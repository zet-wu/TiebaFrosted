import 'dart:convert';
import 'dart:typed_data';

import '../core/device.dart';
import '../core/im_crypto.dart';
import '../core/proto_wire.dart';
import 'models.dart';

/// 握手鉴权被贴吧服务端明确拒绝（`userId=0` 或登录态失效），上层不应高频死循环重连。
class ImAuthRejectedException implements Exception {
  const ImAuthRejectedException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// 当贴吧 IM 网关静默使旧会话失效（WS 未断开，但返回空 `DataRes` / 41 字节空壳包）时抛出，
/// 上层捕获后强制重新握手并透明重试一次。
class ImSessionExpiredException implements Exception {
  const ImSessionExpiredException([this.detail = '私信会话已过期，正在重连']);
  final String detail;

  @override
  String toString() => detail;
}

/// 贴吧 IM WebSocket (`im.tieba.baidu.com:8000`) 命令字常量。
abstract final class TiebaImCmd {
  /// 握手鉴权 + 密钥上传 (`UpdateClientInfoReqIdl / ResIdl`)。
  static const int updateClientInfo = 1001;

  /// 批量增量拉取消息组 (`GetGroupMsgReqIdl / ResIdl`)。
  static const int getGroupMsg = 202003;

  /// 服务端主动推送通知 (`PushNotifyResIdl`)。
  static const int pushNotify = 202006;

  /// 发送私信 (`CommitPersonalMsgReqIdl / ResIdl`)。
  static const int commitPersonalMsg = 205001;

  /// 提交私信已读回执 (`CommitReceivedPmsgReqIdl / ResIdl`)。
  static const int commitReceivedPmsg = 205006;
}

/// 贴吧 IM 消息组类别。
abstract final class TiebaImGroupType {
  static const int privateMsg = 6;
  static const int misc = 8;
}

/// 贴吧 IM 私信消息类型。
abstract final class TiebaImMsgType {
  /// 普通纯文本私信（含 `#(滑稽)` 表情占位符）。
  static const int text = 1;

  /// 图片私信（JSON 数组，含 `type:"3"`、`src`、`big_src`、`bsize`、`big_size`、`picId`）。
  static const int image = 2;

  /// 杂项红点摘要（`groupType=8`）。
  static const int misc = 10;

  /// 服务端插入的会话内系统提示（如拒收陌生人消息提示，JSON 含 `userMsg`）。
  static const int systemNotice = 11;

  /// 已读回执事件（`{"eventId":22001,"eventParam":{"groupId":...,"readMsgId":...}}`）。
  static const int readReceipt = 22;

  /// 互关/关系变更系统提示（纯文本，如「我们互相关注啦，快来聊天吧~」）。
  static const int followNotice = 30;

  static bool isSystemType(int type) =>
      type == systemNotice || type == followNotice;
}

class ImUserInfo {
  const ImUserInfo({
    this.userId = 0,
    this.userName = '',
    this.portrait = '',
    this.nameShow = '',
  });

  final int userId;
  final String userName;
  final String portrait;
  final String nameShow;

  String get displayName => nameShow.isNotEmpty
      ? nameShow
      : (userName.isNotEmpty ? userName : '贴吧用户 $userId');
}

class ImGroupInfo {
  const ImGroupInfo({
    required this.groupId,
    required this.groupType,
    this.lastMsgId = 0,
  });

  final int groupId;
  final int groupType;
  final int lastMsgId;
}

class ImInitResult {
  const ImInitResult({
    required this.groups,
    required this.user,
    required this.isUserAvailable,
  });

  final List<ImGroupInfo> groups;
  final ImUserInfo user;
  final int isUserAvailable;

  ImGroupInfo? get privateGroup {
    for (final g in groups) {
      if (g.groupType == TiebaImGroupType.privateMsg && g.groupId > 0) {
        return g;
      }
    }
    return null;
  }
}

class ImRemoteMessage {
  const ImRemoteMessage({
    required this.msgId,
    required this.msgType,
    required this.content,
    required this.createTime,
    required this.user,
    this.recordId = 0,
    this.unknownTags = const {},
  });

  final int msgId;
  final int msgType;
  final String content;
  final int createTime;
  final ImUserInfo user;
  final int recordId;

  /// 未知 Protobuf 字段调试快照（默认关闭，仅探针模式填充）。
  final Map<int, String> unknownTags;

  /// 若本条是对方发来的已读回执（`msgType == 22 && eventId == 22001`），解析出对方已读到的 `readMsgId`。
  int? parsePeerReadMsgId() {
    if (msgType != TiebaImMsgType.readReceipt || content.isEmpty) return null;
    try {
      final decoded = jsonDecode(content);
      if (decoded is! Map) return null;
      final eventId = _asInt(decoded['eventId']);
      if (eventId != 22001) return null;
      final param = decoded['eventParam'];
      if (param is! Map) return null;
      final readMsgId = _asInt(param['readMsgId']);
      return readMsgId > 0 ? readMsgId : null;
    } on Object {
      return null;
    }
  }
}

class ImMsgGroup {
  const ImMsgGroup({
    required this.groupId,
    required this.groupType,
    required this.messages,
  });

  final int groupId;
  final int groupType;
  final List<ImRemoteMessage> messages;
}

class ImSendResult {
  const ImSendResult({
    required this.msgId,
    required this.groupId,
    required this.recordId,
    required this.toUid,
    required this.toUserType,
  });

  final int msgId;
  final int groupId;
  final int recordId;
  final int toUid;
  final int toUserType;
}

class ImReadReceiptResult {
  const ImReadReceiptResult({
    required this.readMsgId,
    required this.groupId,
    required this.toUid,
    required this.toUserType,
  });

  final int readMsgId;
  final int groupId;
  final int toUid;
  final int toUserType;
}

class ImPushNotify {
  const ImPushNotify({
    required this.groupId,
    required this.msgId,
    required this.noteType,
    required this.groupType,
    required this.createTime,
  });

  final int groupId;
  final int msgId;
  final int noteType;
  final int groupType;
  final int createTime;
}

/// 贴吧 IM WebSocket Protobuf 编解码器（严格对照 `aiotieba` 2026-11 实证 `.proto`）。
abstract final class TiebaImProto {
  /// 贴吧 IM WS 当前对齐的客户端版本号（与 `aiotieba` `CHAT_VERSION` 一致）。
  static const String chatClientVersion = '22.15.1.0';

  // ===========================================================================
  // CMD 1001: UpdateClientInfoReqIdl / ResIdl
  // ===========================================================================

  static Uint8List encodeUpdateClientInfo({
    required String bduss,
    required Uint8List encryptedSecretKey,
    required TiebaDevice device,
    String stoken = '',
    String zid = '',
    String baiduId = '',
    String clientVersion = chatClientVersion,
    bool full = false,
  }) {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final effectiveBaiduId = baiduId.isNotEmpty ? baiduId : device.baiduId;
    final deviceMap = full
        ? <String, String>{
            'model': device.model,
            'brand': device.brand,
            '_phone_imei': device.imei,
            '_os_version': device.osVersion,
            'android_id': device.androidId,
            'mac': '',
            '_client_type': '2',
            '_client_version': clientVersion,
            'user_agent': device.userAgent('tieba/$clientVersion'),
            '_client_id': device.effectiveClientId,
            'net_type': '1',
            'net': '1',
            'cuid': device.newCuid,
            'cuid_galaxy2': device.newCuid,
            'c3_aid': device.aid,
            'cuid_gid': '',
            'timestamp': '$nowMs',
            'sample_id': device.sampleId,
            'z_id': zid,
            'baiduid': effectiveBaiduId,
            'sdk_ver': '3.36.0',
            'framework_ver': '',
            'naws_game_ver': '',
            '_phone_screen': '${device.screenWidth},${device.screenHeight}',
            '_msg_status': '0',
            '_pic_quality': '0',
            'pversion': '1.0.3',
            'q_type': '0',
            'scr_h': '${device.screenHeight}',
            'scr_w': '${device.screenWidth}',
            'scr_dip': '${device.screenDensity}',
            'active_timestamp': '$nowMs',
            'first_install_time': '${device.firstInstallTime}',
            'update_time': '${device.lastUpdateTime}',
            'event_day': device.eventDay,
            'cmode': '1',
            'extra': '',
            'personalized_rec_switch': '1',
            'ad_context': '',
            'start_type': '99',
            'start_scheme': '',
          }
        : <String, String>{
            '_client_type': '2',
            '_client_version': clientVersion,
          };

    final w = ProtoWriter();
    w.writeString(
      1,
      full
          ? 'baidutiebaapp${device.uuid}|com.baidu.tieba$clientVersion'
          : '-|com.baidu.tieba$clientVersion',
    );
    w.writeSubMessage(2, (d) {
      d.writeString(1, bduss);
      d.writeString(2, jsonEncode(deviceMap));
      d.writeBytes(3, encryptedSecretKey);
      if (stoken.isNotEmpty) {
        d.writeString(12, stoken);
      }
    });
    return w.toBytes();
  }

  static ImInitResult decodeUpdateClientInfo(Uint8List rawBytes) {
    final data = _unwrapImResponse(rawBytes);
    final groups = <ImGroupInfo>[];
    var user = const ImUserInfo();
    var isUserAvailable = 0;

    ProtoReader(data).forEachField((tag, wire, r) {
      if (tag == 1 && wire == WireType.lengthDelimited) {
        var groupId = 0;
        var groupType = 0;
        var lastMsgId = 0;
        r.readSubReader().forEachField((gt, gw, gr) {
          if (gt == 1 && gw == WireType.varint) {
            groupId = gr.readInt64();
            return true;
          }
          if (gt == 20 && gw == WireType.varint) {
            groupType = gr.readInt32();
            return true;
          }
          if (gt == 21 && gw == WireType.varint) {
            lastMsgId = gr.readInt64();
            return true;
          }
          return false;
        });
        groups.add(
          ImGroupInfo(
            groupId: groupId,
            groupType: groupType,
            lastMsgId: lastMsgId,
          ),
        );
        return true;
      }
      if (tag == 2 && wire == WireType.lengthDelimited) {
        user = _readImUserInfo(r.readSubReader());
        return true;
      }
      if (tag == 6 && wire == WireType.varint) {
        isUserAvailable = r.readInt64();
        return true;
      }
      return false;
    });

    if (user.userId <= 0 || isUserAvailable != user.userId) {
      throw const ImAuthRejectedException('登录态已失效，请重新登录账号');
    }

    return ImInitResult(
      groups: groups,
      user: user,
      isUserAvailable: isUserAvailable,
    );
  }

  // ===========================================================================
  // CMD 202003: GetGroupMsgReqIdl / ResIdl
  // ===========================================================================

  static Uint8List encodeGetGroupMsg({
    required List<({int groupId, int lastMsgId})> groupCursors,
    int getType = 1,
    String cuid = '',
  }) {
    final w = ProtoWriter();
    if (cuid.isNotEmpty) {
      w.writeString(1, cuid);
    }
    w.writeSubMessage(2, (d) {
      for (final cursor in groupCursors) {
        d.writeSubMessage(6, (gm) {
          gm.writeInt64(1, cursor.groupId, emitZero: true);
          gm.writeInt64(2, cursor.lastMsgId, emitZero: true);
        });
      }
      d.writeString(7, '$getType');
    });
    return w.toBytes();
  }

  static List<ImMsgGroup> decodeGetGroupMsg(
    Uint8List rawBytes, {
    bool captureUnknownTags = false,
  }) {
    final data = _unwrapImResponse(rawBytes);
    final groups = <ImMsgGroup>[];

    ProtoReader(data).forEachField((tag, wire, r) {
      if (tag == 1 && wire == WireType.lengthDelimited) {
        var groupId = 0;
        var groupType = 0;
        final messages = <ImRemoteMessage>[];
        r.readSubReader().forEachField((gt, gw, gr) {
          if (gt == 1 && gw == WireType.lengthDelimited) {
            gr.readSubReader().forEachField((it, iw, ir) {
              if (it == 1 && iw == WireType.varint) {
                groupId = ir.readInt64();
                return true;
              }
              if (it == 20 && iw == WireType.varint) {
                groupType = ir.readInt32();
                return true;
              }
              return false;
            });
            return true;
          }
          if (gt == 2 && gw == WireType.lengthDelimited) {
            messages.add(
              _readMsgInfo(
                gr.readSubReader(),
                captureUnknownTags: captureUnknownTags,
              ),
            );
            return true;
          }
          return false;
        });
        if (groupId > 0) {
          groups.add(
            ImMsgGroup(
              groupId: groupId,
              groupType: groupType,
              messages: messages,
            ),
          );
        }
        return true;
      }
      return false;
    });

    return groups;
  }

  static ImRemoteMessage _readMsgInfo(
    ProtoReader reader, {
    bool captureUnknownTags = false,
  }) {
    var msgId = 0;
    var msgType = 0;
    var content = '';
    var createTime = 0;
    var recordId = 0;
    var user = const ImUserInfo();
    final unknown = captureUnknownTags ? <int, String>{} : const <int, String>{};

    reader.forEachField((tag, wire, r) {
      if (tag == 1 && wire == WireType.varint) {
        msgId = r.readInt64();
        return true;
      }
      if (tag == 3 && wire == WireType.varint) {
        msgType = r.readInt32();
        return true;
      }
      if (tag == 5 && wire == WireType.lengthDelimited) {
        content = r.readString();
        return true;
      }
      if (tag == 8 && wire == WireType.varint) {
        createTime = r.readInt32();
        return true;
      }
      if (tag == 10 && wire == WireType.lengthDelimited) {
        user = _readImUserInfo(r.readSubReader());
        return true;
      }
      if (tag == 11 && wire == WireType.varint) {
        recordId = r.readInt64();
        return true;
      }
      if (captureUnknownTags) {
        unknown[tag] = _captureRawField(wire, r);
        return true;
      }
      return false;
    });

    return ImRemoteMessage(
      msgId: msgId,
      msgType: msgType,
      content: content,
      createTime: createTime,
      user: user,
      recordId: recordId,
      unknownTags: unknown,
    );
  }

  // ===========================================================================
  // CMD 205001: CommitPersonalMsgReqIdl / ResIdl
  // ===========================================================================

  static Uint8List encodeCommitPersonalMsg({
    required int toUid,
    required String content,
    required int recordId,
    int msgType = TiebaImMsgType.text,
  }) {
    final w = ProtoWriter();
    w.writeSubMessage(1, (d) {
      d.writeInt64(2, toUid);
      d.writeInt32(3, msgType);
      d.writeString(4, content, emitEmpty: true);
      d.writeInt64(6, recordId);
    });
    return w.toBytes();
  }

  static ImSendResult decodeCommitPersonalMsg(Uint8List rawBytes) {
    final data = _unwrapImResponse(rawBytes);
    var msgId = 0;
    var groupId = 0;
    var recordId = 0;
    var toUid = 0;
    var toUserType = 0;
    var blockErrno = 0;
    var blockErrmsg = '';

    ProtoReader(data).forEachField((tag, wire, r) {
      if (tag == 1 && wire == WireType.varint) {
        msgId = r.readInt64();
        return true;
      }
      if (tag == 2 && wire == WireType.varint) {
        groupId = r.readInt64();
        return true;
      }
      if (tag == 3 && wire == WireType.varint) {
        recordId = r.readInt64();
        return true;
      }
      if (tag == 4 && wire == WireType.varint) {
        toUid = r.readInt64();
        return true;
      }
      if (tag == 5 && wire == WireType.varint) {
        toUserType = r.readInt32();
        return true;
      }
      if (tag == 6 && wire == WireType.lengthDelimited) {
        r.readSubReader().forEachField((bt, bw, br) {
          if (bt == 1 && bw == WireType.varint) {
            blockErrno = br.readInt32();
            return true;
          }
          if (bt == 2 && bw == WireType.lengthDelimited) {
            blockErrmsg = br.readString();
            return true;
          }
          return false;
        });
        return true;
      }
      return false;
    });

    if (blockErrno != 0) {
      final readable = parseImReadableError(blockErrmsg);
      throw TiebaApiException(
        blockErrno,
        readable.isNotEmpty ? readable : '对方限制了私信或触发发送限制',
      );
    }
    if (msgId <= 0) {
      throw const TiebaApiException(-1, '消息未获服务端确认，请稍后重试');
    }

    return ImSendResult(
      msgId: msgId,
      groupId: groupId,
      recordId: recordId,
      toUid: toUid,
      toUserType: toUserType,
    );
  }

  // ===========================================================================
  // CMD 205006: CommitReceivedPmsgReqIdl / ResIdl
  // ===========================================================================

  static Uint8List encodeCommitReceivedPmsg({
    required int groupId,
    required int toUid,
    required int msgId,
    int msgType = TiebaImMsgType.readReceipt,
  }) {
    final w = ProtoWriter();
    w.writeSubMessage(1, (d) {
      d.writeInt64(1, groupId);
      d.writeInt64(2, toUid);
      d.writeInt32(3, msgType);
      d.writeInt64(4, msgId);
    });
    return w.toBytes();
  }

  static ImReadReceiptResult decodeCommitReceivedPmsg(Uint8List rawBytes) {
    final data = _unwrapImResponse(rawBytes);
    var readMsgId = 0;
    var groupId = 0;
    var toUid = 0;
    var toUserType = 0;

    ProtoReader(data).forEachField((tag, wire, r) {
      if (tag == 1 && wire == WireType.varint) {
        readMsgId = r.readInt64();
        return true;
      }
      if (tag == 2 && wire == WireType.varint) {
        groupId = r.readInt64();
        return true;
      }
      if (tag == 3 && wire == WireType.varint) {
        toUid = r.readInt64();
        return true;
      }
      if (tag == 4 && wire == WireType.varint) {
        toUserType = r.readInt32();
        return true;
      }
      return false;
    });

    return ImReadReceiptResult(
      readMsgId: readMsgId,
      groupId: groupId,
      toUid: toUid,
      toUserType: toUserType,
    );
  }

  // ===========================================================================
  // CMD 202006: PushNotifyResIdl
  // ===========================================================================

  static List<ImPushNotify> decodePushNotify(Uint8List rawBytes) {
    final notifies = <ImPushNotify>[];
    ProtoReader(rawBytes).forEachField((tag, wire, r) {
      if (tag == 2 && wire == WireType.lengthDelimited) {
        r.readSubReader().forEachField((mt, mw, mr) {
          if (mt == 2 && mw == WireType.lengthDelimited) {
            var groupId = 0;
            var msgId = 0;
            var noteType = 0;
            var groupType = 0;
            var createTime = 0;
            mr.readSubReader().forEachField((dt, dw, dr) {
              if (dt == 1 && dw == WireType.varint) {
                groupId = dr.readInt64();
                return true;
              }
              if (dt == 2 && dw == WireType.varint) {
                msgId = dr.readInt64();
                return true;
              }
              if (dt == 4 && dw == WireType.varint) {
                noteType = dr.readInt32();
                return true;
              }
              if (dt == 6 && dw == WireType.lengthDelimited) {
                createTime = int.tryParse(dr.readString()) ?? 0;
                return true;
              }
              if (dt == 7 && dw == WireType.varint) {
                groupType = dr.readInt32();
                return true;
              }
              return false;
            });
            notifies.add(
              ImPushNotify(
                groupId: groupId,
                msgId: msgId,
                noteType: noteType,
                groupType: groupType,
                createTime: createTime,
              ),
            );
            return true;
          }
          return false;
        });
        return true;
      }
      return false;
    });
    return notifies;
  }

  // ===========================================================================
  // Helpers
  // ===========================================================================

  /// 构造一次完整加密握手帧（供外层 Socket 直接复用）。
  static Uint8List buildHandshakePayload({
    required String bduss,
    required Uint8List wsSecKey,
    required TiebaDevice device,
    String stoken = '',
    String zid = '',
    String baiduId = '',
    bool full = false,
  }) {
    final encrypted = ImCrypto.encryptSecretKeyForHandshake(wsSecKey);
    return encodeUpdateClientInfo(
      bduss: bduss,
      encryptedSecretKey: encrypted,
      device: device,
      stoken: stoken,
      zid: zid,
      baiduId: baiduId,
      full: full,
    );
  }

  static Uint8List _unwrapImResponse(Uint8List rawBytes) {
    var errCode = 0;
    var errMsg = '';
    var userMsg = '';
    var data = Uint8List(0);

    ProtoReader(rawBytes).forEachField((tag, wire, r) {
      if (tag == 1 && wire == WireType.lengthDelimited) {
        r.readSubReader().forEachField((et, ew, er) {
          if (et == 1 && ew == WireType.varint) {
            errCode = er.readInt32();
            return true;
          }
          if (et == 2 && ew == WireType.lengthDelimited) {
            errMsg = er.readString();
            return true;
          }
          if (et == 3 && ew == WireType.lengthDelimited) {
            userMsg = er.readString();
            return true;
          }
          return false;
        });
        return true;
      }
      if (tag == 2 && wire == WireType.lengthDelimited) {
        data = r.readBytes();
        return true;
      }
      return false;
    });

    if (errCode != 0) {
      final raw = userMsg.isNotEmpty ? userMsg : errMsg;
      throw TiebaApiException(errCode, parseImReadableError(raw));
    }
    return data;
  }

  /// 将贴吧 IM 错误消息（可能为富文本 JSON 数组 `[{"text":"..."}]` 或 JSON 对象）提取为可读纯文本。
  static String parseImReadableError(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('[')) {
      try {
        final list = jsonDecode(trimmed);
        if (list is List) {
          final buf = StringBuffer();
          for (final item in list) {
            if (item is Map && item['text'] != null) {
              buf.write(item['text']);
            }
          }
          final text = buf.toString().trim();
          if (text.isNotEmpty) return text;
        }
      } on Object {
        // 回退原始文本
      }
    } else if (trimmed.startsWith('{')) {
      try {
        final obj = jsonDecode(trimmed);
        if (obj is Map) {
          for (final key in const ['userMsg', 'errmsg', 'msg', 'text']) {
            final v = obj[key]?.toString().trim() ?? '';
            if (v.isNotEmpty) return v;
          }
        }
      } on Object {
        // 回退原始文本
      }
    }
    return trimmed;
  }

  static ImUserInfo _readImUserInfo(ProtoReader reader) {
    var userId = 0;
    var userName = '';
    var portrait = '';
    var nameShow = '';

    reader.forEachField((tag, wire, r) {
      if (tag == 1 && wire == WireType.varint) {
        userId = r.readInt64();
        return true;
      }
      if (tag == 2 && wire == WireType.lengthDelimited) {
        userName = r.readString();
        return true;
      }
      if (tag == 4 && wire == WireType.lengthDelimited) {
        portrait = _cleanPortrait(r.readString());
        return true;
      }
      if (tag == 18 && wire == WireType.lengthDelimited) {
        nameShow = r.readString();
        return true;
      }
      return false;
    });

    return ImUserInfo(
      userId: userId,
      userName: userName,
      portrait: portrait,
      nameShow: nameShow,
    );
  }

  static String _cleanPortrait(String raw) {
    final trimmed = raw.trim();
    final q = trimmed.indexOf('?');
    return q > 0 ? trimmed.substring(0, q) : trimmed;
  }

  static String _captureRawField(int wire, ProtoReader r) {
    switch (wire) {
      case WireType.varint:
        return 'varint(${r.readVarint()})';
      case WireType.fixed64:
        return 'fixed64(${r.readFixed64()})';
      case WireType.fixed32:
        return 'fixed32(${r.readFixed32()})';
      case WireType.lengthDelimited:
        final bytes = r.readBytes();
        final preview = utf8.decode(bytes, allowMalformed: true);
        final safe = preview.length > 80 ? '${preview.substring(0, 80)}...' : preview;
        return 'bytes(${bytes.length}): $safe';
      default:
        r.skip(wire);
        return 'wire($wire)';
    }
  }
}

int _asInt(Object? v) =>
    v is num ? v.toInt() : int.tryParse('${v ?? ''}') ?? 0;
