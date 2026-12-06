import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tieba_frosted/core/device.dart';
import 'package:tieba_frosted/core/html_text.dart';
import 'package:tieba_frosted/data/api.dart';
import 'package:tieba_frosted/data/cookie_vault.dart';
import 'package:tieba_frosted/data/local_db.dart';
import 'package:tieba_frosted/data/media_saver.dart';
import 'package:tieba_frosted/data/models.dart';
import 'package:tieba_frosted/data/repo.dart';
import 'package:tieba_frosted/data/settings.dart';
import 'package:tieba_frosted/data/store.dart';
import 'package:tieba_frosted/ui/localizations.dart';
import 'package:tieba_frosted/ui/pages/thread_page.dart';
import 'package:tieba_frosted/ui/theme.dart';

class _FakeThreadRepo extends TiebaRepo {
  _FakeThreadRepo({
    required super.api,
    required super.store,
    required super.settings,
    required super.db,
    required super.mediaSaver,
  });

  final List<int> requestedSortTypes = [];

  @override
  Future<ThreadPageResult> getThreadPage({
    required int threadId,
    int page = 1,
    int postId = 0,
    bool seeLz = false,
    int sortType = 0,
    bool back = false,
    int forumId = 0,
    int lastPid = 0,
    bool mark = false,
    int jumpFloorNum = 0,
  }) async {
    requestedSortTypes.add(sortType);
    final longBody = List.generate(
      45,
      (i) => '主楼长文第 ${i + 1} 行，用于把评论区推到首屏以下。',
    ).join('\n');
    final firstFloor = TiebaPost(
      id: 1,
      floor: 1,
      time: 1764000000,
      authorId: 100,
      author: const TiebaUser(id: 100, name: 'lz', nameShow: '楼主'),
      content: [RichTextNode(longBody)],
    );
    final label = switch (sortType) {
      1 => '倒序回复',
      2 => '热门回复',
      _ => '正序回复',
    };
    final replies = [
      for (var i = 0; i < 16; i++)
        TiebaPost(
          id: sortType * 1000 + i + 2,
          floor: i + 2,
          time: 1764000000 + i * 60,
          authorId: 200 + i,
          author: TiebaUser(id: 200 + i, name: 'u$i', nameShow: '吧友$i'),
          content: [RichTextNode('$label #${i + 1}')],
        ),
    ];
    return ThreadPageResult(
      thread: const TiebaThread(
        id: 888,
        threadId: 888,
        title: '测试帖子标题',
        forumId: 1,
        forumName: '测试',
        replyNum: 16,
      ),
      forum: const TiebaForum(id: 1, name: '测试'),
      page: const TiebaPageInfo(currentPage: 1, totalPage: 1, hasMore: false),
      firstFloorPost: firstFloor,
      posts: [firstFloor, ...replies],
      sortType: sortType,
    );
  }
}

void main() {
  testWidgets('排序控件常驻底栏，切换后定位到评论顶部而非帖子顶部', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = FrostedSettings(prefs);
    final db = LocalDb.inMemory();
    final store = FrostedStore(db: db, prefs: prefs, cookies: CookieVault());
    await store.init();
    final api = TiebaApi(
      device: TiebaDevice.ephemeral(),
      credentialProvider: () =>
          (bduss: '', stoken: '', tbs: '', uid: '', zid: '', webCookie: ''),
    );
    final repo = _FakeThreadRepo(
      api: api,
      store: store,
      settings: settings,
      db: db,
      mediaSaver: MediaSaver(Dio()),
    );

    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<FrostedSettings>.value(value: settings),
          ChangeNotifierProvider<FrostedStore>.value(value: store),
          Provider<TiebaRepo>.value(value: repo),
        ],
        child: PrismApp(
          theme: frostedTheme(
            brightness: Brightness.light,
            accentArgb: defaultAccent.toARGB32(),
          ),
          // 排序改成弹出式之后，弹出菜单要读 UiLocalizations，
          // 少了这组 delegate 会在打开菜单时断言失败（真机上是有的）。
          localizationsDelegates: FrostedUiLocalizations.delegates,
          supportedLocales: const [Locale('zh', 'CN')],
          locale: const Locale('zh', 'CN'),
          builder: (context, child) => ViewScope(
            size: const Size(400, 800),
            isMobile: true,
            child: child ?? const SizedBox.shrink(),
          ),
          home: const ThreadPage(threadId: 888, forumName: '测试'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final scrollView = find.byType(CustomScrollView);
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: scrollView, matching: find.byType(Scrollable)),
    );
    // 还没滚动时排序入口就已经在底栏里（不再需要滚出来）。
    expect(scrollable.position.pixels, 0);
    // 窄屏是弹出式：按钮上只显示当前排序，其它选项点开才有。
    expect(find.text('正序'), findsOneWidget);
    expect(find.text('倒序'), findsNothing);
    expect(find.text('热门'), findsNothing);
    // 也不再出现「1 / 1」翻页胶囊。
    expect(find.text('1 / 1'), findsNothing);

    // 点开排序菜单，选「倒序」：主楼很长，必须滚到评论区顶部而不是留在顶部。
    await tester.tap(find.text('正序'));
    await tester.pumpAndSettle();
    expect(find.text('倒序'), findsOneWidget);
    await tester.tap(find.text('倒序'));
    await tester.pumpAndSettle();

    expect(repo.requestedSortTypes, [0, 1]);
    expect(find.text('倒序回复 #1'), findsOneWidget);
    expect(
      scrollable.position.pixels,
      greaterThan(300),
      reason: '切换排序后应停在评论区顶部，不能回到主楼顶部',
    );

    // 底栏贴底：排序入口在屏幕下半部分。
    final sortTop = tester.getTopLeft(find.text('倒序')).dy;
    expect(sortTop, greaterThan(600), reason: '排序入口应在底栏里');

    // 继续换成「热门」，同样停在评论区顶部。
    await tester.tap(find.text('倒序'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('热门'));
    await tester.pumpAndSettle();
    expect(repo.requestedSortTypes, [0, 1, 2]);
    expect(find.text('热门回复 #1'), findsOneWidget);
    expect(scrollable.position.pixels, greaterThan(300));
  });

  testWidgets('底栏在滚动时不会藏起来', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = FrostedSettings(prefs);
    final db = LocalDb.inMemory();
    final store = FrostedStore(db: db, prefs: prefs, cookies: CookieVault());
    await store.init();
    final api = TiebaApi(
      device: TiebaDevice.ephemeral(),
      credentialProvider: () =>
          (bduss: '', stoken: '', tbs: '', uid: '', zid: '', webCookie: ''),
    );
    final repo = _FakeThreadRepo(
      api: api,
      store: store,
      settings: settings,
      db: db,
      mediaSaver: MediaSaver(Dio()),
    );

    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<FrostedSettings>.value(value: settings),
          ChangeNotifierProvider<FrostedStore>.value(value: store),
          Provider<TiebaRepo>.value(value: repo),
        ],
        child: PrismApp(
          theme: frostedTheme(
            brightness: Brightness.light,
            accentArgb: defaultAccent.toARGB32(),
          ),
          // 排序改成弹出式之后，弹出菜单要读 UiLocalizations，
          // 少了这组 delegate 会在打开菜单时断言失败（真机上是有的）。
          localizationsDelegates: FrostedUiLocalizations.delegates,
          supportedLocales: const [Locale('zh', 'CN')],
          locale: const Locale('zh', 'CN'),
          builder: (context, child) => ViewScope(
            size: const Size(400, 800),
            isMobile: true,
            child: child ?? const SizedBox.shrink(),
          ),
          home: const ThreadPage(threadId: 888, forumName: '测试'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 窄屏（400dp）底栏：回复收成「发言」按钮，不再有整条回复框。
    expect(find.text('发言'), findsOneWidget);
    expect(find.text('说点什么...'), findsNothing);
    final replyBarY = tester.getTopLeft(find.text('发言')).dy;

    // 向下滚一大段，顶栏会收起，底栏必须留在原地。
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
    await tester.pumpAndSettle();

    expect(
      tester.getTopLeft(find.text('发言')).dy,
      closeTo(replyBarY, 0.5),
      reason: '滚动时底栏不该跟着滑走',
    );
  });

  testWidgets('窄屏底栏也是一行：回复收成「发言」按钮', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = FrostedSettings(prefs);
    final db = LocalDb.inMemory();
    final store = FrostedStore(db: db, prefs: prefs, cookies: CookieVault());
    await store.init();
    final api = TiebaApi(
      device: TiebaDevice.ephemeral(),
      credentialProvider: () =>
          (bduss: '', stoken: '', tbs: '', uid: '', zid: '', webCookie: ''),
    );
    final repo = _FakeThreadRepo(
      api: api,
      store: store,
      settings: settings,
      db: db,
      mediaSaver: MediaSaver(Dio()),
    );

    // 窄屏：手机竖屏宽度。
    const viewport = Size(360, 780);
    await tester.binding.setSurfaceSize(viewport);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<FrostedSettings>.value(value: settings),
          ChangeNotifierProvider<FrostedStore>.value(value: store),
          Provider<TiebaRepo>.value(value: repo),
        ],
        child: PrismApp(
          theme: frostedTheme(
            brightness: Brightness.light,
            accentArgb: defaultAccent.toARGB32(),
          ),
          // 排序改成弹出式之后，弹出菜单要读 UiLocalizations，
          // 少了这组 delegate 会在打开菜单时断言失败（真机上是有的）。
          localizationsDelegates: FrostedUiLocalizations.delegates,
          supportedLocales: const [Locale('zh', 'CN')],
          locale: const Locale('zh', 'CN'),
          builder: (context, child) => ViewScope(
            size: viewport,
            isMobile: true,
            child: child ?? const SizedBox.shrink(),
          ),
          home: const ThreadPage(threadId: 888, forumName: '测试'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 是一行而不是两行：'发言' 与排序控件的纵向中心基本一致
    // （拆成两行时回复框会落到排序下面一整行）。
    final speak = tester.getRect(find.text('发言'));
    final sortSeg = tester.getRect(find.text('正序'));
    expect(speak.center.dy, closeTo(sortSeg.center.dy, 6));

    // 「发言」在底栏里、贴着底部，且不比排序控件更靠左下。
    expect(viewport.height - speak.bottom, lessThan(40));
    expect(speak.left, greaterThan(sortSeg.right - 1));
    expect(find.text('说点什么...'), findsNothing);

    // 整行没有溢出（宽度 360 塞得下动作 + 排序 + 发言）。
    expect(tester.takeException(), isNull);
  });

  testWidgets('底栏只有一条的高度，并且贴着屏幕底部', (tester) async {
    // 曾经的 bug：底栏里的 Center 在松高度约束下撑满整页，
    // 毛玻璃把正文整篇糊住，而且看起来没沉底。
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = FrostedSettings(prefs);
    final db = LocalDb.inMemory();
    final store = FrostedStore(db: db, prefs: prefs, cookies: CookieVault());
    await store.init();
    final api = TiebaApi(
      device: TiebaDevice.ephemeral(),
      credentialProvider: () =>
          (bduss: '', stoken: '', tbs: '', uid: '', zid: '', webCookie: ''),
    );
    final repo = _FakeThreadRepo(
      api: api,
      store: store,
      settings: settings,
      db: db,
      mediaSaver: MediaSaver(Dio()),
    );

    // 用平板宽度走「一行」分支——出问题的正是这条路径。
    const viewport = Size(1000, 800);
    await tester.binding.setSurfaceSize(viewport);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<FrostedSettings>.value(value: settings),
          ChangeNotifierProvider<FrostedStore>.value(value: store),
          Provider<TiebaRepo>.value(value: repo),
        ],
        child: PrismApp(
          theme: frostedTheme(
            brightness: Brightness.light,
            accentArgb: defaultAccent.toARGB32(),
          ),
          // 排序改成弹出式之后，弹出菜单要读 UiLocalizations，
          // 少了这组 delegate 会在打开菜单时断言失败（真机上是有的）。
          localizationsDelegates: FrostedUiLocalizations.delegates,
          supportedLocales: const [Locale('zh', 'CN')],
          locale: const Locale('zh', 'CN'),
          builder: (context, child) => ViewScope(
            size: viewport,
            isMobile: true,
            child: child ?? const SizedBox.shrink(),
          ),
          home: const ThreadPage(threadId: 888, forumName: '测试'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 回复入口只占一条：高度不超过两行文字那种量级。
    final barRect = tester.getRect(find.text('说点什么...'));
    expect(barRect.height, lessThan(40), reason: '回复框不该被撑高');

    // 而且沉在屏幕底部附近（底边留白就是安全区 + 8）。
    final bottomGap = viewport.height - barRect.bottom;
    expect(bottomGap, lessThan(40), reason: '底栏该贴着底部');

    // 正文没有被一堵满屏毛玻璃盖住：排序控件也在底部那一带。
    final sortRect = tester.getRect(find.text('正序'));
    expect(sortRect.top, greaterThan(viewport.height - 120));

    // 宽屏走的是分段控件：三个选项直接摆在底栏上，不用点开。
    expect(find.text('倒序'), findsOneWidget);
    expect(find.text('热门'), findsOneWidget);
    expect(find.byType(PopupMenuCard), findsNothing);
  });
}
