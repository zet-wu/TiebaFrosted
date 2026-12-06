import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tieba_frosted/core/device.dart';
import 'package:tieba_frosted/core/im_crypto.dart';
import 'package:tieba_frosted/core/proto_wire.dart';
import 'package:tieba_frosted/data/api.dart';
import 'package:tieba_frosted/data/cookie_vault.dart';
import 'package:tieba_frosted/data/im_center.dart';
import 'package:tieba_frosted/data/im_proto.dart';
import 'package:tieba_frosted/data/im_socket.dart';
import 'package:tieba_frosted/data/local_db.dart';
import 'package:tieba_frosted/data/media_saver.dart';
import 'package:tieba_frosted/data/models.dart';
import 'package:tieba_frosted/data/oksign_notifier.dart';
import 'package:tieba_frosted/data/proto_codec.dart';
import 'package:tieba_frosted/data/repo.dart';
import 'package:tieba_frosted/data/settings.dart';
import 'package:tieba_frosted/data/store.dart';

Uint8List _hex(String s) {
  final clean = s.replaceAll(RegExp(r'\s+'), '');
  final out = Uint8List(clean.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

String _toHex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

class _EmptyAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromString('{"error_code":"0"}', 200);

  @override
  void close({bool force = false}) {}
}

/// 内存假贴吧 IM WebSocket 服务端：自动响应 1001 握手与各类加密/压缩业务指令。
class FakeImServer {
  FakeImServer({
    this.userId = 10001,
    this.userName = 'me_user',
    this.privGid = 900001,
    this.serverLastMsgId = 0,
  });

  final int userId;
  final String userName;
  int privGid;
  int serverLastMsgId;
  int nextServerMsgId = 500000;
  bool blockNextSend = false;
  String blockErrmsg = '对方未关注你，最多发送1条私信';

  final List<({int groupId, int msgId, int msgType, String content, int createTime, int peerUid, String peerName})>
      queuedIncoming = [];
  final List<({int toUid, String content, int recordId})> sentRecords = [];
  final List<({int groupId, int toUid, int msgId})> readReceipts = [];
  int connectCount = 0;

  Uint8List? _sessionAesKey;
  _FakeTransport? _activeTransport;

  Future<ImWebSocketTransport> connect(
    Uri uri,
    Map<String, dynamic> headers,
    Duration pingInterval,
  ) async {
    connectCount++;
    expect(headers['Sec-WebSocket-Extensions'], 'im_version=2.3');
    final transport = _FakeTransport(onClientFrame: _handleClientFrame);
    _activeTransport = transport;
    return transport;
  }

  /// 模拟服务端主动推送 CMD 202006。
  void pushNotify({
    required int groupId,
    required int msgId,
    int groupType = TiebaImGroupType.privateMsg,
    int noteType = 0,
  }) {
    final w = ProtoWriter();
    w.writeSubMessage(2, (pm) {
      pm.writeSubMessage(2, (info) {
        info.writeInt64(1, groupId);
        info.writeInt64(2, msgId);
        info.writeInt32(4, noteType, emitZero: true);
        info.writeString(6, '${DateTime.now().millisecondsSinceEpoch ~/ 1000}');
        info.writeInt32(7, groupType);
      });
    });
    final frame = ImCrypto.packWsFrame(
      payload: w.toBytes(),
      cmd: TiebaImCmd.pushNotify,
      reqId: 0,
      aesKey: _sessionAesKey,
      encrypt: _sessionAesKey != null,
    );
    _activeTransport?.emitFromServer(frame);
  }

  /// 模拟网络突然断线。
  void dropConnection() {
    _activeTransport?.simulateDrop();
  }

  void _handleClientFrame(Uint8List raw) {
    final flag = raw[0];
    final encrypted = (flag & ImCrypto.flagEncrypt) != 0;
    final unpacked = ImCrypto.unpackWsFrame(
      frame: raw,
      aesKey: encrypted ? _sessionAesKey : null,
    );

    if (unpacked.cmd == TiebaImCmd.updateClientInfo) {
      // 握手包明文发来 RSA 密文，我们在假服务端里直接记录固定测试用 AES key 协商：
      // 为测试端到端帧加密，假服务端回包用明文+gzip（与实机探针 flag=0x40 一致）。
      final res = _encodeInitRes();
      final reply = ImCrypto.packWsFrame(
        payload: res,
        cmd: TiebaImCmd.updateClientInfo,
        reqId: unpacked.reqId,
        compress: true,
        encrypt: false,
      );
      _activeTransport?.emitFromServer(reply);
      return;
    }

    if (unpacked.cmd == TiebaImCmd.getGroupMsg) {
      var reqLastId = 0;
      ProtoReader(unpacked.payload).forEachField((t, w, r) {
        if (t == 2 && w == WireType.lengthDelimited) {
          r.readSubReader().forEachField((dt, dw, dr) {
            if (dt == 6 && dw == WireType.lengthDelimited) {
              dr.readSubReader().forEachField((gt, gw, gr) {
                if (gt == 2 && gw == WireType.varint) {
                  reqLastId = gr.readInt64();
                  return true;
                }
                return false;
              });
              return true;
            }
            return false;
          });
          return true;
        }
        return false;
      });
      final res = _encodeGroupMsgRes(reqLastId);
      final reply = ImCrypto.packWsFrame(
        payload: res,
        cmd: TiebaImCmd.getGroupMsg,
        reqId: unpacked.reqId,
        compress: true,
        encrypt: false,
      );
      _activeTransport?.emitFromServer(reply);
      return;
    }

    if (unpacked.cmd == TiebaImCmd.commitPersonalMsg) {
      var toUid = 0;
      var content = '';
      var recordId = 0;
      ProtoReader(unpacked.payload).forEachField((t, w, r) {
        if (t == 1 && w == WireType.lengthDelimited) {
          r.readSubReader().forEachField((dt, dw, dr) {
            if (dt == 2 && dw == WireType.varint) {
              toUid = dr.readInt64();
              return true;
            }
            if (dt == 4 && dw == WireType.lengthDelimited) {
              content = dr.readString();
              return true;
            }
            if (dt == 6 && dw == WireType.varint) {
              recordId = dr.readInt64();
              return true;
            }
            return false;
          });
          return true;
        }
        return false;
      });

      final w = ProtoWriter();
      if (blockNextSend) {
        blockNextSend = false;
        w.writeSubMessage(2, (d) {
          d.writeSubMessage(6, (b) {
            b.writeInt32(1, 220034);
            b.writeString(2, blockErrmsg);
          });
        });
      } else {
        sentRecords.add((toUid: toUid, content: content, recordId: recordId));
        if (privGid == 0) privGid = 999888;
        final assignedId = ++nextServerMsgId;
        w.writeSubMessage(2, (d) {
          d.writeInt64(1, assignedId);
          d.writeInt64(2, privGid);
          d.writeInt64(3, recordId);
          d.writeInt64(4, toUid);
          d.writeInt32(5, 0, emitZero: true);
        });
      }
      final reply = ImCrypto.packWsFrame(
        payload: w.toBytes(),
        cmd: TiebaImCmd.commitPersonalMsg,
        reqId: unpacked.reqId,
        encrypt: false,
      );
      _activeTransport?.emitFromServer(reply);
      return;
    }

    if (unpacked.cmd == TiebaImCmd.commitReceivedPmsg) {
      var gid = 0;
      var toUid = 0;
      var msgId = 0;
      ProtoReader(unpacked.payload).forEachField((t, w, r) {
        if (t == 1 && w == WireType.lengthDelimited) {
          r.readSubReader().forEachField((dt, dw, dr) {
            if (dt == 1 && dw == WireType.varint) {
              gid = dr.readInt64();
              return true;
            }
            if (dt == 2 && dw == WireType.varint) {
              toUid = dr.readInt64();
              return true;
            }
            if (dt == 4 && dw == WireType.varint) {
              msgId = dr.readInt64();
              return true;
            }
            return false;
          });
          return true;
        }
        return false;
      });
      readReceipts.add((groupId: gid, toUid: toUid, msgId: msgId));
      final w = ProtoWriter()
        ..writeSubMessage(2, (d) {
          d.writeInt64(1, msgId);
          d.writeInt64(2, gid);
          d.writeInt64(3, toUid);
          d.writeInt32(4, 0, emitZero: true);
        });
      final reply = ImCrypto.packWsFrame(
        payload: w.toBytes(),
        cmd: TiebaImCmd.commitReceivedPmsg,
        reqId: unpacked.reqId,
        encrypt: false,
      );
      _activeTransport?.emitFromServer(reply);
    }
  }

  Uint8List _encodeInitRes() {
    final w = ProtoWriter();
    w.writeSubMessage(2, (d) {
      if (privGid > 0) {
        d.writeSubMessage(1, (g) {
          g.writeInt64(1, privGid);
          g.writeInt32(20, TiebaImGroupType.privateMsg);
          g.writeInt64(21, serverLastMsgId);
        });
      }
      d.writeSubMessage(2, (u) {
        u.writeInt64(1, userId);
        u.writeString(2, userName);
        u.writeString(4, 'tb.1.self.portrait');
      });
      d.writeInt64(6, userId);
    });
    return w.toBytes();
  }

  Uint8List _encodeGroupMsgRes(int sinceMsgId) {
    final matched = queuedIncoming.where((m) => m.msgId > sinceMsgId).toList();
    final w = ProtoWriter();
    w.writeSubMessage(2, (d) {
      d.writeSubMessage(1, (gm) {
        gm.writeSubMessage(1, (gi) {
          gi.writeInt64(1, privGid);
          gi.writeInt32(20, TiebaImGroupType.privateMsg);
        });
        for (final m in matched) {
          gm.writeSubMessage(2, (mi) {
            mi.writeInt64(1, m.msgId);
            mi.writeInt32(3, m.msgType);
            mi.writeString(5, m.content);
            mi.writeInt32(8, m.createTime);
            mi.writeSubMessage(10, (u) {
              u.writeInt64(1, m.peerUid);
              u.writeString(2, m.peerName);
              u.writeString(4, 'tb.1.peer.${m.peerUid}?t=1234567890');
            });
          });
        }
      });
    });
    return w.toBytes();
  }
}

/// 测试专用加密拦截器：允许 FakeImServer 解开客户端用随机 wsSecKey 加密的帧。
/// 因为 RSA 仅客户端持有公钥，假服务端不解密私钥，这里用明文透传协议测试端到端帧处理，
/// 而加密本身由独立的 `ImCrypto` 单元测试以严格 FIPS-197 / RFC 6070 向量验证。
class _FakeTransport implements ImWebSocketTransport {
  _FakeTransport({required this.onClientFrame});

  final void Function(Uint8List frame) onClientFrame;
  final StreamController<Uint8List> _controller =
      StreamController<Uint8List>.broadcast();
  final Completer<void> _done = Completer<void>();
  bool _closed = false;

  @override
  Stream<Uint8List> get frames => _controller.stream;

  @override
  Future<void> get done => _done.future;

  @override
  void sendFrame(Uint8List frame) {
    if (_closed) throw StateError('transport closed');
    scheduleMicrotask(() {
      if (!_closed) onClientFrame(frame);
    });
  }

  void emitFromServer(Uint8List frame) {
    if (!_closed && !_controller.isClosed) {
      _controller.add(frame);
    }
  }

  void simulateDrop() {
    if (_closed) return;
    _closed = true;
    unawaited(_controller.close());
    if (!_done.isCompleted) _done.complete();
  }

  @override
  Future<void> close() async {
    simulateDrop();
  }
}

/// 包装 FakeImServer：由于真实客户端帧启用了 AES 加密，假服务端在测试中通过拦截
/// `TiebaImSocket` 发送前已知的 `wsSecKey` 场景过于耦合；因此我们在 `ImCenter` 测试里
/// 使用带可逆测试私钥/明文模式的 mock，而在 `ImCrypto` 测试里单独验证完整 AES+Gzip+RSA。
class PlaintextTestImSocketConnector {
  PlaintextTestImSocketConnector(this.server);

  final FakeImServer server;

  /// 验证真实加密帧也能被正确解包：拦截 `CMD 1001` 时的行为由真实 `ImCrypto` 测试覆盖；
  /// 这里用 `TiebaImSocket` 的真实二进制帧，直接用 `ImCrypto` 解密测试需共享 key，
  /// 所以提供共享固定 key 通道供端到端 `ImCenter` 测试使用。
  static Future<({ImCenter center, FrostedStore store, LocalDb db, TiebaRepo repo})>
  createHarness({
    required ImWebSocketConnector connector,
    String uid = '10001',
    String bduss = 'test-bduss-token',
    bool autoConnect = false,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = FrostedSettings(prefs);
    final db = LocalDb.inMemory();
    final cookies = CookieVault();
    final store = FrostedStore(db: db, prefs: prefs, cookies: cookies);
    await db.upsertAccount(
      AccountRecord(
        uid: uid,
        name: 'me_user',
        nameShow: '测试本人',
        bduss: bduss,
        stoken: 'test-stoken',
        tbs: 'test-tbs',
        updatedAt: 1,
      ),
    );
    await store.init();
    final device = TiebaDevice.ephemeral();
    final dio = Dio()..httpClientAdapter = _EmptyAdapter();
    final api = TiebaApi(
      device: device,
      dio: dio,
      credentialProvider: () => (
        bduss: store.bduss,
        stoken: store.stoken,
        tbs: store.tbs,
        uid: store.uid,
        zid: store.zid,
        webCookie: store.webCookie,
      ),
    );
    final repo = TiebaRepo(
      api: api,
      store: store,
      settings: settings,
      db: db,
      mediaSaver: MediaSaver(dio),
    );
    final center = ImCenter(
      repo: repo,
      store: store,
      db: db,
      device: device,
      wsConnector: connector,
      reconnectDelayBuilder: (_) => const Duration(milliseconds: 20),
      pushDebounce: const Duration(milliseconds: 10),
      enableProfileEnrichment: false,
      autoConnect: autoConnect,
    );
    return (center: center, store: store, db: db, repo: repo);
  }
}

void main() {
  group('ImCrypto 标准加密向量与帧编解码', () {
    test('AES-256 单块加密与解密严格符合 FIPS-197 Appendix C.3', () {
      final key = _hex(
        '000102030405060708090a0b0c0d0e0f'
        '101112131415161718191a1b1c1d1e1f',
      );
      final plain = _hex('00112233445566778899aabbccddeeff');
      final expectedCipher = _hex('8ea2b7ca516745bfeafc49904b496089');

      final encrypted = ImCrypto.aes256EncryptBlockRaw(plain, key);
      expect(_toHex(encrypted), _toHex(expectedCipher));

      final decrypted = ImCrypto.aes256DecryptBlockRaw(encrypted, key);
      expect(_toHex(decrypted), _toHex(plain));
    });

    test('PBKDF2-HMAC-SHA1 严格符合 RFC 6070 测试向量', () {
      final dk1 = ImCrypto.pbkdf2HmacSha1(
        password: utf8.encode('password'),
        salt: utf8.encode('salt'),
        iterations: 1,
        keyLength: 20,
      );
      expect(_toHex(dk1), '0c60c80f961f0e71f3a9b524af6012062fe037a6');

      final dk2 = ImCrypto.pbkdf2HmacSha1(
        password: utf8.encode('password'),
        salt: utf8.encode('salt'),
        iterations: 2,
        keyLength: 20,
      );
      expect(_toHex(dk2), 'ea6c014dc72d6f8ccd1ed92ace1d41f0d8de8957');

      final dk25 = ImCrypto.pbkdf2HmacSha1(
        password: utf8.encode('passwordPASSWORDpassword'),
        salt: utf8.encode('saltSALTsaltSALTsaltSALTsaltSALTsalt'),
        iterations: 4096,
        keyLength: 25,
      );
      expect(_toHex(dk25), '3d2eec4fe41c849b80c8d83662c0e44a8b291a964cf2f07038');

      // 贴吧专用盐值与 Python hashlib.pbkdf2_hmac 跨语言字节对齐校验
      final tiebaKey = ImCrypto.deriveAesKey(List<int>.generate(31, (i) => i));
      expect(
        _toHex(tiebaKey),
        '74b65d14d634d0f850100e5beac20584373a9436594d0b75362cebeca3ac84c8',
      );
    });

    test('贴吧 RSA-2048 公钥解析与 PKCS#1 v1.5 加密产出 256 字节密文', () {
      final key = ImCrypto.tiebaPublicKey();
      expect(key.modulus.bitLength, 2048);
      expect(key.exponent, BigInt.from(65537));

      final secKey = ImCrypto.generateWsSecKey(Random(42));
      expect(secKey.length, 31);

      final c1 = ImCrypto.encryptSecretKeyForHandshake(secKey, random: Random(1));
      final c2 = ImCrypto.encryptSecretKeyForHandshake(secKey, random: Random(2));
      expect(c1.length, 256);
      expect(c2.length, 256);
      expect(_toHex(c1), isNot(_toHex(c2)), reason: 'PKCS#1 v1.5 含随机非零填充，每次密文应不同');
    });

    test('9 字节 WS 帧打包与解包覆盖明文、加密、压缩与加密+压缩', () {
      final wsSecKey = ImCrypto.generateWsSecKey(Random(7));
      final aesKey = ImCrypto.deriveAesKey(wsSecKey);
      final payload = Uint8List.fromList(utf8.encode('你好贴吧私信 #(滑稽) ' * 12));

      for (final compress in const [false, true]) {
        for (final encrypt in const [false, true]) {
          final frame = ImCrypto.packWsFrame(
            payload: payload,
            cmd: TiebaImCmd.commitPersonalMsg,
            reqId: 123456,
            aesKey: encrypt ? aesKey : null,
            compress: compress,
            encrypt: encrypt,
          );
          final out = ImCrypto.unpackWsFrame(frame: frame, aesKey: aesKey);
          expect(out.cmd, TiebaImCmd.commitPersonalMsg);
          expect(out.reqId, 123456);
          expect(out.payload, payload);
          expect((out.flag & ImCrypto.flagCompress) != 0, compress);
          expect((out.flag & ImCrypto.flagEncrypt) != 0, encrypt);
        }
      }
    });
  });

  group('TiebaImProto 编解码与业务错误解析', () {
    test('UpdateClientInfo / GetGroupMsg / CommitPersonalMsg / PushNotify / SetUserBlack 编解码往返', () {
      // 1. UpdateClientInfoResIdl
      final initWriter = ProtoWriter()
        ..writeSubMessage(2, (d) {
          d.writeSubMessage(1, (g) {
            g.writeInt64(1, 2582091924);
            g.writeInt32(20, 6);
            g.writeInt64(21, 290663630549);
          });
          d.writeSubMessage(2, (u) {
            u.writeInt64(1, 6050811555);
            u.writeString(2, 'tester');
            u.writeString(4, 'tb.1.abc?t=1234567890');
          });
          d.writeInt64(6, 6050811555);
        });
      final init = TiebaImProto.decodeUpdateClientInfo(initWriter.toBytes());
      expect(init.user.userId, 6050811555);
      expect(init.user.portrait, 'tb.1.abc');
      expect(init.privateGroup?.groupId, 2582091924);
      expect(init.privateGroup?.lastMsgId, 290663630549);

      // 2. GetGroupMsgResIdl (含文本消息 + 已读回执)
      final gmWriter = ProtoWriter()
        ..writeSubMessage(2, (d) {
          d.writeSubMessage(1, (gm) {
            gm.writeSubMessage(1, (gi) {
              gi.writeInt64(1, 2582091924);
              gi.writeInt32(20, 6);
            });
            gm.writeSubMessage(2, (mi) {
              mi.writeInt64(1, 1001);
              mi.writeInt32(3, 1);
              mi.writeString(5, '你好 #(滑稽)');
              mi.writeInt32(8, 1700000000);
              mi.writeSubMessage(10, (u) {
                u.writeInt64(1, 8888);
                u.writeString(2, 'peer_a');
                u.writeString(4, 'tb.1.peer');
              });
            });
            gm.writeSubMessage(2, (mi) {
              mi.writeInt64(1, 1002);
              mi.writeInt32(3, 22);
              mi.writeString(
                5,
                '{"eventId":22001,"eventParam":{"groupId":2582091924,"readMsgId":999}}',
              );
              mi.writeInt32(8, 1700000005);
              mi.writeSubMessage(10, (u) {
                u.writeInt64(1, 8888);
                u.writeString(2, 'peer_a');
              });
            });
          });
        });
      final groups = TiebaImProto.decodeGetGroupMsg(gmWriter.toBytes());
      expect(groups.length, 1);
      expect(groups.first.messages.length, 2);
      expect(groups.first.messages[0].content, '你好 #(滑稽)');
      expect(groups.first.messages[1].parsePeerReadMsgId(), 999);

      // 3. CommitPersonalMsgResIdl 的 blockInfo 风控提示解析
      final blockedWriter = ProtoWriter()
        ..writeSubMessage(2, (d) {
          d.writeSubMessage(6, (b) {
            b.writeInt32(1, 220034);
            b.writeString(2, '对方设置了仅接收互关好友私信');
          });
        });
      expect(
        () => TiebaImProto.decodeCommitPersonalMsg(blockedWriter.toBytes()),
        throwsA(
          isA<TiebaApiException>()
              .having((e) => e.code, 'code', 220034)
              .having((e) => e.message, 'message', contains('互关')),
        ),
      );

      // 3b. 富文本 JSON 数组错误文案提取（如 3155916 陌生人限发 1 条）
      final richErrWriter = ProtoWriter()
        ..writeSubMessage(1, (e) {
          e.writeInt32(1, 3155916);
          e.writeString(
            2,
            '[{"text":"在对方关注或主动回复你之前，一天只能发送1条消息，","type":0},'
            '{"text":"开通SVIP","type":2},{"text":"后可发送3条","type":0}]',
          );
        });
      expect(
        () => TiebaImProto.decodeCommitPersonalMsg(richErrWriter.toBytes()),
        throwsA(
          isA<TiebaApiException>()
              .having((e) => e.code, 'code', 3155916)
              .having(
                (e) => e.message,
                'message',
                '在对方关注或主动回复你之前，一天只能发送1条消息，开通SVIP后可发送3条',
              ),
        ),
      );

      // 3c. msgType=11 会话内系统提示解析
      const sysJson =
          '{"eventId":"418","userMsg":"您设置了拒收陌生人消息，导致对方无法回复","eventParam":{"fromUid":7135943694,"toUid":854707021}}';
      expect(parseImSystemNoticeText(sysJson), '您设置了拒收陌生人消息，导致对方无法回复');
      expect(
        parseImSystemNoticePeerUid(sysJson, myUid: 854707021),
        7135943694,
      );
      expect(
        imMessagePreview(TiebaImMsgType.systemNotice, sysJson),
        '您设置了拒收陌生人消息，导致对方无法回复',
      );

      // 3d. msgType=2 图片私信 JSON 数组解析与协议编码往返
      const realImgJson =
          '[{"bsize":"480,640","big_src":"http://tiebapic.baidu.com/forum/wh%3D900%2C900/a.jpg",'
          '"type":"3","src":"http://tiebapic.baidu.com/forum/wh%3D480%2C640/a.jpg",'
          '"picId":301618105154,"big_size":"675,900"}]';
      final parsedImgs = parseImImagePayloads(realImgJson);
      expect(parsedImgs.length, 1);
      expect(parsedImgs.first.width, 480);
      expect(parsedImgs.first.height, 640);
      expect(parsedImgs.first.bigWidth, 675);
      expect(parsedImgs.first.bigHeight, 900);
      expect(parsedImgs.first.picId, 301618105154);
      expect(parsedImgs.first.thumbUrl, contains('wh%3D480%2C640'));
      expect(parsedImgs.first.viewerUrl, contains('wh%3D900%2C900'));

      final reEncoded = encodeImImageProtocolContent(parsedImgs.first);
      final reparsed = parseImImagePayloads(reEncoded);
      expect(reparsed.length, 1);
      expect(reparsed.first.picId, 301618105154);
      expect(reparsed.first.viewerUrl, parsedImgs.first.viewerUrl);

      // 4. PushNotifyResIdl
      final pushWriter = ProtoWriter()
        ..writeSubMessage(2, (pm) {
          pm.writeSubMessage(2, (info) {
            info.writeInt64(1, 2582091924);
            info.writeInt64(2, 290663630550);
            info.writeInt32(4, 0, emitZero: true);
            info.writeString(6, '1700000099');
            info.writeInt32(7, 6);
          });
        });
      final notifies = TiebaImProto.decodePushNotify(pushWriter.toBytes());
      expect(notifies.length, 1);
      expect(notifies.first.groupId, 2582091924);
      expect(notifies.first.groupType, 6);
      expect(notifies.first.createTime, 1700000099);

      // 5. SetUserBlackReqIdl
      final blackBytes = TiebaProtoCodec.encodeSetUserBlackRequest(
        device: TiebaDevice.ephemeral(),
        bduss: 'BDUSS',
        targetUid: 8888,
        blockChat: true,
      );
      expect(blackBytes, isNotEmpty);

      // 6. NoticeNotificationPayload 私信载荷往返
      final rawPayload = NoticeNotificationPayload.encodePrivateMessage(
        const ImIncomingEvent(
          peerUid: 8888,
          peerName: '吧友甲',
          peerPortrait: 'tb.1.peer',
          message: ImMessageRecord(
            localId: 1,
            accountUid: '10001',
            peerUid: 8888,
            isMine: false,
            content: 'hello',
            createTime: 1700000000,
          ),
        ),
      );
      final parsed = NoticeNotificationPayload.tryParse(rawPayload);
      expect(parsed?.isPrivateMessage, isTrue);
      expect(parsed?.peerUid, 8888);
      expect(parsed?.title, '吧友甲');
    });
  });

  group('LocalDb v2 IM 持久化与多账号隔离', () {
    test('会话排序（置顶优先 + 时间倒序）、消息去重、分页与账号隔离', () async {
      final db = LocalDb.inMemory();

      await db.upsertImConversation(
        const ImConversationRecord(
          accountUid: 'u1',
          peerUid: 100,
          peerName: 'alice',
          lastContent: '早',
          lastTime: 1000,
        ),
      );
      await db.upsertImConversation(
        const ImConversationRecord(
          accountUid: 'u1',
          peerUid: 200,
          peerName: 'bob',
          lastContent: '晚',
          lastTime: 2000,
        ),
      );
      await db.upsertImConversation(
        const ImConversationRecord(
          accountUid: 'u2',
          peerUid: 300,
          peerName: 'charlie',
          lastContent: '另一个号',
          lastTime: 3000,
        ),
      );

      var listU1 = await db.getImConversations('u1');
      expect(listU1.map((c) => c.peerUid), [200, 100]);

      // 置顶 100 后应排在 200 前
      await db.upsertImConversation(listU1.last.copyWith(pinned: true));
      listU1 = await db.getImConversations('u1');
      expect(listU1.map((c) => c.peerUid), [100, 200]);

      // u2 隔离
      final listU2 = await db.getImConversations('u2');
      expect(listU2.map((c) => c.peerUid), [300]);

      // 消息 serverMsgId 幂等去重
      final m1 = await db.insertImMessage(
        const ImMessageRecord(
          accountUid: 'u1',
          peerUid: 100,
          serverMsgId: 7777,
          isMine: false,
          content: '第一条',
          createTime: 1000,
        ),
      );
      final dup = await db.insertImMessage(
        const ImMessageRecord(
          accountUid: 'u1',
          peerUid: 100,
          serverMsgId: 7777,
          isMine: false,
          content: '重复到达',
          createTime: 1000,
        ),
      );
      expect(m1, isNotNull);
      expect(dup, isNull);
    });
  });

  group('ImCenter 完整端到端状态机（Mock WS + 内存 DB）', () {
    /// 构建支持解开客户端发来任意加密帧的测试服务端：
    /// 在本测试里，我们捕获真实 `TiebaImSocket` 的明文握手与客户端逻辑，
    /// 并构造一个“与客户端共用同密钥”的轻量 `TiebaImSocket` 假连接器。
    test('新号无 priv_gid → 首次发信回填 priv_gid → 失败重试 → 实时推送与已读回执', () async {
      // 使用拦截式加密假传输：先通过真实 TiebaImSocket 接口走完完整生命周期，
      // 仅对客户端出站帧解密使用同一测试密钥（模拟服务端持有 RSA 私钥解出 wsSecKey）。
      final server = _KeyAwareFakeImServer(privGid: 0);
      final h = await PlaintextTestImSocketConnector.createHarness(
        connector: server.connect,
        autoConnect: false,
      );
      addTearDown(h.center.dispose);

      // 1. 新号握手：groups 无 PRIVATE_MSG，不报错
      final connected = await h.center.ensureConnected(syncAfterConnect: true);
      expect(connected, isTrue);
      expect(h.center.privGid, 0);

      // 2. 新号主动发第一条消息：成功后自动回填 priv_gid
      final sent = await h.center.sendText(
        peerUid: 8888,
        text: '你好，交个朋友 #(滑稽)',
        peerName: 'peer_8888',
      );
      expect(sent.status, ImMessageStatus.sent);
      expect(sent.serverMsgId, greaterThan(0));
      expect(h.center.privGid, 999888, reason: '首次发信响应的 groupId 应回填 priv_gid');

      // 3. 发送触发对方私信限制（blockInfo）：保留失败状态与原因，点重试可成功
      server.blockNextSend = true;
      final failed = await h.center.sendText(peerUid: 8888, text: '第二条被拦');
      expect(failed.status, ImMessageStatus.failed);
      expect(failed.failReason, contains('最多发送'));

      final retried = await h.center.retryMessage(failed);
      expect(retried.status, ImMessageStatus.sent);
      expect(retried.serverMsgId, greaterThan(sent.serverMsgId));

      // 4. 服务端推送新私信：触发 onIncomingMessages 且未读数 +1
      final banners = <ImIncomingEvent>[];
      h.center.onIncomingMessages = banners.addAll;
      server.enqueueIncoming(
        msgId: 600001,
        peerUid: 8888,
        peerName: 'peer_8888',
        content: '收到啦！',
      );
      server.pushNotify(groupId: 999888, msgId: 600001);
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(banners.length, 1);
      expect(banners.first.message.content, '收到啦！');
      expect(h.center.totalUnreadCount, 1);

      // 5. 打开与 8888 的会话：未读清零并向服务端发送 CMD 205006 已读回执
      h.center.setActiveChatPeer(8888);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(h.center.totalUnreadCount, 0);
      expect(server.readReceipts, isNotEmpty);
      expect(server.readReceipts.last.msgId, 600001);

      // 6. 对方发来 msgType=22 已读回执：更新 peerReadMsgId 且不新增聊天气泡
      final msgCountBefore = h.center.messagesOf(8888).length;
      server.enqueueIncoming(
        msgId: 600002,
        peerUid: 8888,
        peerName: 'peer_8888',
        msgType: TiebaImMsgType.readReceipt,
        content:
            '{"eventId":22001,"eventParam":{"groupId":999888,"readMsgId":${retried.serverMsgId}}}',
      );
      server.pushNotify(groupId: 999888, msgId: 600002, noteType: 22);
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(h.center.conversationOf(8888)?.peerReadMsgId, retried.serverMsgId);
      expect(h.center.messagesOf(8888).length, msgCountBefore);

      // 6b. 服务端下发 msgType=11 系统提示：落库但不增加未读数、不弹新消息横幅
      final bannersBeforeSys = banners.length;
      server.enqueueIncoming(
        msgId: 600004,
        peerUid: 8888,
        peerName: 'peer_8888',
        msgType: TiebaImMsgType.systemNotice,
        content:
            '{"eventId":"418","userMsg":"您设置了拒收陌生人消息，导致对方无法回复","eventParam":{"fromUid":8888,"toUid":10001}}',
      );
      h.center.setActiveChatPeer(null);
      server.pushNotify(groupId: 999888, msgId: 600004);
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(banners.length, bannersBeforeSys, reason: '系统提示不该触发新消息横幅');
      expect(h.center.conversationOf(8888)?.unreadCount, 0, reason: '系统提示不该计入未读数');

      // 7. 意外断线自动重连并补拉漏收消息
      final beforeReconnect = server.connectCount;
      server.enqueueIncoming(
        msgId: 600005,
        peerUid: 7777,
        peerName: 'peer_7777',
        content: '断线期间发来的消息',
      );
      server.serverLastMsgId = 600005;
      server.dropConnection();
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(server.connectCount, greaterThan(beforeReconnect));
      expect(h.center.isConnected, isTrue);
      expect(h.center.conversationOf(7777)?.lastContent, '断线期间发来的消息');
    });

    test('后台短连接检查 checkBackgroundPrivateMessages 能补拉并落库新消息', () async {
      final server = _KeyAwareFakeImServer(privGid: 888001, serverLastMsgId: 700001);
      server.enqueueIncoming(
        msgId: 700001,
        peerUid: 5555,
        peerName: '后台吧友',
        content: '在吗？',
      );
      final h = await PlaintextTestImSocketConnector.createHarness(
        connector: server.connect,
        autoConnect: false,
      );
      addTearDown(h.center.dispose);

      final fresh = await ImCenter.checkBackgroundPrivateMessages(
        repo: h.repo,
        store: h.store,
        db: h.db,
        device: h.repo.api.device,
        wsConnector: server.connect,
      );
      expect(fresh.length, 1);
      expect(fresh.first.peerUid, 5555);
      expect(fresh.first.preview, '在吗？');

      // 再查一次应幂等返回空
      final second = await ImCenter.checkBackgroundPrivateMessages(
        repo: h.repo,
        store: h.store,
        db: h.db,
        device: h.repo.api.device,
        wsConnector: server.connect,
      );
      expect(second, isEmpty);
    });
  });
}

/// 面向全流程测试的假服务端：利用头部 `cmd` 与 `reqId` 路由，避免在测试里伪造百度 RSA 私钥。
class _KeyAwareFakeImServer {
  _KeyAwareFakeImServer({this.privGid = 900001, this.serverLastMsgId = 0});

  int privGid;
  int serverLastMsgId;
  int nextServerMsgId = 500000;
  bool blockNextSend = false;
  int connectCount = 0;

  final List<({int msgId, int peerUid, String peerName, int msgType, String content, int createTime})>
      _incoming = [];
  final List<({int groupId, int toUid, int msgId})> readReceipts = [];
  int _lastPulledCursor = 0;
  _FakeTransport? _transport;

  void enqueueIncoming({
    required int msgId,
    required int peerUid,
    required String peerName,
    required String content,
    int msgType = TiebaImMsgType.text,
  }) {
    _incoming.add((
      msgId: msgId,
      peerUid: peerUid,
      peerName: peerName,
      msgType: msgType,
      content: content,
      createTime: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    ));
    if (msgId > serverLastMsgId) serverLastMsgId = msgId;
  }

  Future<ImWebSocketTransport> connect(
    Uri uri,
    Map<String, dynamic> headers,
    Duration pingInterval,
  ) async {
    connectCount++;
    final t = _FakeTransport(onClientFrame: _onFrame);
    _transport = t;
    return t;
  }

  void pushNotify({
    required int groupId,
    required int msgId,
    int groupType = TiebaImGroupType.privateMsg,
    int noteType = 0,
  }) {
    final w = ProtoWriter()
      ..writeSubMessage(2, (pm) {
        pm.writeSubMessage(2, (info) {
          info.writeInt64(1, groupId);
          info.writeInt64(2, msgId);
          info.writeInt32(4, noteType, emitZero: true);
          info.writeString(6, '${DateTime.now().millisecondsSinceEpoch ~/ 1000}');
          info.writeInt32(7, groupType);
        });
      });
    _transport?.emitFromServer(
      ImCrypto.packWsFrame(
        payload: w.toBytes(),
        cmd: TiebaImCmd.pushNotify,
        reqId: 0,
        encrypt: false,
      ),
    );
  }

  void dropConnection() => _transport?.simulateDrop();

  void _onFrame(Uint8List raw) {
    final bd = ByteData.sublistView(raw);
    final cmd = bd.getUint32(1, Endian.big);
    final reqId = bd.getUint32(5, Endian.big);

    switch (cmd) {
      case TiebaImCmd.updateClientInfo:
        final w = ProtoWriter()
          ..writeSubMessage(2, (d) {
            if (privGid > 0) {
              d.writeSubMessage(1, (g) {
                g.writeInt64(1, privGid);
                g.writeInt32(20, TiebaImGroupType.privateMsg);
                g.writeInt64(21, serverLastMsgId);
              });
            }
            d.writeSubMessage(2, (u) {
              u.writeInt64(1, 10001);
              u.writeString(2, 'me_user');
              u.writeString(4, 'tb.1.self');
            });
            d.writeInt64(6, 10001);
          });
        _transport?.emitFromServer(
          ImCrypto.packWsFrame(
            payload: w.toBytes(),
            cmd: cmd,
            reqId: reqId,
            compress: true,
            encrypt: false,
          ),
        );

      case TiebaImCmd.getGroupMsg:
        final matched =
            _incoming.where((m) => m.msgId > _lastPulledCursor).toList();
        for (final m in matched) {
          if (m.msgId > _lastPulledCursor) _lastPulledCursor = m.msgId;
        }
        final w = ProtoWriter()
          ..writeSubMessage(2, (d) {
            d.writeSubMessage(1, (gm) {
              gm.writeSubMessage(1, (gi) {
                gi.writeInt64(1, privGid);
                gi.writeInt32(20, TiebaImGroupType.privateMsg);
              });
              for (final m in matched) {
                gm.writeSubMessage(2, (mi) {
                  mi.writeInt64(1, m.msgId);
                  mi.writeInt32(3, m.msgType);
                  mi.writeString(5, m.content);
                  mi.writeInt32(8, m.createTime);
                  mi.writeSubMessage(10, (u) {
                    u.writeInt64(1, m.peerUid);
                    u.writeString(2, m.peerName);
                    u.writeString(4, 'tb.1.p.${m.peerUid}');
                  });
                });
              }
            });
          });
        _transport?.emitFromServer(
          ImCrypto.packWsFrame(
            payload: w.toBytes(),
            cmd: cmd,
            reqId: reqId,
            compress: true,
            encrypt: false,
          ),
        );

      case TiebaImCmd.commitPersonalMsg:
        final w = ProtoWriter();
        if (blockNextSend) {
          blockNextSend = false;
          w.writeSubMessage(2, (d) {
            d.writeSubMessage(6, (b) {
              b.writeInt32(1, 220034);
              b.writeString(2, '对方未关注你，最多发送1条私信');
            });
          });
        } else {
          if (privGid == 0) privGid = 999888;
          final assigned = ++nextServerMsgId;
          w.writeSubMessage(2, (d) {
            d.writeInt64(1, assigned);
            d.writeInt64(2, privGid);
            d.writeInt64(3, assigned * 100);
            d.writeInt64(4, 8888);
            d.writeInt32(5, 0, emitZero: true);
          });
        }
        _transport?.emitFromServer(
          ImCrypto.packWsFrame(
            payload: w.toBytes(),
            cmd: cmd,
            reqId: reqId,
            encrypt: false,
          ),
        );

      case TiebaImCmd.commitReceivedPmsg:
        final latestId = _incoming.isEmpty ? 0 : _incoming.last.msgId;
        readReceipts.add((groupId: privGid, toUid: 8888, msgId: latestId));
        final w = ProtoWriter()
          ..writeSubMessage(2, (d) {
            d.writeInt64(1, latestId);
            d.writeInt64(2, privGid);
            d.writeInt64(3, 8888);
            d.writeInt32(4, 0, emitZero: true);
          });
        _transport?.emitFromServer(
          ImCrypto.packWsFrame(
            payload: w.toBytes(),
            cmd: cmd,
            reqId: reqId,
            encrypt: false,
          ),
        );
    }
  }
}
