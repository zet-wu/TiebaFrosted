import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint, kDebugMode;

import '../core/device.dart';
import '../core/im_crypto.dart';
import 'im_proto.dart';

/// IM WebSocket 连接状态。
enum ImConnectionState { disconnected, connecting, connected, reconnecting }

/// 可替换的 WebSocket 二进制传输层接口（生产走 `dart:io` `WebSocket`，单测可注入内存假实现）。
abstract interface class ImWebSocketTransport {
  Stream<Uint8List> get frames;
  Future<void> get done;
  void sendFrame(Uint8List frame);
  Future<void> close();
}

typedef ImWebSocketConnector = Future<ImWebSocketTransport> Function(
  Uri uri,
  Map<String, dynamic> headers,
  Duration pingInterval,
);

class _IoWebSocketTransport implements ImWebSocketTransport {
  _IoWebSocketTransport(this._ws)
      : _frames = _ws
            .where((e) => e is List<int>)
            .map((e) => e is Uint8List ? e : Uint8List.fromList(e as List<int>));

  final WebSocket _ws;
  final Stream<Uint8List> _frames;

  @override
  Stream<Uint8List> get frames => _frames;

  @override
  Future<void> get done => _ws.done;

  @override
  void sendFrame(Uint8List frame) => _ws.add(frame);

  @override
  Future<void> close() async {
    try {
      await _ws.close();
    } on Object {
      // 忽略关闭期异常
    }
  }
}

/// 贴吧 IM WebSocket 客户端（`ws://im.tieba.baidu.com:8000`）。
///
/// 负责单条长连接的建立、CMD 1001 RSA/AES 握手、reqId 请求响应多路复用、
/// 心跳保活以及 CMD 202006 实时推送分发；断线重连策略交由上层 [ImCenter] 编排。
class TiebaImSocket {
  TiebaImSocket({
    required this.device,
    ImWebSocketConnector? connector,
    this.endpoint,
    this.connectTimeout = const Duration(seconds: 10),
    this.readTimeout = const Duration(seconds: 8),
    this.pingInterval = const Duration(seconds: 25),
  }) : _connector = connector ?? _defaultConnect;

  static final Uri defaultEndpoint = Uri(
    scheme: 'ws',
    host: 'im.tieba.baidu.com',
    port: 8000,
  );

  final TiebaDevice device;
  final ImWebSocketConnector _connector;
  final Uri? endpoint;
  final Duration connectTimeout;
  final Duration readTimeout;
  final Duration pingInterval;

  ImWebSocketTransport? _transport;
  StreamSubscription<Uint8List>? _frameSub;
  Uint8List? _aesKey;
  int _reqSeq = (DateTime.now().millisecondsSinceEpoch ~/ 1000) & 0x7fffffff;
  bool _disposed = false;
  ImConnectionState _state = ImConnectionState.disconnected;

  final Map<int, Completer<Uint8List>> _pending = {};
  final StreamController<List<ImPushNotify>> _pushController =
      StreamController<List<ImPushNotify>>.broadcast();
  final StreamController<ImConnectionState> _stateController =
      StreamController<ImConnectionState>.broadcast();
  final StreamController<Object?> _disconnectController =
      StreamController<Object?>.broadcast();

  ImConnectionState get state => _state;
  bool get isConnected => _state == ImConnectionState.connected;

  /// 服务端通过 CMD 202006 主动推来的消息提醒流。
  Stream<List<ImPushNotify>> get pushes => _pushController.stream;

  /// 连接状态变化流。
  Stream<ImConnectionState> get states => _stateController.stream;

  /// 非主动断开时发出事件（供上层触发指数退避重连）。
  Stream<Object?> get unexpectedDisconnects => _disconnectController.stream;

  static Future<ImWebSocketTransport> _defaultConnect(
    Uri uri,
    Map<String, dynamic> headers,
    Duration pingInterval,
  ) async {
    final ws = await WebSocket.connect(
      uri.toString(),
      headers: headers,
      compression: CompressionOptions.compressionOff,
    );
    ws.pingInterval = pingInterval;
    return _IoWebSocketTransport(ws);
  }

  void _setState(ImConnectionState next) {
    if (_state == next) return;
    _state = next;
    if (!_stateController.isClosed) _stateController.add(next);
  }

  /// 建立连接并完成 `CMD 1001` 密钥协商与账号鉴权。
  Future<ImInitResult> connect({
    required String bduss,
    String stoken = '',
    String zid = '',
    String baiduId = '',
    bool fullHandshake = false,
  }) async {
    if (_disposed) throw StateError('TiebaImSocket 已销毁');
    if (bduss.trim().isEmpty) {
      throw StateError('缺少 BDUSS，无法建立私信连接');
    }

    await disconnect();
    _setState(ImConnectionState.connecting);

    final wsSecKey = ImCrypto.generateWsSecKey();
    final aesKey = ImCrypto.deriveAesKey(wsSecKey);
    final uri = endpoint ?? defaultEndpoint;

    try {
      final transport = await _connector(
        uri,
        <String, dynamic>{
          'Sec-WebSocket-Extensions': 'im_version=2.3',
          'Accept-Encoding': 'gzip',
          'User-Agent': device.userAgent('tieba/${TiebaImProto.chatClientVersion}'),
        },
        pingInterval,
      ).timeout(connectTimeout);

      if (_disposed) {
        await transport.close();
        throw StateError('TiebaImSocket 已销毁');
      }

      _transport = transport;
      _aesKey = aesKey;
      _frameSub = transport.frames.listen(
        (raw) => _handleFrame(raw, transport),
        onError: (Object err) => _handleTransportDrop(transport, err),
        onDone: () => _handleTransportDrop(transport, null),
      );

      final handshakeBytes = TiebaImProto.buildHandshakePayload(
        bduss: bduss,
        wsSecKey: wsSecKey,
        device: device,
        stoken: stoken,
        zid: zid,
        baiduId: baiduId,
        full: fullHandshake,
      );
      final respBytes = await sendRaw(
        payload: handshakeBytes,
        cmd: TiebaImCmd.updateClientInfo,
        encrypt: false,
      );
      final initResult = TiebaImProto.decodeUpdateClientInfo(respBytes);
      if (_transport == transport && !_disposed) {
        _setState(ImConnectionState.connected);
      }
      return initResult;
    } on Object {
      await disconnect();
      rethrow;
    }
  }

  /// 发送任意 Protobuf 载荷并等待同 `reqId` 的响应体。
  Future<Uint8List> sendRaw({
    required Uint8List payload,
    required int cmd,
    bool compress = false,
    bool encrypt = true,
  }) async {
    final transport = _transport;
    final aesKey = _aesKey;
    if (transport == null || (encrypt && aesKey == null)) {
      throw StateError('私信长连接尚未就绪');
    }

    _reqSeq = (_reqSeq + 1) & 0x7fffffff;
    if (_reqSeq == 0) _reqSeq = 1;
    final reqId = _reqSeq;

    final completer = Completer<Uint8List>();
    _pending[reqId] = completer;

    try {
      final frame = ImCrypto.packWsFrame(
        payload: payload,
        cmd: cmd,
        reqId: reqId,
        aesKey: encrypt ? aesKey : null,
        compress: compress,
        encrypt: encrypt,
      );
      if (kDebugMode) {
        debugPrint(
          '[IM-WS TX] cmd=$cmd reqId=$reqId flag=0x${frame[0].toRadixString(16)} '
          'plainLen=${payload.length} frameLen=${frame.length}',
        );
      }
      transport.sendFrame(frame);
      return await completer.future.timeout(
        readTimeout,
        onTimeout: () {
          _pending.remove(reqId);
          throw TimeoutException('私信请求超时 (cmd=$cmd)', readTimeout);
        },
      );
    } on Object {
      _pending.remove(reqId);
      rethrow;
    }
  }

  /// 增量拉取消息组 (`CMD 202003`)。
  Future<List<ImMsgGroup>> getGroupMsg(
    List<({int groupId, int lastMsgId})> cursors, {
    int getType = 1,
  }) async {
    final req = TiebaImProto.encodeGetGroupMsg(
      groupCursors: cursors,
      getType: getType,
    );
    final resp = await sendRaw(payload: req, cmd: TiebaImCmd.getGroupMsg);
    return TiebaImProto.decodeGetGroupMsg(resp);
  }

  /// 发送私信 (`CMD 205001`)。
  Future<ImSendResult> sendPersonalMsg({
    required int toUid,
    required String content,
    required int recordId,
    int msgType = TiebaImMsgType.text,
  }) async {
    final req = TiebaImProto.encodeCommitPersonalMsg(
      toUid: toUid,
      content: content,
      recordId: recordId,
      msgType: msgType,
    );
    final resp = await sendRaw(
      payload: req,
      cmd: TiebaImCmd.commitPersonalMsg,
    );
    return TiebaImProto.decodeCommitPersonalMsg(resp);
  }

  /// 上报私信已读回执 (`CMD 205006`)。
  Future<ImReadReceiptResult> commitReadReceipt({
    required int groupId,
    required int toUid,
    required int msgId,
  }) async {
    final req = TiebaImProto.encodeCommitReceivedPmsg(
      groupId: groupId,
      toUid: toUid,
      msgId: msgId,
    );
    final resp = await sendRaw(
      payload: req,
      cmd: TiebaImCmd.commitReceivedPmsg,
    );
    return TiebaImProto.decodeCommitReceivedPmsg(resp);
  }

  void _handleFrame(Uint8List raw, ImWebSocketTransport owner) {
    if (_transport != owner || _disposed) return;
    if (kDebugMode && raw.length >= 9) {
      final bd = ByteData.sublistView(raw);
      debugPrint(
        '[IM-WS RX] rawLen=${raw.length} flag=0x${raw[0].toRadixString(16)} '
        'cmd=${bd.getUint32(1, Endian.big)} reqId=${bd.getUint32(5, Endian.big)} '
        'pendingKeys=${_pending.keys.toList()}',
      );
    }
    try {
      final unpacked = ImCrypto.unpackWsFrame(frame: raw, aesKey: _aesKey);
      if (unpacked.cmd == TiebaImCmd.pushNotify) {
        final notifies = TiebaImProto.decodePushNotify(unpacked.payload);
        if (notifies.isNotEmpty && !_pushController.isClosed) {
          _pushController.add(notifies);
        }
        return;
      }
      final completer = _pending.remove(unpacked.reqId);
      if (completer != null && !completer.isCompleted) {
        completer.complete(unpacked.payload);
      } else if (kDebugMode) {
        debugPrint(
          '[IM-WS RX UNMATCHED] cmd=${unpacked.cmd} reqId=${unpacked.reqId} '
          'payloadLen=${unpacked.payload.length}',
        );
      }
    } on Object catch (e) {
      if (kDebugMode) {
        debugPrint('[IM-WS RX DECODE ERR] rawLen=${raw.length} err=$e');
      }
    }
  }

  void _handleTransportDrop(ImWebSocketTransport owner, Object? error) {
    if (_transport != owner) return;
    if (kDebugMode) debugPrint('[IM-WS DROP] err=$error');
    _cleanupTransport(owner);
    _failAllPending(error ?? StateError('私信连接已断开'));
    _setState(ImConnectionState.disconnected);
    if (!_disposed && !_disconnectController.isClosed) {
      _disconnectController.add(error);
    }
  }

  void _cleanupTransport(ImWebSocketTransport? target) {
    if (target == null || _transport != target) return;
    final sub = _frameSub;
    _frameSub = null;
    _transport = null;
    _aesKey = null;
    if (sub != null) unawaited(sub.cancel());
    unawaited(target.close());
  }

  void _failAllPending(Object err) {
    if (_pending.isEmpty) return;
    final items = _pending.values.toList();
    _pending.clear();
    for (final c in items) {
      if (!c.isCompleted) c.completeError(err);
    }
  }

  /// 主动断开连接（不触发 [unexpectedDisconnects]）。
  Future<void> disconnect() async {
    final transport = _transport;
    final sub = _frameSub;
    _transport = null;
    _frameSub = null;
    _aesKey = null;
    _failAllPending(StateError('私信连接已主动关闭'));
    if (sub != null) {
      try {
        await sub.cancel();
      } on Object {
        // 忽略
      }
    }
    if (transport != null) {
      await transport.close();
    }
    _setState(ImConnectionState.disconnected);
  }

  Future<void> dispose() async {
    _disposed = true;
    await disconnect();
    await _pushController.close();
    await _stateController.close();
    await _disconnectController.close();
  }
}
