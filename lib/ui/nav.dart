import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import 'predictive_back.dart';

Future<T?> pushPage<T>(
  BuildContext context,
  Widget page, {
  bool dragBack = true,
  bool capped = true,
}) {
  return Navigator.of(context).push<T>(
    _FrostedCardPageRoute<T>(
      builder: (routeContext) {
        final host = PredictiveBackHost(child: page);
        if (!capped) return host;
        // 平板把推入的页面也收成居中的内容列：这些页面在根 Navigator 上，
        // 位于主壳的限宽列之上，不在这里收口就只有四个主格是窄的。
        return ContentColumn(
          backgroundColor: Theme.of(routeContext).scaffoldBackgroundColor,
          child: host,
        );
      },
      dragBackEnabled: dragBack,
    ),
  );
}

/// 详情类页面：宽屏进右栏，窄屏与改造前一样整页推入。
///
/// 已经在右栏里时一律推入右栏自己的 Navigator，这样「帖子 → 楼中楼 → 用户主页」
/// 的下钻留在右半边，不会盖住左边的列表。
///
/// [selection] 给列表用来标记当前选中的是哪一项。
Future<T?> openDetail<T>(
  BuildContext context,
  Widget page, {
  Object? selection,
  bool dragBack = true,
}) {
  final pane = DetailPaneScope.maybeOf(context);
  if (pane == null) {
    return pushPage<T>(context, page, dragBack: dragBack);
  }
  if (pane.owns(context)) {
    return Navigator.of(context).push<T>(
      CardPageRoute<T>(builder: (_) => page, dragBackEnabled: dragBack),
    );
  }
  if (context.canShowTwoPane) {
    pane.show((_) => page, selection: selection);
    return Future<T?>.value();
  }
  return pushPage<T>(context, page, dragBack: dragBack);
}

/// 轻量半透明看图路由：淡入 + 轻缩放，配合看图器下拉跟手关闭实时透出底层页面。
Future<T?> pushLightboxPage<T>(BuildContext context, Widget page) {
  final disableAnim = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
  return Navigator.of(context).push<T>(
    _FrostedLightboxRoute<T>(
      opaque: false,
      barrierColor: null,
      transitionDuration: disableAnim
          ? Duration.zero
          : const Duration(milliseconds: 220),
      reverseTransitionDuration: disableAnim
          ? Duration.zero
          : const Duration(milliseconds: 190),
      pageBuilder: (_, _, _) => PredictiveBackHost(child: page),
      transitionsBuilder: (context, animation, _, child) {
        if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
          return child;
        }
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        final scale = Tween<double>(begin: 0.94, end: 1.0).animate(curved);
        return FadeTransition(
          opacity: curved,
          child: ScaleTransition(scale: scale, child: child),
        );
      },
    ),
  );
}

Future<T?> openDialog<T>(BuildContext context, Widget child) =>
    showFloatingDialog<T>(context: context, child: child);

/// 覆写预测性返回的提交 / 取消收尾：
///
/// Flutter 默认的 [TransitionRoute.handleCommitBackGesture] 会在 `navigator.pop()`
/// 后强行调用 `controller.reverse(from: 1.0)`，既把已滑出的卡片跳回起点，又把
/// [CardRouteMixin.didPop] 的 300ms 弹簧替换成 ~550ms 线性匀速退场；
/// 取消手势时的 `controller.forward()` 同样走线性长时长。这里直接沿用
/// [CardRouteMixin.settleTo] 的弹簧从当前进度收尾。
class _FrostedCardPageRoute<T> extends CardPageRoute<T> {
  _FrostedCardPageRoute({required super.builder, super.dragBackEnabled});

  @override
  void handleCommitBackGesture() {
    if (isCurrent) {
      navigator?.pop();
    }
    navigator?.didStopUserGesture();
  }

  @override
  void handleCancelBackGesture() {
    final ctrl = controller;
    if (isCurrent && ctrl != null && !ctrl.isCompleted) {
      settleTo(1);
    }
    navigator?.didStopUserGesture();
  }
}

/// 看图器路由的预测性返回提交：直接从当前进度 pop 淡出，避免默认实现
/// `reverse(from: 1.0)` 造成画面先闪回不透明再退出。
class _FrostedLightboxRoute<T> extends PageRouteBuilder<T> {
  _FrostedLightboxRoute({
    required super.pageBuilder,
    required super.transitionsBuilder,
    super.transitionDuration,
    super.reverseTransitionDuration,
    super.opaque,
    super.barrierColor,
  });

  @override
  void handleCommitBackGesture() {
    if (isCurrent) {
      navigator?.pop();
    }
    navigator?.didStopUserGesture();
  }
}
