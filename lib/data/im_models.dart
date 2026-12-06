import 'dart:convert';

import 'im_proto.dart';

/// 本地私信消息发送状态。
enum ImMessageStatus {
  sending(0),
  sent(1),
  failed(2);

  const ImMessageStatus(this.code);
  final int code;

  static ImMessageStatus fromCode(int code) {
    for (final v in values) {
      if (v.code == code) return v;
    }
    return sent;
  }
}

/// 每个登录账号对应的 IM 收件箱同步游标状态（`im_sync_state` 表）。
class ImSyncStateRecord {
  const ImSyncStateRecord({
    required this.accountUid,
    this.privGid = 0,
    this.lastSyncedMsgId = 0,
    this.updatedAt = 0,
  });

  final String accountUid;
  final int privGid;
  final int lastSyncedMsgId;
  final int updatedAt;

  ImSyncStateRecord copyWith({
    int? privGid,
    int? lastSyncedMsgId,
    int? updatedAt,
  }) => ImSyncStateRecord(
    accountUid: accountUid,
    privGid: privGid ?? this.privGid,
    lastSyncedMsgId: lastSyncedMsgId ?? this.lastSyncedMsgId,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  Map<String, Object?> toMap() => {
    'account_uid': accountUid,
    'priv_gid': privGid,
    'last_synced_msg_id': lastSyncedMsgId,
    'updated_at': updatedAt,
  };

  factory ImSyncStateRecord.fromMap(Map<String, Object?> m) =>
      ImSyncStateRecord(
        accountUid: (m['account_uid'] ?? '').toString(),
        privGid: (m['priv_gid'] as num?)?.toInt() ?? 0,
        lastSyncedMsgId: (m['last_synced_msg_id'] as num?)?.toInt() ?? 0,
        updatedAt: (m['updated_at'] as num?)?.toInt() ?? 0,
      );
}

/// 本地私信会话条目（`im_conversations` 表）。
class ImConversationRecord {
  const ImConversationRecord({
    required this.accountUid,
    required this.peerUid,
    this.peerName = '',
    this.peerNameShow = '',
    this.peerPortrait = '',
    this.lastMsgId = 0,
    this.lastLocalMsgId = 0,
    this.lastContent = '',
    this.lastMsgType = TiebaImMsgType.text,
    this.lastTime = 0,
    this.unreadCount = 0,
    this.peerReadMsgId = 0,
    this.myReportedReadMsgId = 0,
    this.pinned = false,
    this.hidden = false,
  });

  final String accountUid;
  final int peerUid;
  final String peerName;
  final String peerNameShow;
  final String peerPortrait;
  final int lastMsgId;
  final int lastLocalMsgId;
  final String lastContent;
  final int lastMsgType;
  final int lastTime;
  final int unreadCount;
  final int peerReadMsgId;
  final int myReportedReadMsgId;
  final bool pinned;
  final bool hidden;

  String get displayName => peerNameShow.isNotEmpty
      ? peerNameShow
      : (peerName.isNotEmpty ? peerName : '贴吧用户 $peerUid');

  String get previewText => imMessagePreview(lastMsgType, lastContent);

  ImConversationRecord copyWith({
    String? peerName,
    String? peerNameShow,
    String? peerPortrait,
    int? lastMsgId,
    int? lastLocalMsgId,
    String? lastContent,
    int? lastMsgType,
    int? lastTime,
    int? unreadCount,
    int? peerReadMsgId,
    int? myReportedReadMsgId,
    bool? pinned,
    bool? hidden,
  }) => ImConversationRecord(
    accountUid: accountUid,
    peerUid: peerUid,
    peerName: peerName ?? this.peerName,
    peerNameShow: peerNameShow ?? this.peerNameShow,
    peerPortrait: peerPortrait ?? this.peerPortrait,
    lastMsgId: lastMsgId ?? this.lastMsgId,
    lastLocalMsgId: lastLocalMsgId ?? this.lastLocalMsgId,
    lastContent: lastContent ?? this.lastContent,
    lastMsgType: lastMsgType ?? this.lastMsgType,
    lastTime: lastTime ?? this.lastTime,
    unreadCount: unreadCount ?? this.unreadCount,
    peerReadMsgId: peerReadMsgId ?? this.peerReadMsgId,
    myReportedReadMsgId: myReportedReadMsgId ?? this.myReportedReadMsgId,
    pinned: pinned ?? this.pinned,
    hidden: hidden ?? this.hidden,
  );

  Map<String, Object?> toMap() => {
    'account_uid': accountUid,
    'peer_uid': peerUid,
    'peer_name': peerName,
    'peer_name_show': peerNameShow,
    'peer_portrait': peerPortrait,
    'last_msg_id': lastMsgId,
    'last_local_msg_id': lastLocalMsgId,
    'last_content': lastContent,
    'last_msg_type': lastMsgType,
    'last_time': lastTime,
    'unread_count': unreadCount,
    'peer_read_msg_id': peerReadMsgId,
    'my_reported_read_msg_id': myReportedReadMsgId,
    'pinned': pinned ? 1 : 0,
    'hidden': hidden ? 1 : 0,
  };

  factory ImConversationRecord.fromMap(Map<String, Object?> m) =>
      ImConversationRecord(
        accountUid: (m['account_uid'] ?? '').toString(),
        peerUid: (m['peer_uid'] as num?)?.toInt() ?? 0,
        peerName: (m['peer_name'] ?? '').toString(),
        peerNameShow: (m['peer_name_show'] ?? '').toString(),
        peerPortrait: (m['peer_portrait'] ?? '').toString(),
        lastMsgId: (m['last_msg_id'] as num?)?.toInt() ?? 0,
        lastLocalMsgId: (m['last_local_msg_id'] as num?)?.toInt() ?? 0,
        lastContent: (m['last_content'] ?? '').toString(),
        lastMsgType: (m['last_msg_type'] as num?)?.toInt() ?? TiebaImMsgType.text,
        lastTime: (m['last_time'] as num?)?.toInt() ?? 0,
        unreadCount: (m['unread_count'] as num?)?.toInt() ?? 0,
        peerReadMsgId: (m['peer_read_msg_id'] as num?)?.toInt() ?? 0,
        myReportedReadMsgId: (m['my_reported_read_msg_id'] as num?)?.toInt() ?? 0,
        pinned: ((m['pinned'] as num?)?.toInt() ?? 0) != 0,
        hidden: ((m['hidden'] as num?)?.toInt() ?? 0) != 0,
      );
}

/// 本地私信消息条目（`im_messages` 表）。
class ImMessageRecord {
  const ImMessageRecord({
    this.localId = 0,
    required this.accountUid,
    required this.peerUid,
    this.serverMsgId = 0,
    this.recordId = 0,
    required this.isMine,
    this.msgType = TiebaImMsgType.text,
    required this.content,
    required this.createTime,
    this.status = ImMessageStatus.sent,
    this.failReason = '',
  });

  final int localId;
  final String accountUid;
  final int peerUid;
  final int serverMsgId;
  final int recordId;
  final bool isMine;
  final int msgType;
  final String content;
  final int createTime;
  final ImMessageStatus status;
  final String failReason;

  bool get isPlainText => msgType == TiebaImMsgType.text;
  bool get isImage => msgType == TiebaImMsgType.image;
  bool get isSystemNotice => TiebaImMsgType.isSystemType(msgType);

  ImMessageRecord copyWith({
    int? localId,
    int? serverMsgId,
    int? recordId,
    bool? isMine,
    int? msgType,
    String? content,
    int? createTime,
    ImMessageStatus? status,
    String? failReason,
  }) => ImMessageRecord(
    localId: localId ?? this.localId,
    accountUid: accountUid,
    peerUid: peerUid,
    serverMsgId: serverMsgId ?? this.serverMsgId,
    recordId: recordId ?? this.recordId,
    isMine: isMine ?? this.isMine,
    msgType: msgType ?? this.msgType,
    content: content ?? this.content,
    createTime: createTime ?? this.createTime,
    status: status ?? this.status,
    failReason: failReason ?? this.failReason,
  );

  Map<String, Object?> toMap() => {
    if (localId > 0) 'local_id': localId,
    'account_uid': accountUid,
    'peer_uid': peerUid,
    'server_msg_id': serverMsgId,
    'record_id': recordId,
    'direction': isMine ? 1 : 0,
    'msg_type': msgType,
    'content': content,
    'create_time': createTime,
    'status': status.code,
    'fail_reason': failReason,
  };

  factory ImMessageRecord.fromMap(Map<String, Object?> m) => ImMessageRecord(
    localId: (m['local_id'] as num?)?.toInt() ?? 0,
    accountUid: (m['account_uid'] ?? '').toString(),
    peerUid: (m['peer_uid'] as num?)?.toInt() ?? 0,
    serverMsgId: (m['server_msg_id'] as num?)?.toInt() ?? 0,
    recordId: (m['record_id'] as num?)?.toInt() ?? 0,
    isMine: ((m['direction'] as num?)?.toInt() ?? 0) != 0,
    msgType: (m['msg_type'] as num?)?.toInt() ?? TiebaImMsgType.text,
    content: (m['content'] ?? '').toString(),
    createTime: (m['create_time'] as num?)?.toInt() ?? 0,
    status: ImMessageStatus.fromCode((m['status'] as num?)?.toInt() ?? 1),
    failReason: (m['fail_reason'] ?? '').toString(),
  );
}

/// 图片私信条目（对应贴吧 `msgType == 2` JSON 数组元素）。
class ImImagePayload {
  const ImImagePayload({
    this.src = '',
    this.bigSrc = '',
    this.width = 0,
    this.height = 0,
    this.bigWidth = 0,
    this.bigHeight = 0,
    this.picId = 0,
    this.localPath = '',
  });

  final String src;
  final String bigSrc;
  final int width;
  final int height;
  final int bigWidth;
  final int bigHeight;
  final int picId;

  /// 本地上传中 / 失败待重试时的临时文件路径（仅存本地 DB，不发往贴吧服务端）。
  final String localPath;

  String get thumbUrl => src.isNotEmpty ? src : bigSrc;
  String get viewerUrl => bigSrc.isNotEmpty ? bigSrc : src;
  int get displayWidth => width > 0 ? width : bigWidth;
  int get displayHeight => height > 0 ? height : bigHeight;
  bool get hasRemoteUrl => thumbUrl.isNotEmpty;

  /// 序列化为贴吧官方 `msgType == 2` 协议 JSON 数组（不带本地路径）。
  Map<String, Object?> toProtocolItem() {
    final w = displayWidth > 0 ? displayWidth : 480;
    final h = displayHeight > 0 ? displayHeight : 640;
    final bw = bigWidth > 0 ? bigWidth : w;
    final bh = bigHeight > 0 ? bigHeight : h;
    final thumb = thumbUrl;
    final big = viewerUrl;
    return <String, Object?>{
      'bsize': '$w,$h',
      'big_src': big,
      'type': '3',
      'src': thumb,
      if (picId > 0) 'picId': picId,
      'big_size': '$bw,$bh',
    };
  }

  /// 序列化为本地占位 JSON（上传前先展示本地缩略图并支持失败重试）。
  Map<String, Object?> toLocalItem() => <String, Object?>{
    ...toProtocolItem(),
    if (localPath.isNotEmpty) 'local_path': localPath,
  };
}

String encodeImImageProtocolContent(ImImagePayload image) =>
    jsonEncode(<Map<String, Object?>>[image.toProtocolItem()]);

String encodeImImageLocalContent(ImImagePayload image) =>
    jsonEncode(<Map<String, Object?>>[image.toLocalItem()]);

/// 解析 `msgType == 2` 的图片私信 JSON 数组（或单对象）。
List<ImImagePayload> parseImImagePayloads(String content) {
  final trimmed = content.trim();
  if (trimmed.isEmpty) return const [];
  try {
    final decoded = jsonDecode(trimmed);
    final rawList = decoded is List
        ? decoded
        : (decoded is Map ? <Object?>[decoded] : const <Object?>[]);
    final result = <ImImagePayload>[];
    for (final item in rawList) {
      if (item is! Map) continue;
      final src = _normalizeImImageUrl(
        item['src']?.toString() ?? item['small_src']?.toString() ?? '',
      );
      final bigSrc = _normalizeImImageUrl(
        item['big_src']?.toString() ??
            item['origin_src']?.toString() ??
            item['bigSrc']?.toString() ??
            '',
      );
      final localPath = item['local_path']?.toString().trim() ?? '';
      if (src.isEmpty && bigSrc.isEmpty && localPath.isEmpty) continue;
      final smallSize = _parseSizePair(item['bsize']?.toString() ?? '');
      final bigSize = _parseSizePair(item['big_size']?.toString() ?? '');
      final rawPicId = item['picId'] ?? item['pic_id'];
      final picId = rawPicId is num
          ? rawPicId.toInt()
          : int.tryParse('${rawPicId ?? ''}') ?? 0;
      result.add(
        ImImagePayload(
          src: src,
          bigSrc: bigSrc,
          width: smallSize.$1,
          height: smallSize.$2,
          bigWidth: bigSize.$1,
          bigHeight: bigSize.$2,
          picId: picId,
          localPath: localPath,
        ),
      );
    }
    return result;
  } on Object {
    return const [];
  }
}

String _normalizeImImageUrl(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return '';
  if (s.startsWith('//')) return 'https:$s';
  return s;
}

(int, int) _parseSizePair(String raw) {
  final parts = raw.split(',');
  if (parts.length != 2) return (0, 0);
  final w = int.tryParse(parts[0].trim()) ?? 0;
  final h = int.tryParse(parts[1].trim()) ?? 0;
  return (w, h);
}

/// 提取 `msgType == 11` 会话内系统提示的可读正文（JSON 含 `userMsg` / `text` / `msg`）。
String parseImSystemNoticeText(String content) {
  final trimmed = content.trim();
  if (trimmed.isEmpty) return '';
  if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
    final parsed = TiebaImProto.parseImReadableError(trimmed);
    if (parsed.isNotEmpty) return parsed;
  }
  return trimmed;
}

/// 将私信正文或非文本消息类型格式化为会话列表/通知栏摘要。
String imMessagePreview(int msgType, String content) {
  if (msgType == TiebaImMsgType.text) {
    final compact = content.trim().replaceAll(RegExp(r'\s+'), ' ');
    return compact.isEmpty ? '[空消息]' : compact;
  }
  if (TiebaImMsgType.isSystemType(msgType)) {
    final text = parseImSystemNoticeText(content).replaceAll(RegExp(r'\s+'), ' ');
    return text.isNotEmpty ? text : '[系统提示]';
  }
  return switch (msgType) {
    2 => '[图片消息]',
    3 => '[语音消息]',
    4 => '[表情消息]',
    5 => '[帖子分享]',
    _ => '[不支持的私信类型 #$msgType]',
  };
}

/// 从 `msgType == 11` 的 `eventParam` 中尝试解析对端 uid（当 `userInfo.userId` 缺失或为本人时兜底）。
int? parseImSystemNoticePeerUid(String content, {required int myUid}) {
  final trimmed = content.trim();
  if (!trimmed.startsWith('{')) return null;
  try {
    final obj = jsonDecode(trimmed);
    if (obj is! Map) return null;
    final param = obj['eventParam'];
    if (param is! Map) return null;
    for (final key in const ['fromUid', 'toUid']) {
      final raw = param[key];
      final uid = raw is num ? raw.toInt() : int.tryParse('${raw ?? ''}') ?? 0;
      if (uid > 0 && uid != myUid) return uid;
    }
  } on Object {
    // 忽略
  }
  return null;
}
