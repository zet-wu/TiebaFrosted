import 'dart:async';

import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import 'data/im_center.dart';
import 'data/im_socket.dart';
import 'data/local_db.dart';
import 'data/media_saver.dart';
import 'data/notice_center.dart';
import 'data/repo.dart';
import 'data/settings.dart';
import 'data/store.dart';
import 'data/updater.dart';
import 'ui/chrome.dart';
import 'ui/localizations.dart';
import 'ui/shell.dart';
import 'ui/theme.dart';

class _FrostedScrollBehavior extends ScrollBehavior {
  const _FrostedScrollBehavior();

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => child;

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      const ClampingScrollPhysics();
}

class TiebaFrostedApp extends StatefulWidget {
  const TiebaFrostedApp({
    super.key,
    required this.settings,
    required this.store,
    required this.db,
    required this.mediaSaver,
    required this.repo,
    required this.updater,
    this.autoConnectIm = false,
    this.imWsConnector,
  });

  final FrostedSettings settings;
  final FrostedStore store;
  final LocalDb db;
  final MediaSaver mediaSaver;
  final TiebaRepo repo;
  final FrostedUpdater updater;

  /// 冷启动时是否自动建立私信 WebSocket 长连接（生产入口 `main.dart` 开启，单测默认关闭以免外联）。
  final bool autoConnectIm;
  final ImWebSocketConnector? imWsConnector;

  @override
  State<TiebaFrostedApp> createState() => _TiebaFrostedAppState();
}

class _TiebaFrostedAppState extends State<TiebaFrostedApp> {
  final Map<String, ThemeData> _themes = {};
  Timer? _hueTimer;
  Color? _monetLight;
  Color? _monetDark;

  @override
  void initState() {
    super.initState();
    widget.settings.addListener(_syncHueTimer);
    _syncHueTimer();
    unawaited(_loadMonet());
  }

  Future<void> _loadMonet() async {
    try {
      final seeds = await DynamicColorPlugin.getSystemSeeds();
      if (!mounted || seeds == null) return;
      systemMonetLightSeed = seeds.light;
      systemMonetDarkSeed = seeds.dark;
      setState(() {
        _monetLight = seeds.light;
        _monetDark = seeds.dark;
        _themes.clear();
      });
    } on Object {
      // 非 Android 12+ 设备回退默认贴吧蓝
    }
  }

  @override
  void dispose() {
    widget.settings.removeListener(_syncHueTimer);
    _hueTimer?.cancel();
    super.dispose();
  }

  void _syncHueTimer() {
    final cycling = widget.settings.accentColor == accentHueCycle;
    if (cycling && _hueTimer == null) {
      // 间隔需明显大于 ThemeCrossFade 的 200ms 过渡，避免连续截屏互抢导致闪烁卡顿。
      _hueTimer = Timer.periodic(const Duration(milliseconds: 600), (_) {
        if (mounted) setState(() {});
      });
    } else if (!cycling && _hueTimer != null) {
      _hueTimer?.cancel();
      _hueTimer = null;
    }
  }

  ThemeData _themeFor(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final configured = widget.settings.accentColor;
    final monet = dark ? _monetDark : _monetLight;
    final argb = configured == 0 && monet != null
        ? monet.toARGB32()
        : accentArgbAt(configured, dark: dark);
    final style = widget.settings.colorStyle;
    if (configured == accentHueCycle) {
      return frostedTheme(
        brightness: brightness,
        accentArgb: argb,
        style: style,
      );
    }
    // 字体缩放由 PrismApp.textScale 独立驱动，不放进 ThemeData 缓存键，
    // 避免拖动字号滑块时触发全屏 ThemeCrossFade 截屏重绘。
    final key = '${brightness.name}-$argb-${style.index}';
    if (_themes.length > 16) _themes.clear();
    return _themes.putIfAbsent(
      key,
      () => frostedTheme(
        brightness: brightness,
        accentArgb: argb,
        style: style,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider<LocalDb>.value(value: widget.db),
        Provider<MediaSaver>.value(value: widget.mediaSaver),
        Provider<TiebaRepo>.value(value: widget.repo),
        ChangeNotifierProvider<FrostedSettings>.value(value: widget.settings),
        ChangeNotifierProvider<FrostedStore>.value(value: widget.store),
        ChangeNotifierProvider<FrostedUpdater>.value(value: widget.updater),
        // 通知中心：回复 / @提到 的未读、定时拉取与横幅都归它管；懒创建，第一次读它时才起。
        ChangeNotifierProvider<NoticeCenter>(
          create: (_) => NoticeCenter(
            repo: widget.repo,
            settings: widget.settings,
            store: widget.store,
          ),
        ),
        // 本地私信中枢：WS 长连接、收件箱增量同步、SQLite 持久化与实时横幅。
        ChangeNotifierProvider<ImCenter>(
          create: (_) => ImCenter(
            repo: widget.repo,
            store: widget.store,
            db: widget.db,
            device: widget.repo.api.device,
            wsConnector: widget.imWsConnector,
            autoConnect: widget.autoConnectIm,
          ),
        ),
        ChangeNotifierProvider<ChromeController>(
          create: (_) => ChromeController(),
        ),
      ],
      child:
          Selector<
            FrostedSettings,
            ({
              int darkMode,
              int accentColor,
              ColorStyle colorStyle,
              double fontScale,
              LiquidGlassLevel liquidGlass,
            })
          >(
            selector: (_, s) => (
              darkMode: s.darkMode,
              accentColor: s.accentColor,
              colorStyle: s.colorStyle,
              fontScale: s.fontScale,
              liquidGlass: s.liquidGlass,
            ),
            child: const FrostedShell(),
            builder: (context, slice, shell) {
              final themeMode = switch (slice.darkMode) {
                1 => ThemeMode.light,
                2 => ThemeMode.dark,
                _ => ThemeMode.system,
              };
              final liquidGlass = switch (slice.liquidGlass) {
                LiquidGlassLevel.off => null,
                LiquidGlassLevel.standard => LiquidGlassQuality.standard,
                LiquidGlassLevel.ultra => LiquidGlassQuality.ultra,
              };
              return PrismApp(
                title: 'TiebaFrosted',
                debugShowCheckedModeBanner: false,
                theme: _themeFor(Brightness.light),
                darkTheme: _themeFor(Brightness.dark),
                themeMode: themeMode,
                textScale: slice.fontScale,
                minTextScale: 0.85,
                maxTextScale: 1.3,
                liquidGlass: liquidGlass,
                localizationsDelegates: FrostedUiLocalizations.delegates,
                supportedLocales: const [Locale('zh', 'CN')],
                locale: const Locale('zh', 'CN'),
                builder: (context, child) => ScrollConfiguration(
                  behavior: const _FrostedScrollBehavior(),
                  child: ViewScope(
                    size: MediaQuery.sizeOf(context),
                    isMobile: true,
                    child: child ?? const SizedBox.shrink(),
                  ),
                ),
                home: shell,
              );
            },
          ),
    );
  }
}
