/// 消息通知：把「回复我的」「@我的」两类通知聚成一条时间线，负责未读、
/// 定时拉取与前台横幅。
///
/// 消息页（`ui/pages/notifications_page.dart`）按类型分栏浏览，这里给的是跨类型
/// 的一屏：设置 → 通知 → 通知中心。未读按账号存在 [FrostedStore] 里（通知 id
/// 集合），所以冷启动、切号、退出重进都不会把已经看过的再数一遍。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'models.dart';
import 'native_channels.dart';
import 'repo.dart';
import 'settings.dart';
import 'store.dart';

/// 通知属于哪一类。
enum NoticeKind {
  reply('reply', '回复', '回复了你的帖子'),
  at('at', '@提到', '在帖子里 @了你');

  const NoticeKind(this.key, this.label, this.action);

  final String key;
  final String label;

  /// 卡片上「谁做了什么」里的那半句。
  final String action;

  static NoticeKind fromKey(String? key) {
    for (final kind in values) {
      if (kind.key == key) return kind;
    }
    return reply;
  }
}

/// 一条通知：谁、做了什么、什么时候、指向哪条帖子。
///
/// 落盘只留渲染与跳转要用的字段（[toJson] / [fromJson]），不存楼层树。
class NoticeItem {
  const NoticeItem({required this.id, required this.kind, required this.item});

  /// `reply:postId` / `at:postId`：两类来源的 id 空间各自独立，带上类型前缀。
  final String id;
  final NoticeKind kind;
  final NotificationItem item;

  String get action => kind.action;
  String get userName => item.userName.isNotEmpty ? item.userName : '贴吧用户';
  int get userId => item.userId;

  /// 通知时间（秒），排序用。
  int get time => item.time;

  static NoticeItem? fromNotification(NotificationItem item, NoticeKind kind) {
    // 一条回复对应一个 postId；老接口偶尔只给帖子 id，退回它也能去重。
    final key = item.postId > 0 ? item.postId : item.threadId;
    if (key <= 0) return null;
    return NoticeItem(id: '${kind.key}:$key', kind: kind, item: item);
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'kind': kind.key,
    'item': {
      'threadId': item.threadId,
      'postId': item.postId,
      'title': item.title,
      'content': item.content,
      'quoteContent': item.quoteContent,
      'forumName': item.forumName,
      'userName': item.userName,
      'userPortrait': item.userPortrait,
      'userId': item.userId,
      'time': item.time,
      'isFloor': item.isFloor,
    },
  };

  static NoticeItem? fromJson(Map<String, dynamic> o) {
    final id = o['id']?.toString() ?? '';
    final raw = o['item'];
    if (id.isEmpty || raw is! Map) return null;
    return NoticeItem(
      id: id,
      kind: NoticeKind.fromKey(o['kind']?.toString()),
      item: NotificationItem(
        threadId: _int(raw['threadId']),
        postId: _int(raw['postId']),
        title: raw['title']?.toString() ?? '',
        content: raw['content']?.toString() ?? '',
        quoteContent: raw['quoteContent']?.toString() ?? '',
        forumName: raw['forumName']?.toString() ?? '',
        userName: raw['userName']?.toString() ?? '',
        userPortrait: raw['userPortrait']?.toString() ?? '',
        userId: _int(raw['userId']),
        time: _int(raw['time']),
        isFloor: raw['isFloor'] == true,
      ),
    );
  }

  static int _int(Object? value) =>
      value is num ? value.toInt() : int.tryParse('${value ?? ''}') ?? 0;
}

/// 一页通知的取数方式（测试里可以换掉）。
typedef NoticePage = ({List<NotificationItem> items, bool hasMore});
typedef NoticeLoader = Future<NoticePage> Function();

/// 通知中心：拉取、排序、未读与横幅都在这里。
class NoticeCenter extends ChangeNotifier {
  NoticeCenter({
    required this.repo,
    required this.settings,
    required this.store,
    this.replyLoader,
    this.atLoader,
  }) {
    _uid = store.uid;
    _identity = _identityOf();
    _restore();
    _tuning = (
      settings.notifyReplies,
      settings.notifyAt,
      settings.notifySystem,
      settings.notifyInterval,
    );
    settings.addListener(_onSettings);
    store.addListener(_onStore);
  }

  final TiebaRepo repo;
  final FrostedSettings settings;
  final FrostedStore store;

  /// 一页通知的取数方式；不传就走 [TiebaRepo]。测试里换掉它，不用真的发请求。
  final NoticeLoader? replyLoader;
  final NoticeLoader? atLoader;

  /// 一屏最多留多少条、记住多少个已读 id。
  static const maxItems = 40;
  static const maxSeen = 400;

  String _uid = '';
  String _identity = '';
  List<NoticeItem> _items = const [];
  final Set<String> _seen = {};
  List<String> _seenOrder = const [];
  int? _lastCheckedAt;
  bool _loading = false;
  bool _busy = false;
  bool _booted = false;
  bool _disposed = false;
  bool _foreground = true;
  String? _error;
  Timer? _timer;
  (bool, bool, bool, NotifyInterval)? _tuning;

  /// 拿到这一次的新通知（不含已经见过的）：前台界面据此弹应用内横幅。
  void Function(List<NoticeItem> fresh)? onHeadsUp;

  /// 拿到这一次的新通知且开启了系统通知栏提醒时调用。
  void Function(List<NoticeItem> fresh)? onSystemNotify;

  /// 未读全部清空时调用，清掉系统通知栏里残留的通知卡片。
  VoidCallback? onClearSystemNotices;

  /// 同步 Android 原生后台周期通知检查（测试里可注入替换）。
  Future<bool> Function(int intervalMinutes)? syncBackgroundSchedule;

  List<NoticeItem> get items => _items;
  bool get loading => _loading;
  String? get error => _error;
  int? get lastCheckedAt => _lastCheckedAt;

  bool isUnread(String id) => !_seen.contains(id);
  int get unreadCount => _items.where((item) => isUnread(item.id)).length;
  int unreadOf(NoticeKind kind) =>
      _items.where((item) => item.kind == kind && isUnread(item.id)).length;

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    settings.removeListener(_onSettings);
    store.removeListener(_onStore);
    onHeadsUp = null;
    onSystemNotify = null;
    onClearSystemNotices = null;
    super.dispose();
  }

  /// 应用起来后调一次：恢复上次的未读并排下一次拉取（同时同步 Android 后台周期任务）。
  ///
  /// 冷启动不主动回源——主壳四个一级页面都靠本地快照瞬时恢复（见
  /// `tab_cache.dart`），通知也走同一条路：第一次拉取发生在定时器到点、回到
  /// 前台且已经过期，或用户打开通知中心时。
  void bootstrap() {
    if (_booted || _disposed) return;
    _booted = true;
    _schedule();
    _syncNativeSchedule();
  }

  /// 从磁盘重读通知状态（后台任务拉取过新通知后，前台恢复时立刻同步进来）。
  Future<void> reloadFromStorage() async {
    if (_disposed) return;
    await store.reloadNoticeStateFromPrefs();
    if (_disposed) return;
    _restore();
    notifyListeners();
  }

  /// 前后台切换：后台交由 Android JobScheduler 定时检查；回到前台时先同步后台结果，过期再补一次。
  void setForeground(bool value) {
    if (_foreground == value) return;
    _foreground = value;
    _schedule();
    if (value && _booted) {
      unawaited(_onResume());
    }
  }

  Future<void> _onResume() async {
    await reloadFromStorage();
    if (!_disposed && _foreground && _isDue) {
      await refresh();
    }
  }

  /// 手动 / 定时拉取。`announce` 为真时把新到的通知交给 [onHeadsUp]。
  Future<void> refresh({bool announce = true}) async {
    if (_disposed) return;
    if (!store.isLoggedIn) {
      if (_items.isEmpty && _seen.isEmpty) return;
      _items = const [];
      _seen.clear();
      _seenOrder = const [];
      _lastCheckedAt = null;
      notifyListeners();
      return;
    }
    if (_busy) return;
    _busy = true;
    if (_items.isEmpty) {
      _loading = true;
      _error = null;
      notifyListeners();
    }
    try {
      // 两路请求同时发出，先发后等。
      final replies = settings.notifyReplies
          ? _fetch(replyLoader ?? () => repo.getReplyMe())
          : null;
      final ats = settings.notifyAt
          ? _fetch(atLoader ?? () => repo.getAtMe())
          : null;
      final replyPage = replies == null ? null : await replies;
      final atPage = ats == null ? null : await ats;
      if (_disposed) return;

      final known = {for (final item in _items) item.id};
      final merged = <String, NoticeItem>{
        for (final item in _items) item.id: item,
      };
      Object? error;
      if (replyPage != null) {
        error ??= replyPage.$2;
        _merge(merged, replyPage.$1, NoticeKind.reply);
      }
      if (atPage != null) {
        error ??= atPage.$2;
        _merge(merged, atPage.$1, NoticeKind.at);
      }
      final next = merged.values.toList()..sort(_newestFirst);
      final fresh = <NoticeItem>[
        for (final item in next)
          if (!known.contains(item.id) && isUnread(item.id)) item,
      ];
      _items = List.unmodifiable(next.take(maxItems));
      _error = error?.toString();
      _lastCheckedAt = DateTime.now().millisecondsSinceEpoch;
      _persist();
      notifyListeners();
      if (announce && fresh.isNotEmpty) {
        if (settings.notifyBanner) {
          onHeadsUp?.call(fresh);
        }
        if (settings.notifySystem) {
          onSystemNotify?.call(fresh);
        }
      }
    } finally {
      _loading = false;
      _busy = false;
    }
  }

  /// 记一条已读；返回是否真的变过（调用方据此决定要不要刷新界面）。
  bool markSeen(String id) {
    if (id.isEmpty || !_seen.add(id)) return false;
    _rememberSeen([id]);
    _persist();
    if (unreadCount == 0) onClearSystemNotices?.call();
    notifyListeners();
    return true;
  }

  void markAllSeen() {
    final unread = [
      for (final item in _items)
        if (isUnread(item.id)) item.id,
    ];
    if (unread.isEmpty) return;
    _seen.addAll(unread);
    _rememberSeen(unread);
    _persist();
    onClearSystemNotices?.call();
    notifyListeners();
  }

  void _merge(
    Map<String, NoticeItem> into,
    NoticePage? page,
    NoticeKind kind,
  ) {
    for (final notification in page?.items ?? const <NotificationItem>[]) {
      final item = NoticeItem.fromNotification(notification, kind);
      if (item != null) into[item.id] = item;
    }
  }

  Future<(NoticePage?, Object?)> _fetch(
    Future<NoticePage> Function() load,
  ) async {
    try {
      return (await load(), null);
    } on Object catch (error) {
      return (null, error);
    }
  }

  static int _newestFirst(NoticeItem a, NoticeItem b) {
    final byTime = b.time.compareTo(a.time);
    return byTime != 0 ? byTime : a.id.compareTo(b.id);
  }

  /// 已读按最近使用排前面，超出上限就丢掉最早的。
  void _rememberSeen(Iterable<String> ids) {
    final fresh = ids.toSet();
    _seenOrder = [
      ...fresh,
      ..._seenOrder.where((id) => !fresh.contains(id)),
    ].take(maxSeen).toList();
    _seen
      ..clear()
      ..addAll(_seenOrder);
  }

  void _restore() {
    final state = store.noticeState(_uid);
    final rawItems = state['items'];
    final items = <NoticeItem>[];
    if (rawItems is List) {
      for (final raw in rawItems) {
        if (raw is! Map) continue;
        final item = NoticeItem.fromJson({
          for (final e in raw.entries) e.key.toString(): e.value,
        });
        if (item != null) items.add(item);
      }
    }
    _items = List.unmodifiable(items..sort(_newestFirst));
    final rawSeen = state['seen'];
    _seenOrder = rawSeen is List
        ? [for (final id in rawSeen) id.toString()]
        : const [];
    _seen
      ..clear()
      ..addAll(_seenOrder);
    _lastCheckedAt = int.tryParse(state['at']?.toString() ?? '');
  }

  void _persist() {
    if (_uid.isEmpty) return;
    store.saveNoticeState(
      _uid,
      items: [for (final item in _items) item.toJson()],
      seen: _seenOrder,
      checkedAt: _lastCheckedAt,
    );
  }

  /// 设置里改了开关或频率才重排定时器；字号这类无关设置一来就重排会把定时器
  /// 一直往后推。
  void _onSettings() {
    final tuning = (
      settings.notifyReplies,
      settings.notifyAt,
      settings.notifySystem,
      settings.notifyInterval,
    );
    if (tuning == _tuning) return;
    _tuning = tuning;
    _schedule();
    _syncNativeSchedule();
    if (store.isLoggedIn) unawaited(refresh(announce: false));
  }

  /// 换号 / 登录 / 退出：状态按账号走，换号就整份换掉。
  void _onStore() {
    final identity = _identityOf();
    if (identity == _identity) return;
    _identity = identity;
    _uid = store.uid;
    _items = const [];
    _seen.clear();
    _seenOrder = const [];
    _lastCheckedAt = null;
    _restore();
    _schedule();
    _syncNativeSchedule();
    notifyListeners();
    if (store.isLoggedIn) unawaited(refresh(announce: false));
  }

  int get effectiveBackgroundIntervalMinutes {
    if (!store.isLoggedIn) return 0;
    if (!settings.notifySystem) return 0;
    if (!settings.notifyReplies && !settings.notifyAt) return 0;
    return settings.notifyInterval.minutes;
  }

  void _syncNativeSchedule() {
    if (_disposed) return;
    final minutes = effectiveBackgroundIntervalMinutes;
    final sync = syncBackgroundSchedule ??
        ((m) => NativeChannels.syncNoticeCheckSchedule(intervalMinutes: m));
    unawaited(sync(minutes));
  }

  /// 账号身份：uid 配上账号落盘时间，重新登录换了凭据也算一次变化。
  String _identityOf() {
    if (!store.isLoggedIn) return '';
    return '${store.uid}:${store.currentAccount?.updatedAt ?? 0}';
  }

  /// 自动检查是否已经到期：关掉频率、没登录、或上一次检查还没到间隔都算没到期。
  bool get _isDue {
    if (!store.isLoggedIn) return false;
    final minutes = settings.notifyInterval.minutes;
    if (minutes <= 0) return false;
    final last = _lastCheckedAt;
    if (last == null) return true;
    return DateTime.now().millisecondsSinceEpoch - last >=
        Duration(minutes: minutes).inMilliseconds;
  }

  void _schedule() {
    _timer?.cancel();
    _timer = null;
    if (_disposed || !_foreground) return;
    final minutes = settings.notifyInterval.minutes;
    if (minutes <= 0) return;
    if (!store.isLoggedIn) return;
    if (!settings.notifyReplies && !settings.notifyAt) return;
    _timer = Timer(Duration(minutes: minutes), () {
      _timer = null;
      if (_disposed) return;
      unawaited(refresh().whenComplete(_schedule).catchError((Object _) {}));
    });
  }
}
