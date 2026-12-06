import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tieba_frosted/core/html_text.dart';
import 'package:tieba_frosted/data/local_db.dart';
import 'package:tieba_frosted/data/settings.dart';
import 'package:tieba_frosted/ui/chrome.dart';
import 'package:tieba_frosted/ui/image_fit.dart';
import 'package:tieba_frosted/ui/localizations.dart';
import 'package:tieba_frosted/ui/official_client.dart';
import 'package:tieba_frosted/ui/pages/image_viewer_page.dart';
import 'package:tieba_frosted/ui/theme.dart';
import 'package:tieba_frosted/ui/widgets/common.dart';

const _size = Size(412, 915);

Future<FrostedSettings> _settings() async {
  SharedPreferences.setMockInitialValues({});
  return FrostedSettings(await SharedPreferences.getInstance());
}

Widget _host(FrostedSettings settings, Widget home) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<FrostedSettings>.value(value: settings),
      ChangeNotifierProvider<ChromeController>.value(value: ChromeController()),
      Provider<LocalDb>.value(value: LocalDb.inMemory()),
    ],
    child: MediaQuery(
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
    ),
  );
}

class _WarningProbe extends StatelessWidget {
  const _WarningProbe({required this.onResult});

  final void Function(WriteWarningChoice choice) onResult;

  @override
  Widget build(BuildContext context) {
    return FrostedPage(
      title: '探针',
      body: Center(
        child: TextButton(
          onPressed: () async {
            final choice = await showWriteWarning(
              context,
              newThread: false,
              threadId: 12345,
              postId: 999,
              forumName: '原神',
            );
            onResult(choice);
          },
          child: const Text('回帖'),
        ),
      ),
    );
  }
}

class _DmWarningProbe extends StatelessWidget {
  const _DmWarningProbe({required this.onResult});

  final void Function(WriteWarningChoice choice) onResult;

  @override
  Widget build(BuildContext context) {
    return FrostedPage(
      title: '私信探针',
      body: Center(
        child: TextButton(
          onPressed: () async {
            final choice = await showPrivateMessageWarning(
              context,
              peerUid: 42,
            );
            onResult(choice);
          },
          child: const Text('发私信'),
        ),
      ),
    );
  }
}

void main() {
  group('官方客户端 deep link', () {
    test('带楼层 pid 时走楼中楼锚点，不带时走主贴回帖框', () {
      final withPid = officialReplyUri(threadId: 100, postId: 200);
      expect(withPid, startsWith('com.baidu.tieba://unidispatch/pb?'));
      expect(withPid, contains('obj_locate=comment_lzl_cut_guide'));
      expect(withPid, contains('hightlight_anchor_pid=200'));
      expect(withPid, contains('tid=100'));

      final plain = officialReplyUri(threadId: 100);
      expect(plain, contains('obj_locate=pb_reply'));
      expect(plain, contains('tid=100'));
      expect(plain, isNot(contains('hightlight_anchor_pid')));

      expect(officialReplyUri(threadId: 0), isEmpty);
    });
  });

  group('发贴回贴风险提示', () {
    test('默认开启并可落盘', () async {
      final settings = await _settings();
      expect(settings.postOrReplyWarning, isTrue);

      await settings.setPostOrReplyWarning(false);
      expect(settings.postOrReplyWarning, isFalse);
      expect(
        (await SharedPreferences.getInstance()).getBool('post_or_reply_warning'),
        isFalse,
      );

      final reloaded = FrostedSettings(await SharedPreferences.getInstance());
      expect(reloaded.postOrReplyWarning, isFalse);
    });

    testWidgets('开启时先弹提示，「继续回贴」才继续', (tester) async {
      tester.view.physicalSize = _size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final settings = await _settings();
      WriteWarningChoice? picked;
      await tester.pumpWidget(
        _host(settings, _WarningProbe(onResult: (c) => picked = c)),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('回帖'));
      await tester.pumpAndSettle();

      expect(find.text('建议使用官方途径回贴'), findsOneWidget);
      expect(find.textContaining('验证码'), findsOneWidget);

      await tester.tap(find.text('继续回贴'));
      await tester.pumpAndSettle();
      expect(picked, WriteWarningChoice.stay);
    });

    testWidgets('「取消」放弃这次编辑', (tester) async {
      tester.view.physicalSize = _size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final settings = await _settings();
      WriteWarningChoice? picked;
      await tester.pumpWidget(
        _host(settings, _WarningProbe(onResult: (c) => picked = c)),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('回帖'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      expect(picked, WriteWarningChoice.cancel);
    });

    testWidgets('关掉开关后直接进入编辑', (tester) async {
      tester.view.physicalSize = _size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final settings = await _settings();
      await settings.setPostOrReplyWarning(false);
      WriteWarningChoice? picked;
      await tester.pumpWidget(
        _host(settings, _WarningProbe(onResult: (c) => picked = c)),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('回帖'));
      await tester.pumpAndSettle();

      expect(find.text('建议使用官方途径回贴'), findsNothing);
      expect(picked, WriteWarningChoice.stay);
    });
  });

  group('发私信风险提示', () {
    test('默认开启并可落盘', () async {
      final settings = await _settings();
      expect(settings.privateMessageWarning, isTrue);

      await settings.setPrivateMessageWarning(false);
      expect(settings.privateMessageWarning, isFalse);
      expect(
        (await SharedPreferences.getInstance()).getBool(
          'private_message_warning',
        ),
        isFalse,
      );

      final reloaded = FrostedSettings(await SharedPreferences.getInstance());
      expect(reloaded.privateMessageWarning, isFalse);
    });

    testWidgets('开启时先弹提示，「继续发私信」才放行，「取消」放弃发送', (tester) async {
      tester.view.physicalSize = _size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final settings = await _settings();
      WriteWarningChoice? picked;
      await tester.pumpWidget(
        _host(settings, _DmWarningProbe(onResult: (c) => picked = c)),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('发私信'));
      await tester.pumpAndSettle();

      expect(find.text('建议使用官方途径发私信'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(picked, WriteWarningChoice.cancel);

      await tester.tap(find.text('发私信'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('继续发私信'));
      await tester.pumpAndSettle();
      expect(picked, WriteWarningChoice.stay);
    });

    testWidgets('关掉开关后不再弹窗直接放行', (tester) async {
      tester.view.physicalSize = _size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final settings = await _settings();
      await settings.setPrivateMessageWarning(false);
      WriteWarningChoice? picked;
      await tester.pumpWidget(
        _host(settings, _DmWarningProbe(onResult: (c) => picked = c)),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('发私信'));
      await tester.pumpAndSettle();

      expect(find.text('建议使用官方途径发私信'), findsNothing);
      expect(picked, WriteWarningChoice.stay);
    });
  });

  group('图片预览尺寸', () {
    test('普通图按真实宽高比、不裁切', () {
      final size = imagePreviewSize(
        maxWidth: 300,
        aspect: 4 / 3,
        maxHeight: 500,
      );
      expect(size.width, 300);
      expect(size.height, closeTo(225, 0.01));
      expect(size.cropped, isFalse);
    });

    test('超宽图按真实比例铺满宽度，同样不裁切', () {
      final size = imagePreviewSize(
        maxWidth: 300,
        aspect: 8,
        maxHeight: 500,
      );
      expect(size.width, 300);
      expect(size.height, closeTo(37.5, 0.01));
      expect(size.cropped, isFalse);
    });

    test('长图截到高度上限并标记裁切', () {
      final size = imagePreviewSize(
        maxWidth: 300,
        aspect: 0.25,
        maxHeight: 400,
      );
      expect(size.width, 300);
      expect(size.height, 400);
      expect(size.cropped, isTrue);
    });

    test('查看器里长图自动放大到铺满宽度，短图保持 1x', () {
      const viewport = Size(412, 915);
      // 0.25 的长图 contain 后宽 228.75，放大 1.80 倍正好铺满 412
      final longScale = longImageAutoScale(aspect: 0.25, viewport: viewport);
      expect(longScale, closeTo(1.80, 0.01));

      expect(
        longImageAutoScale(aspect: 4 / 3, viewport: viewport),
        1.0,
        reason: '普通图不该被自动放大',
      );
      expect(
        longImageAutoScale(aspect: null, viewport: viewport),
        1.0,
        reason: '拿不到尺寸时按普通图处理',
      );
      // 极长图有倍率上限，避免一下糊成马赛克
      expect(
        longImageAutoScale(
          aspect: 0.05,
          viewport: viewport,
          maxScale: 3.0,
        ),
        3.0,
      );
    });

    test('长图判定用高宽比 2.2 作门槛', () {
      expect(isLongImage(0.4), isTrue);
      expect(isLongImage(0.5), isFalse);
      expect(isLongImage(null), isFalse);
    });

    test('放大后的平移边界按图片内容算：短轴锁居中、长轴夹在内容内', () {
      const viewport = Size(400, 800);
      // 1:6 的长图 contain 后是 133×800 的一条，3× 正好铺满 400 宽
      final content = containedImageSize(viewport: viewport, aspect: 1 / 6);
      expect(content.width, closeTo(400 / 3, 0.01));
      expect(content.height, closeTo(800, 0.01));

      final vertical = panBoundsForAxis(
        scale: 3,
        viewportExtent: viewport.height,
        contentExtent: content.height,
      );
      expect(vertical.min, closeTo(-1600, 0.01), reason: '3× 时正好能看完 2400 高的长图');
      expect(vertical.max, closeTo(0, 0.01), reason: '顶部对齐，不许多拉出留白');

      final horizontal = panBoundsForAxis(
        scale: 3,
        viewportExtent: viewport.width,
        contentExtent: content.width,
      );
      expect(horizontal.min, closeTo(-400, 0.01));
      expect(horizontal.max, closeTo(-400, 0.01), reason: '铺满宽度后横向锁死');

      // 普通图 2.4× 竖向仍在一屏内：锁居中，不许拖进上下留白
      final normal = containedImageSize(viewport: viewport, aspect: 1.5);
      final normalVertical = panBoundsForAxis(
        scale: 2.4,
        viewportExtent: viewport.height,
        contentExtent: normal.height,
      );
      expect(normalVertical.min, closeTo(-560, 0.01));
      expect(normalVertical.max, closeTo(-560, 0.01));
    });

    test('拿不到宽高比时按铺满画布算边界，长图竖向拖动加权 1.6', () {
      const viewport = Size(400, 800);
      expect(containedImageSize(viewport: viewport, aspect: null), viewport);
      expect(verticalPanWeight(0.25), 1.6);
      expect(verticalPanWeight(4 / 3), 1.0);
      expect(verticalPanWeight(null), 1.0);
    });

    testWidgets('查看器对长图开场自动放大，普通图维持 1x', (tester) async {
      tester.view.physicalSize = _size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final settings = await _settings();
      await tester.pumpWidget(
        _host(
          settings,
          const ImageViewerPage(
            key: ValueKey('long'),
            images: [
              RichImageNode(url: '', originUrl: '', width: 400, height: 1600),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      // 412 / (915 * 0.25) ≈ 1.80
      expect(_viewerScale(tester), closeTo(1.8, 0.02));
      expect(find.textContaining('×'), findsNothing, reason: '不再显示放大倍数');

      await tester.pumpWidget(
        _host(
          settings,
          const ImageViewerPage(
            key: ValueKey('short'),
            images: [
              RichImageNode(url: '', originUrl: '', width: 400, height: 300),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(_viewerScale(tester), closeTo(1.0, 0.001));
    });
  });
}

/// 看图页当前倍率（直接读 `InteractiveViewer` 的变换矩阵）。
double _viewerScale(WidgetTester tester) => tester
    .widget<InteractiveViewer>(find.byType(InteractiveViewer).last)
    .transformationController!
    .value
    .getMaxScaleOnAxis();
