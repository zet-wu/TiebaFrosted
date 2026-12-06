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
import 'package:tieba_frosted/ui/pages/home_page.dart';
import 'package:tieba_frosted/ui/theme.dart';
import 'package:tieba_frosted/ui/widgets/forum_card.dart';

/// 构造 60 个关注贴吧（超过 Dart List.sort 切换双轴快排的 32 项阈值），
/// 包含同等级多条（如多个 Lv.14）与跨等级降序。
List<FollowedForum> _sampleForums() => [
  for (var i = 0; i < 60; i++)
    FollowedForum(
      forumId: 1000 + i,
      forumName: '贴吧$i',
      levelId: i < 10
          ? 16
          : i < 30
          ? 14
          : (18 - (i ~/ 4)).clamp(1, 13),
    ),
];

class _FakeHomeRepo extends TiebaRepo {
  _FakeHomeRepo({
    required super.api,
    required super.store,
    required super.settings,
    required super.db,
    required super.mediaSaver,
    required this.rawForums,
  });

  final List<FollowedForum> rawForums;
  int fetchCount = 0;

  @override
  Future<List<FollowedForum>> getFollowedForums({bool applyPins = true}) async {
    fetchCount++;
    return sortFollowedForums(rawForums, applyPins ? store.topForums : const {});
  }
}

void main() {
  group('sortFollowedForums 稳定排序', () {
    test('超过 32 个贴吧时严格保持等级降序与同等级内服务端原始顺序，反复排序幂等', () {
      final raw = _sampleForums();
      final once = sortFollowedForums(raw, const {});
      final twice = sortFollowedForums(once, const {});

      expect(
        [for (final f in once) f.forumId],
        [for (final f in raw) f.forumId],
      );
      expect(
        [for (final f in twice) f.forumId],
        [for (final f in raw) f.forumId],
      );
      for (var i = 1; i < once.length; i++) {
        expect(once[i - 1].levelId, greaterThanOrEqualTo(once[i].levelId));
      }
    });

    test('置顶低等级贴吧后其余保持原序，取消置顶后自动归位到对应等级段', () {
      final raw = _sampleForums();
      final lowForum = raw.last; // Lv.4 左右
      expect(lowForum.levelId, lessThan(14));

      final pinned = sortFollowedForums(raw, {lowForum.forumName});
      expect(pinned.first.forumName, lowForum.forumName);
      // 其余 59 个贴吧相对顺序毫发无损
      expect(
        [for (final f in pinned.skip(1)) f.forumId],
        [for (final f in raw.take(raw.length - 1)) f.forumId],
      );

      // 取消置顶后不会滞留在第 0 位，回到对应的等级位置
      final unpinned = sortFollowedForums(pinned, const {});
      expect(unpinned.first.levelId, 16);
      for (var i = 1; i < unpinned.length; i++) {
        expect(
          unpinned[i - 1].levelId,
          greaterThanOrEqualTo(unpinned[i].levelId),
        );
      }
    });

    test('已乱序的旧快照重新排序后会恢复为等级降序并保留同级相对顺序', () {
      const scrambled = [
        FollowedForum(forumId: 1, forumName: '五级A', levelId: 5),
        FollowedForum(forumId: 2, forumName: '十四级A', levelId: 14),
        FollowedForum(forumId: 3, forumName: '一级A', levelId: 1),
        FollowedForum(forumId: 4, forumName: '十四级B', levelId: 14),
        FollowedForum(forumId: 5, forumName: '十六级A', levelId: 16),
      ];
      final fixed = sortFollowedForums(scrambled, const {});
      expect(
        [for (final f in fixed) f.forumName],
        ['十六级A', '十四级A', '十四级B', '五级A', '一级A'],
      );
    });
  });

  testWidgets('首页刷新超过 32 个贴吧后不会打乱原有等级排序', (tester) async {
    TabSnapshotCache.instance.configureForTesting(() async => null);
    addTearDown(() => TabSnapshotCache.instance.configureForTesting(null));
    SharedPreferences.setMockInitialValues({});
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
    await store.toggleTopForum('贴吧55'); // 置顶一个低等级贴吧

    final chrome = ChromeController();
    addTearDown(chrome.dispose);
    final raw = _sampleForums();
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
    final repo = _FakeHomeRepo(
      api: api,
      store: store,
      settings: settings,
      db: db,
      mediaSaver: MediaSaver(Dio()),
      rawForums: raw,
    );

    await tester.binding.setSurfaceSize(const Size(400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MultiProvider(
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

    List<String> visibleNames() => [
      for (final card in tester.widgetList<ForumCard>(find.byType(ForumCard)))
        card.name,
    ];

    final beforeRefresh = visibleNames();
    expect(beforeRefresh.first, '贴吧55');
    expect(beforeRefresh.sublist(1, 6), ['贴吧0', '贴吧1', '贴吧2', '贴吧3', '贴吧4']);
    expect(repo.fetchCount, 1);

    // 触发首页刷新（与双击底栏或下拉刷新走同一条 _loadForums 链路）。
    chrome.requestHomeRefresh();
    await tester.pumpAndSettle();

    expect(repo.fetchCount, 2);
    expect(visibleNames(), beforeRefresh);
  });
}
