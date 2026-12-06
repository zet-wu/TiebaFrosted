import 'dart:math' as math;
import 'dart:ui' show Size;

/// 宽高比（宽 / 高）。
double? aspectRatioOf(int width, int height) {
  if (width <= 0 || height <= 0) return null;
  return width / height;
}

/// 长图判定：高宽比达到 2.2 的长条图，列表里再怎么等比也塞不进一屏。
bool isLongImage(double? aspect) =>
    aspect != null && aspect > 0 && 1 / aspect >= 2.2;

/// 列表里的单图预览尺寸：
/// - 普通图按真实宽高比铺满可用宽度，不作裁切；
/// - 长图按宽度铺满、高度截到 [maxHeight]（只能露开头一段，靠查看器放大看细节）。
({double width, double height, bool cropped}) imagePreviewSize({
  required double maxWidth,
  required double? aspect,
  required double maxHeight,
}) {
  if (maxWidth <= 0) return (width: 0, height: 0, cropped: false);
  final ratio = (aspect != null && aspect > 0) ? aspect : 4 / 3;
  final natural = maxWidth / ratio;
  if (natural > maxHeight) {
    return (width: maxWidth, height: maxHeight, cropped: true);
  }
  return (width: maxWidth, height: natural, cropped: false);
}

/// 帖子卡片里九宫格「单图」的尺寸。
///
/// 可用宽度不超过 320 时与改造前逐像素一致（宽 160..320、高 110..220，
/// 在手机上就是 `0.78 × 可用宽度`）；平板把内容列放宽后单图跟着放大，
/// 宽度上限由 [maxContentWidth] 给出，高度上限按放大倍数同比放宽，
/// 免得一张竖图在宽列里占掉两屏。
({double width, double height}) gridSingleImageSize({
  required double availableWidth,
  required double? aspect,
  required double maxContentWidth,
}) {
  const baseCap = 320.0;
  final cap = (maxContentWidth * 0.78).clamp(160.0, double.infinity);
  final width = (availableWidth * 0.78).clamp(160.0, cap);
  final heightCap = width > baseCap ? 220.0 * width / baseCap : 220.0;
  final ratio = (aspect != null && aspect > 0) ? aspect : 16 / 10;
  return (width: width, height: (width / ratio).clamp(110.0, heightCap));
}

/// 查看器里长图的初始放大倍率：把 contain 后那条窄图撑满画布宽度，
/// 让文字一开始就看得清；普通图维持 1.0（完整居中显示）。
double longImageAutoScale({
  required double? aspect,
  required Size viewport,
  double maxScale = 3.0,
}) {
  if (!isLongImage(aspect) || viewport.width <= 0 || viewport.height <= 0) {
    return 1.0;
  }
  final displayedWidth = viewport.height * aspect!;
  if (displayedWidth <= 0) return 1.0;
  return (viewport.width / displayedWidth).clamp(1.0, maxScale);
}

/// 图片在画布里真正占的尺寸（`BoxFit.contain`，1× 时）。
///
/// 拿不到宽高比时按铺满画布处理，平移范围与旧行为一致（可以拖进留白）。
Size containedImageSize({required Size viewport, required double? aspect}) {
  if (viewport.width <= 0 || viewport.height <= 0) return Size.zero;
  final ratio = (aspect != null && aspect > 0) ? aspect : null;
  if (ratio == null) return viewport;
  final width = math.min(viewport.width, viewport.height * ratio);
  return Size(width, width / ratio);
}

/// 放大后单轴允许的平移范围（画布坐标）。
///
/// - 内容放大后仍比画布窄：锁在居中位置（`min == max`），拖不出左右 / 上下留白；
/// - 否则夹在「内容刚好盖住画布」的区间里，可以一屏接一屏地看完整张长图。
({double min, double max}) panBoundsForAxis({
  required double scale,
  required double viewportExtent,
  required double contentExtent,
}) {
  if (scale <= 0 || viewportExtent <= 0 || contentExtent <= 0) {
    return (min: 0, max: 0);
  }
  if (contentExtent * scale <= viewportExtent) {
    final centered = viewportExtent * (1 - scale) / 2;
    return (min: centered, max: centered);
  }
  return (
    min: viewportExtent - scale * (viewportExtent + contentExtent) / 2,
    max: -scale * (viewportExtent - contentExtent) / 2,
  );
}

/// 长图放大后的竖向拖动权重：手指走 1 像素，长图内容走 1.6 像素，
/// 一屏接一屏地看不用反复倒手；普通图保持 1:1，定位细节不飘。
double verticalPanWeight(double? aspect) => isLongImage(aspect) ? 1.6 : 1.0;

/// 判断放大态图片在横向手势方向 [dx] 上是否仍有可平移余量：
/// - `dx < 0`（手指向左滑，看图片右侧 / 翻下一张）：`translationX > bounds.min + tolerance` 时可继续平移；
/// - `dx > 0`（手指向右滑，看图片左侧 / 翻上一张）：`translationX < bounds.max - tolerance` 时可继续平移。
///
/// 长图自动铺满屏宽时 `bounds.min == bounds.max`，两个方向均返回 `false`，
/// 允许用户直接左右横滑切到其余楼层的图片，而竖向拖动仍专心阅读长图。
bool canPanHorizontally({
  required double dx,
  required double scale,
  required double translationX,
  required double viewportWidth,
  required double contentWidth,
  double tolerance = 1.0,
}) {
  if (dx == 0 || scale <= 1.04) return false;
  final bounds = panBoundsForAxis(
    scale: scale,
    viewportExtent: viewportWidth,
    contentExtent: contentWidth,
  );
  if (dx < 0) return translationX > bounds.min + tolerance;
  return translationX < bounds.max - tolerance;
}
