import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tieba_frosted/app.dart';
import 'package:tieba_frosted/core/device.dart';
import 'package:tieba_frosted/data/api.dart';
import 'package:tieba_frosted/data/cookie_vault.dart';
import 'package:tieba_frosted/core/html_text.dart';
import 'package:tieba_frosted/data/local_db.dart';
import 'package:tieba_frosted/data/media_saver.dart';
import 'package:tieba_frosted/data/models.dart';
import 'package:tieba_frosted/data/repo.dart';
import 'package:tieba_frosted/data/settings.dart';
import 'package:tieba_frosted/data/store.dart';
import 'package:tieba_frosted/data/tab_cache.dart';
import 'package:tieba_frosted/data/updater.dart';
import 'package:tieba_frosted/ui/image_fit.dart';
import 'package:tieba_frosted/ui/localizations.dart';
import 'package:tieba_frosted/ui/nav.dart';
import 'package:tieba_frosted/ui/pages/home_page.dart';
import 'package:tieba_frosted/ui/theme.dart';
import 'package:tieba_frosted/ui/widgets/remote_image.dart';
import 'package:tieba_frosted/ui/widgets/rich_text.dart';

class _EmptyAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromBytes(const [0x12, 0x00], 200);
  }

  @override
  void close({bool force = false}) {}
}

Future<void> _pumpApp(
  WidgetTester tester,
  Size size, {
  List<FollowedForum>? forums,
}) async {
  TabSnapshotCache.instance.configureForTesting(() async => null);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final settings = FrostedSettings(prefs);
  final db = LocalDb.inMemory();
  final store = FrostedStore(db: db, prefs: prefs, cookies: CookieVault());
  if (forums != null) {
    // 有账号才会去读关注列表快照，首页才有内容可断言。
    await db.upsertAccount(
      const AccountRecord(
        uid: '1001',
        name: 'alice',
        nameShow: '测试',
        bduss: 'BDUSS_TEST',
        stoken: 'ST_TEST',
      ),
    );
  }
  await store.init();
  if (forums != null) {
    await TabSnapshotCache.instance.saveFollowedForums('1001', forums);
  }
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
  final mediaSaver = MediaSaver(api.rawDio);

  tester.view.physicalSize = size;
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
    ),
  );
  await tester.pumpAndSettle();
}

/// 点一下就用 `pushPage` 推一个探针页面的宿主。
class _PushHost extends StatelessWidget {
  const _PushHost();

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: () =>
        pushPage(context, const SizedBox.expand(key: ValueKey('pushed-page'))),
    child: const SizedBox.expand(),
  );
}

/// 点一下就用 `openDetail` 开一个详情页的宿主。
class _DetailPushHost extends StatelessWidget {
  const _DetailPushHost();

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: () => openDetail(
      context,
      const SizedBox.expand(key: ValueKey('detail-page')),
      selection: 'probe',
    ),
    child: const SizedBox.expand(),
  );
}

Future<void> _pumpProbe(WidgetTester tester, Size size, {Widget? home}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final settings = FrostedSettings(prefs);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MediaQuery(
      data: MediaQueryData(size: size),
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
          size: size,
          isMobile: true,
          child: inner ?? const SizedBox.shrink(),
        ),
        home: home ?? const _PushHost(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  tearDown(() {
    TabSnapshotCache.instance.configureForTesting(null);
  });
  group('平板断点', () {
    test('窗口尺寸类按 600 / 840 / 1200 切分', () {
      expect(windowSizeOf(320), WindowSize.compact);
      expect(windowSizeOf(599.9), WindowSize.compact);
      expect(windowSizeOf(600), WindowSize.medium);
      expect(windowSizeOf(839), WindowSize.medium);
      expect(windowSizeOf(840), WindowSize.expanded);
      expect(windowSizeOf(1199), WindowSize.expanded);
      expect(windowSizeOf(1200), WindowSize.large);
    });

    test('媒体宽度上限在内容列放宽前保持原样', () {
      expect(mediaMaxWidthFor(320), 320);
      expect(mediaMaxWidthFor(390), 390);
      expect(mediaMaxWidthFor(812), mediaMaxWidth);
      expect(mediaMaxWidthFor(double.infinity), mediaMaxWidth);
    });

    test('网格列数按可用宽度算，不再写死', () {
      expect(gridColumnsFor(390), 2);
      expect(gridColumnsFor(560), 3);
      expect(gridColumnsFor(810), 5);
      expect(gridColumnsFor(double.infinity), 1);
    });
  });

  group('导航命中几何', () {
    const phone = Size(412, 915);

    test('底栏宽度按格子数收窄，不再一律当成四格', () {
      // 四格：4 × 86 + 4 × 4 = 360，仍受两侧留白限制。
      expect(dockBarWidthFor(phone.width, 4), 360);
      // 三格（收起了「动态」）：3 × 86 + 16 = 274。
      expect(dockBarWidthFor(phone.width, 3), 274);
      // 五格以上铺满可用宽度。
      expect(dockBarWidthFor(phone.width, 5), phone.width - 42);
    });

    test('三格时点药丸外不再误命中最后一格', () {
      final barWidth = dockBarWidthFor(phone.width, 3);
      final barLeft = (phone.width - barWidth) / 2;
      // 药丸左侧的空白：旧写法按四格的 360 算，会算成第 0 格。
      expect(dockIndexAt(Offset(barLeft - 6, 30), 3, phone), -1);
      // 药丸右侧的空白：旧写法没有上界，会被 clamp 成最后一格。
      expect(dockIndexAt(Offset(barLeft + barWidth + 6, 30), 3, phone), -1);
    });

    test('底栏每一格的中心都落在自己身上', () {
      for (final count in [3, 4]) {
        final barWidth = dockBarWidthFor(phone.width, count);
        final barLeft = (phone.width - barWidth) / 2;
        for (var index = 0; index < count; index++) {
          final center = barLeft + barWidth * (index + 0.5) / count;
          expect(
            dockIndexAt(Offset(center, 30), count, phone),
            index,
            reason: '$count 格的第 $index 格',
          );
        }
      }
    });

    test('侧栏第一行在开关与间隔之后，横向留出左右内缩', () {
      const paneWidth = railCompactWidth;
      // 40 + 4（开关行）+ 8（间隔）= 52 之上才是第一行。
      expect(
        railIndexAt(const Offset(20, 40), count: 4, paneWidth: paneWidth),
        -1,
      );
      expect(
        railIndexAt(const Offset(20, 60), count: 4, paneWidth: paneWidth),
        0,
      );
      expect(
        railIndexAt(const Offset(20, 110), count: 4, paneWidth: paneWidth),
        1,
      );
      // 横向内缩之外点到的是空白。
      expect(
        railIndexAt(const Offset(1, 60), count: 4, paneWidth: paneWidth),
        -1,
      );
      expect(
        railIndexAt(const Offset(20, 60), count: 4, paneWidth: paneWidth - 1),
        0,
      );
      // 行数用完以后不再命中。
      expect(
        railIndexAt(const Offset(20, 400), count: 4, paneWidth: paneWidth),
        -1,
      );
    });

    test('侧栏命中也算上状态栏那一段', () {
      const paneWidth = railCompactWidth;
      const safe = EdgeInsets.only(top: 24);
      // 有 24dp 状态栏时第一行从 80 开始，而不是从 56 开始。
      expect(
        railIndexAt(
          const Offset(20, 60),
          count: 4,
          paneWidth: paneWidth,
          safeArea: safe,
        ),
        -1,
      );
      expect(
        railIndexAt(
          const Offset(20, 90),
          count: 4,
          paneWidth: paneWidth,
          safeArea: safe,
        ),
        0,
      );
      expect(
        railIndexAt(
          const Offset(20, 140),
          count: 4,
          paneWidth: paneWidth,
          safeArea: safe,
        ),
        1,
      );
    });
  });

  group('九宫格单图尺寸', () {
    test('可用宽度不超过 320 时与改造前逐像素一致', () {
      // 改造前：w = (宽 × 0.78).clamp(160, 320)，h = (w / 宽高比).clamp(110, 220)
      for (final aspect in [0.7, 1.0, 16 / 10, 2.2]) {
        for (final width in [280.0, 360.0, 390.0]) {
          final oldW = (width * 0.78).clamp(160.0, 320.0);
          final oldH = (oldW / aspect).clamp(110.0, 220.0);
          final size = gridSingleImageSize(
            availableWidth: width,
            aspect: aspect,
            maxContentWidth: width,
          );
          expect(
            size.width,
            closeTo(oldW, 1e-9),
            reason: '宽 $width 比例 $aspect',
          );
          expect(
            size.height,
            closeTo(oldH, 1e-9),
            reason: '宽 $width 比例 $aspect',
          );
        }
      }
    });

    test('平板内容列里单图和高度上限一起放大', () {
      const aspect = 16 / 10;
      final size = gridSingleImageSize(
        availableWidth: 812,
        aspect: aspect,
        maxContentWidth: mediaMaxWidthFor(812),
      );
      // 上限 720 × 0.78 = 561.6，比手机上的 320 大一截。
      expect(size.width, closeTo(561.6, 0.01));
      expect(size.width, greaterThan(320));
      expect(size.height, closeTo(561.6 / aspect, 0.01));
      // 竖图不会被拉成两屏高：高度上限按放大倍数同步放宽。
      final portrait = gridSingleImageSize(
        availableWidth: 812,
        aspect: 0.7,
        maxContentWidth: mediaMaxWidthFor(812),
      );
      expect(portrait.height, lessThan(561.6 / 0.7));
      expect(portrait.height, closeTo(220 * 561.6 / 320, 0.01));
    });
  });

  group('双栏主壳', () {
    // 平板上的主壳：左侧侧栏，然后是「列表 | 详情」两栏。
    testWidgets('10 寸横屏：列表 380，详情占满剩下的宽度', (tester) async {
      await _pumpApp(tester, const Size(1280, 800));
      final master = tester.getRect(find.byType(HomePage, skipOffstage: false));
      final body = 1280.0 - railCompactWidth;
      expect(master.left, closeTo(railCompactWidth, 0.5));
      expect(master.width, closeTo(380, 0.5));
      // 详情栏拿走列表与分割条之外的全部宽度。
      expect(master.right, lessThan(body + railCompactWidth - 300));
      expect(find.text('从左边挑一个帖子'), findsOneWidget);
    });

    testWidgets('8 寸竖屏：列表不超过可用宽度的一半', (tester) async {
      await _pumpApp(tester, const Size(800, 1280));
      final master = tester.getRect(find.byType(HomePage, skipOffstage: false));
      final body = 800.0 - railCompactWidth;
      expect(master.left, closeTo(railCompactWidth, 0.5));
      expect(master.width, lessThanOrEqualTo(body / 2 + 0.5));
      expect(master.width, greaterThanOrEqualTo(320));
    });

    testWidgets('手机上没有右栏，页面照旧铺满', (tester) async {
      await _pumpApp(tester, const Size(412, 915));
      final master = tester.getRect(find.byType(HomePage, skipOffstage: false));
      expect(master.width, closeTo(412, 0.5));
      expect(master.left, closeTo(0, 0.5));
      expect(find.text('从左边挑一个帖子'), findsNothing);
    });
  });

  group('右栏返回语义', () {
    testWidgets('先退右栏自己的页面栈，再清空右栏', (tester) async {
      final controller = DetailPaneController();
      addTearDown(controller.dispose);

      await _pumpProbe(
        tester,
        const Size(1280, 800),
        home: DetailPaneScope(
          controller: controller,
          child: DetailPane(
            controller: controller,
            placeholder: const Text('还没选'),
          ),
        ),
      );
      expect(find.text('还没选'), findsOneWidget);

      controller.show((_) => const Text('吧页'));
      await tester.pumpAndSettle();
      expect(find.text('吧页'), findsOneWidget);

      // 在右栏里继续下钻一页。
      final paneContext = tester.element(find.text('吧页'));
      unawaited(
        Navigator.of(
          paneContext,
        ).push<void>(CardPageRoute<void>(builder: (_) => const Text('帖子'))),
      );
      await tester.pumpAndSettle();
      expect(find.text('帖子'), findsOneWidget);

      // 第一次返回：退掉下钻的那一页，右栏仍在。
      expect(controller.handleBack(), isTrue);
      await tester.pumpAndSettle();
      expect(find.text('吧页'), findsOneWidget);
      expect(find.text('帖子'), findsNothing);
      expect(controller.hasContent, isTrue);

      // 第二次返回：清空右栏，回到占位。
      expect(controller.handleBack(), isTrue);
      await tester.pumpAndSettle();
      expect(find.text('还没选'), findsOneWidget);
      expect(controller.hasContent, isFalse);

      // 右栏空了就没有可退的东西，交回根路由。
      expect(controller.handleBack(), isFalse);
    });
  });

  group('手机模式不变量', () {
    // 这一组是「手机形态有没有被平板改造带跑」的守门测试：
    // 平板上加的东西，在手机尺寸下必须全部退化成改造前的行为。

    testWidgets('平板才有的东西一个都不出现', (tester) async {
      await _pumpApp(tester, const Size(412, 915));

      // 底栏在、侧栏不在。
      expect(find.byType(NavigationDock), findsOneWidget);
      expect(find.byType(NavigationSidebar), findsNothing);
      // 双栏不在。
      expect(find.byType(TwoPaneScaffold), findsNothing);
      expect(find.text('从左边挑一个帖子'), findsNothing);
      // 底栏的文字可以点（侧栏收起时文字是被裁掉的，这也是旧用例失败的原因）。
      expect(find.text('首页'), findsWidgets);
    });

    testWidgets('内容铺满，没有被内容列收窄', (tester) async {
      await _pumpApp(tester, const Size(412, 915));
      final page = tester.getRect(find.byType(HomePage, skipOffstage: false));
      expect(page.left, closeTo(0, 0.5));
      expect(page.width, closeTo(412, 0.5));
    });

    testWidgets('openDetail 不写右栏，退回整页推入', (tester) async {
      final controller = DetailPaneController();
      addTearDown(controller.dispose);

      await _pumpProbe(
        tester,
        const Size(412, 915),
        home: DetailPaneScope(
          controller: controller,
          child: Stack(
            children: [
              Positioned.fill(
                child: DetailPane(
                  controller: controller,
                  placeholder: const Text('还没选'),
                ),
              ),
              const Positioned.fill(child: _DetailPushHost()),
            ],
          ),
        ),
      );

      await tester.tap(find.byType(_DetailPushHost));
      await tester.pumpAndSettle();

      // 右栏没有被写入 —— 手机是整页推入，占位还压在下面。
      expect(controller.hasContent, isFalse);
      expect(find.text('还没选', skipOffstage: false), findsOneWidget);
      // 推入的页面占满整屏，而不是半边。
      final page = tester.getRect(find.byKey(const ValueKey('detail-page')));
      expect(page.left, closeTo(0, 0.5));
      expect(page.width, closeTo(412, 0.5));
    });

    testWidgets('手机横屏同样按手机处理，不进侧栏', (tester) async {
      // 宽 915 但短边只有 412：是横过来的手机，不是平板。
      await _pumpApp(tester, const Size(915, 412));
      expect(find.byType(NavigationDock), findsOneWidget);
      expect(find.byType(NavigationSidebar), findsNothing);
      expect(find.byType(TwoPaneScaffold), findsNothing);
    });
  });

  group('平板尺寸下不溢出', () {
    // 溢出在 widget 测试里是一条异常，所以走一遍主格就能发现。
    for (final size in const [
      Size(1280, 800),
      Size(800, 1280),
      Size(412, 915),
    ]) {
      testWidgets('${size.width.toInt()}×${size.height.toInt()} 走一遍四个主格', (
        tester,
      ) async {
        await _pumpApp(tester, size);
        expect(tester.takeException(), isNull, reason: '首屏');

        if (size.shortestSide >= 600) {
          // 平板：侧栏四格的纵向中心（状态栏为 0 时第一行从 56 起，步长 44）。
          final rail = tester.getRect(find.byType(NavigationSidebar));
          int selected() => tester
              .widget<NavigationSidebar>(find.byType(NavigationSidebar))
              .selectedIndex;
          final count = tester
              .widget<NavigationSidebar>(find.byType(NavigationSidebar))
              .destinations
              .length;
          expect(count, greaterThan(1));
          for (var index = 0; index < count; index++) {
            await tester.tapAt(
              Offset(rail.left + rail.width / 2, 56.0 + 44 * index + 20),
            );
            await tester.pumpAndSettle();
            expect(selected(), index, reason: '侧栏第 ${index + 1} 格没切过去');
            expect(
              tester.takeException(),
              isNull,
              reason: '侧栏第 ${index + 1} 格',
            );
          }
        } else {
          // 手机：底栏四格按药丸内的等分点。
          final dock = tester.getRect(find.byType(NavigationDock));
          int selected() => tester
              .widget<NavigationDock>(find.byType(NavigationDock))
              .selectedIndex;
          final count = tester
              .widget<NavigationDock>(find.byType(NavigationDock))
              .destinations
              .length;
          final barWidth = dockBarWidthFor(dock.width, count);
          final barLeft = dock.left + (dock.width - barWidth) / 2;
          for (var index = 0; index < count; index++) {
            await tester.tapAt(
              Offset(
                barLeft + barWidth * (index + 0.5) / count,
                dock.center.dy,
              ),
            );
            await tester.pumpAndSettle();
            expect(selected(), index, reason: '底栏第 ${index + 1} 格没切过去');
            expect(
              tester.takeException(),
              isNull,
              reason: '底栏第 ${index + 1} 格',
            );
          }
        }
      });
    }
  });

  group('图片解码宽度', () {
    testWidgets('九宫格单图按显示尺寸 × DPR 解码，不再写死 768', (tester) async {
      Future<int> decodeWidthAt(Size size, double dpr) async {
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(size: size, devicePixelRatio: dpr),
            child: ViewScope(
              size: size,
              isMobile: true,
              child: PrismApp(
                theme: frostedTheme(
                  brightness: Brightness.dark,
                  accentArgb: defaultAccent.toARGB32(),
                  style: ColorStyle.tinted,
                ),
                liquidGlass: null,
                localizationsDelegates: FrostedUiLocalizations.delegates,
                supportedLocales: const [Locale('zh', 'CN')],
                locale: const Locale('zh', 'CN'),
                home: Center(
                  child: SizedBox(
                    width: size.width - 32,
                    child: const TiebaImageGrid(
                      images: [
                        RichImageNode(
                          url: 'https://example.com/a.jpg',
                          originUrl: '',
                          width: 1600,
                          height: 1000,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        return tester
            .widget<RemoteImage>(find.byType(RemoteImage))
            .maxCacheWidth;
      }

      // 手机：可用宽 380 → 单图取 0.78 即 296.4dp，2 倍屏 → 约 593。
      final phone = await decodeWidthAt(const Size(412, 915), 2.0);
      expect(phone, closeTo(380 * 0.78 * 2, 8));

      // 平板：显示被 mediaMaxWidth 限到 561.6dp，2.5 倍屏 → 约 1404，明显高于旧上限 768。
      final tablet = await decodeWidthAt(const Size(1280, 800), 2.5);
      expect(tablet, greaterThan(768));
      expect(tablet, closeTo(561.6 * 2.5, 8));
    });
  });

  group('超长帖子折叠', () {
    List<TiebaRichNode> textOf(int chars) => [RichTextNode('字' * chars)];

    Future<void> pumpContent(
      WidgetTester tester,
      List<TiebaRichNode> nodes,
    ) async {
      // 必须同时设置视口尺寸：只换 MediaQuery 的话窗口仍是默认 800×600，
      // 折叠按钮会落在窗口外，tap 直接落空（而且只给一条 warning）。
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(size: Size(412, 915)),
          child: ViewScope(
            size: const Size(412, 915),
            isMobile: true,
            child: PrismApp(
              theme: frostedTheme(
                brightness: Brightness.dark,
                accentArgb: defaultAccent.toARGB32(),
                style: ColorStyle.tinted,
              ),
              liquidGlass: null,
              localizationsDelegates: FrostedUiLocalizations.delegates,
              supportedLocales: const [Locale('zh', 'CN')],
              locale: const Locale('zh', 'CN'),
              home: SingleChildScrollView(
                child: CollapsibleRichContent(nodes: nodes),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    test('字数统计把文本、链接、@ 都算进去', () {
      expect(richContentCharCount(const []), 0);
      expect(richContentCharCount(const [RichTextNode('12345')]), 5);
      expect(
        richContentCharCount(const [
          RichTextNode('12345'),
          RichLinkNode(label: 'ab', url: 'https://example.com'),
          RichAtNode(text: '@xy', uid: 1),
        ]),
        5 + 2 + 3,
      );
    });

    testWidgets('短内容不折叠，也不出现展开按钮', (tester) async {
      await pumpContent(tester, textOf(200));
      expect(find.textContaining('展开全文'), findsNothing);
      expect(find.textContaining('收起'), findsNothing);
    });

    /// 正文那一段 RichText（按钮文字也是 RichText，不能按顺序取）。
    RichText bodyText(WidgetTester tester) => tester.widget<RichText>(
      find.byWidgetPredicate(
        (w) =>
            w is RichText &&
            w.text.toPlainText().contains('字') &&
            !w.text.toPlainText().contains('展开全文'),
      ),
    );

    testWidgets('超长内容先折起来，展开后能收起', (tester) async {
      await pumpContent(tester, textOf(6000));

      // 折叠态：只排前 30 行，全文没被交给文本层。
      expect(bodyText(tester).maxLines, 30);
      expect(find.textContaining('展开全文'), findsOneWidget);

      await tester.tap(find.textContaining('展开全文'));
      await tester.pumpAndSettle();

      // 展开后不再限行，按钮变成「收起」。
      expect(bodyText(tester).maxLines, isNull);
      expect(find.text('收起'), findsOneWidget);

      // 展开后全文有几层楼那么长，按钮被推到视口外，先滚到它所在的位置。
      await tester.ensureVisible(find.text('收起'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('收起'));
      await tester.pumpAndSettle();
      expect(bodyText(tester).maxLines, 30);
      expect(find.textContaining('展开全文'), findsOneWidget);
    });

    testWidgets('折叠时图片先不加载，展开后出现', (tester) async {
      final longWithImage = [
        RichTextNode('字' * 6000),
        const RichImageNode(
          url: 'https://example.com/a.jpg',
          originUrl: '',
          width: 800,
          height: 600,
        ),
      ];
      await pumpContent(tester, longWithImage);

      // 折叠态：图一律不建，网络与解码都不发生。
      expect(find.byType(RemoteImage), findsNothing);
      expect(find.textContaining('展开全文'), findsOneWidget);

      await tester.tap(find.textContaining('展开全文'));
      await tester.pumpAndSettle();
      expect(find.byType(RemoteImage), findsOneWidget);
    });

    testWidgets('同一份内容重复构建时复用已排好的 span', (tester) async {
      // 长帖里每层楼有上千节点，滚动时反复重建 span 是主要的卡顿来源。
      // 这里用「重建后子节点实例不变」间接验证缓存生效。
      await pumpContent(tester, textOf(200));
      final before = (bodyText(tester).text as TextSpan).children;

      await tester.pump();
      final after = (bodyText(tester).text as TextSpan).children;

      expect(identical(before, after), isTrue);
    });
  });

  group('导航形态', () {
    testWidgets('手机是底栏，没有侧栏', (tester) async {
      await _pumpApp(tester, const Size(412, 915));
      expect(find.byType(NavigationDock), findsOneWidget);
      expect(find.byType(NavigationSidebar), findsNothing);
    });

    testWidgets('平板换成侧栏，没有底栏', (tester) async {
      await _pumpApp(tester, const Size(1280, 800));
      expect(find.byType(NavigationSidebar), findsOneWidget);
      expect(find.byType(NavigationDock), findsNothing);
    });

    testWidgets('点侧栏图标能切页', (tester) async {
      await _pumpApp(tester, const Size(1280, 800));
      int selected() => tester
          .widget<NavigationSidebar>(find.byType(NavigationSidebar))
          .selectedIndex;
      expect(selected(), 0);

      // 侧栏第 2 格是「动态」；收起时只有图标，没有可点的文字，按位置点。
      final rail = tester.getRect(find.byType(NavigationSidebar));
      await tester.tapAt(Offset(rail.left + rail.width / 2, rail.top + 110));
      await tester.pumpAndSettle();

      expect(selected(), 1);
    });

    testWidgets('侧栏的收起/展开开关真的会展开', (tester) async {
      await _pumpApp(tester, const Size(1280, 800));
      bool expanded() => tester
          .widget<NavigationSidebar>(find.byType(NavigationSidebar))
          .expanded;
      double railWidth() =>
          tester.getRect(find.byType(NavigationSidebar)).width;

      expect(expanded(), isFalse);
      expect(railWidth(), closeTo(railCompactWidth, 0.5));

      // 开关在第一行：状态栏高度 + 4 的竖向留白之后，高 40。
      // 测试画布没有状态栏，所以它的中心在 top + 26。
      final rail = tester.getRect(find.byType(NavigationSidebar));
      await tester.tapAt(Offset(rail.left + rail.width / 2, rail.top + 26));
      await tester.pumpAndSettle();

      expect(expanded(), isTrue);
      expect(railWidth(), closeTo(railExpandedWidth, 0.5));

      // 再点一次收回去。
      final wide = tester.getRect(find.byType(NavigationSidebar));
      await tester.tapAt(
        Offset(wide.left + railCompactWidth / 2, wide.top + 26),
      );
      await tester.pumpAndSettle();
      expect(expanded(), isFalse);
      expect(railWidth(), closeTo(railCompactWidth, 0.5));
    });
  });

  group('首页贴吧列表版式', () {
    const forums = [
      FollowedForum(
        forumId: 9,
        forumName: '口袋妖怪',
        levelId: 14,
        levelName: '岛屿之王',
      ),
      FollowedForum(
        forumId: 10,
        forumName: '某科学的超电磁炮',
        levelId: 14,
        levelName: '一方通行',
      ),
    ];

    testWidgets('列表/卡片开关在双栏下依然生效', (tester) async {
      await _pumpApp(tester, const Size(1280, 800), forums: forums);
      // 双排：前两个吧在同一行上（同一 top、递增 left），且两排也是两行式卡片。
      final first = tester.getRect(find.text('口袋妖怪吧'));
      final second = tester.getRect(find.text('某科学的超电磁炮吧'));
      expect(second.top, closeTo(first.top, 1));
      expect(second.left, greaterThan(first.left + 1));
      final gridTag = tester.getRect(find.text('Lv.14 岛屿之王'));
      expect(gridTag.top, greaterThan(first.top));

      await tester.tap(find.byTooltip('切换为单列排列'));
      await tester.pumpAndSettle();

      // 单排：一张张往下排，不再并排。
      final cardFirst = tester.getRect(find.text('口袋妖怪吧'));
      final cardSecond = tester.getRect(find.text('某科学的超电磁炮吧'));
      expect(cardSecond.top, greaterThan(cardFirst.top + 1));
      // 名字与头衔在头像右侧的剩余宽度里居中：比较的是各自的**中心**，
      // 而不是左边缘——两个吧名长度不同，居中后左边缘本来就不同。
      expect(cardSecond.center.dx, closeTo(cardFirst.center.dx, 1));

      await tester.tap(find.byTooltip('切换为网格排列'));
      await tester.pumpAndSettle();
      final backFirst = tester.getRect(find.text('口袋妖怪吧'));
      final backSecond = tester.getRect(find.text('某科学的超电磁炮吧'));
      expect(backSecond.top, closeTo(backFirst.top, 1));
    });

    testWidgets('卡片把等级头衔写进徽章', (tester) async {
      await _pumpApp(tester, const Size(1280, 800), forums: forums);
      await tester.tap(find.byTooltip('切换为单列排列'));
      await tester.pumpAndSettle();

      // 头衔来自 FollowedForum.levelName，和 Lv 一起出现在同一个徽章里。
      expect(find.text('Lv.14 岛屿之王'), findsOneWidget);
      expect(find.text('Lv.14 一方通行'), findsOneWidget);
      // 长吧名在卡片里单独占一行，完整显示。
      expect(find.text('某科学的超电磁炮吧'), findsOneWidget);
    });
  });

  group('推入页内容列', () {
    testWidgets('平板下推入的页面同样被收成居中内容列', (tester) async {
      await _pumpProbe(tester, const Size(1280, 800));
      await tester.tap(find.byType(_PushHost));
      await tester.pumpAndSettle();
      final rect = tester.getRect(find.byKey(const ValueKey('pushed-page')));
      expect(rect.width, closeTo(840, 0.5));
      expect(rect.left, closeTo((1280 - 840) / 2, 0.5));
    });

    testWidgets('手机下推入的页面仍铺满', (tester) async {
      await _pumpProbe(tester, const Size(412, 915));
      await tester.tap(find.byType(_PushHost));
      await tester.pumpAndSettle();
      final rect = tester.getRect(find.byKey(const ValueKey('pushed-page')));
      expect(rect.width, closeTo(412, 0.5));
      expect(rect.left, closeTo(0, 0.5));
    });
  });
}
