import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tieba_frosted/core/device.dart';
import 'package:tieba_frosted/data/api.dart';
import 'package:tieba_frosted/data/cookie_vault.dart';
import 'package:tieba_frosted/data/local_db.dart';
import 'package:tieba_frosted/data/media_saver.dart';
import 'package:tieba_frosted/data/models.dart';
import 'package:tieba_frosted/data/repo.dart';
import 'package:tieba_frosted/data/settings.dart';
import 'package:tieba_frosted/data/store.dart';
import 'package:tieba_frosted/data/tab_cache.dart';
import 'package:tieba_frosted/ui/chrome.dart';
import 'package:tieba_frosted/ui/localizations.dart';
import 'package:tieba_frosted/ui/pages/feed_page.dart';
import 'package:tieba_frosted/ui/pages/settings_habit_page.dart';
import 'package:tieba_frosted/ui/theme.dart';

class _FakeRecRepo extends TiebaRepo {
  _FakeRecRepo({
    required super.api,
    required super.store,
    required super.settings,
    required super.db,
    required super.mediaSaver,
  });

  int recCalls = 0;

  @override
  Future<List<TiebaThread>> getPersonalized({
    int loadType = 1,
    int page = 1,
  }) async {
    recCalls++;
    return [
      TiebaThread(
        id: 2000 + recCalls,
        threadId: 2000 + recCalls,
        title: '最新推荐帖子 #$recCalls',
        forumName: '显卡',
      ),
    ];
  }
}

Future<({FrostedSettings settings, FrostedStore store, _FakeRecRepo repo})>
_makeEnv({Map<String, Object> prefsSeed = const {}}) async {
  SharedPreferences.setMockInitialValues(prefsSeed);
  final prefs = await SharedPreferences.getInstance();
  final settings = FrostedSettings(prefs);
  final db = LocalDb.inMemory();
  final store = FrostedStore(db: db, prefs: prefs, cookies: CookieVault());
  await store.init();
  final api = TiebaApi(
    device: TiebaDevice.ephemeral(),
    credentialProvider: () => (
      bduss: '',
      stoken: '',
      tbs: '',
      uid: '',
      zid: '',
      webCookie: '',
    ),
  );
  final repo = _FakeRecRepo(
    api: api,
    store: store,
    settings: settings,
    db: db,
    mediaSaver: MediaSaver(Dio()),
  );
  return (settings: settings, store: store, repo: repo);
}

Widget _wrapPage({
  required FrostedSettings settings,
  required FrostedStore store,
  required TiebaRepo repo,
  required ChromeController chrome,
  required Widget child,
}) => MultiProvider(
  providers: [
    ChangeNotifierProvider<FrostedSettings>.value(value: settings),
    ChangeNotifierProvider<FrostedStore>.value(value: store),
    ChangeNotifierProvider<ChromeController>.value(value: chrome),
    Provider<TiebaRepo>.value(value: repo),
  ],
  child: PrismApp(
    theme: frostedTheme(
      brightness: Brightness.light,
      accentArgb: defaultAccent.toARGB32(),
    ),
    localizationsDelegates: FrostedUiLocalizations.delegates,
    supportedLocales: const [Locale('zh', 'CN')],
    locale: const Locale('zh', 'CN'),
    builder: (context, inner) => ViewScope(
      size: const Size(400, 900),
      isMobile: true,
      child: BottomInsetScope(
        inset: 0,
        child: inner ?? const SizedBox.shrink(),
      ),
    ),
    home: child,
  ),
);

void main() {
  group('FeedAutoRefresh 阈值与持久化', () {
    test('isStale 按关闭 / 每次 / 分钟阈值与旧快照准确判定', () {
      const now = 1_764_000_000_000;
      const thirtyMinAgo = now - 30 * 60 * 1000;
      const tenMinAgo = now - 10 * 60 * 1000;

      expect(
        FeedAutoRefresh.off.isStale(lastUpdatedMs: 0, nowMs: now),
        isFalse,
      );
      expect(
        FeedAutoRefresh.always.isStale(lastUpdatedMs: now, nowMs: now),
        isTrue,
      );
      expect(
        FeedAutoRefresh.thirtyMinutes.isStale(
          lastUpdatedMs: thirtyMinAgo,
          nowMs: now,
        ),
        isTrue,
      );
      expect(
        FeedAutoRefresh.thirtyMinutes.isStale(
          lastUpdatedMs: tenMinAgo,
          nowMs: now,
        ),
        isFalse,
      );
      expect(
        FeedAutoRefresh.oneHour.isStale(lastUpdatedMs: 0, nowMs: now),
        isTrue,
      );
    });

    test('配置写入 SharedPreferences 后可读回', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final settings = FrostedSettings(prefs);
      expect(settings.feedAutoRefresh, FeedAutoRefresh.off);

      await settings.setFeedAutoRefresh(FeedAutoRefresh.threeHours);
      expect(prefs.getInt('feed_auto_refresh_minutes'), 180);
      expect(
        FrostedSettings(prefs).feedAutoRefresh,
        FeedAutoRefresh.threeHours,
      );
    });
  });

  group('FeedPage 推荐页自动刷新', () {
    setUp(() {
      TabSnapshotCache.instance.configureForTesting(() async => null);
    });

    tearDown(() {
      TabSnapshotCache.instance.configureForTesting(null);
    });

    testWidgets('默认关闭时即使快照很久也不自动刷新', (tester) async {
      final env = await _makeEnv();
      final oldMs = DateTime.now()
          .subtract(const Duration(hours: 24))
          .millisecondsSinceEpoch;
      await TabSnapshotCache.instance.saveFeedRec(
        'guest',
        const [
          TiebaThread(id: 100, threadId: 100, title: '昨天早上8点的旧帖', forumName: '显卡'),
        ],
        savedAtMs: oldMs,
      );
      final chrome = ChromeController();
      addTearDown(chrome.dispose);

      await tester.binding.setSurfaceSize(const Size(400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        _wrapPage(
          settings: env.settings,
          store: env.store,
          repo: env.repo,
          chrome: chrome,
          child: const FeedPage(),
        ),
      );
      await tester.pumpAndSettle();

      expect(env.repo.recCalls, 0);
      expect(find.text('昨天早上8点的旧帖'), findsOneWidget);
    });

    testWidgets('开启「超过 1 小时」后，冷启动遇到过期快照会自动拉取新帖，后台切回也能触发', (
      tester,
    ) async {
      final env = await _makeEnv(
        prefsSeed: {'feed_auto_refresh_minutes': FeedAutoRefresh.oneHour.minutes},
      );
      final oldMs = DateTime.now()
          .subtract(const Duration(hours: 2))
          .millisecondsSinceEpoch;
      await TabSnapshotCache.instance.saveFeedRec(
        'guest',
        const [
          TiebaThread(id: 100, threadId: 100, title: '昨天早上8点的旧帖', forumName: '显卡'),
        ],
        savedAtMs: oldMs,
      );
      final chrome = ChromeController();
      addTearDown(chrome.dispose);

      await tester.binding.setSurfaceSize(const Size(400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        _wrapPage(
          settings: env.settings,
          store: env.store,
          repo: env.repo,
          chrome: chrome,
          child: const FeedPage(),
        ),
      );
      await tester.pumpAndSettle();

      // 冷启动发现快照已超过 1 小时 -> 自动刷新拿到新帖 #1。
      expect(env.repo.recCalls, 1);
      expect(find.text('最新推荐帖子 #1'), findsOneWidget);

      // 切到「每次打开都刷新」并模拟退到后台再回到前台 -> 自动刷新拿到新帖 #2。
      await env.settings.setFeedAutoRefresh(FeedAutoRefresh.always);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(env.repo.recCalls, 2);
      expect(find.text('最新推荐帖子 #2'), findsOneWidget);
    });
  });

  testWidgets('使用习惯设置页可选择「推荐页自动刷新」阈值', (tester) async {
    final env = await _makeEnv();
    final chrome = ChromeController();
    addTearDown(chrome.dispose);

    await tester.binding.setSurfaceSize(const Size(400, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      _wrapPage(
        settings: env.settings,
        store: env.store,
        repo: env.repo,
        chrome: chrome,
        child: const SettingsHabitPage(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('推荐页自动刷新'), findsOneWidget);
    await tester.tap(find.text('推荐页自动刷新'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('超过 1 小时'));
    await tester.pumpAndSettle();

    expect(env.settings.feedAutoRefresh, FeedAutoRefresh.oneHour);
    expect(find.text('超过 1 小时后重新打开时自动刷新'), findsOneWidget);
  });
}
