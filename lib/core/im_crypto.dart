import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// 贴吧 IM WebSocket (`im.tieba.baidu.com:8000`) 协议加解密与 9 字节二进制帧封装。
///
/// 零新增外部依赖，纯 Dart 实现以便在 Android / iOS / `flutter test` 环境一致运行：
/// 1. 握手 (`CMD=1001`)：用贴吧内置 RSA-2048 公钥 (PKCS#1 v1.5) 加密客户端生成的 31 字节随机密钥；
/// 2. 后续业务帧：经 `PBKDF2-HMAC-SHA1(iter=5, dkLen=32)` 派生 256-bit 密钥后做 AES-256-ECB + PKCS#7 加解密；
/// 3. 帧头：`1B flag | 4B cmd (BE) | 4B reqId (BE) | payload`。
abstract final class ImCrypto {
  /// 贴吧客户端内置的 WS 握手 RSA-2048 SubjectPublicKeyInfo (DER Base64)。
  static const String tiebaWsPublicKeyBase64 =
      'MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAwQpwBZxXJV/JVRF/uNfy'
      'MSdu7YWwRNLM8+2xbniGp2iIQHOikPpTYQjlQgMi1uvq1kZpJ32rHo3hkwjy2l0l'
      'Fwr3u4Hk2Wk7vnsqYQjAlYlK0TCzjpmiI+OiPOUNVtbWHQiLiVqFtzvpvi4AU7C1'
      'iKGvc/4IS45WjHxeScHhnZZ7njS4S1UgNP/GflRIbzgbBhyZ9kEW5/OO5YfG1fy6'
      'r4KSlDJw4o/mw5XhftyIpL+5ZBVBC6E1EIiP/dd9AbK62VV1PByfPMHMixpxI3GM'
      '2qwcmFsXcCcgvUXJBa9k6zP8dDQ3csCM2QNT+CQAOxthjtp/TFWaD7MzOdsIYb3T'
      'HwIDAQAB';

  /// PBKDF2-HMAC-SHA1 固定盐值（与贴吧客户端 / aiotieba 完全一致）。
  static const List<int> pbkdf2Salt = <int>[
    0xa4,
    0x0b,
    0xc8,
    0x34,
    0xd6,
    0x95,
    0xf3,
    0x13,
  ];

  static const int pbkdf2Iterations = 5;
  static const int aesKeyLength = 32;
  static const int wsSecKeyLength = 31;

  static const int flagBase = 0x08;
  static const int flagCompress = 0x40;
  static const int flagEncrypt = 0x80;

  static ({BigInt modulus, BigInt exponent})? _cachedPublicKey;

  /// 生成 31 字节随机 WS 会话密钥。
  static Uint8List generateWsSecKey([Random? random]) {
    final rng = random ?? Random.secure();
    final out = Uint8List(wsSecKeyLength);
    for (var i = 0; i < out.length; i++) {
      out[i] = rng.nextInt(256);
    }
    return out;
  }

  /// 解析贴吧 RSA-2048 公钥（带内存缓存）。
  static ({BigInt modulus, BigInt exponent}) tiebaPublicKey() {
    return _cachedPublicKey ??= parseRsaPublicKeyFromSpki(
      base64Decode(tiebaWsPublicKeyBase64),
    );
  }

  /// 使用贴吧 RSA-2048 公钥执行 RSAES-PKCS1-v1_5 加密。
  static Uint8List encryptSecretKeyForHandshake(
    Uint8List wsSecKey, {
    Random? random,
  }) {
    final key = tiebaPublicKey();
    return rsaPkcs1v15Encrypt(
      wsSecKey,
      modulus: key.modulus,
      exponent: key.exponent,
      random: random,
    );
  }

  /// 通过 `PBKDF2-HMAC-SHA1` 从 31 字节 `wsSecKey` 派生 32 字节 AES-256 密钥。
  static Uint8List deriveAesKey(List<int> wsSecKey) => pbkdf2HmacSha1(
    password: wsSecKey,
    salt: pbkdf2Salt,
    iterations: pbkdf2Iterations,
    keyLength: aesKeyLength,
  );

  /// 打包 WS 二进制帧（先可选 Gzip 压缩，再可选 AES-256-ECB+PKCS7 加密，前拼 9 字节头）。
  static Uint8List packWsFrame({
    required Uint8List payload,
    required int cmd,
    required int reqId,
    Uint8List? aesKey,
    bool compress = false,
    bool encrypt = true,
  }) {
    var flag = flagBase;
    var body = payload;

    if (compress) {
      flag |= flagCompress;
      body = Uint8List.fromList(gzip.encode(body));
    }
    if (encrypt) {
      if (aesKey == null || aesKey.length != aesKeyLength) {
        throw ArgumentError('encrypt=true 时必须提供 32 字节派生 AES 密钥');
      }
      flag |= flagEncrypt;
      body = aes256EcbEncryptPkcs7(body, aesKey);
    }

    final frame = Uint8List(9 + body.length);
    final bd = ByteData.sublistView(frame);
    frame[0] = flag;
    bd.setUint32(1, cmd, Endian.big);
    bd.setUint32(5, reqId, Endian.big);
    frame.setRange(9, frame.length, body);
    return frame;
  }

  /// 解包 WS 二进制帧（先按 flag 位解密，再按 flag 位解压）。
  static ({int flag, int cmd, int reqId, Uint8List payload}) unpackWsFrame({
    required Uint8List frame,
    Uint8List? aesKey,
  }) {
    if (frame.length < 9) {
      throw FormatException('WS 帧长度不足 9 字节: ${frame.length}');
    }
    final bd = ByteData.sublistView(frame);
    final flag = frame[0];
    final cmd = bd.getUint32(1, Endian.big);
    final reqId = bd.getUint32(5, Endian.big);
    var body = Uint8List.sublistView(frame, 9);

    if ((flag & flagEncrypt) != 0) {
      if (aesKey == null || aesKey.length != aesKeyLength) {
        throw StateError('收到加密 WS 帧但缺少 32 字节 AES 密钥');
      }
      body = aes256EcbDecryptPkcs7(body, aesKey);
    }
    if ((flag & flagCompress) != 0) {
      body = Uint8List.fromList(gzip.decode(body));
    }
    return (flag: flag, cmd: cmd, reqId: reqId, payload: body);
  }

  // ===========================================================================
  // PBKDF2-HMAC-SHA1 (RFC 2898 / RFC 6070)
  // ===========================================================================

  static Uint8List pbkdf2HmacSha1({
    required List<int> password,
    required List<int> salt,
    required int iterations,
    required int keyLength,
  }) {
    if (iterations <= 0 || keyLength <= 0) {
      throw ArgumentError('iterations 和 keyLength 必须为正整数');
    }
    const hLen = 20; // SHA-1 digest size
    final blockCount = (keyLength + hLen - 1) ~/ hLen;
    final hmac = Hmac(sha1, password);
    final out = Uint8List(keyLength);
    var outOffset = 0;

    final saltBlock = Uint8List(salt.length + 4);
    saltBlock.setRange(0, salt.length, salt);
    final blockCounter = ByteData.sublistView(saltBlock, salt.length);

    for (var i = 1; i <= blockCount; i++) {
      blockCounter.setUint32(0, i, Endian.big);
      var u = Uint8List.fromList(hmac.convert(saltBlock).bytes);
      final t = Uint8List.fromList(u);
      for (var j = 1; j < iterations; j++) {
        u = Uint8List.fromList(hmac.convert(u).bytes);
        for (var k = 0; k < hLen; k++) {
          t[k] ^= u[k];
        }
      }
      final take = min(hLen, keyLength - outOffset);
      out.setRange(outOffset, outOffset + take, t);
      outOffset += take;
    }
    return out;
  }

  // ===========================================================================
  // RSA-2048 SPKI DER 解析 + RSAES-PKCS1-v1_5 公钥加密 (RFC 8017 §7.2.1)
  // ===========================================================================

  /// 从 DER SubjectPublicKeyInfo 中提取 RSA `(modulus, exponent)`。
  static ({BigInt modulus, BigInt exponent}) parseRsaPublicKeyFromSpki(
    Uint8List der,
  ) {
    final outer = _DerReader(der);
    final spki = outer.readSequence();
    spki.skipElement(); // AlgorithmIdentifier
    final bitString = spki.readBitString();
    final keySeq = _DerReader(bitString).readSequence();
    final modulus = keySeq.readPositiveBigInt();
    final exponent = keySeq.readPositiveBigInt();
    return (modulus: modulus, exponent: exponent);
  }

  static Uint8List rsaPkcs1v15Encrypt(
    Uint8List message, {
    required BigInt modulus,
    required BigInt exponent,
    Random? random,
  }) {
    final k = (modulus.bitLength + 7) >> 3;
    if (message.length > k - 11) {
      throw ArgumentError('消息过长 (${message.length} > ${k - 11})');
    }
    final rng = random ?? Random.secure();
    final psLen = k - message.length - 3;
    final em = Uint8List(k);
    em[0] = 0x00;
    em[1] = 0x02;
    for (var i = 0; i < psLen; i++) {
      em[2 + i] = 1 + rng.nextInt(255); // 非零随机填充字节
    }
    em[2 + psLen] = 0x00;
    em.setRange(3 + psLen, k, message);

    final m = _bytesToBigInt(em);
    final c = m.modPow(exponent, modulus);
    return _bigIntToFixedBytes(c, k);
  }

  static BigInt _bytesToBigInt(Uint8List bytes) {
    var result = BigInt.zero;
    for (final b in bytes) {
      result = (result << 8) | BigInt.from(b);
    }
    return result;
  }

  static Uint8List _bigIntToFixedBytes(BigInt value, int length) {
    final out = Uint8List(length);
    var v = value;
    for (var i = length - 1; i >= 0; i--) {
      out[i] = (v & BigInt.from(0xff)).toInt();
      v >>= 8;
    }
    return out;
  }

  // ===========================================================================
  // AES-256-ECB + PKCS#7 (FIPS-197)
  // ===========================================================================

  static Uint8List aes256EcbEncryptPkcs7(Uint8List plain, Uint8List key) {
    final padded = _pkcs7Pad(plain, 16);
    final cipher = _Aes256(key);
    final out = Uint8List(padded.length);
    for (var offset = 0; offset < padded.length; offset += 16) {
      cipher.encryptBlock(padded, offset, out, offset);
    }
    return out;
  }

  static Uint8List aes256EcbDecryptPkcs7(Uint8List encrypted, Uint8List key) {
    if (encrypted.isEmpty || encrypted.length % 16 != 0) {
      throw FormatException('AES 密文长度必须是 16 的正整数倍: ${encrypted.length}');
    }
    final cipher = _Aes256(key);
    final plain = Uint8List(encrypted.length);
    for (var offset = 0; offset < encrypted.length; offset += 16) {
      cipher.decryptBlock(encrypted, offset, plain, offset);
    }
    return _pkcs7Unpad(plain, 16);
  }

  /// 单块 AES-256 原始加密（无填充，供 FIPS-197 测试向量验证）。
  static Uint8List aes256EncryptBlockRaw(Uint8List block16, Uint8List key32) {
    if (block16.length != 16) throw ArgumentError('block 必须为 16 字节');
    final out = Uint8List(16);
    _Aes256(key32).encryptBlock(block16, 0, out, 0);
    return out;
  }

  /// 单块 AES-256 原始解密（无填充，供 FIPS-197 测试向量验证）。
  static Uint8List aes256DecryptBlockRaw(Uint8List block16, Uint8List key32) {
    if (block16.length != 16) throw ArgumentError('block 必须为 16 字节');
    final out = Uint8List(16);
    _Aes256(key32).decryptBlock(block16, 0, out, 0);
    return out;
  }

  static Uint8List _pkcs7Pad(Uint8List data, int blockSize) {
    final padLen = blockSize - (data.length % blockSize);
    final out = Uint8List(data.length + padLen);
    out.setRange(0, data.length, data);
    out.fillRange(data.length, out.length, padLen);
    return out;
  }

  static Uint8List _pkcs7Unpad(Uint8List data, int blockSize) {
    if (data.isEmpty || data.length % blockSize != 0) {
      throw const FormatException('PKCS7 数据长度非法');
    }
    final padLen = data[data.length - 1];
    if (padLen < 1 || padLen > blockSize || padLen > data.length) {
      throw FormatException('PKCS7 填充字节非法: $padLen');
    }
    for (var i = data.length - padLen; i < data.length; i++) {
      if (data[i] != padLen) {
        throw const FormatException('PKCS7 填充校验失败');
      }
    }
    return Uint8List.sublistView(data, 0, data.length - padLen);
  }
}

/// 极简 ASN.1 DER 读取器（仅覆盖 RSA SPKI 公钥解析所需的 SEQUENCE / BIT STRING / INTEGER）。
class _DerReader {
  _DerReader(this._bytes, [this._pos = 0, int? end])
      : _end = end ?? _bytes.length;

  final Uint8List _bytes;
  int _pos;
  final int _end;

  ({int tag, int start, int length}) _readTlv() {
    if (_pos >= _end) throw const FormatException('DER 数据截断');
    final tag = _bytes[_pos++];
    if (_pos >= _end) throw const FormatException('DER 长度截断');
    final firstLen = _bytes[_pos++];
    int length;
    if ((firstLen & 0x80) == 0) {
      length = firstLen;
    } else {
      final count = firstLen & 0x7f;
      if (count == 0 || count > 4 || _pos + count > _end) {
        throw const FormatException('DER 长格式长度非法');
      }
      length = 0;
      for (var i = 0; i < count; i++) {
        length = (length << 8) | _bytes[_pos++];
      }
    }
    if (_pos + length > _end) {
      throw const FormatException('DER 值区越界');
    }
    final start = _pos;
    _pos += length;
    return (tag: tag, start: start, length: length);
  }

  void skipElement() => _readTlv();

  _DerReader readSequence() {
    final tlv = _readTlv();
    if (tlv.tag != 0x30) {
      throw FormatException('期望 DER SEQUENCE (0x30), 实际 0x${tlv.tag.toRadixString(16)}');
    }
    return _DerReader(_bytes, tlv.start, tlv.start + tlv.length);
  }

  Uint8List readBitString() {
    final tlv = _readTlv();
    if (tlv.tag != 0x03 || tlv.length < 1) {
      throw FormatException('期望 DER BIT STRING (0x03), 实际 0x${tlv.tag.toRadixString(16)}');
    }
    // 首字节为未使用比特数（RSA SPKI 恒为 0）。
    return Uint8List.sublistView(_bytes, tlv.start + 1, tlv.start + tlv.length);
  }

  BigInt readPositiveBigInt() {
    final tlv = _readTlv();
    if (tlv.tag != 0x02 || tlv.length < 1) {
      throw FormatException('期望 DER INTEGER (0x02), 实际 0x${tlv.tag.toRadixString(16)}');
    }
    var result = BigInt.zero;
    for (var i = tlv.start; i < tlv.start + tlv.length; i++) {
      result = (result << 8) | BigInt.from(_bytes[i]);
    }
    return result;
  }
}

/// 标准 FIPS-197 AES-256 块密码实现（32 字节密钥、14 轮）。
class _Aes256 {
  _Aes256(Uint8List key) {
    if (key.length != 32) {
      throw ArgumentError('AES-256 密钥必须为 32 字节，实际 ${key.length}');
    }
    _expandKey(key);
  }

  static const int _nr = 14;
  final Uint32List _w = Uint32List(4 * (_nr + 1)); // 60 words

  static const List<int> _sbox = <int>[
    0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76,
    0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0, 0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0,
    0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
    0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75,
    0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0, 0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84,
    0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
    0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8,
    0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5, 0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2,
    0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
    0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb,
    0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c, 0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79,
    0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
    0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a,
    0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e, 0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e,
    0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
    0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16,
  ];

  static final Uint8List _invSbox = () {
    final inv = Uint8List(256);
    for (var i = 0; i < 256; i++) {
      inv[_sbox[i]] = i;
    }
    return inv;
  }();

  static const List<int> _rcon = <int>[
    0x00, 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40,
  ];

  static int _subWord(int w) =>
      (_sbox[(w >>> 24) & 0xff] << 24) |
      (_sbox[(w >>> 16) & 0xff] << 16) |
      (_sbox[(w >>> 8) & 0xff] << 8) |
      _sbox[w & 0xff];

  static int _rotWord(int w) => ((w << 8) & 0xffffffff) | ((w >>> 24) & 0xff);

  void _expandKey(Uint8List key) {
    for (var i = 0; i < 8; i++) {
      final j = i * 4;
      _w[i] = (key[j] << 24) | (key[j + 1] << 16) | (key[j + 2] << 8) | key[j + 3];
    }
    for (var i = 8; i < 60; i++) {
      var temp = _w[i - 1];
      if (i % 8 == 0) {
        temp = _subWord(_rotWord(temp)) ^ (_rcon[i ~/ 8] << 24);
      } else if (i % 8 == 4) {
        temp = _subWord(temp);
      }
      _w[i] = (_w[i - 8] ^ temp) & 0xffffffff;
    }
  }

  static int _xtime(int a) => ((a << 1) ^ ((a & 0x80) != 0 ? 0x1b : 0)) & 0xff;

  static int _mul(int a, int b) {
    var p = 0;
    var x = a;
    var y = b;
    for (var i = 0; i < 8; i++) {
      if ((y & 1) != 0) p ^= x;
      x = _xtime(x);
      y >>= 1;
    }
    return p;
  }

  void _addRoundKey(Uint8List s, int round) {
    final base = round * 4;
    for (var c = 0; c < 4; c++) {
      final word = _w[base + c];
      final idx = c * 4;
      s[idx] ^= (word >>> 24) & 0xff;
      s[idx + 1] ^= (word >>> 16) & 0xff;
      s[idx + 2] ^= (word >>> 8) & 0xff;
      s[idx + 3] ^= word & 0xff;
    }
  }

  void encryptBlock(Uint8List input, int inOff, Uint8List output, int outOff) {
    final s = Uint8List(16);
    for (var i = 0; i < 16; i++) {
      s[i] = input[inOff + i];
    }
    _addRoundKey(s, 0);

    for (var round = 1; round <= _nr; round++) {
      // SubBytes
      for (var i = 0; i < 16; i++) {
        s[i] = _sbox[s[i]];
      }
      // ShiftRows (column-major: index = col*4 + row)
      var t = s[1];
      s[1] = s[5];
      s[5] = s[9];
      s[9] = s[13];
      s[13] = t;

      t = s[2];
      s[2] = s[10];
      s[10] = t;
      t = s[6];
      s[6] = s[14];
      s[14] = t;

      t = s[15];
      s[15] = s[11];
      s[11] = s[7];
      s[7] = s[3];
      s[3] = t;

      // MixColumns (skipped in final round)
      if (round < _nr) {
        for (var c = 0; c < 4; c++) {
          final i = c * 4;
          final a0 = s[i];
          final a1 = s[i + 1];
          final a2 = s[i + 2];
          final a3 = s[i + 3];
          final xorAll = a0 ^ a1 ^ a2 ^ a3;
          s[i] = a0 ^ xorAll ^ _xtime(a0 ^ a1);
          s[i + 1] = a1 ^ xorAll ^ _xtime(a1 ^ a2);
          s[i + 2] = a2 ^ xorAll ^ _xtime(a2 ^ a3);
          s[i + 3] = a3 ^ xorAll ^ _xtime(a3 ^ a0);
        }
      }
      _addRoundKey(s, round);
    }

    for (var i = 0; i < 16; i++) {
      output[outOff + i] = s[i];
    }
  }

  void decryptBlock(Uint8List input, int inOff, Uint8List output, int outOff) {
    final s = Uint8List(16);
    for (var i = 0; i < 16; i++) {
      s[i] = input[inOff + i];
    }
    _addRoundKey(s, _nr);

    for (var round = _nr - 1; round >= 0; round--) {
      // InvShiftRows
      var t = s[13];
      s[13] = s[9];
      s[9] = s[5];
      s[5] = s[1];
      s[1] = t;

      t = s[2];
      s[2] = s[10];
      s[10] = t;
      t = s[6];
      s[6] = s[14];
      s[14] = t;

      t = s[3];
      s[3] = s[7];
      s[7] = s[11];
      s[11] = s[15];
      s[15] = t;

      // InvSubBytes
      for (var i = 0; i < 16; i++) {
        s[i] = _invSbox[s[i]];
      }

      _addRoundKey(s, round);

      // InvMixColumns (skipped after round 0)
      if (round > 0) {
        for (var c = 0; c < 4; c++) {
          final i = c * 4;
          final a0 = s[i];
          final a1 = s[i + 1];
          final a2 = s[i + 2];
          final a3 = s[i + 3];
          s[i] = _mul(a0, 0x0e) ^ _mul(a1, 0x0b) ^ _mul(a2, 0x0d) ^ _mul(a3, 0x09);
          s[i + 1] = _mul(a0, 0x09) ^ _mul(a1, 0x0e) ^ _mul(a2, 0x0b) ^ _mul(a3, 0x0d);
          s[i + 2] = _mul(a0, 0x0d) ^ _mul(a1, 0x09) ^ _mul(a2, 0x0e) ^ _mul(a3, 0x0b);
          s[i + 3] = _mul(a0, 0x0b) ^ _mul(a1, 0x0d) ^ _mul(a2, 0x09) ^ _mul(a3, 0x0e);
        }
      }
    }

    for (var i = 0; i < 16; i++) {
      output[outOff + i] = s[i];
    }
  }
}
