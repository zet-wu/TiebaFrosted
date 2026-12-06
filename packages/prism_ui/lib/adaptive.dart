import 'package:flutter/widgets.dart';

/// The window's size class in Material 3's terms, cut where a page's own
/// column fits: [SideSheet] holds 360..560 and the navigation sidebar 48 or
/// 220, so from 600 up a page has room to stand beside something.
enum WindowSize { compact, medium, expanded, large }

const double compactMaxWidth = 600;
const double mediumMaxWidth = 840;
const double expandedMaxWidth = 1200;

/// A real tablet, or an unfolded foldable: wide and tall at once, whichever
/// way it is turned. A phone on its side is wide but its shortest side stays
/// in the 360s, so it is not one of these.
const double tabletMinShortestSide = 600;

/// Two columns take the master's 320..460 and still leave the detail a
/// comfortable reading width.
const double twoPaneMinWidth = 720;

/// The widest a picture or a video is drawn in a content column, so a wide
/// column does not turn a 4:3 photo into something a screen tall.
const double mediaMaxWidth = 720;

const double _mediumContentWidth = 680;
const double _expandedContentWidth = 760;
const double _largeContentWidth = 840;

WindowSize windowSizeOf(double width) {
  if (width < compactMaxWidth) {
    return WindowSize.compact;
  }
  if (width < mediumMaxWidth) {
    return WindowSize.medium;
  }
  if (width < expandedMaxWidth) {
    return WindowSize.expanded;
  }
  return WindowSize.large;
}

extension AdaptiveView on BuildContext {
  WindowSize get windowSize => windowSizeOf(MediaQuery.sizeOf(this).width);

  /// Whether navigation takes a sidebar: a tablet keeps one whichever way it
  /// is turned, so the shortest side decides it, not the width.
  bool get usesNavigationRail =>
      MediaQuery.sizeOf(this).shortestSide >= tabletMinShortestSide;

  /// Whether a page can stand beside its own list.
  bool get canShowTwoPane =>
      usesNavigationRail && MediaQuery.sizeOf(this).width >= twoPaneMinWidth;

  /// The width a page centres its content within. A phone, including one on
  /// its side, gets the whole screen, so nothing moves from where it is now.
  double get contentMaxWidth {
    if (!usesNavigationRail) {
      return double.infinity;
    }
    return switch (windowSize) {
      WindowSize.compact => double.infinity,
      WindowSize.medium => _mediumContentWidth,
      WindowSize.expanded => _expandedContentWidth,
      WindowSize.large => _largeContentWidth,
    };
  }

  /// A page's horizontal inset. A phone keeps the 14 it has; a content column
  /// opens up as it grows.
  double get pageHorizontalPadding {
    if (!usesNavigationRail) {
      return 14;
    }
    return switch (windowSize) {
      WindowSize.compact => 14,
      WindowSize.medium => 20,
      WindowSize.expanded => 24,
      WindowSize.large => 32,
    };
  }
}

/// How many tiles a grid fits across [availableWidth], so a count fixed for a
/// phone does not leave a tablet with tiles a phone wide.
int gridColumnsFor(
  double availableWidth, {
  double minTile = 160,
  int min = 1,
  int max = 6,
}) {
  if (!availableWidth.isFinite || availableWidth <= 0) {
    return min;
  }
  return (availableWidth / minTile).floor().clamp(min, max);
}

/// The width a picture or a video may take inside [availableWidth].
double mediaMaxWidthFor(double availableWidth) {
  if (!availableWidth.isFinite) {
    return mediaMaxWidth;
  }
  return availableWidth.clamp(0, mediaMaxWidth);
}

/// Centres [child] in a content column no wider than the page may use, filling
/// what is left over with [backgroundColor] when one is given.
///
/// A page keeps the width it has today on a phone ([contentMaxWidth] is
/// infinite there), so this only narrows a real tablet. The child still gets
/// tight constraints, as it would have had full width: a `PrismScaffold` frame
/// is a `Stack` of `Positioned` children and collapses under loose ones.
class ContentColumn extends StatelessWidget {
  const ContentColumn({super.key, required this.child, this.backgroundColor});

  final Widget child;

  /// Paints the gutters beside the column, for a page that would otherwise
  /// show through to whatever it was pushed over.
  final Color? backgroundColor;

  @override
  Widget build(BuildContext context) {
    final maxWidth = context.contentMaxWidth;
    final background = backgroundColor;
    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.maxWidth;
        final width = maxWidth < available ? maxWidth : available;
        final column = Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            width: width,
            height: constraints.hasBoundedHeight ? constraints.maxHeight : null,
            child: child,
          ),
        );
        if (background == null || width >= available) {
          return column;
        }
        return ColoredBox(color: background, child: column);
      },
    );
  }
}
