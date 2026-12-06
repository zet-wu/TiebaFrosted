import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../core/device.dart';
import 'im_proto.dart';
import 'im_socket.dart';
import 'local_db.dart';
import 'models.dart';
import 'repo.dart';
import 'store.dart';

/// 新到达的私信事件（用于前台应用内横幅或后台系统通知栏）。
class ImIncomingEvent {
  const ImIncomingEvent({
    required this.peerUid,
    required this.peerName,
    required this.peerPortrait,
    required this.message,
  });

  final int peerUid;
  final String peerName;
  final String peerPortrait;
  final ImMessageRecord message;

  String get preview => imMessagePreview(message.msgType, message.content);
}

/// 贴吧本地私信状态与同步中枢。
///
/// 职责：
/// 1. 管理 `im.tieba.baidu.com:8000` WebSocket 长连接、前后台切换、多账号切换与指数退避重连；
/// 2. 维护单账号 `priv_gid` 与 `last_synced_msg_id` 游标，自动增量拉取离线/实时消息与已读回执；
/// 3. 将所有会话与收发记录持久化至 [LocalDb]，驱动私信列表页与 [ChatPage]；
/// 4. 收到非当前会话的新消息时，通过 [onIncomingMessages] 回调触发前台横幅。
class ImCenter extends ChangeNotifier {
  ImCenter({
    required this.repo,
    required this.store,
    required this.db,
    required this.device,
    ImWebSocketConnector? wsConnector,
    Duration Function(int attempt)? reconnectDelayBuilder,
    this.pushDebounce = const Duration(milliseconds: 150),
    this.enableProfileEnrichment = true,
    this.autoConnect = true,
  }) : _wsConnector = wsConnector,
       _reconnectDelayBuilder = reconnectDelayBuilder ?? _defaultBackoff {
    _socket = TiebaImSocket(device: device, connector: _wsConnector);
    _pushSub = _socket.pushes.listen(_onPushNotifies);
    _stateSub = _socket.states.listen(_onSocketState);
    _dropSub = _socket.unexpectedDisconnects.listen(_onUnexpectedDrop);
    _identity = _identityOf();
    store.addListener(_onStoreChange);
  }

  final TiebaRepo repo;
  final FrostedStore store;
  final LocalDb db;
  final TiebaDevice device;
  final ImWebSocketConnector? _wsConnector;
  final Duration Function(int attempt) _reconnectDelayBuilder;
  final Duration pushDebounce;
  final bool enableProfileEnrichment;
  final bool autoConnect;

  late final TiebaImSocket _socket;
  StreamSubscription<List<ImPushNotify>>? _pushSub;
  StreamSubscription<ImConnectionState>? _stateSub;
  StreamSubscription<Object?>? _dropSub;

  String _identity = '';
  bool _booted = false;
  bool _disposed = false;
  bool _foreground = true;
  bool _connecting = false;
  bool _syncing = false;
  int _reconnectAttempt = 0;
  Timer? _reconnectTimer;
  Timer? _pushDebounceTimer;
  Timer? _keepaliveTimer;
  Future<void>? _connectFuture;

  static const _fgHeartbeatPrefKey = 'im_fg_heartbeat_ms';

  ImConnectionState _connectionState = ImConnectionState.disconnected;
  ImSyncStateRecord _syncState = const ImSyncStateRecord(accountUid: '');
  List<ImConversationRecord> _conversations = const [];
  final Map<int, List<ImMessageRecord>> _loadedMessages = {};
  final Set<int> _enrichingPeers = {};
  int? _activeChatPeerUid;
  String? _lastError;
  bool _authRejected = false;

  /// 前台收到非当前活跃会话的新私信时回调（`FrostedShell` 据此弹横幅）。
  void Function(List<ImIncomingEvent> events)? onIncomingMessages;

  /// 服务端推送 `groupType=8` 杂项红点时回调（可联动 `NoticeCenter` 刷新）。
  VoidCallback? onMiscNoticePush;

  ImConnectionState get connectionState => _connectionState;
  bool get isConnected => _connectionState == ImConnectionState.connected;
  bool get syncing => _syncing;
  String? get lastError => _lastError;
  bool get authRejected => _authRejected;
  int get privGid => _syncState.privGid;
  int get lastSyncedMsgId => _syncState.lastSyncedMsgId;
  List<ImConversationRecord> get conversations => _conversations;

  int get totalUnreadCount =>
      _conversations.fold(0, (sum, c) => sum + c.unreadCount);

  ImConversationRecord? conversationOf(int peerUid) {
    for (final c in _conversations) {
      if (c.peerUid == peerUid) return c;
    }
    return null;
  }

  /// 获取当前内存已加载的会话消息列表（最新在 index 0）。
  List<ImMessageRecord> messagesOf(int peerUid) =>
      List.unmodifiable(_loadedMessages[peerUid] ?? const []);

  String get _accountUid => store.uid;

  static Duration _defaultBackoff(int attempt) {
    final seconds = min(30, 1 << attempt.clamp(0, 5));
    return Duration(seconds: seconds);
  }

  String _identityOf() => '${store.uid}|${store.bduss}';

  /// 启动私信中枢：立即恢复本地 SQLite 会话，再在已登录且允许自动连接时建立长连接。
  Future<void> bootstrap() async {
    if (_booted || _disposed) return;
    _booted = true;
    if (autoConnect && _foreground) {
      _markForegroundHeartbeat(active: true);
      _startKeepalive();
    }
    await _reloadAccountLocalState();
    if (autoConnect && store.isLoggedIn && _foreground) {
      unawaited(ensureConnected(syncAfterConnect: true));
    }
  }

  /// 从本地数据库重读会话与当前活跃聊天记录（用于后台补拉落库后回到前台同步 UI）。
  Future<void> reloadFromStorage() async {
    if (_disposed) return;
    await _reloadAccountLocalState();
    final active = _activeChatPeerUid;
    if (active != null && active > 0 && _accountUid.isNotEmpty) {
      await _reloadLoadedMessages(_accountUid, active);
      _notify();
    }
  }

  /// 前后台切换：退到后台主动挂起长连接省电；回前台立即同步本地存储并恢复长连接。
  void setForeground(bool foreground) {
    if (_foreground == foreground || _disposed) return;
    _foreground = foreground;
    if (!foreground) {
      _markForegroundHeartbeat(active: false);
      _cancelTimers();
      unawaited(_socket.disconnect());
      _setConnectionState(ImConnectionState.disconnected);
      return;
    }
    if (autoConnect) {
      _markForegroundHeartbeat(active: true);
      _startKeepalive();
    }
    unawaited(reloadFromStorage());
    if (autoConnect && store.isLoggedIn) {
      _reconnectAttempt = 0;
      unawaited(ensureConnected(syncAfterConnect: true));
    }
  }

  void _markForegroundHeartbeat({required bool active}) {
    if (!autoConnect) return;
    unawaited(
      store.prefs.setInt(
        _fgHeartbeatPrefKey,
        active ? DateTime.now().millisecondsSinceEpoch : 0,
      ),
    );
  }

  void _startKeepalive() {
    if (!autoConnect || _disposed) return;
    _keepaliveTimer?.cancel();
    _keepaliveTimer = Timer.periodic(const Duration(seconds: 35), (_) {
      if (_disposed || !_foreground) return;
      _markForegroundHeartbeat(active: true);
      if (store.isLoggedIn && _socket.isConnected && !_syncing) {
        unawaited(_pullPrivateMessages(announce: true, forcePull: true));
      }
    });
  }

  /// 判断前台主引擎近期是否在线（供后台 Isolate 避免抢占同一账号的 WS 会话）。
  static bool isForegroundHeartbeatFresh(int? lastMs) {
    if (lastMs == null || lastMs <= 0) return false;
    return DateTime.now().millisecondsSinceEpoch - lastMs < 60000;
  }

  /// 记录当前停留在哪个会话页，抑制该会话的顶部横幅并自动清零未读。
  void setActiveChatPeer(int? peerUid) {
    _activeChatPeerUid = peerUid;
    if (peerUid != null && peerUid > 0) {
      unawaited(markConversationRead(peerUid));
    }
  }

  void _onStoreChange() {
    if (_disposed) return;
    final next = _identityOf();
    if (next == _identity) return;
    _identity = next;
    _cancelTimers();
    _loadedMessages.clear();
    _enrichingPeers.clear();
    _lastError = null;
    _authRejected = false;
    _reconnectAttempt = 0;
    unawaited(_handleAccountSwitch());
  }

  Future<void> _handleAccountSwitch() async {
    await _socket.disconnect();
    if (_disposed) return;
    await _reloadAccountLocalState();
    if (!_disposed && autoConnect && store.isLoggedIn && _foreground) {
      unawaited(ensureConnected(syncAfterConnect: true));
    }
  }

  Future<void> _reloadAccountLocalState() async {
    final uid = _accountUid;
    if (uid.isEmpty || !store.isLoggedIn) {
      _syncState = const ImSyncStateRecord(accountUid: '');
      _conversations = const [];
      _loadedMessages.clear();
      _notify();
      return;
    }
    _syncState = await db.getImSyncState(uid);
    _conversations = await db.getImConversations(uid);
    _notify();
  }

  /// 确保已连接 WS；如已在连接中则复用同一 Future。
  Future<bool> ensureConnected({bool syncAfterConnect = true}) async {
    if (_disposed || !store.isLoggedIn) return false;
    if (_socket.isConnected) {
      if (syncAfterConnect) await syncNow(announce: false);
      return true;
    }
    if (_connectFuture != null) {
      try {
        await _connectFuture;
      } on Object {
        // 已在下方返回连接态
      }
      return _socket.isConnected;
    }

    final future = _doConnect(syncAfterConnect: syncAfterConnect);
    _connectFuture = future;
    try {
      await future;
    } finally {
      if (identical(_connectFuture, future)) {
        _connectFuture = null;
      }
    }
    return _socket.isConnected;
  }

  Future<void> _doConnect({required bool syncAfterConnect}) async {
    if (_disposed || _connecting || !store.isLoggedIn) return;
    _connecting = true;
    _cancelReconnectTimer();
    _setConnectionState(
      _reconnectAttempt > 0
          ? ImConnectionState.reconnecting
          : ImConnectionState.connecting,
    );

    final uidAtStart = _accountUid;
    final bdussAtStart = store.bduss;
    try {
      final acc = store.currentAccount;
      ImInitResult init;
      try {
        init = await _socket.connect(
          bduss: bdussAtStart,
          stoken: store.stoken,
          zid: store.zid,
          baiduId: acc?.baiduId ?? '',
          fullHandshake: store.stoken.isNotEmpty,
        );
      } on ImAuthRejectedException {
        if (store.stoken.isEmpty) rethrow;
        if (kDebugMode) {
          debugPrint('[IM] full handshake rejected, retrying minimal handshake');
        }
        init = await _socket.connect(
          bduss: bdussAtStart,
          stoken: store.stoken,
          zid: store.zid,
          baiduId: acc?.baiduId ?? '',
          fullHandshake: false,
        );
      }
      if (_disposed || _accountUid != uidAtStart) return;

      _reconnectAttempt = 0;
      _lastError = null;
      _authRejected = false;

      final priv = init.privateGroup;
      if (kDebugMode) {
        debugPrint(
          '[IM] handshake ok: uid=${init.user.userId} '
          'groups=${init.groups.map((g) => '${g.groupType}:${g.groupId}@${g.lastMsgId}').join(',')} '
          'localCursor=${_syncState.lastSyncedMsgId}',
        );
      }
      if (priv != null && priv.groupId > 0 && priv.groupId != _syncState.privGid) {
        _syncState = _syncState.copyWith(
          privGid: priv.groupId,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        );
        await db.saveImSyncState(_syncState);
      }

      if (syncAfterConnect && priv != null && priv.groupId > 0) {
        await _pullPrivateMessages(
          announce: false,
          serverLatestMsgId: priv.lastMsgId,
        );
      }
      _notify();
    } on Object catch (e) {
      if (kDebugMode) debugPrint('[IM] connect failed: $e');
      if (_disposed || _accountUid != uidAtStart) return;
      _lastError = _cleanErr(e);
      _authRejected = e is ImAuthRejectedException;
      _setConnectionState(ImConnectionState.disconnected);
      // 鉴权被服务端明确拒绝时不再自动高频重连，避免反复冲击触发风控；等用户手动重连或重登。
      if (!_authRejected) {
        _scheduleReconnect();
      }
    } finally {
      _connecting = false;
    }
  }

  /// 手动或下拉触发一次同步（未连上时先重连）。
  Future<void> syncNow({bool announce = false}) async {
    if (_disposed || !store.isLoggedIn) return;
    if (!_socket.isConnected) {
      await ensureConnected(syncAfterConnect: true);
      return;
    }
    await _pullPrivateMessages(announce: announce, forcePull: true);
  }

  Future<void> _pullPrivateMessages({
    required bool announce,
    int serverLatestMsgId = 0,
    bool forcePull = false,
  }) async {
    if (_disposed || _syncing || !_socket.isConnected) return;
    final uid = _accountUid;
    final gid = _syncState.privGid;
    if (uid.isEmpty || gid <= 0) return;

    final cursor = _syncState.lastSyncedMsgId;
    if (!forcePull && serverLatestMsgId > 0 && serverLatestMsgId <= cursor) {
      return;
    }

    _syncing = true;
    _notify();
    try {
      final groups = await _socket.getGroupMsg(
        [(groupId: gid, lastMsgId: cursor)],
        getType: 1,
      );
      if (kDebugMode) {
        final summary = groups
            .map(
              (g) =>
                  'gid=${g.groupId}(type=${g.groupType},msgs=${g.messages.length},'
                  'types=${g.messages.map((m) => m.msgType).toSet()})',
            )
            .join('; ');
        debugPrint(
          '[IM] getGroupMsg(gid=$gid, cursor=$cursor, serverLatest=$serverLatestMsgId) -> [$summary]',
        );
      }
      if (_disposed || _accountUid != uid) return;

      final result = await _ingestGroups(
        accountUid: uid,
        groups: groups,
        announce: announce,
        serverLatestMsgId: serverLatestMsgId,
      );

      if (result.freshEvents.isNotEmpty && announce) {
        final visible = [
          for (final ev in result.freshEvents)
            if (ev.peerUid != _activeChatPeerUid) ev,
        ];
        if (visible.isNotEmpty) {
          onIncomingMessages?.call(visible);
        }
      }
      if (result.activePeerLatestMsgId > 0 && _activeChatPeerUid != null) {
        unawaited(markConversationRead(_activeChatPeerUid!));
      }
      _lastError = null;
    } on Object catch (e) {
      if (kDebugMode) debugPrint('[IM] pull failed: $e');
      if (!_disposed && _accountUid == uid) {
        _lastError = _cleanErr(e);
      }
    } finally {
      _syncing = false;
      _notify();
    }
  }

  Future<({List<ImIncomingEvent> freshEvents, int activePeerLatestMsgId})>
  _ingestGroups({
    required String accountUid,
    required List<ImMsgGroup> groups,
    required bool announce,
    int serverLatestMsgId = 0,
  }) async {
    final myUid = int.tryParse(accountUid) ?? 0;
    var maxCursor = max(_syncState.lastSyncedMsgId, serverLatestMsgId);
    final freshEvents = <ImIncomingEvent>[];
    var activePeerLatestMsgId = 0;
    final touchedPeers = <int>{};

    for (final group in groups) {
      if (group.groupType != TiebaImGroupType.privateMsg) continue;
      if (group.groupId > 0 && _syncState.privGid == 0) {
        _syncState = _syncState.copyWith(privGid: group.groupId);
      }

      for (final remote in group.messages) {
        if (remote.msgId > maxCursor) maxCursor = remote.msgId;
        var peerUid = remote.user.userId;
        final isSystemNotice = TiebaImMsgType.isSystemType(remote.msgType);
        if (isSystemNotice && (peerUid <= 0 || peerUid == myUid)) {
          peerUid =
              parseImSystemNoticePeerUid(remote.content, myUid: myUid) ?? 0;
        }
        if (peerUid <= 0) continue;

        // 1) 对方发来的已读回执（msgType == 22, eventId == 22001）
        if (remote.msgType == TiebaImMsgType.readReceipt) {
          final readMsgId = remote.parsePeerReadMsgId();
          if (readMsgId != null && readMsgId > 0) {
            final existing = await db.getImConversation(accountUid, peerUid);
            if (existing != null && readMsgId > existing.peerReadMsgId) {
              await db.upsertImConversation(
                existing.copyWith(peerReadMsgId: readMsgId),
              );
              touchedPeers.add(peerUid);
            }
          }
          continue;
        }

        // 跳过自己回显且无明确目标 peer 的消息，避免生成“和自己聊天”的脏会话
        if (myUid > 0 && peerUid == myUid) continue;

        final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        final msgTime = remote.createTime > 0 ? remote.createTime : nowSec;
        final inserted = await db.insertImMessage(
          ImMessageRecord(
            accountUid: accountUid,
            peerUid: peerUid,
            serverMsgId: remote.msgId,
            recordId: remote.recordId,
            isMine: false,
            msgType: remote.msgType,
            content: remote.content,
            createTime: msgTime,
            status: ImMessageStatus.sent,
          ),
        );
        if (inserted == null) continue; // 已存在（幂等去重）

        final prev = await db.getImConversation(accountUid, peerUid);
        final isViewingPeer = _activeChatPeerUid == peerUid;
        final nextPeerName = remote.user.userName.isNotEmpty
            ? remote.user.userName
            : (prev?.peerName ?? '');
        final nextPeerNameShow = remote.user.nameShow.isNotEmpty
            ? remote.user.nameShow
            : (prev?.peerNameShow ?? '');
        final nextPortrait = remote.user.portrait.isNotEmpty
            ? remote.user.portrait
            : (prev?.peerPortrait ?? '');
        final isNewer = prev == null ||
            msgTime > prev.lastTime ||
            remote.msgId >= prev.lastMsgId;
        // 系统提示条不覆盖已有真实消息预览，也不增加未读数或弹横幅。
        final shouldUpdatePreview =
            isNewer && (!isSystemNotice || (prev?.lastContent.isEmpty ?? true));

        final updatedConv = (prev ??
                ImConversationRecord(accountUid: accountUid, peerUid: peerUid))
            .copyWith(
              peerName: nextPeerName,
              peerNameShow: nextPeerNameShow,
              peerPortrait: nextPortrait,
              lastMsgId: max(prev?.lastMsgId ?? 0, remote.msgId),
              lastContent: shouldUpdatePreview
                  ? remote.content
                  : (prev?.lastContent ?? remote.content),
              lastMsgType: shouldUpdatePreview
                  ? remote.msgType
                  : (prev?.lastMsgType ?? remote.msgType),
              lastTime: max(prev?.lastTime ?? 0, msgTime),
              unreadCount: isSystemNotice
                  ? (prev?.unreadCount ?? 0)
                  : (isViewingPeer ? 0 : (prev?.unreadCount ?? 0) + 1),
              hidden: false,
            );
        await db.upsertImConversation(updatedConv);
        touchedPeers.add(peerUid);

        if (!isSystemNotice) {
          if (isViewingPeer && remote.msgId > activePeerLatestMsgId) {
            activePeerLatestMsgId = remote.msgId;
          }
          freshEvents.add(
            ImIncomingEvent(
              peerUid: peerUid,
              peerName: updatedConv.displayName,
              peerPortrait: updatedConv.peerPortrait,
              message: inserted,
            ),
          );
        }
        if (enableProfileEnrichment && updatedConv.peerNameShow.isEmpty) {
          unawaited(_enrichPeerProfile(accountUid, peerUid));
        }
      }
    }

    if (maxCursor != _syncState.lastSyncedMsgId ||
        _syncState.accountUid != accountUid) {
      _syncState = ImSyncStateRecord(
        accountUid: accountUid,
        privGid: _syncState.privGid,
        lastSyncedMsgId: maxCursor,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );
      await db.saveImSyncState(_syncState);
    }

    if (touchedPeers.isNotEmpty) {
      _conversations = await db.getImConversations(accountUid);
      for (final peerUid in touchedPeers) {
        if (_loadedMessages.containsKey(peerUid)) {
          await _reloadLoadedMessages(accountUid, peerUid);
        }
      }
    }
    return (
      freshEvents: freshEvents,
      activePeerLatestMsgId: activePeerLatestMsgId,
    );
  }

  /// 确保与 [peerUid] 存在会话（例如从他人主页点「私信」发起新对话），并同步缓存基础资料。
  Future<ImConversationRecord> openOrCreateConversation({
    required int peerUid,
    String peerName = '',
    String peerNameShow = '',
    String peerPortrait = '',
  }) async {
    final uid = _accountUid;
    final existing = await db.getImConversation(uid, peerUid);
    if (existing != null) {
      final merged = existing.copyWith(
        peerName: peerName.isNotEmpty ? peerName : existing.peerName,
        peerNameShow: peerNameShow.isNotEmpty
            ? peerNameShow
            : existing.peerNameShow,
        peerPortrait: peerPortrait.isNotEmpty
            ? peerPortrait
            : existing.peerPortrait,
        hidden: false,
      );
      if (merged.peerName != existing.peerName ||
          merged.peerNameShow != existing.peerNameShow ||
          merged.peerPortrait != existing.peerPortrait ||
          existing.hidden) {
        await db.upsertImConversation(merged);
        _conversations = await db.getImConversations(uid);
        _notify();
      }
      return merged;
    }

    final created = ImConversationRecord(
      accountUid: uid,
      peerUid: peerUid,
      peerName: peerName,
      peerNameShow: peerNameShow,
      peerPortrait: peerPortrait,
    );
    await db.upsertImConversation(created);
    _conversations = await db.getImConversations(uid);
    _notify();
    if (enableProfileEnrichment && peerNameShow.isEmpty && peerUid > 0) {
      unawaited(_enrichPeerProfile(uid, peerUid));
    }
    return created;
  }

  /// 加载与 [peerUid] 的本地聊天记录（首页）。
  Future<List<ImMessageRecord>> loadMessages(
    int peerUid, {
    int limit = 30,
  }) async {
    final uid = _accountUid;
    if (uid.isEmpty) return const [];
    final list = await db.getImMessages(uid, peerUid, limit: limit);
    _loadedMessages[peerUid] = list;
    _notify();
    return list;
  }

  /// 向上翻页加载更早的本地记录；返回本次新增条数。
  Future<int> loadMoreMessages(int peerUid, {int limit = 30}) async {
    final uid = _accountUid;
    final current = _loadedMessages[peerUid];
    if (uid.isEmpty || current == null || current.isEmpty) return 0;
    final oldestLocalId = current.last.localId;
    final older = await db.getImMessages(
      uid,
      peerUid,
      limit: limit,
      beforeLocalId: oldestLocalId,
    );
    if (older.isEmpty) return 0;
    _loadedMessages[peerUid] = [...current, ...older];
    _notify();
    return older.length;
  }

  Future<void> _reloadLoadedMessages(String accountUid, int peerUid) async {
    final currentLen = _loadedMessages[peerUid]?.length ?? 30;
    final limit = max(30, currentLen + 10);
    _loadedMessages[peerUid] = await db.getImMessages(
      accountUid,
      peerUid,
      limit: limit,
    );
  }

  /// 发送纯文本私信（含 `#(滑稽)` 表情占位符），先乐观落库再经 WS 发送。
  Future<ImMessageRecord> sendText({
    required int peerUid,
    required String text,
    String peerName = '',
    String peerNameShow = '',
    String peerPortrait = '',
  }) async {
    final uid = _accountUid;
    final clean = text.trim();
    if (uid.isEmpty || !store.isLoggedIn) {
      throw StateError('请先登录贴吧账号');
    }
    if (peerUid <= 0) {
      throw ArgumentError('无效的目标用户 ID');
    }
    if (clean.isEmpty) {
      throw ArgumentError('私信内容不能为空');
    }

    final conv = await openOrCreateConversation(
      peerUid: peerUid,
      peerName: peerName,
      peerNameShow: peerNameShow,
      peerPortrait: peerPortrait,
    );
    final recordId = _nextLocalMsgId(conv);
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    final optimistic = await db.insertImMessage(
      ImMessageRecord(
        accountUid: uid,
        peerUid: peerUid,
        recordId: recordId,
        isMine: true,
        msgType: TiebaImMsgType.text,
        content: clean,
        createTime: nowSec,
        status: ImMessageStatus.sending,
      ),
    );
    if (optimistic == null) {
      throw StateError('写入本地私信失败');
    }

    await db.upsertImConversation(
      conv.copyWith(
        lastLocalMsgId: recordId,
        lastContent: clean,
        lastMsgType: TiebaImMsgType.text,
        lastTime: nowSec,
        hidden: false,
      ),
    );
    _conversations = await db.getImConversations(uid);
    _prependLoadedMessage(peerUid, optimistic);
    _notify();

    return _transmitMessage(optimistic, recordId: recordId);
  }

  /// 发送图片私信（`msgType = 2`）：先乐观落库展示本地预览，再经贴吧图床上传并走 WS 发送。
  Future<ImMessageRecord> sendImage({
    required int peerUid,
    required File file,
    int width = 1080,
    int height = 1080,
    String peerName = '',
    String peerNameShow = '',
    String peerPortrait = '',
  }) async {
    final uid = _accountUid;
    if (uid.isEmpty || !store.isLoggedIn) {
      throw StateError('请先登录贴吧账号');
    }
    if (peerUid <= 0) {
      throw ArgumentError('无效的目标用户 ID');
    }

    final conv = await openOrCreateConversation(
      peerUid: peerUid,
      peerName: peerName,
      peerNameShow: peerNameShow,
      peerPortrait: peerPortrait,
    );
    final recordId = _nextLocalMsgId(conv);
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final placeholder = encodeImImageLocalContent(
      ImImagePayload(
        width: width,
        height: height,
        bigWidth: width,
        bigHeight: height,
        localPath: file.path,
      ),
    );

    final optimistic = await db.insertImMessage(
      ImMessageRecord(
        accountUid: uid,
        peerUid: peerUid,
        recordId: recordId,
        isMine: true,
        msgType: TiebaImMsgType.image,
        content: placeholder,
        createTime: nowSec,
        status: ImMessageStatus.sending,
      ),
    );
    if (optimistic == null) {
      throw StateError('写入本地图片私信失败');
    }

    await db.upsertImConversation(
      conv.copyWith(
        lastLocalMsgId: recordId,
        lastContent: placeholder,
        lastMsgType: TiebaImMsgType.image,
        lastTime: nowSec,
        hidden: false,
      ),
    );
    _conversations = await db.getImConversations(uid);
    _prependLoadedMessage(peerUid, optimistic);
    _notify();

    return _uploadAndTransmitImage(
      optimistic,
      file: file,
      width: width,
      height: height,
      recordId: recordId,
    );
  }

  Future<ImMessageRecord> _uploadAndTransmitImage(
    ImMessageRecord pending, {
    required File file,
    required int width,
    required int height,
    required int recordId,
  }) async {
    final uid = pending.accountUid;
    try {
      final uploaded = await repo.uploadImage(
        file: file,
        forumName: '',
        width: width,
        height: height,
      );
      if (uploaded.smallUrl.isEmpty && uploaded.bigUrl.isEmpty) {
        throw const TiebaApiException(-1, '图片上传未返回可用地址');
      }
      final payload = ImImagePayload(
        src: uploaded.smallUrl,
        bigSrc: uploaded.bigUrl,
        width: uploaded.smallWidth,
        height: uploaded.smallHeight,
        bigWidth: uploaded.bigWidth,
        bigHeight: uploaded.bigHeight,
        picId: int.tryParse(uploaded.picId) ?? 0,
      );
      final protocolContent = encodeImImageProtocolContent(payload);
      final ready = pending.copyWith(content: protocolContent);
      await db.updateImMessage(ready);
      if (!_disposed && _accountUid == uid) {
        _replaceLoadedMessage(pending.peerUid, ready);
        _notify();
      }
      return await _transmitMessage(ready, recordId: recordId);
    } on Object catch (e) {
      final failed = pending.copyWith(
        status: ImMessageStatus.failed,
        failReason: _cleanErr(e),
      );
      await db.updateImMessage(failed);
      if (!_disposed && _accountUid == uid) {
        _replaceLoadedMessage(pending.peerUid, failed);
        _notify();
      }
      return failed;
    }
  }

  /// 重发一条发送失败的消息（图片消息若尚未上传成功则自动补传）。
  Future<ImMessageRecord> retryMessage(ImMessageRecord failed) async {
    final uid = _accountUid;
    if (uid.isEmpty || failed.accountUid != uid) return failed;
    final conv = await db.getImConversation(uid, failed.peerUid);
    final recordId = conv == null ? failed.recordId + 1 : _nextLocalMsgId(conv);
    final retrying = failed.copyWith(
      recordId: recordId,
      status: ImMessageStatus.sending,
      failReason: '',
    );
    await db.updateImMessage(retrying);
    _replaceLoadedMessage(failed.peerUid, retrying);
    _notify();

    if (retrying.isImage) {
      final imgs = parseImImagePayloads(retrying.content);
      final first = imgs.isNotEmpty ? imgs.first : null;
      if (first != null && !first.hasRemoteUrl && first.localPath.isNotEmpty) {
        return _uploadAndTransmitImage(
          retrying,
          file: File(first.localPath),
          width: first.displayWidth > 0 ? first.displayWidth : 1080,
          height: first.displayHeight > 0 ? first.displayHeight : 1080,
          recordId: recordId,
        );
      }
    }
    return _transmitMessage(retrying, recordId: recordId);
  }

  Future<ImMessageRecord> _transmitMessage(
    ImMessageRecord pending, {
    required int recordId,
  }) async {
    final uid = pending.accountUid;
    try {
      final ok = await ensureConnected(syncAfterConnect: false);
      if (!ok) {
        throw StateError(_lastError ?? '私信服务未连接，请检查网络后重试');
      }
      if (kDebugMode) {
        debugPrint(
          '[IM] sendPersonalMsg toUid=${pending.peerUid} '
          'msgType=${pending.msgType} recordId=$recordId privGid=${_syncState.privGid}',
        );
      }
      final res = await _socket.sendPersonalMsg(
        toUid: pending.peerUid,
        content: pending.content,
        recordId: recordId,
        msgType: pending.msgType,
      );
      if (kDebugMode) {
        debugPrint(
          '[IM] sendPersonalMsg ok: msgId=${res.msgId} groupId=${res.groupId} '
          'recordId=${res.recordId} toUid=${res.toUid}',
        );
      }
      final confirmed = pending.copyWith(
        serverMsgId: res.msgId,
        recordId: res.recordId > 0 ? res.recordId : recordId,
        status: ImMessageStatus.sent,
        failReason: '',
      );
      await db.updateImMessage(confirmed);

      if (res.groupId > 0 && res.toUserType == 0 && _syncState.privGid == 0) {
        _syncState = _syncState.copyWith(
          privGid: res.groupId,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        );
        await db.saveImSyncState(_syncState);
      }

      final conv = await db.getImConversation(uid, pending.peerUid);
      if (conv != null) {
        await db.upsertImConversation(
          conv.copyWith(
            lastMsgId: max(conv.lastMsgId, res.msgId),
            lastLocalMsgId: max(
              conv.lastLocalMsgId,
              res.recordId > 0 ? res.recordId : recordId,
            ),
            lastContent: pending.content,
            lastMsgType: pending.msgType,
            lastTime: max(conv.lastTime, pending.createTime),
          ),
        );
      }
      if (!_disposed && _accountUid == uid) {
        _conversations = await db.getImConversations(uid);
        _replaceLoadedMessage(pending.peerUid, confirmed);
        _notify();
      }
      return confirmed;
    } on Object catch (e) {
      final failed = pending.copyWith(
        status: ImMessageStatus.failed,
        failReason: _cleanErr(e),
      );
      await db.updateImMessage(failed);
      if (!_disposed && _accountUid == uid) {
        _replaceLoadedMessage(pending.peerUid, failed);
        _notify();
      }
      return failed;
    }
  }

  /// 标记与 [peerUid] 的会话已读，并在连接可用时向服务端上报 `CMD 205006`。
  Future<void> markConversationRead(int peerUid) async {
    final uid = _accountUid;
    if (uid.isEmpty || peerUid <= 0) return;
    final conv = await db.getImConversation(uid, peerUid);
    if (conv == null) return;

    if (conv.unreadCount > 0) {
      await db.upsertImConversation(conv.copyWith(unreadCount: 0));
      _conversations = await db.getImConversations(uid);
      _notify();
    }

    final gid = _syncState.privGid;
    if (gid <= 0 || !_socket.isConnected) return;

    // 取对方发来的最新一条服务端 msgId 上报已读
    final recent = await db.getImMessages(uid, peerUid, limit: 20);
    var latestIncomingId = 0;
    for (final m in recent) {
      if (!m.isMine && m.serverMsgId > latestIncomingId) {
        latestIncomingId = m.serverMsgId;
      }
    }
    if (latestIncomingId <= 0 || latestIncomingId <= conv.myReportedReadMsgId) {
      return;
    }

    try {
      final res = await _socket.commitReadReceipt(
        groupId: gid,
        toUid: peerUid,
        msgId: latestIncomingId,
      );
      final ackId = res.readMsgId > 0 ? res.readMsgId : latestIncomingId;
      final latestConv = await db.getImConversation(uid, peerUid);
      if (latestConv != null && ackId > latestConv.myReportedReadMsgId) {
        await db.upsertImConversation(
          latestConv.copyWith(myReportedReadMsgId: ackId),
        );
        if (!_disposed && _accountUid == uid) {
          _conversations = await db.getImConversations(uid);
          _notify();
        }
      }
    } on Object {
      // 已读回执上报失败不影响本地未读清零，下次打开会话会重试
    }
  }

  Future<void> setPinned(int peerUid, bool pinned) async {
    final uid = _accountUid;
    final conv = await db.getImConversation(uid, peerUid);
    if (conv == null) return;
    await db.upsertImConversation(conv.copyWith(pinned: pinned));
    _conversations = await db.getImConversations(uid);
    _notify();
  }

  Future<void> deleteConversation(
    int peerUid, {
    bool clearMessages = true,
  }) async {
    final uid = _accountUid;
    if (uid.isEmpty) return;
    await db.deleteImConversation(uid, peerUid, clearMessages: clearMessages);
    _loadedMessages.remove(peerUid);
    _conversations = await db.getImConversations(uid);
    _notify();
  }

  Future<void> clearMessages(int peerUid) async {
    final uid = _accountUid;
    if (uid.isEmpty) return;
    await db.clearImConversationMessages(uid, peerUid);
    final conv = await db.getImConversation(uid, peerUid);
    if (conv != null) {
      await db.upsertImConversation(
        conv.copyWith(lastContent: '', unreadCount: 0),
      );
    }
    _loadedMessages[peerUid] = const [];
    _conversations = await db.getImConversations(uid);
    _notify();
  }

  Future<void> deleteLocalMessage(int peerUid, int localId) async {
    final uid = _accountUid;
    if (uid.isEmpty) return;
    await db.deleteImMessage(localId);
    final list = _loadedMessages[peerUid];
    if (list != null) {
      _loadedMessages[peerUid] = [
        for (final m in list)
          if (m.localId != localId) m,
      ];
    }
    _notify();
  }

  int _nextLocalMsgId(ImConversationRecord conv) {
    final base = max(conv.lastLocalMsgId, conv.lastMsgId * 100);
    return base + 1;
  }

  void _prependLoadedMessage(int peerUid, ImMessageRecord msg) {
    final list = _loadedMessages[peerUid];
    if (list == null) {
      _loadedMessages[peerUid] = [msg];
    } else {
      _loadedMessages[peerUid] = [msg, ...list];
    }
  }

  void _replaceLoadedMessage(int peerUid, ImMessageRecord updated) {
    final list = _loadedMessages[peerUid];
    if (list == null) return;
    _loadedMessages[peerUid] = [
      for (final m in list)
        if (m.localId == updated.localId) updated else m,
    ];
  }

  Future<void> _enrichPeerProfile(String accountUid, int peerUid) async {
    if (_enrichingPeers.contains(peerUid)) return;
    _enrichingPeers.add(peerUid);
    try {
      final profile = await repo.getUserProfile(targetUid: peerUid);
      if (_disposed || _accountUid != accountUid) return;
      final user = profile.user;
      final conv = await db.getImConversation(accountUid, peerUid);
      if (conv == null) return;
      final updated = conv.copyWith(
        peerName: user.name.isNotEmpty ? user.name : conv.peerName,
        peerNameShow: user.nameShow.isNotEmpty
            ? user.nameShow
            : conv.peerNameShow,
        peerPortrait: user.portrait.isNotEmpty
            ? user.portrait
            : conv.peerPortrait,
      );
      if (updated.peerName != conv.peerName ||
          updated.peerNameShow != conv.peerNameShow ||
          updated.peerPortrait != conv.peerPortrait) {
        await db.upsertImConversation(updated);
        _conversations = await db.getImConversations(accountUid);
        _notify();
      }
    } on Object {
      // 资料补全失败静默忽略，保持已有 userName/portrait
    } finally {
      _enrichingPeers.remove(peerUid);
    }
  }

  void _onPushNotifies(List<ImPushNotify> notifies) {
    if (_disposed) return;
    var hasPrivate = false;
    var hasMisc = false;
    for (final n in notifies) {
      if (n.groupType == TiebaImGroupType.privateMsg) {
        hasPrivate = true;
        if (n.groupId > 0 && _syncState.privGid == 0) {
          _syncState = _syncState.copyWith(privGid: n.groupId);
          unawaited(db.saveImSyncState(_syncState));
        }
      } else if (n.groupType == TiebaImGroupType.misc) {
        hasMisc = true;
      }
    }
    if (hasMisc) {
      onMiscNoticePush?.call();
    }
    if (hasPrivate) {
      _pushDebounceTimer?.cancel();
      _pushDebounceTimer = Timer(pushDebounce, () {
        if (!_disposed) {
          unawaited(_pullPrivateMessages(announce: true, forcePull: true));
        }
      });
    }
  }

  void _onSocketState(ImConnectionState next) {
    if (_disposed) return;
    _setConnectionState(next);
  }

  void _onUnexpectedDrop(Object? err) {
    if (_disposed) return;
    if (err != null) _lastError = _cleanErr(err);
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (_disposed || !_foreground || !store.isLoggedIn) return;
    _cancelReconnectTimer();
    final delay = _reconnectDelayBuilder(_reconnectAttempt);
    _reconnectAttempt++;
    _setConnectionState(ImConnectionState.reconnecting);
    _reconnectTimer = Timer(delay, () {
      if (_disposed || !_foreground || !store.isLoggedIn) return;
      unawaited(ensureConnected(syncAfterConnect: true));
    });
  }

  void _setConnectionState(ImConnectionState next) {
    if (_connectionState == next) return;
    _connectionState = next;
    _notify();
  }

  void _cancelReconnectTimer() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
  }

  void _cancelTimers() {
    _cancelReconnectTimer();
    _pushDebounceTimer?.cancel();
    _pushDebounceTimer = null;
    _keepaliveTimer?.cancel();
    _keepaliveTimer = null;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _markForegroundHeartbeat(active: false);
    _cancelTimers();
    store.removeListener(_onStoreChange);
    onIncomingMessages = null;
    onMiscNoticePush = null;
    unawaited(_pushSub?.cancel() ?? Future<void>.value());
    unawaited(_stateSub?.cancel() ?? Future<void>.value());
    unawaited(_dropSub?.cancel() ?? Future<void>.value());
    unawaited(_socket.dispose());
    super.dispose();
  }

  /// 供 Android 后台周期任务（`background.dart`）做一次短连接握手补拉新私信并落库。
  static Future<List<ImIncomingEvent>> checkBackgroundPrivateMessages({
    required TiebaRepo repo,
    required FrostedStore store,
    required LocalDb db,
    required TiebaDevice device,
    ImWebSocketConnector? wsConnector,
  }) async {
    if (!store.isLoggedIn) return const [];
    final captured = <ImIncomingEvent>[];
    final center = ImCenter(
      repo: repo,
      store: store,
      db: db,
      device: device,
      wsConnector: wsConnector,
      enableProfileEnrichment: false,
    )..onIncomingMessages = captured.addAll;
    try {
      await center._reloadAccountLocalState();
      final connected = await center.ensureConnected(syncAfterConnect: false);
      if (!connected || center.privGid <= 0) return const [];
      await center._pullPrivateMessages(announce: true, forcePull: true);
      return captured;
    } on Object {
      return const [];
    } finally {
      center.dispose();
    }
  }
}

String _cleanErr(Object e) {
  if (e is TiebaApiException) return e.message;
  if (e is TimeoutException) return e.message ?? '私信请求超时，请重试';
  final raw = '$e';
  if (raw.startsWith('Bad state: ')) return raw.substring(11);
  return raw;
}
