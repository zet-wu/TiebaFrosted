import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tieba_frosted/app.dart';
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
import 'package:tieba_frosted/data/repo.dart';
import 'package:tieba_frosted/data/settings.dart';
import 'package:tieba_frosted/data/store.dart';
import 'package:tieba_frosted/data/tab_cache.dart';
import 'package:tieba_frosted/data/updater.dart';
import 'package:tieba_frosted/ui/localizations.dart';
import 'package:tieba_frosted/ui/pages/chat_page.dart';
import 'package:tieba_frosted/ui/pages/user_profile_page.dart';
import 'package:tieba_frosted/ui/pages/web_page.dart';
import 'package:tieba_frosted/ui/routes.dart';
import 'package:tieba_frosted/ui/theme.dart';

const _size = Size(412, 915);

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

class _StubTransport implements ImWebSocketTransport {
  _StubTransport(this._onSend);

  final void Function(Uint8List frame, void Function(Uint8List) reply) _onSend;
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
    if (_closed) return;
    scheduleMicrotask(() {
      if (_closed) return;
      _onSend(frame, (reply) {
        if (!_closed && !_controller.isClosed) _controller.add(reply);
      });
    });
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _controller.close();
    if (!_done.isCompleted) _done.complete();
  }
}

ImWebSocketConnector _stubConnector({int nextMsgId = 9001}) {
  var seq = nextMsgId;
  return (uri, headers, pingInterval) async => _StubTransport((raw, reply) {
    final bd = ByteData.sublistView(raw);
    final cmd = bd.getUint32(1, Endian.big);
    final reqId = bd.getUint32(5, Endian.big);
    if (cmd == TiebaImCmd.updateClientInfo) {
      final w = ProtoWriter()
        ..writeSubMessage(2, (d) {
          d.writeSubMessage(1, (g) {
            g.writeInt64(1, 555666);
            g.writeInt32(20, TiebaImGroupType.privateMsg);
            g.writeInt64(21, 0, emitZero: true);
          });
          d.writeSubMessage(2, (u) {
            u.writeInt64(1, 1001);
            u.writeString(2, 'me');
            u.writeString(4, 'tb.1.me');
          });
          d.writeInt64(6, 1001);
        });
      reply(
        ImCrypto.packWsFrame(
          payload: w.toBytes(),
          cmd: cmd,
          reqId: reqId,
          encrypt: false,
        ),
      );
    } else if (cmd == TiebaImCmd.getGroupMsg) {
      final w = ProtoWriter()..writeSubMessage(2, (_) {});
      reply(
        ImCrypto.packWsFrame(
          payload: w.toBytes(),
          cmd: cmd,
          reqId: reqId,
          encrypt: false,
        ),
      );
    } else if (cmd == TiebaImCmd.commitPersonalMsg) {
      final id = seq++;
      final w = ProtoWriter()
        ..writeSubMessage(2, (d) {
          d.writeInt64(1, id);
          d.writeInt64(2, 555666);
          d.writeInt64(3, id * 100);
          d.writeInt64(4, 42);
          d.writeInt32(5, 0, emitZero: true);
        });
      reply(
        ImCrypto.packWsFrame(
          payload: w.toBytes(),
          cmd: cmd,
          reqId: reqId,
          encrypt: false,
        ),
      );
    }
  });
}

Widget _prism(FrostedSettings settings, Widget home) {
  return MediaQuery(
    data: const MediaQueryData(
      size: _size,
      padding: EdgeInsets.only(top: 44, bottom: 24),
      viewPadding: EdgeInsets.only(top: 44, bottom: 24),
    ),
    child: PrismApp(
      theme: frostedTheme(
        brightness: Brightness.dark,
        accentArgb: defaultAccent.toARGB32(),
        style: settings.colorStyle,
      ),
      liquidGlass: null,
      localizationsDelegates: FrostedUiLocalizations.delegates,
      supportedLocales: const [Locale('zh', 'CN')],
      locale: const Locale('zh', 'CN'),
      builder: (context, inner) => ViewScope(
        size: _size,
        isMobile: true,
        child: BottomInsetScope(
          inset: NavigationDock.insetOf(context),
          child: inner ?? const SizedBox.shrink(),
        ),
      ),
      home: home,
    ),
  );
}

Future<Widget> _buildProfileHost({
  int uid = 42,
  String name = '吧友甲',
  String? activeUid,
}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final settings = FrostedSettings(prefs);
  final db = LocalDb.inMemory();
  final cookies = CookieVault();
  final store = FrostedStore(db: db, prefs: prefs, cookies: cookies);
  await store.init();
  if (activeUid != null) {
    await db.upsertAccount(
      AccountRecord(
        uid: activeUid,
        name: '本人',
        bduss: 'bduss-for-test',
        stoken: 'stoken-for-test',
        tbs: 'tbs-for-test',
        updatedAt: 1,
      ),
    );
    await store.init();
  }
  final device = TiebaDevice.ephemeral();
  final dio = Dio()..httpClientAdapter = _EmptyAdapter();
  final api = TiebaApi(
    device: device,
    dio: dio,
    credentialProvider: () => (
      bduss: store.bduss,
      stoken: store.stoken,
      tbs: store.tbs,
      uid: store.activeUid ?? '',
      zid: '',
      webCookie: '',
    ),
  );
  final repo = TiebaRepo(
    api: api,
    store: store,
    settings: settings,
    db: db,
    mediaSaver: MediaSaver(api.rawDio),
  );
  final im = ImCenter(
    repo: repo,
    store: store,
    db: db,
    device: device,
    wsConnector: _stubConnector(),
    enableProfileEnrichment: false,
    autoConnect: false,
  );
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<FrostedSettings>.value(value: settings),
      ChangeNotifierProvider<FrostedStore>.value(value: store),
      ChangeNotifierProvider<ImCenter>.value(value: im),
      Provider<LocalDb>.value(value: db),
      Provider<TiebaRepo>.value(value: repo),
    ],
    child: _prism(
      settings,
      UserProfilePage(uid: uid, initialName: name),
    ),
  );
}

void main() {
  group('网页版私信兜底地址', () {
    test('不带 uid 时落在私信中心', () {
      expect(
        privateMessageUrl(),
        'https://tieba.baidu.com/im/pcmsg',
      );
    });

    test('带 uid 时拼上 uid 参数，网页端认它就直接进会话', () {
      expect(
        privateMessageUrl(uid: 42),
        'https://tieba.baidu.com/im/pcmsg?uid=42',
      );
      expect(privateMessageUrl(uid: 0), privateMessageUrl());
    });
  });

  testWidgets('他人主页有「私信」按钮，未登录时先引导登录而不是直接开页', (tester) async {
    tester.view.physicalSize = _size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await _buildProfileHost());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('私信'), findsOneWidget);

    await tester.tap(find.text('私信'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('私信需要贴吧账号登录后才能收发'), findsOneWidget);
    expect(find.byType(WebPage), findsNothing);
    expect(find.byType(ChatPage), findsNothing);
  });

  testWidgets('已登录点击他人主页「私信」直进本地 ChatPage 并可发消息（不走 WebPage）', (tester) async {
    tester.view.physicalSize = _size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await _buildProfileHost(uid: 42, name: '吧友甲', activeUid: '1001'),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    await tester.tap(find.text('私信'));
    await tester.pumpAndSettle();

    expect(find.byType(ChatPage), findsOneWidget);
    expect(find.byType(WebPage), findsNothing, reason: '本地私信不再打开网页版');
    expect(find.text('吧友甲'), findsWidgets);

    await tester.enterText(find.byKey(const ValueKey('chat-input')), '本地私信测试');
    await tester.tap(find.byKey(const ValueKey('chat-send')));
    await tester.pumpAndSettle();

    // 默认开启「发私信风险提示」：先弹提示，点「取消」保留输入框内容不发送
    expect(find.text('建议使用官方途径发私信'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('本地私信测试'), findsOneWidget, reason: '取消后输入框文字应保留');

    // 再点发送并选「继续发私信」才真正送出并渲染气泡
    await tester.tap(find.byKey(const ValueKey('chat-send')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('继续发私信'));
    await tester.pumpAndSettle();

    expect(find.text('本地私信测试'), findsOneWidget);
  });

  testWidgets('自己的主页不显示「私信」', (tester) async {
    tester.view.physicalSize = _size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await _buildProfileHost(uid: 42, name: '本人', activeUid: '42'),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('私信'), findsNothing);
  });

  testWidgets('平板双栏下消息页第三段「私信」点会话在右栏打开 ChatPage', (tester) async {
    TabSnapshotCache.instance.configureForTesting(() async => null);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = FrostedSettings(prefs);
    final db = LocalDb.inMemory();
    await db.upsertAccount(
      const AccountRecord(
        uid: '1001',
        name: 'alice',
        nameShow: '测试本人',
        bduss: 'BDUSS_TEST',
        stoken: 'ST_TEST',
        tbs: 'TBS_TEST',
      ),
    );
    await db.upsertImConversation(
      const ImConversationRecord(
        accountUid: '1001',
        peerUid: 42,
        peerName: 'bob',
        peerNameShow: '吧友乙',
        lastContent: '平板双栏测试消息',
        lastTime: 1700000000,
        unreadCount: 2,
      ),
    );
    await db.insertImMessage(
      const ImMessageRecord(
        accountUid: '1001',
        peerUid: 42,
        serverMsgId: 8001,
        isMine: false,
        msgType: 99,
        content: '{"unsupported":"sample"}',
        createTime: 1700000000,
      ),
    );
    await db.insertImMessage(
      const ImMessageRecord(
        accountUid: '1001',
        peerUid: 42,
        serverMsgId: 8002,
        isMine: false,
        msgType: TiebaImMsgType.image,
        content:
            '[{"bsize":"480,640","big_src":"https://tiebapic.baidu.com/forum/big.jpg","type":"3","src":"https://tiebapic.baidu.com/forum/small.jpg","picId":123,"big_size":"675,900"}]',
        createTime: 1700000010,
      ),
    );
    final store = FrostedStore(db: db, prefs: prefs, cookies: CookieVault());
    await store.init();
    final dio = Dio()..httpClientAdapter = _EmptyAdapter();
    final api = TiebaApi(
      device: TiebaDevice.ephemeral(),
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
    final mediaSaver = MediaSaver(dio);

    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      TiebaFrostedApp(
        settings: settings,
        store: store,
        db: db,
        mediaSaver: mediaSaver,
        repo: TiebaRepo(
          api: api,
          store: store,
          settings: settings,
          db: db,
          mediaSaver: mediaSaver,
        ),
        updater: FrostedUpdater(prefs),
        autoConnectIm: false,
        imWsConnector: _stubConnector(),
      ),
    );
    await tester.pumpAndSettle();

    // 切到「消息」一级页签（平板侧栏默认收起成图标态，第 3 项位于 top + 160）
    final rail = tester.getRect(find.byType(NavigationSidebar));
    await tester.tapAt(Offset(rail.left + rail.width / 2, rail.top + 160));
    await tester.pumpAndSettle();

    // 切到顶部分段胶囊第三段「私信 2」
    await tester.tap(find.text('私信 2'));
    await tester.pumpAndSettle();

    expect(find.text('吧友乙'), findsOneWidget);
    expect(find.text('平板双栏测试消息'), findsOneWidget);

    // 点击会话：宽屏在右栏打开 ChatPage，且左栏会话列表仍可见，非文本消息降级展示
    await tester.tap(find.text('吧友乙'));
    await tester.pumpAndSettle();

    expect(find.byType(ChatPage), findsOneWidget);
    expect(find.text('平板双栏测试消息'), findsOneWidget, reason: '双栏模式下左栏列表保持可见');
    expect(find.byKey(const ValueKey('chat-pick-image')), findsOneWidget);
    expect(find.text('[不支持的私信类型 #99]'), findsOneWidget);
    expect(find.text('点此在网页版查看详情 →'), findsOneWidget);
  });
}
