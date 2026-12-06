import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../../core/emoticons.dart';
import '../../core/html_text.dart';
import '../image_fit.dart';
import 'glyphs.dart';
import 'press_scale.dart';
import 'remote_image.dart';

/// 贴吧富文本渲染器：支持纯文本、表情、@提及、超链接、图片网格与视频卡片。
class TiebaRichContent extends StatelessWidget {
  const TiebaRichContent({
    super.key,
    required this.nodes,
    this.style,
    this.linkColor,
    this.maxLines,
    this.hideMedia = false,
    this.onLinkTap,
    this.onAtTap,
    this.onImageTap,
    this.onVideoTap,
  });

  final List<TiebaRichNode> nodes;
  final TextStyle? style;
  final Color? linkColor;
  final int? maxLines;
  final bool hideMedia;
  final void Function(String url)? onLinkTap;
  final void Function(int uid, String name)? onAtTap;
  final void Function(List<RichImageNode> images, int index)? onImageTap;
  final void Function(RichVideoNode video)? onVideoTap;

  @override
  Widget build(BuildContext context) {
    if (nodes.isEmpty) return const SizedBox.shrink();
    final baseStyle =
        style ??
        AppTextStyle.body
            .of(context)
            .copyWith(color: context.colorScheme.onSurface);

    // 将行内节点与块级媒体按顺序分段渲染
    final blocks = <Widget>[];
    final inlineBuf = <TiebaRichNode>[];
    final allImages = nodes.whereType<RichImageNode>().toList();

    void flushInline() {
      if (inlineBuf.isEmpty) return;
      final copy = List<TiebaRichNode>.of(inlineBuf);
      inlineBuf.clear();
      final trimmed = _trimInlineNodes(copy);
      if (trimmed.isEmpty) return;
      blocks.add(
        _InlineRichText(
          nodes: trimmed,
          style: baseStyle,
          linkColor: linkColor,
          maxLines: maxLines,
          onLinkTap: onLinkTap,
          onAtTap: onAtTap,
        ),
      );
    }

    for (final node in nodes) {
      if (node is RichImageNode) {
        if (hideMedia) continue;
        flushInline();
        final idx = allImages.indexOf(node);
        blocks.add(
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: _SingleRichImage(
              image: node,
              onTap: onImageTap == null
                  ? null
                  : () => onImageTap!(allImages, idx < 0 ? 0 : idx),
            ),
          ),
        );
      } else if (node is RichVideoNode) {
        if (hideMedia) continue;
        flushInline();
        blocks.add(
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: _RichVideoBox(
              video: node,
              onTap: onVideoTap == null ? null : () => onVideoTap!(node),
            ),
          ),
        );
      } else if (node is RichVoiceNode) {
        flushInline();
        blocks.add(
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: ShapeDecoration(
                color: context.surfaceLevel.next.colorOf(context.colorScheme),
                shape: AppShape.md,
              ),
              child: Text(
                '语音消息 ${(node.durationMs / 1000).ceil()}″',
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: context.colorScheme.primary),
              ),
            ),
          ),
        );
      } else {
        inlineBuf.add(node);
      }
    }
    flushInline();

    if (blocks.isEmpty) return const SizedBox.shrink();
    if (blocks.length == 1) return blocks.first;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < blocks.length; i++) ...[
          if (i > 0) const SizedBox(height: 4),
          blocks[i],
        ],
      ],
    );
  }

  /// 去掉首尾的空文本节点。
  ///
  /// 用下标扫描而不是反复 `removeAt(0)`：后者是 O(n²)，节点多时会卡在开头。
  List<TiebaRichNode> _trimInlineNodes(List<TiebaRichNode> input) {
    var start = 0;
    var end = input.length;
    while (start < end && _isBlankText(input[start])) {
      start++;
    }
    while (end > start && _isBlankText(input[end - 1])) {
      end--;
    }
    return input.sublist(start, end);
  }

  static bool _isBlankText(TiebaRichNode node) =>
      node is RichTextNode && node.text.trim().isEmpty;
}

/// 内容有多长（字符数，媒体节点按 1 计）。
///
/// 用来决定要不要折叠：贴吧主楼动辄几万字，一次性排版会让首屏卡住好几秒，
/// 而提前折起来只断前几十行就能立刻出来。
int richContentCharCount(List<TiebaRichNode> nodes) {
  var total = 0;
  for (final node in nodes) {
    total += switch (node) {
      RichTextNode(:final text) => text.length,
      RichLinkNode(:final label, :final url) =>
        (label.isEmpty ? url : label).length,
      RichAtNode(:final text) => text.length,
      _ => 1,
    };
  }
  return total;
}

class _InlineRichText extends StatefulWidget {
  const _InlineRichText({
    required this.nodes,
    required this.style,
    this.linkColor,
    this.maxLines,
    this.onLinkTap,
    this.onAtTap,
  });

  final List<TiebaRichNode> nodes;
  final TextStyle style;
  final Color? linkColor;
  final int? maxLines;
  final void Function(String url)? onLinkTap;
  final void Function(int uid, String name)? onAtTap;

  @override
  State<_InlineRichText> createState() => _InlineRichTextState();
}

class _InlineRichTextState extends State<_InlineRichText> {
  List<TapGestureRecognizer> _recognizers = [];

  /// 上一次算好的 span 列表与它的输入。
  ///
  /// 长帖里每层楼可能有成百上千个节点，原来每次 build 都重建一遍 span 和
  /// recognizer（还要先全销毁），滚动或任何 setState 都会白烧一次。输入没变
  /// 就复用。
  List<InlineSpan>? _spans;
  ({
    List<TiebaRichNode> nodes,
    TextStyle style,
    Color accent,
    double emoSize,
    Object? link,
    Object? at,
  })?
  _spansFor;

  @override
  void dispose() {
    _disposeSpans();
    super.dispose();
  }

  void _disposeSpans() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers = [];
    _spans = null;
    _spansFor = null;
  }

  TapGestureRecognizer _makeTap(VoidCallback onTap) {
    final r = TapGestureRecognizer()..onTap = onTap;
    _recognizers.add(r);
    return r;
  }

  @override
  Widget build(BuildContext context) {
    final accent = widget.linkColor ?? context.colorScheme.primary;
    final emoSize = (widget.style.fontSize ?? 16.0) * 1.25;
    final key = (
      nodes: widget.nodes,
      style: widget.style,
      accent: accent,
      emoSize: emoSize,
      link: widget.onLinkTap,
      at: widget.onAtTap,
    );
    if (_spans == null || _spansFor != key) {
      _disposeSpans();
      _spansFor = key;
      _spans = _buildSpans(accent, emoSize);
    }

    return Text.rich(
      TextSpan(style: widget.style, children: _spans),
      maxLines: widget.maxLines,
      overflow: widget.maxLines == null
          ? TextOverflow.clip
          : TextOverflow.ellipsis,
    );
  }

  List<InlineSpan> _buildSpans(Color accent, double emoSize) {
    final spans = <InlineSpan>[];

    for (final node in widget.nodes) {
      switch (node) {
        case RichTextNode(:final text):
          spans.add(TextSpan(text: text));
        case RichLinkNode(:final label, :final url):
          spans.add(
            TextSpan(
              text: label.isNotEmpty ? label : url,
              style: widget.style.copyWith(color: accent),
              recognizer: widget.onLinkTap == null
                  ? null
                  : _makeTap(() => widget.onLinkTap!(url)),
            ),
          );
        case RichAtNode(:final text, :final uid):
          spans.add(
            TextSpan(
              text: text,
              style: widget.style.copyWith(
                color: accent,
                fontWeight: FontWeight.w500,
              ),
              recognizer: widget.onAtTap == null
                  ? null
                  : _makeTap(() => widget.onAtTap!(uid, text)),
            ),
          );
        case RichEmoticonNode(:final id, :final name):
          final url = TiebaEmoticons.urlForId(id);
          if (url.isEmpty) {
            spans.add(TextSpan(text: '#($name)'));
          } else {
            spans.add(
              WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 1),
                  child: TiebaEmoticonImage(
                    url: url,
                    size: emoSize,
                    fallbackName: name,
                    fallbackStyle: widget.style,
                  ),
                ),
              ),
            );
          }
        case RichImageNode():
        case RichVideoNode():
        case RichVoiceNode():
          break;
      }
    }

    return spans;
  }
}

/// 超长内容先折起来，点「展开全文」再看全部。
///
/// 贴吧主楼动辄几万字，一次把全文交给 `Text.rich` 会让首屏排版卡好几秒——
/// 折叠时把 [collapsedLines] 当 `maxLines` 传下去，Flutter 只断这几行就收工，
/// 内容没变形状，只是先不给全文排版。字数没到 [collapseAfter] 的完全不受影响。
class CollapsibleRichContent extends StatefulWidget {
  const CollapsibleRichContent({
    super.key,
    required this.nodes,
    this.style,
    this.hideMedia = false,
    this.collapseAfter = 2400,
    this.collapsedLines = 30,
    this.onLinkTap,
    this.onAtTap,
    this.onImageTap,
    this.onVideoTap,
  });

  final List<TiebaRichNode> nodes;
  final TextStyle? style;
  final bool hideMedia;

  /// 超过这么多字符才折叠。
  final int collapseAfter;

  /// 折叠时先显示多少行。
  final int collapsedLines;

  final void Function(String url)? onLinkTap;
  final void Function(int uid, String name)? onAtTap;
  final void Function(List<RichImageNode> images, int index)? onImageTap;
  final void Function(RichVideoNode video)? onVideoTap;

  @override
  State<CollapsibleRichContent> createState() => _CollapsibleRichContentState();
}

class _CollapsibleRichContentState extends State<CollapsibleRichContent> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final chars = richContentCharCount(widget.nodes);
    final collapsible = chars > widget.collapseAfter;
    final collapsed = collapsible && !_expanded;

    final content = TiebaRichContent(
      nodes: widget.nodes,
      style: widget.style,
      // 折叠时连图一起先不发：超长帖卡住的主因是几十张图同时解码下载，
      // 只限文字行数并不能救首屏。「展开全文」本来就是「看全部内容」。
      hideMedia: widget.hideMedia || collapsed,
      // 折叠时只排这些行；展开或本来就短就排全文。
      maxLines: collapsed ? widget.collapsedLines : null,
      onLinkTap: widget.onLinkTap,
      onAtTap: widget.onAtTap,
      onImageTap: widget.onImageTap,
      onVideoTap: widget.onVideoTap,
    );
    if (!collapsible) {
      return content;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        content,
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: TextButton(
            onPressed: () => setState(() => _expanded = !_expanded),
            child: Text(
              _expanded ? '收起' : '展开全文（约 $chars 字）',
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(
                    color: context.colorScheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 一张图实际要解码多少像素宽。///
/// 以前各处的上限写死成 1080 / 768 / 540，平板把内容列放宽、屏幕 DPR 又高
/// （2.5～3）时，图片会被拉伸到两三倍显示尺寸，看起来发糊。这里按「显示宽度
/// × 设备像素比」算，[cap] 只用来兜住极端尺寸，不再当常态上限用。
int _decodeWidthFor(
  BuildContext context,
  double logicalWidth, {
  int cap = 2048,
}) {
  final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 2.0;
  if (!logicalWidth.isFinite || logicalWidth <= 0) {
    return cap;
  }
  return (logicalWidth * dpr).round().clamp(1, cap);
}

class _SingleRichImage extends StatelessWidget {
  const _SingleRichImage({required this.image, this.onTap});

  final RichImageNode image;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final aspect = aspectRatioOf(image.width, image.height);
    // 长图列表里只能露开头一段；上限取屏幕高度的 55%，比一屏短也够看清第一段。
    final maxHeight = MediaQuery.sizeOf(context).height * 0.55;
    final box = LayoutBuilder(
      builder: (context, constraints) {
        // 正文单图跟着内容列走，但不超过 [mediaMaxWidth]，免得宽列里一张
        // 4:3 的图就占掉一屏高。手机上的可用宽度本来就小于这个上限，原样不变。
        final maxW = mediaMaxWidthFor(
          constraints.maxWidth.isFinite ? constraints.maxWidth : 320.0,
        );
        final size = imagePreviewSize(
          maxWidth: maxW,
          aspect: aspect,
          maxHeight: maxHeight,
        );
        final isUltraLong = image.width > 0 && image.height > image.width * 3;
        final preview = RemoteImage(
          url: image.url,
          width: size.width,
          height: size.height,
          // 解码宽度跟着实际显示尺寸走：原来写死 1080，平板宽列 + 高 DPR 上会糊。
          maxCacheWidth: isUltraLong
              ? 480
              : _decodeWidthFor(context, size.width),
          // 尺寸按真实宽高比算好了，普通图不会裁；长图靠顶部对齐露出开头。
          fit: size.cropped ? BoxFit.cover : BoxFit.contain,
          alignment: Alignment.topCenter,
          radius: AppCorner.md,
        );
        if (!size.cropped) return preview;
        return Stack(
          children: [
            preview,
            Positioned(
              right: 8,
              bottom: 8,
              child: DecoratedBox(
                decoration: const ShapeDecoration(
                  color: Color(0x77000000),
                  shape: AppShape.full,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  child: Text(
                    '长图',
                    style: AppTextStyle.caption2
                        .of(context)
                        .copyWith(color: const Color(0xFFFFFFFF)),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
    if (onTap == null) return box;
    return PressScale(
      scale: 0.97,
      child: GestureDetector(onTap: onTap, child: box),
    );
  }
}

class _RichVideoBox extends StatelessWidget {
  const _RichVideoBox({required this.video, this.onTap});

  final RichVideoNode video;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final aspect = (video.width > 0 && video.height > 0)
        ? (video.width / video.height).clamp(0.6, 2.0)
        : 16 / 9;
    // 视频封面同样不超过内容列的媒体上限，16:9 才不会在宽列里撑成一整屏。
    final child = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: mediaMaxWidth),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppCorner.md),
        child: AspectRatio(
          aspectRatio: aspect,
          child: Stack(
            fit: StackFit.expand,
            children: [
              RemoteImage(
                url: video.coverUrl,
                cacheWidth: 768,
                fit: BoxFit.cover,
              ),
              const ColoredBox(color: Color(0x3D000000)),
              Center(
                child: Container(
                  width: 48,
                  height: 48,
                  alignment: Alignment.center,
                  decoration: const ShapeDecoration(
                    color: Color(0x99000000),
                    shape: AppShape.full,
                  ),
                  child: const GlyphIcon(
                    FrostedGlyphs.play,
                    size: 24,
                    color: Color(0xFFFFFFFF),
                  ),
                ),
              ),
              if (video.duration > 0)
                Positioned(
                  right: 8,
                  bottom: 8,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: const ShapeDecoration(
                      color: Color(0x99000000),
                      shape: AppShape.xs,
                    ),
                    child: Text(
                      _formatDuration(video.duration),
                      style: AppTextStyle.caption2
                          .of(context)
                          .copyWith(color: const Color(0xFFFFFFFF)),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    if (onTap == null) return child;
    return PressScale(
      scale: 0.97,
      child: GestureDetector(onTap: onTap, child: child),
    );
  }

  String _formatDuration(int sec) {
    final m = sec ~/ 60;
    final s = sec % 60;
    return '$m:${s < 10 ? '0$s' : '$s'}';
  }
}

/// 帖子卡片九宫格/多图展示（最多显示 3/6/9 张，单图按比例，多图网格）。
class TiebaImageGrid extends StatelessWidget {
  const TiebaImageGrid({
    super.key,
    required this.images,
    this.maxDisplay = 3,
    this.onTap,
  });

  final List<RichImageNode> images;
  final int maxDisplay;
  final void Function(int index)? onTap;

  @override
  Widget build(BuildContext context) {
    if (images.isEmpty) return const SizedBox.shrink();
    final shown = images.take(maxDisplay).toList();
    if (shown.length == 1) {
      final img = shown.first;
      final aspect = (img.width > 0 && img.height > 0)
          ? (img.width / img.height).clamp(0.7, 2.2)
          : 16 / 10;
      final isUltraLong = img.width > 0 && img.height > img.width * 3;
      return LayoutBuilder(
        builder: (context, constraints) {
          // 平板上内容列变宽，单图跟着放大；高度上限按放大的倍数一起放宽。
          // 可用宽度不超过 320 时，尺寸与改造前逐像素一致。
          final size = gridSingleImageSize(
            availableWidth: constraints.maxWidth,
            aspect: aspect,
            maxContentWidth: mediaMaxWidthFor(constraints.maxWidth),
          );
          return PressScale(
            scale: 0.97,
            child: GestureDetector(
              onTap: onTap == null ? null : () => onTap!(0),
              child: RemoteImage(
                url: img.url,
                width: size.width,
                height: size.height,
                maxCacheWidth: isUltraLong
                    ? 480
                    : _decodeWidthFor(context, size.width, cap: 1536),
                fit: BoxFit.cover,
                radius: AppCorner.md,
              ),
            ),
          );
        },
      );
    }

    final cols = shown.length == 2 ? 2 : 3;
    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = 6.0;
        final itemW = (constraints.maxWidth - gap * (cols - 1)) / cols;
        final itemH = cols == 2 ? itemW * 0.78 : itemW;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (var i = 0; i < shown.length; i++)
              PressScale(
                scale: 0.97,
                child: GestureDetector(
                  onTap: onTap == null ? null : () => onTap!(i),
                  child: Stack(
                    children: [
                      RemoteImage(
                        url: shown[i].url,
                        width: itemW,
                        height: itemH,
                        maxCacheWidth:
                            shown[i].width > 0 &&
                                shown[i].height > shown[i].width * 3
                            ? 360
                            : _decodeWidthFor(context, itemW, cap: 1080),
                        fit: BoxFit.cover,
                        radius: AppCorner.sm + 4,
                      ),
                      if (i == shown.length - 1 && images.length > shown.length)
                        Positioned.fill(
                          child: Container(
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: const Color(0x66000000),
                              borderRadius: BorderRadius.circular(
                                AppCorner.sm + 4,
                              ),
                            ),
                            child: Text(
                              '+${images.length - shown.length}',
                              style: AppTextStyle.headline
                                  .of(context)
                                  .copyWith(
                                    color: const Color(0xFFFFFFFF),
                                    fontWeight: FontWeight.w700,
                                  ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
