// ignore_for_file: avoid_print

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:tieba_frosted/core/device.dart';
import 'package:tieba_frosted/core/im_crypto.dart';
import 'package:tieba_frosted/data/im_proto.dart';

/// Phase 0 协议实机探针：
/// 1. 探测 ws://im.tieba.baidu.com:8000 与 wss://:443 / :8443 握手连通性；
/// 2. 执行 CMD=1001 握手与 RSA/AES-256-ECB 帧解析；
/// 3. 若通过环境变量传入 `TIEBA_BDUSS`（可选 `TIEBA_STOKEN`），进一步实测
///    `CMD=202003` (`lastMsgId=0`, `gettype=0/1/2`) 并 dump 未知 Protobuf 字段。
Future<void> main(List<String> args) async {
  final bduss = Platform.environment['TIEBA_BDUSS']?.trim() ?? '';
  final stoken = Platform.environment['TIEBA_STOKEN']?.trim() ?? '';
  final endpoints = <String>[
    'ws://im.tieba.baidu.com:8000',
    'wss://im.tieba.baidu.com:443',
    'wss://im.tieba.baidu.com:8443',
  ];

  print('=== 1. WebSocket Endpoint Probe ===');
  WebSocket? activeWs;
  for (final url in endpoints) {
    try {
      final ws = await WebSocket.connect(
        url,
        headers: const {
          'Sec-WebSocket-Extensions': 'im_version=2.3',
          'Accept-Encoding': 'gzip',
          'User-Agent': 'TiebaFrosted-Probe/1.0',
        },
      ).timeout(const Duration(seconds: 6));
      print('[OK] Connected: $url (protocol=${ws.protocol}, ext=${ws.extensions})');
      if (activeWs == null) {
        activeWs = ws;
      } else {
        await ws.close();
      }
    } on Object catch (e) {
      print('[FAIL] $url -> $e');
    }
  }

  if (activeWs == null) {
    stderr.writeln('无法连接任何贴吧 IM WebSocket 端点');
    exitCode = 1;
    return;
  }

  final wsSecKey = ImCrypto.generateWsSecKey();
  final aesKey = ImCrypto.deriveAesKey(wsSecKey);
  final device = TiebaDevice.ephemeral();
  final incoming = StreamController<({int flag, int cmd, int reqId, Uint8List payload})>.broadcast();
  final sub = activeWs.listen(
    (dynamic event) {
      if (event is List<int>) {
        final raw = event is Uint8List ? event : Uint8List.fromList(event);
        try {
          final frame = ImCrypto.unpackWsFrame(frame: raw, aesKey: aesKey);
          incoming.add(frame);
        } on Object catch (e) {
          print('[DECODE ERR] len=${raw.length} flag=0x${raw.isEmpty ? 0 : raw[0].toRadixString(16)} err=$e');
        }
      }
    },
    onError: (Object e) => print('[WS ERR] $e'),
    onDone: () => print('[WS CLOSED] code=${activeWs!.closeCode} reason=${activeWs.closeReason}'),
  );

  Future<({int flag, int cmd, int reqId, Uint8List payload})> sendAndWait({
    required Uint8List payload,
    required int cmd,
    required int reqId,
    bool encrypt = true,
  }) async {
    final waiter = incoming.stream.firstWhere((f) => f.reqId == reqId).timeout(
      const Duration(seconds: 8),
    );
    final frame = ImCrypto.packWsFrame(
      payload: payload,
      cmd: cmd,
      reqId: reqId,
      aesKey: encrypt ? aesKey : null,
      encrypt: encrypt,
    );
    activeWs!.add(frame);
    return waiter;
  }

  try {
    print('\n=== 2. CMD 1001 Handshake Probe ===');
    final handshake = TiebaImProto.buildHandshakePayload(
      bduss: bduss,
      wsSecKey: wsSecKey,
      device: device,
      stoken: stoken,
      full: stoken.isNotEmpty,
    );
    final resp = await sendAndWait(
      payload: handshake,
      cmd: TiebaImCmd.updateClientInfo,
      reqId: 10001,
      encrypt: false,
    );
    print(
      '[RESP 1001] flag=0x${resp.flag.toRadixString(16)} cmd=${resp.cmd} '
      'reqId=${resp.reqId} payloadLen=${resp.payload.length}',
    );
    if (bduss.isEmpty) {
      print('[INFO] 未提供 TIEBA_BDUSS，验证协议帧往返完成（预期鉴权错误）：');
      try {
        TiebaImProto.decodeUpdateClientInfo(resp.payload);
      } on Object catch (e) {
        print('[EXPECTED AUTH ERR] $e');
      }
      print('提示：设置环境变量 TIEBA_BDUSS（及可选 TIEBA_STOKEN）后再运行可探查真实历史消息与未知字段。');
      return;
    }

    final init = TiebaImProto.decodeUpdateClientInfo(resp.payload);
    print(
      '[AUTH OK] uid=${init.user.userId} name=${init.user.userName} '
      'portrait=${init.user.portrait} groups=${init.groups.length}',
    );
    for (final g in init.groups) {
      print('  - groupId=${g.groupId} groupType=${g.groupType} lastMsgId=${g.lastMsgId}');
    }

    final priv = init.privateGroup;
    if (priv == null) {
      print('[INFO] 当前账号无 GroupType.PRIVATE_MSG (新号边界)');
      return;
    }

    print('\n=== 3. CMD 202003 History & Unknown Tag Probe ===');
    var reqId = 10010;
    for (final getType in const [1, 2, 0]) {
      final cursor = getType == 1 ? 0 : priv.lastMsgId;
      final req = TiebaImProto.encodeGetGroupMsg(
        groupCursors: [(groupId: priv.groupId, lastMsgId: cursor)],
        getType: getType,
      );
      try {
        final r = await sendAndWait(
          payload: req,
          cmd: TiebaImCmd.getGroupMsg,
          reqId: reqId++,
        );
        final groups = TiebaImProto.decodeGetGroupMsg(
          r.payload,
          captureUnknownTags: true,
        );
        print('[getType=$getType cursor=$cursor] groups=${groups.length}');
        for (final g in groups) {
          print('  groupId=${g.groupId} type=${g.groupType} msgs=${g.messages.length}');
          for (final m in g.messages.take(5)) {
            final preview = m.content.length > 40 ? '${m.content.substring(0, 40)}...' : m.content;
            print(
              '    msgId=${m.msgId} type=${m.msgType} time=${m.createTime} '
              'uid=${m.user.userId}(${m.user.displayName}) recordId=${m.recordId} '
              'text=${jsonEncode(preview)} unknown=${m.unknownTags}',
            );
          }
        }
      } on Object catch (e) {
        print('[getType=$getType ERR] $e');
      }
    }
  } finally {
    await sub.cancel();
    await incoming.close();
    await activeWs.close();
  }
}
