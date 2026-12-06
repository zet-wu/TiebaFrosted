import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/settings.dart';
import '../../data/store.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/remote_image.dart';
import '../widgets/segmented_capsule.dart';

/// 底栏液态玻璃调节页：上方为可滚动《银河系搭车客指南》选段与高对比色卡预览流 + 真实可拖拽底栏，下方为风格切换与双滑块控制区。
///
/// 拖动滑块时先驱动局部状态实现 60fps 零闪烁预览，松手、点击预设或退出页面时统一落盘。
class DockGlassSettingsPage extends StatefulWidget {
  const DockGlassSettingsPage({super.key});

  @override
  State<DockGlassSettingsPage> createState() => _DockGlassSettingsPageState();
}

class _DockGlassSettingsPageState extends State<DockGlassSettingsPage> {
  static const Key _previewCenterKey = ValueKey('dock-glass-preview-center');
  static const int _forwardLoops = 4;
  static const int _backwardLoops = 3;
  static const List<Widget> _previewCards = [
    _TextContrastPreviewCard(),
    _SecondaryArticlePreviewCard(),
    _SpectrumPreviewCard(),
    _ReadingSampleCard(),
    _ColorRibbonPreviewCard(),
    _ClosingTextPreviewCard(),
    _DarkContrastPreviewCard(),
    _FarewellPreviewCard(),
  ];

  late DockGlassPreset _style;
  late double _frost;
  late double _refraction;
  int _previewTab = 0;
  FrostedSettings? _settings;

  bool get _isModified =>
      _style != DockGlassPreset.prism ||
      (_frost - defaultDockFrostAmount).abs() >= 0.005 ||
      (_refraction - defaultDockRefractionAmount).abs() >= 0.005;

  NavigationDockGlassStyle get _previewGlassStyle =>
      _style == DockGlassPreset.crystal
          ? NavigationDockGlassStyle.crystal(
              frost: _frost,
              refraction: _refraction,
            )
          : const NavigationDockGlassStyle.prism();

  @override
  void initState() {
    super.initState();
    final settings = context.read<FrostedSettings>();
    _settings = settings;
    _style = settings.dockGlassStyle;
    _frost = settings.dockFrostAmount;
    _refraction = settings.dockRefractionAmount;
  }

  @override
  void dispose() {
    // 防止用户拖动途中离开页面丢失最后一次调节值。
    final settings = _settings;
    if (settings != null) {
      if (settings.dockGlassStyle != _style) {
        settings.applyDockGlassStyle(_style);
      }
      if ((settings.dockFrostAmount - _frost).abs() >= 0.001) {
        settings.applyDockFrostAmount(_frost);
      }
      if ((settings.dockRefractionAmount - _refraction).abs() >= 0.001) {
        settings.applyDockRefractionAmount(_refraction);
      }
    }
    super.dispose();
  }

  void _selectStyle(DockGlassPreset next) {
    if (next == _style) return;
    HapticFeedback.selectionClick();
    setState(() => _style = next);
    context.read<FrostedSettings>().applyDockGlassStyle(next);
  }

  void _onFrostChanged(double raw) {
    final next = normalizeDockGlassAmount(raw);
    if ((next - _frost).abs() < 0.001) return;
    setState(() => _frost = next);
  }

  void _commitFrost(double raw) {
    final next = normalizeDockGlassAmount(raw);
    setState(() => _frost = next);
    context.read<FrostedSettings>().applyDockFrostAmount(next);
  }

  void _stepFrost(double delta) {
    final next = normalizeDockGlassAmount(_frost + delta);
    if ((next - _frost).abs() < 0.001) return;
    HapticFeedback.selectionClick();
    _commitFrost(next);
  }

  void _onRefractionChanged(double raw) {
    final next = normalizeDockGlassAmount(raw);
    if ((next - _refraction).abs() < 0.001) return;
    setState(() => _refraction = next);
  }

  void _commitRefraction(double raw) {
    final next = normalizeDockGlassAmount(raw);
    setState(() => _refraction = next);
    context.read<FrostedSettings>().applyDockRefractionAmount(next);
  }

  void _stepRefraction(double delta) {
    final next = normalizeDockGlassAmount(_refraction + delta);
    if ((next - _refraction).abs() < 0.001) return;
    HapticFeedback.selectionClick();
    _commitRefraction(next);
  }

  void _applyCrystalPreset(double frost, double refraction) {
    HapticFeedback.selectionClick();
    final f = normalizeDockGlassAmount(frost);
    final r = normalizeDockGlassAmount(refraction);
    setState(() {
      _style = DockGlassPreset.crystal;
      _frost = f;
      _refraction = r;
    });
    context.read<FrostedSettings>()
      ..applyDockGlassStyle(DockGlassPreset.crystal)
      ..applyDockFrostAmount(f)
      ..applyDockRefractionAmount(r);
  }

  void _reset() {
    HapticFeedback.selectionClick();
    setState(() {
      _style = DockGlassPreset.prism;
      _frost = defaultDockFrostAmount;
      _refraction = defaultDockRefractionAmount;
    });
    context.read<FrostedSettings>().resetDockGlass();
  }

  String _resolveAvatar(BuildContext context, FrostedSettings settings) {
    if (!settings.profileTabAvatar) return '';
    try {
      final store = context.watch<FrostedStore>();
      return store.isLoggedIn ? (store.currentAccount?.portrait ?? '') : '';
    } on ProviderNotFoundException {
      return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<FrostedSettings>();
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final glassEnabled = settings.liquidGlass != LiquidGlassLevel.off;
    final dockAvatar = _resolveAvatar(context, settings);
    final isCrystal = glassEnabled && _style == DockGlassPreset.crystal;

    return FrostedPage(
      title: '底栏液态玻璃',
      actions: [
        if (_isModified)
          TextButton(onPressed: _reset, child: const Text('恢复默认')),
      ],
      body: Column(
        children: [
          Expanded(
            child: ClipRect(
              child: Stack(
                children: [
                  Positioned.fill(
                    child: ScrollConfiguration(
                      behavior: ScrollConfiguration.of(
                        context,
                      ).copyWith(scrollbars: false),
                      child: CustomScrollView(
                        key: const ValueKey('dock-glass-preview-list'),
                        center: _previewCenterKey,
                        slivers: [
                          SliverList(
                            delegate: SliverChildBuilderDelegate(
                              (context, index) {
                                final cardIndex =
                                    _previewCards.length -
                                    1 -
                                    (index % _previewCards.length);
                                return Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    16,
                                    0,
                                    16,
                                    12,
                                  ),
                                  child: _previewCards[cardIndex],
                                );
                              },
                              childCount:
                                  _previewCards.length * _backwardLoops,
                            ),
                          ),
                          SliverList(
                            key: _previewCenterKey,
                            delegate: SliverChildBuilderDelegate(
                              (context, index) {
                                final card =
                                    _previewCards[index %
                                        _previewCards.length];
                                if (index == 0) {
                                  return Padding(
                                    padding: EdgeInsets.fromLTRB(
                                      16,
                                      pageTopInset(context),
                                      16,
                                      12,
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        const _PreviewHint(),
                                        const SizedBox(height: 10),
                                        card,
                                      ],
                                    ),
                                  );
                                }
                                return Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    16,
                                    0,
                                    16,
                                    12,
                                  ),
                                  child: card,
                                );
                              },
                              childCount:
                                  _previewCards.length * _forwardLoops,
                            ),
                          ),
                          SliverToBoxAdapter(
                            child: SizedBox(
                              height: NavigationDock.heightOf(context) + 80,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: MediaQuery.removePadding(
                      context: context,
                      removeBottom: true,
                      child: NavigationDock(
                        key: const ValueKey('dock-glass-preview-dock'),
                        destinations: [
                          const NavigationDockDestination(
                            glyph: FrostedGlyphs.home,
                            label: '首页',
                          ),
                          const NavigationDockDestination(
                            glyph: FrostedGlyphs.explore,
                            label: '动态',
                          ),
                          const NavigationDockDestination(
                            glyph: FrostedGlyphs.bell,
                            label: '消息',
                          ),
                          NavigationDockDestination(
                            glyph: FrostedGlyphs.person,
                            label: '我的',
                            icon: dockAvatar.isEmpty
                                ? null
                                : Avatar(url: dockAvatar, size: 28),
                          ),
                        ],
                        selectedIndex: _previewTab,
                        onSelected: (index) =>
                            setState(() => _previewTab = index),
                        tintSelection: isCrystal,
                        glassStyle: _previewGlassStyle,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          _ControlPanel(
            glassEnabled: glassEnabled,
            style: _style,
            frost: _frost,
            refraction: _refraction,
            bottomInset: bottomInset,
            onGlassEnabledChanged: (enabled) => settings.setLiquidGlass(
              enabled ? LiquidGlassLevel.standard : LiquidGlassLevel.off,
            ),
            onStyleChanged: _selectStyle,
            onPresetSelected: _applyCrystalPreset,
            onFrostChanged: _onFrostChanged,
            onFrostEnd: _commitFrost,
            onStepFrost: _stepFrost,
            onRefractionChanged: _onRefractionChanged,
            onRefractionEnd: _commitRefraction,
            onStepRefraction: _stepRefraction,
          ),
        ],
      ),
    );
  }
}

class _PreviewHint extends StatelessWidget {
  const _PreviewHint();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Text(
        '实时预览 · 可上下循环滑动中英选段让底栏扫过任意卡片，并拖动底栏体验折射',
        style: AppTextStyle.footnote
            .of(context, emphasized: true)
            .copyWith(color: context.colorScheme.onSurfaceVariant),
      ),
    );
  }
}

class _BilingualExcerpt extends StatelessWidget {
  const _BilingualExcerpt({
    required this.zh,
    required this.en,
    this.zhFontSize = 14.5,
    this.zhColor,
  });

  final String zh;
  final String en;
  final double zhFontSize;
  final Color? zhColor;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          zh,
          style: AppTextStyle.body
              .of(context)
              .copyWith(
                fontSize: zhFontSize,
                height: 1.48,
                color: zhColor ?? scheme.onSurface,
              ),
        ),
        const SizedBox(height: 6),
        Container(
          padding: const EdgeInsets.only(left: 8),
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(
                color: scheme.primary.withValues(alpha: 0.35),
                width: 2,
              ),
            ),
          ),
          child: Text(
            en,
            style: AppTextStyle.footnote
                .of(context)
                .copyWith(
                  fontSize: 12.5,
                  height: 1.42,
                  color: scheme.onSurfaceVariant,
                ),
          ),
        ),
      ],
    );
  }
}

class _TextContrastPreviewCard extends StatelessWidget {
  const _TextContrastPreviewCard();

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return FrostedCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            "Don't Panic · 不要惊慌",
            style: AppTextStyle.headline
                .of(context)
                .copyWith(color: scheme.onSurface, height: 1.35),
          ),
          const SizedBox(height: 8),
          const Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              _PreviewTag(label: 'Prologue'),
              _PreviewTag(label: 'Earth · 地球', color: Color(0xFF00897B)),
              _PreviewTag(label: 'H2G2', color: Color(0xFFE65100)),
            ],
          ),
          const SizedBox(height: 10),
          const _BilingualExcerpt(
            zh: '在银河系西旋臂荒凉偏远的尽头，有一颗名不见经传的小小黄色恒星，绕着它旋转的是一颗微不足道的蓝绿色行星。而《指南》封面上印着几个友善的大字：不要惊慌。',
            en: "Far out in the uncharted backwaters of the western spiral arm of the Galaxy lies a small unregarded yellow sun — and in large, friendly letters on the cover: DON'T PANIC.",
            zhFontSize: 15,
          ),
          const SizedBox(height: 10),
          Text(
            "The Hitchhiker's Guide to the Galaxy · 序言 / Prologue",
            style: AppTextStyle.caption1
                .of(context)
                .copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _PreviewTag extends StatelessWidget {
  const _PreviewTag({required this.label, this.color});

  final String label;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final fg = color ?? context.colorScheme.primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: ShapeDecoration(
        color: fg.withValues(alpha: 0.12),
        shape: AppShape.xs,
      ),
      child: Text(
        label,
        style: AppTextStyle.caption2
            .of(context, emphasized: true)
            .copyWith(color: fg),
      ),
    );
  }
}

class _SecondaryArticlePreviewCard extends StatelessWidget {
  const _SecondaryArticlePreviewCard();

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return FrostedCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'A Towel · 星际搭车客的毛巾',
            style: AppTextStyle.headline
                .of(context)
                .copyWith(color: scheme.onSurface, height: 1.3),
          ),
          const SizedBox(height: 6),
          const _BilingualExcerpt(
            zh: '《指南》说，毛巾大概是星际搭车客所能随身携带的最具实用价值之物。',
            en: 'A towel, it says, is about the most massively useful thing an interstellar hitchhiker can have.',
            zhFontSize: 14,
          ),
        ],
      ),
    );
  }
}

class _ReadingSampleCard extends StatelessWidget {
  const _ReadingSampleCard();

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return FrostedCard(
      padding: const EdgeInsets.all(15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Mostly Harmless · 基本无害',
            style: AppTextStyle.headline
                .of(context)
                .copyWith(color: scheme.onSurface, height: 1.35),
          ),
          const SizedBox(height: 8),
          const _BilingualExcerpt(
            zh: '福特·派法特在地球滞留了十五年，把原本仅有“无害”的词条扩写成篇；经编辑删改后，最终只留下四个字：“基本无害”。',
            en: 'After fifteen years on Earth, Ford Prefect\'s revised entry for the planet was cut down to just two words: "Mostly harmless."',
          ),
          const SizedBox(height: 8),
          Text(
            'Chapter 6 · 第 6 章 · Betelgeuse Seven',
            style: AppTextStyle.caption1
                .of(context)
                .copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _ClosingTextPreviewCard extends StatelessWidget {
  const _ClosingTextPreviewCard();

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return FrostedCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'The Ultimate Answer · 42',
            style: AppTextStyle.headline
                .of(context)
                .copyWith(color: scheme.onSurface, height: 1.35),
          ),
          const SizedBox(height: 8),
          const _BilingualExcerpt(
            zh: '“深思”整整运算了 750 万年，以无穷的庄严与平静给出了生命、宇宙以及一切的终极答案——42。',
            en: '"Forty-two," said Deep Thought, with infinite majesty and calm, after seven and a half million years of calculation.',
            zhFontSize: 15,
          ),
        ],
      ),
    );
  }
}

class _SpectrumPreviewCard extends StatelessWidget {
  const _SpectrumPreviewCard();

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    return FrostedCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            height: 112,
            width: double.infinity,
            decoration: ShapeDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: dark
                    ? const [
                        Color(0xFF0A4D8C),
                        Color(0xFF1A7F7A),
                        Color(0xFFD96B27),
                      ]
                    : const [
                        Color(0xFF1D74F5),
                        Color(0xFF12B886),
                        Color(0xFFFF7A45),
                      ],
              ),
              shape: AppShape.all(AppCorner.md),
            ),
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: ShapeDecoration(
                        color: Colors.white.withValues(alpha: 0.24),
                        shape: AppShape.full,
                      ),
                      child: const Text(
                        "DON'T PANIC",
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.8,
                        ),
                      ),
                    ),
                    const Spacer(),
                    const Text(
                      '42 · ZZ9',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                const Text(
                  'Heart of Gold · 黄金之心号启动无限非概率引擎，将星光折出意想不到的弧度',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    height: 1.35,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          _BilingualExcerpt(
            zh: '把这张星区渐变卡滑到底栏背后，拖动或按压胶囊即可观察折射、磨砂与水滴色散。',
            en: 'Infinite Improbability Drive — slide this spectrum card under the dock to inspect glass refraction and dispersion.',
            zhFontSize: 13.5,
            zhColor: scheme.onSurfaceVariant,
          ),
        ],
      ),
    );
  }
}

class _ColorRibbonPreviewCard extends StatelessWidget {
  const _ColorRibbonPreviewCard();

  static const _swatches = <Color>[
    Color(0xFF2563EB),
    Color(0xFF06B6D4),
    Color(0xFF10B981),
    Color(0xFFF59E0B),
    Color(0xFFEF4444),
    Color(0xFFA855F7),
  ];

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return FrostedCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Infinite Improbability Spectrum · 6 色色带',
            style: AppTextStyle.subheadline
                .of(context, emphasized: true)
                .copyWith(color: scheme.onSurface),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              for (var i = 0; i < _swatches.length; i++) ...[
                Expanded(
                  child: Container(
                    height: 54,
                    decoration: ShapeDecoration(
                      color: _swatches[i],
                      shape: AppShape.all(AppCorner.sm),
                    ),
                  ),
                ),
                if (i < _swatches.length - 1) const SizedBox(width: 6),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _DarkContrastPreviewCard extends StatelessWidget {
  const _DarkContrastPreviewCard();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: ShapeDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF141824), Color(0xFF1E293B), Color(0xFF0F172A)],
        ),
        shape: AppShape.all(AppCorner.lg),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: ShapeDecoration(
                  color: const Color(0xFF38BDF8).withValues(alpha: 0.22),
                  shape: AppShape.full,
                ),
                child: const Text(
                  'DEEP SPACE',
                  style: TextStyle(
                    color: Color(0xFF7DD3FC),
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: ShapeDecoration(
                  color: const Color(0xFFF472B6).withValues(alpha: 0.22),
                  shape: AppShape.full,
                ),
                child: const Text(
                  '深空尺度',
                  style: TextStyle(
                    color: Color(0xFFF9A8D4),
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          const Text(
            'Space is big. · 太空无比辽阔',
            style: TextStyle(
              color: Colors.white,
              fontSize: 15,
              fontWeight: FontWeight.w600,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '你或许觉得从家走到药店的路已经够远了，但跟太空比起来，那简直连零头都算不上。',
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.84),
              fontSize: 13.5,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.only(left: 8),
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(
                  color: const Color(0xFF7DD3FC).withValues(alpha: 0.5),
                  width: 2,
                ),
              ),
            ),
            child: Text(
              "You just won't believe how vastly, hugely, mind-bogglingly big it is. That's just peanuts to space.",
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.64),
                fontSize: 12.5,
                height: 1.42,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FarewellPreviewCard extends StatelessWidget {
  const _FarewellPreviewCard();

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return FrostedCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'So Long, and Thanks for All the Fish',
            style: AppTextStyle.headline
                .of(context)
                .copyWith(color: scheme.onSurface, height: 1.3),
          ),
          const SizedBox(height: 6),
          const _BilingualExcerpt(
            zh: '在地球的智慧物种中，海豚排在第二位，人类只排第三。临走前它们最后一次跃出水面，留下赠言：“再见，谢谢你们的鱼。”',
            en: 'The last ever dolphin message was misinterpreted as a surprisingly sophisticated double-backwards-somersault: "So long, and thanks for all the fish."',
            zhFontSize: 14,
          ),
        ],
      ),
    );
  }
}

class _ControlPanel extends StatelessWidget {
  const _ControlPanel({
    required this.glassEnabled,
    required this.style,
    required this.frost,
    required this.refraction,
    required this.bottomInset,
    required this.onGlassEnabledChanged,
    required this.onStyleChanged,
    required this.onPresetSelected,
    required this.onFrostChanged,
    required this.onFrostEnd,
    required this.onStepFrost,
    required this.onRefractionChanged,
    required this.onRefractionEnd,
    required this.onStepRefraction,
  });

  final bool glassEnabled;
  final DockGlassPreset style;
  final double frost;
  final double refraction;
  final double bottomInset;
  final ValueChanged<bool> onGlassEnabledChanged;
  final ValueChanged<DockGlassPreset> onStyleChanged;
  final void Function(double frost, double refraction) onPresetSelected;
  final ValueChanged<double> onFrostChanged;
  final ValueChanged<double> onFrostEnd;
  final ValueChanged<double> onStepFrost;
  final ValueChanged<double> onRefractionChanged;
  final ValueChanged<double> onRefractionEnd;
  final ValueChanged<double> onStepRefraction;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final frostPct = (frost * 100).round();
    final refractPct = (refraction * 100).round();
    final controlScaler = MediaQuery.textScalerOf(context).clamp(
      minScaleFactor: 0.9,
      maxScaleFactor: 1.1,
    );

    return MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: controlScaler),
      child: Container(
        decoration: ShapeDecoration(
          color: context.surfaceLevel.next.colorOf(scheme),
          shape: const RoundedSuperellipseBorder(
            borderRadius: BorderRadius.vertical(
              top: Radius.circular(AppCorner.xl),
            ),
          ),
          shadows: [
            BoxShadow(
              color: scheme.shadow.withValues(
                alpha: scheme.brightness == Brightness.dark ? 0.36 : 0.08,
              ),
              blurRadius: 18,
              offset: const Offset(0, -4),
            ),
          ],
        ),
        padding: EdgeInsets.fromLTRB(20, 16, 20, bottomInset + 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!glassEnabled) ...[
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: ShapeDecoration(
                  color: scheme.primary.withValues(alpha: 0.10),
                  shape: AppShape.all(AppCorner.md),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '底栏液态玻璃已关闭，开启后即可实时生效',
                        style: AppTextStyle.footnote
                            .of(context)
                            .copyWith(color: scheme.onSurface),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Switch(
                      key: const ValueKey('dock-glass-enable-switch'),
                      value: glassEnabled,
                      onChanged: onGlassEnabledChanged,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
            ],
            FrostedSegmentedControl<DockGlassPreset>(
              value: style,
              onChanged: onStyleChanged,
              segments: const [
                (DockGlassPreset.prism, 'Prism 磨砂'),
                (DockGlassPreset.crystal, '清透液态玻璃'),
              ],
            ),
            const SizedBox(height: 14),
            if (style == DockGlassPreset.prism) ...[
              Text(
                '当前使用 Prism 默认磨砂胶囊，在密集文字上方保持高对比度。切换到「清透液态玻璃」后可分别调节磨砂程度与边缘折射强度。',
                style: AppTextStyle.footnote.of(context).copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 10),
              FilledButton(
                key: const ValueKey('dock-glass-try-crystal'),
                onPressed: () => onStyleChanged(DockGlassPreset.crystal),
                child: const Text('切换为清透液态玻璃'),
              ),
            ] else ...[
              Row(
                children: [
                  _PresetChip(
                    label: '纯透强折射',
                    active: frostPct == 0 && refractPct == 100,
                    onTap: () => onPresetSelected(0.0, 1.0),
                  ),
                  const SizedBox(width: 8),
                  _PresetChip(
                    label: '轻雾清透',
                    active: frostPct == 20 && refractPct == 85,
                    onTap: () => onPresetSelected(0.20, 0.85),
                  ),
                  const SizedBox(width: 8),
                  _PresetChip(
                    label: '柔雾玻璃',
                    active: frostPct == 55 && refractPct == 60,
                    onTap: () => onPresetSelected(0.55, 0.60),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _GlassSliderRow(
                sliderKey: const ValueKey('dock-frost-slider'),
                title: '磨砂效果',
                valueText: '$frostPct%',
                leftLabel: '透明',
                rightLabel: '磨砂',
                value: frost,
                onChanged: onFrostChanged,
                onChangeEnd: onFrostEnd,
                onTapLeft: () => onStepFrost(-0.1),
                onTapRight: () => onStepFrost(0.1),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Container(
                  height: 0.5,
                  color: scheme.outlineVariant.withValues(alpha: 0.45),
                ),
              ),
              _GlassSliderRow(
                sliderKey: const ValueKey('dock-refraction-slider'),
                title: '玻璃折射',
                valueText: '$refractPct%',
                leftLabel: '无折射',
                rightLabel: '强折射',
                value: refraction,
                onChanged: onRefractionChanged,
                onChangeEnd: onRefractionEnd,
                onTapLeft: () => onStepRefraction(-0.1),
                onTapRight: () => onStepRefraction(0.1),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PresetChip extends StatelessWidget {
  const _PresetChip({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return Expanded(
      child: FrostedTapSurface(
        pill: true,
        fill: active
            ? scheme.primary.withValues(alpha: 0.16)
            : scheme.onSurface.withValues(alpha: 0.06),
        onPressed: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 6),
          child: Text(
            label,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyle.caption1
                .of(context, emphasized: active)
                .copyWith(
                  color: active ? scheme.primary : scheme.onSurfaceVariant,
                ),
          ),
        ),
      ),
    );
  }
}

class _GlassSliderRow extends StatelessWidget {
  const _GlassSliderRow({
    required this.sliderKey,
    required this.title,
    required this.valueText,
    required this.leftLabel,
    required this.rightLabel,
    required this.value,
    required this.onChanged,
    required this.onChangeEnd,
    required this.onTapLeft,
    required this.onTapRight,
  });

  final Key sliderKey;
  final String title;
  final String valueText;
  final String leftLabel;
  final String rightLabel;
  final double value;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;
  final VoidCallback onTapLeft;
  final VoidCallback onTapRight;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Text(
              title,
              style: AppTextStyle.subheadline
                  .of(context, emphasized: true)
                  .copyWith(color: scheme.onSurface),
            ),
            const Spacer(),
            Text(
              valueText,
              style: AppTextStyle.footnote
                  .of(context, emphasized: true)
                  .toTabular
                  .copyWith(color: scheme.primary),
            ),
          ],
        ),
        const SizedBox(height: 2),
        Row(
          children: [
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTapLeft,
              child: SizedBox(
                width: 44,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    leftLabel,
                    maxLines: 1,
                    softWrap: false,
                    style: AppTextStyle.caption1
                        .of(context)
                        .copyWith(color: scheme.onSurfaceVariant),
                  ),
                ),
              ),
            ),
            Expanded(
              child: Slider(
                key: sliderKey,
                value: value.clamp(0.0, 1.0),
                min: 0.0,
                max: 1.0,
                divisions: 20,
                label: valueText,
                onChanged: onChanged,
                onChangeEnd: onChangeEnd,
              ),
            ),
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTapRight,
              child: SizedBox(
                width: 44,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    rightLabel,
                    textAlign: TextAlign.end,
                    maxLines: 1,
                    softWrap: false,
                    style: AppTextStyle.caption1
                        .of(context)
                        .copyWith(color: scheme.onSurfaceVariant),
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
