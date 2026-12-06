import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tieba_frosted/core/device.dart';
import 'package:tieba_frosted/data/api.dart';
import 'package:tieba_frosted/data/auto_sign_scheduler.dart';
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
import 'package:tieba_frosted/ui/pages/home_page.dart';
import 'package:tieba_frosted/ui/pages/settings_oksign_page.dart';
import 'package:tieba_frosted/ui/theme.dart';

class _StubRepo extends TiebaRepo {
  _StubRepo({
    required super.api,
    required super.store,
    required super.settings,
    required super.db,
    required super.mediaSaver,
    this.forums = const [],
  });

  final List<FollowedForum> forums;

  @override
  Future<List<FollowedForum>> getFollowedForums({bool applyPins = true}) async =>
      sortFollowedForums(forums, applyPins ? store.topForums : const {});
}

Future<({FrostedSettings settings, FrostedStore store, _StubRepo repo})>
_makeEnv({
  Map<String, Object> prefsSeed = const {},
  List<FollowedForum> forums = const [],
}) async {
  SharedPreferences.setMockInitialValues(prefsSeed);
  final prefs = await SharedPreferences.getInstance();
  final settings = FrostedSettings(prefs);
  final db = LocalDb.inMemory();
  await db.upsertAccount(
    const AccountRecord(
      uid: '42',
      name: 'tester',
      bduss: 'BDUSS_OK',
      stoken: 'STOKEN_OK',
      tbs: 'tbs_ok',
    ),
  );
  final store = FrostedStore(db: db, prefs: prefs, cookies: CookieVault());
  await store.init();
  final api = TiebaApi(
    device: TiebaDevice.ephemeral(),
    credentialProvider: () => (
      bduss: store.bduss,
      stoken: store.stoken,
      tbs: store.tbs,
      uid: store.uid,
      zid: '',
      webCookie: '',
    ),
  );
  final repo = _StubRepo(
    api: api,
    store: store,
    settings: settings,
    db: db,
    mediaSaver: MediaSaver(Dio()),
    forums: forums,
  );
  return (settings: settings, store: store, repo: repo);
}

void main() {
  group('AutoSignScheduler 定时自动签到', () {
    test('到点判定与次日时间计算准确，且每日去重', () {
      final before = DateTime(2026, 12, 5, 8, 59);
      final exact = DateTime(2026, 12, 5, 9, 0);
      final after = DateTime(2026, 12, 5, 10, 30);

      expect(
        nextAutoSignDateTime(before, 9, 0),
        DateTime(2026, 12, 5, 9, 0),
      );
      expect(
        nextAutoSignDateTime(exact, 9, 0),
        DateTime(2026, 12, 6, 9, 0),
      );

      expect(
        isAutoSignDueToday(
          before,
          enabled: true,
          hour: 9,
          minute: 0,
          lastDate: '',
        ),
        isFalse,
      );
      expect(
        isAutoSignDueToday(
          exact,
          enabled: true,
          hour: 9,
          minute: 0,
          lastDate: '',
        ),
        isTrue,
      );
      expect(
        isAutoSignDueToday(
          after,
          enabled: true,
          hour: 9,
          minute: 0,
          lastDate: '2026-12-05',
        ),
        isFalse,
      );
      expect(
        isAutoSignDueToday(
          after,
          enabled: false,
          hour: 9,
          minute: 0,
          lastDate: '',
        ),
        isFalse,
      );
    });

    test('开启且已到点时自动补签一次、记录结果、同步原生计划且不重复签', () async {
      final env = await _makeEnv(
        prefsSeed: {
          'auto_sign': true,
          'auto_sign_hour': 9,
          'auto_sign_minute': 0,
        },
      );
      var runs = 0;
      final synced = <({bool enabled, int hour, int minute})>[];
      final completed = <String>[];

      final scheduler = AutoSignScheduler(
        repo: env.repo,
        settings: env.settings,
        store: env.store,
        notify: false,
        clock: () => DateTime(2026, 12, 5, 9, 15),
        signRunner: () async {
          runs++;
          return (total: 12, signed: 10, skipped: 2, failed: 0);
        },
        nativeSync: ({required enabled, required hour, required minute}) async {
          synced.add((enabled: enabled, hour: hour, minute: minute));
          return true;
        },
        onCompleted: completed.add,
      );
      addTearDown(scheduler.dispose);

      scheduler.bootstrap();
      await Future<void>.delayed(Duration.zero);

      expect(runs, 1);
      expect(env.settings.autoSignLastDate, '2026-12-05');
      expect(env.settings.autoSignLastSummary, contains('成功 10'));
      expect(completed, hasLength(1));
      expect(synced.last, (enabled: true, hour: 9, minute: 0));

      // 同一天再次回到前台不会重复签到。
      await scheduler.onResume();
      expect(runs, 1);

      // 修改时间立刻重新同步原生闹钟。
      await env.settings.setAutoSignTime(7, 30);
      expect(synced.last, (enabled: true, hour: 7, minute: 30));
    });
  });

  testWidgets('自动签到设置页支持选择签到时间并展示上次自动签到结果', (tester) async {
    final env = await _makeEnv(
      prefsSeed: {
        'auto_sign': true,
        'auto_sign_hour': 9,
        'auto_sign_minute': 0,
        'auto_sign_last_date': '2026-12-05',
        'auto_sign_last_summary': '共 20 吧：成功 18，已签跳过 2，失败 0',
      },
    );
    final chrome = ChromeController();
    addTearDown(chrome.dispose);

    await tester.binding.setSurfaceSize(const Size(400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<FrostedSettings>.value(value: env.settings),
          ChangeNotifierProvider<FrostedStore>.value(value: env.store),
          ChangeNotifierProvider<ChromeController>.value(value: chrome),
          Provider<TiebaRepo>.value(value: env.repo),
        ],
        child: PrismApp(
          theme: frostedTheme(
            brightness: Brightness.light,
            accentArgb: defaultAccent.toARGB32(),
          ),
          localizationsDelegates: FrostedUiLocalizations.delegates,
          supportedLocales: const [Locale('zh', 'CN')],
          locale: const Locale('zh', 'CN'),
          builder: (context, child) => ViewScope(
            size: const Size(400, 900),
            isMobile: true,
            child: child ?? const SizedBox.shrink(),
          ),
          home: const SettingsOkSignPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('最近自动签到 (2026-12-05)'), findsOneWidget);
    expect(find.textContaining('成功 18'), findsOneWidget);
    expect(find.text('每日 09:00（点击调整）'), findsOneWidget);

    await tester.tap(find.text('定时签到时间'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('07:00'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();

    expect(env.settings.autoSignHour, 7);
    expect(env.settings.autoSignMinute, 0);
    expect(find.text('每日 07:00（点击调整）'), findsOneWidget);
  });

  testWidgets('首页顶置贴吧独立分区与长按菜单置顶/取消置顶即时生效', (tester) async {
    TabSnapshotCache.instance.configureForTesting(() async => null);
    addTearDown(() => TabSnapshotCache.instance.configureForTesting(null));
    final env = await _makeEnv(
      forums: const [
        FollowedForum(forumId: 1, forumName: '显卡', levelId: 14),
        FollowedForum(forumId: 2, forumName: '图拉丁', levelId: 14),
        FollowedForum(forumId: 3, forumName: '孙笑川', levelId: 14),
      ],
    );
    final chrome = ChromeController();
    addTearDown(chrome.dispose);

    await tester.binding.setSurfaceSize(const Size(400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<FrostedSettings>.value(value: env.settings),
          ChangeNotifierProvider<FrostedStore>.value(value: env.store),
          ChangeNotifierProvider<ChromeController>.value(value: chrome),
          Provider<TiebaRepo>.value(value: env.repo),
        ],
        child: PrismApp(
          theme: frostedTheme(
            brightness: Brightness.light,
            accentArgb: defaultAccent.toARGB32(),
          ),
          localizationsDelegates: FrostedUiLocalizations.delegates,
          supportedLocales: const [Locale('zh', 'CN')],
          locale: const Locale('zh', 'CN'),
          builder: (context, child) => ViewScope(
            size: const Size(400, 900),
            isMobile: true,
            child: BottomInsetScope(
              inset: 0,
              child: child ?? const SizedBox.shrink(),
            ),
          ),
          home: const HomePage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 初始无置顶贴吧，不显示「置顶贴吧」分区。
    expect(find.textContaining('置顶贴吧'), findsNothing);

    // 长按「孙笑川吧」弹出菜单并选择「置顶此吧」。
    await tester.longPress(find.text('孙笑川吧'));
    await tester.pumpAndSettle();
    expect(find.text('置顶此吧'), findsOneWidget);
    await tester.tap(find.text('置顶此吧'));
    await tester.pumpAndSettle();

    expect(env.store.isTopForum('孙笑川'), isTrue);
    expect(find.text('置顶贴吧 (1)'), findsOneWidget);
    expect(find.text('关注贴吧'), findsWidgets);

    // 再次长按可取消置顶，分区收起。
    await tester.longPress(find.text('孙笑川吧'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消置顶'));
    await tester.pumpAndSettle();

    expect(env.store.isTopForum('孙笑川'), isFalse);
    expect(find.textContaining('置顶贴吧'), findsNothing);
    // 取消置顶同等级贴吧后，立即回到原本的第 3 位（显卡 → 图拉丁 → 孙笑川）。
    expect(
      tester.getTopLeft(find.text('显卡吧')).dy,
      lessThanOrEqualTo(tester.getTopLeft(find.text('孙笑川吧')).dy),
    );
    expect(
      tester.getTopLeft(find.text('孙笑川吧')).dy,
      greaterThan(tester.getTopLeft(find.text('显卡吧')).dy),
    );
  });
}
