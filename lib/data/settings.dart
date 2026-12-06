import 'package:flutter/foundation.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'dock_tabs.dart';
import 'font_scale.dart';

/// 特殊强调色值：跟随色相缓慢循环。
const int accentHueCycle = -1;

/// 液态玻璃档位（关 / 标准 / 超高）。
enum LiquidGlassLevel { off, standard, ultra }

/// 帖子详情页评论区的楼层排版：卡片（每层一张卡）或融合（铺在页面上）。
enum CommentStyle { card, merged }

/// 通知中心的自动检查频率（[minutes] 为 0 表示只在打开时拉取）。
enum NotifyInterval {
  off(0, '关闭（只在下拉时拉取）'),
  five(5, '每 5 分钟'),
  fifteen(15, '每 15 分钟'),
  thirty(30, '每 30 分钟'),
  hourly(60, '每小时');

  const NotifyInterval(this.minutes, this.label);

  final int minutes;
  final String label;

  static NotifyInterval fromMinutes(int? minutes) {
    for (final value in values) {
      if (value.minutes == minutes) return value;
    }
    return fifteen;
  }
}

/// 推荐页离开后再次打开时的自动刷新阈值。
///
/// [minutes] 为 `0` 表示关闭（仅手动刷新），`-1` 表示每次冷启动或切回前台都刷新。
enum FeedAutoRefresh {
  off(0, '关闭（仅手动刷新）'),
  fifteenMinutes(15, '超过 15 分钟'),
  thirtyMinutes(30, '超过 30 分钟'),
  oneHour(60, '超过 1 小时'),
  threeHours(180, '超过 3 小时'),
  sixHours(360, '超过 6 小时'),
  always(-1, '每次打开都刷新');

  const FeedAutoRefresh(this.minutes, this.label);

  final int minutes;
  final String label;

  static FeedAutoRefresh fromMinutes(int? minutes) {
    for (final value in values) {
      if (value.minutes == minutes) return value;
    }
    return off;
  }

  /// 判断上次刷新时间 [lastUpdatedMs]（毫秒，0 表示未知/旧快照）相对 [nowMs] 是否应自动刷新。
  bool isStale({required int lastUpdatedMs, required int nowMs}) {
    if (this == off) return false;
    if (this == always) return true;
    if (lastUpdatedMs <= 0) return true;
    return nowMs - lastUpdatedMs >= minutes * 60 * 1000;
  }
}

/// 清透液态玻璃底栏默认参数（0% 磨砂 + 100% 折射）。
const double defaultDockFrostAmount = 0.0;
const double defaultDockRefractionAmount = 1.0;

/// 将底栏磨砂/折射比例规范到 `[0.0, 1.0]` 并消除浮点尾差。
double normalizeDockGlassAmount(double value) {
  if (!value.isFinite) return 0.0;
  final clamped = value.clamp(0.0, 1.0).toDouble();
  return (clamped * 100).round() / 100;
}

String dockGlassStyleLabel(DockGlassPreset style) => switch (style) {
  DockGlassPreset.prism => 'Prism 磨砂',
  DockGlassPreset.crystal => '清透液态玻璃',
};

String dockGlassSummary({
  required bool glassEnabled,
  required DockGlassPreset style,
  required double frost,
  required double refraction,
}) {
  if (!glassEnabled) return '已关闭（需先开启底栏液态玻璃）';
  if (style == DockGlassPreset.prism) return 'Prism 磨砂';
  final frostPct = (normalizeDockGlassAmount(frost) * 100).round();
  final refractPct = (normalizeDockGlassAmount(refraction) * 100).round();
  return '清透液态 · 磨砂 $frostPct% · 折射 $refractPct%';
}

/// TiebaFrosted 全部设置项（SharedPreferences + ChangeNotifier）。
class FrostedSettings extends ChangeNotifier {
  FrostedSettings(this._prefs) {
    _load();
  }

  final SharedPreferences _prefs;

  // 外观
  int darkMode = 0; // 0 跟随系统 / 1 浅色 / 2 深色
  int accentColor = 0; // 0 跟随壁纸 Monet / ARGB / -1 色相循环
  ColorStyle colorStyle = ColorStyle.soft; // vivid / tinted / soft / monochrome
  LiquidGlassLevel liquidGlass = LiquidGlassLevel.standard;
  DockGlassPreset dockGlassStyle = DockGlassPreset.prism;
  double dockFrostAmount = defaultDockFrostAmount;
  double dockRefractionAmount = defaultDockRefractionAmount;
  bool blurEffects = true;
  double fontScale = 1.0;

  /// 分类排版微调（标题 / 楼主名 / 正文 / 回复 / 楼中楼），与 [fontScale] 相乘生效。
  Map<FontCategory, FontTuning> fontTuning = defaultFontTuning;

  // 浏览与交互习惯
  bool loadOriginImage = false;
  bool showBothUsernameAndNickname = false;
  bool showThreadAbstract = true;
  bool showSingleLineTitle = false;
  bool hideForumSortTip = false;
  bool confirmBeforeLike = false;
  bool quickSwitchAccount = true;

  /// 发贴 / 回贴前提示第三方客户端风险，并可一键改用官方客户端（默认开）。
  bool postOrReplyWarning = true;

  /// 发私信前提示第三方客户端风险，并可一键改用官方客户端（默认开）。
  bool privateMessageWarning = true;
  bool profileTabAvatar = true;
  bool hideReply = false;
  bool hideMedia = false;

  /// 隐藏「动态」页入口：底栏收起动态格，推荐 / 关注 / 热榜信息流整格不再出现。
  bool hideFeedEntry = false;

  /// 隐藏回帖功能：帖内回复输入条、楼层回复按钮与「回复此楼」菜单全部收起。
  bool hideReplyComposer = false;

  /// 「进吧」页排列：false 为多列网格（原版默认），true 为单列列表。
  bool forumListSingle = false;

  /// 评论区（帖子楼层）排版，默认沿用卡片。
  CommentStyle commentStyle = CommentStyle.card;

  /// 动态页左右滑动切换「推荐 / 关注 / 热榜」。
  bool swipeSwitchFeed = true;

  /// 滚动时自动收起顶栏与底栏（关掉后两只栏常驻）。
  bool autoHideBars = true;

  /// 顶栏常驻：开启后无论怎么滚动，顶栏都不收起（优先于 [autoHideBars]）。
  ///
  /// 底栏已经不参与滚动隐藏，所以这里只管顶栏。
  bool keepTopBar = false;

  /// 首页顶部显示「经过贴吧」横滑条。
  bool homeShowHistoryForum = true;

  /// 站外链接一律用内置浏览器打开；关掉后交给系统浏览器。
  bool useWebView = true;

  /// Android 13+ 的预测性返回手势（跟手预览上一页）；关掉后与旧版一致。
  bool predictiveBack = true;

  /// 启动时停在底栏哪一格（按当前可见顺序）：0 首页 / 1 动态 / 2 消息 / 3 我的。
  /// 隐藏「动态」入口后格子会前移，取值超出可见格数时退到第一格。
  int startTab = 0;

  /// 底栏四格的显示顺序（按 [DockTab] 身份持久化，重排后不会错位）。
  List<DockTab> dockTabs = defaultDockTabOrder;

  /// 进入「动态」时默认停在哪个分栏：0 推荐 / 1 关注 / 2 热榜。
  int defaultFeedTab = 0;

  /// 推荐页长时间关闭或切后台后再打开时是否自动刷新（默认关闭，沿用本地快照）。
  FeedAutoRefresh feedAutoRefresh = FeedAutoRefresh.off;

  // 屏蔽总开关
  bool enableBlock = true;
  bool blockVideoThread = false;

  // 自动签到
  bool autoSign = false;
  int autoSignHour = 9;
  int autoSignMinute = 0;
  bool okSignUseOfficial = true;
  String autoSignLastDate = '';
  String autoSignLastSummary = '';

  // 通知：回复 / @提到 的提醒开关、系统通知栏、前台横幅与自动检查频率
  bool notifyReplies = true;
  bool notifyAt = true;
  bool notifyBanner = true;
  bool notifySystem = true;
  NotifyInterval notifyInterval = NotifyInterval.fifteen;

  // 自定义与杂项
  int defaultSortType = 0; // 0 按回复时间 / 1 按发帖时间
  String feedAnchor = '';
  bool useHttps = true;

  LiquidGlassQuality? get liquidGlassQuality => switch (liquidGlass) {
    LiquidGlassLevel.off => null,
    LiquidGlassLevel.standard => LiquidGlassQuality.standard,
    LiquidGlassLevel.ultra => LiquidGlassQuality.ultra,
  };

  NavigationDockGlassStyle get navigationDockGlassStyle =>
      dockGlassStyle == DockGlassPreset.crystal
      ? NavigationDockGlassStyle.crystal(
          frost: dockFrostAmount,
          refraction: dockRefractionAmount,
        )
      : const NavigationDockGlassStyle.prism();

  void _load() {
    darkMode = _prefs.getInt('dark_mode') ?? 0;
    accentColor = _prefs.getInt('accent_color') ?? 0;
    final styleIdx = _prefs.getInt('color_style') ?? ColorStyle.soft.index;
    colorStyle =
        ColorStyle.values[styleIdx.clamp(0, ColorStyle.values.length - 1)];
    final glassIdx =
        _prefs.getInt('liquid_glass') ?? LiquidGlassLevel.standard.index;
    liquidGlass = LiquidGlassLevel
        .values[glassIdx.clamp(0, LiquidGlassLevel.values.length - 1)];
    final dockIdx =
        _prefs.getInt('dock_glass_style') ?? DockGlassPreset.prism.index;
    dockGlassStyle = DockGlassPreset
        .values[dockIdx.clamp(0, DockGlassPreset.values.length - 1)];
    dockFrostAmount = normalizeDockGlassAmount(
      _prefs.getDouble('dock_frost_amount') ?? defaultDockFrostAmount,
    );
    dockRefractionAmount = normalizeDockGlassAmount(
      _prefs.getDouble('dock_refraction_amount') ?? defaultDockRefractionAmount,
    );
    blurEffects = _prefs.getBool('blur_effects') ?? true;
    fontScale = (_prefs.getDouble('font_scale') ?? 1.0).clamp(0.85, 1.3);
    fontTuning = decodeFontTuning(_prefs.getString('font_tuning'));

    loadOriginImage = _prefs.getBool('load_origin_image') ?? false;
    showBothUsernameAndNickname =
        _prefs.getBool('show_both_username_and_nickname') ?? false;
    showThreadAbstract = _prefs.getBool('show_thread_abstract') ?? true;
    showSingleLineTitle = _prefs.getBool('show_single_line_title') ?? false;
    hideForumSortTip = _prefs.getBool('hide_forum_sort_tip') ?? false;
    confirmBeforeLike = _prefs.getBool('confirm_before_like') ?? false;
    quickSwitchAccount = _prefs.getBool('quick_switch_account') ?? true;
    postOrReplyWarning = _prefs.getBool('post_or_reply_warning') ?? true;
    privateMessageWarning = _prefs.getBool('private_message_warning') ?? true;
    profileTabAvatar = _prefs.getBool('profile_tab_avatar') ?? true;
    hideReply = _prefs.getBool('hide_reply') ?? false;
    hideMedia = _prefs.getBool('hide_media') ?? false;
    hideFeedEntry = _prefs.getBool('hide_feed_entry') ?? false;
    hideReplyComposer = _prefs.getBool('hide_reply_composer') ?? false;
    forumListSingle = _prefs.getBool('forum_list_single') ?? false;
    final commentIdx =
        _prefs.getInt('comment_style') ?? CommentStyle.card.index;
    commentStyle = CommentStyle
        .values[commentIdx.clamp(0, CommentStyle.values.length - 1)];
    swipeSwitchFeed = _prefs.getBool('swipe_switch_feed') ?? true;
    autoHideBars = _prefs.getBool('auto_hide_bars') ?? true;
    keepTopBar = _prefs.getBool('keep_top_bar') ?? false;
    homeShowHistoryForum = _prefs.getBool('home_show_history_forum') ?? true;
    useWebView = _prefs.getBool('use_webview') ?? true;
    predictiveBack = _prefs.getBool('predictive_back') ?? true;
    startTab = (_prefs.getInt('start_tab') ?? 0).clamp(0, 3);
    final storedDockTabs = _prefs.getStringList('dock_tabs');
    dockTabs = storedDockTabs == null
        ? defaultDockTabOrder
        : normalizeDockTabOrder(storedDockTabs.map(DockTab.byName).nonNulls);
    defaultFeedTab = (_prefs.getInt('default_feed_tab') ?? 0).clamp(0, 2);
    feedAutoRefresh = FeedAutoRefresh.fromMinutes(
      _prefs.getInt('feed_auto_refresh_minutes'),
    );

    enableBlock = _prefs.getBool('enable_block') ?? true;
    blockVideoThread = _prefs.getBool('block_video_thread') ?? false;

    autoSign = _prefs.getBool('auto_sign') ?? false;
    autoSignHour = (_prefs.getInt('auto_sign_hour') ?? 9).clamp(0, 23);
    autoSignMinute = (_prefs.getInt('auto_sign_minute') ?? 0).clamp(0, 59);
    okSignUseOfficial = _prefs.getBool('oksign_use_official') ?? true;
    autoSignLastDate = _prefs.getString('auto_sign_last_date') ?? '';
    autoSignLastSummary = _prefs.getString('auto_sign_last_summary') ?? '';

    notifyReplies = _prefs.getBool('notify_replies') ?? true;
    notifyAt = _prefs.getBool('notify_at') ?? true;
    notifyBanner = _prefs.getBool('notify_banner') ?? true;
    notifySystem = _prefs.getBool('notify_system') ?? true;
    notifyInterval = NotifyInterval.fromMinutes(
      _prefs.getInt('notify_interval'),
    );

    defaultSortType = (_prefs.getInt('default_sort_type') ?? 0).clamp(0, 1);
    feedAnchor = _prefs.getString('feed_anchor') ?? '';
    useHttps = _prefs.getBool('use_https') ?? true;
  }

  Future<void> setDarkMode(int value) async {
    if (darkMode == value) return;
    darkMode = value;
    notifyListeners();
    await _prefs.setInt('dark_mode', value);
  }

  Future<void> setAccentColor(int value) async {
    if (accentColor == value) return;
    accentColor = value;
    notifyListeners();
    await _prefs.setInt('accent_color', value);
  }

  Future<void> setColorStyle(ColorStyle value) async {
    if (colorStyle == value) return;
    colorStyle = value;
    notifyListeners();
    await _prefs.setInt('color_style', value.index);
  }

  Future<void> setLiquidGlass(LiquidGlassLevel value) async {
    if (liquidGlass == value) return;
    liquidGlass = value;
    notifyListeners();
    await _prefs.setInt('liquid_glass', value.index);
  }

  void applyDockGlassStyle(DockGlassPreset value) {
    if (dockGlassStyle == value) return;
    dockGlassStyle = value;
    notifyListeners();
    _prefs.setInt('dock_glass_style', value.index);
  }

  void applyDockFrostAmount(double value) {
    final normalized = normalizeDockGlassAmount(value);
    if ((normalized - dockFrostAmount).abs() < 0.001) return;
    dockFrostAmount = normalized;
    notifyListeners();
    _prefs.setDouble('dock_frost_amount', normalized);
  }

  void applyDockRefractionAmount(double value) {
    final normalized = normalizeDockGlassAmount(value);
    if ((normalized - dockRefractionAmount).abs() < 0.001) return;
    dockRefractionAmount = normalized;
    notifyListeners();
    _prefs.setDouble('dock_refraction_amount', normalized);
  }

  void resetDockGlass() {
    if (dockGlassStyle == DockGlassPreset.prism &&
        (dockFrostAmount - defaultDockFrostAmount).abs() < 0.001 &&
        (dockRefractionAmount - defaultDockRefractionAmount).abs() < 0.001) {
      return;
    }
    dockGlassStyle = DockGlassPreset.prism;
    dockFrostAmount = defaultDockFrostAmount;
    dockRefractionAmount = defaultDockRefractionAmount;
    notifyListeners();
    _prefs
      ..setInt('dock_glass_style', dockGlassStyle.index)
      ..setDouble('dock_frost_amount', dockFrostAmount)
      ..setDouble('dock_refraction_amount', dockRefractionAmount);
  }

  Future<void> setBlurEffects(bool value) async {
    if (blurEffects == value) return;
    blurEffects = value;
    notifyListeners();
    await _prefs.setBool('blur_effects', value);
  }

  Future<void> setFontScale(double value) async {
    final next = (value.clamp(0.85, 1.3) * 100).round() / 100.0;
    if (fontScale == next) return;
    fontScale = next;
    notifyListeners();
    await _prefs.setDouble('font_scale', fontScale);
  }

  FontTuning tuningOf(FontCategory category) =>
      fontTuning[category] ?? const FontTuning();

  Future<void> setFontTuning(FontCategory category, FontTuning tuning) async {
    if (tuningOf(category) == tuning) return;
    fontTuning = normalizeFontTuning({...fontTuning, category: tuning});
    notifyListeners();
    await _prefs.setString('font_tuning', encodeFontTuning(fontTuning));
  }

  Future<void> adjustFontTuning(
    FontCategory category, {
    int scaleSteps = 0,
    FontWeightChoice? weight,
  }) {
    final current = tuningOf(category);
    return setFontTuning(
      category,
      current.copyWith(
        scale: stepFontTuning(current.scale, scaleSteps),
        weight: weight,
      ),
    );
  }

  Future<void> resetFontTuning() async {
    if (isDefaultFontTuning(fontTuning)) return;
    fontTuning = defaultFontTuning;
    notifyListeners();
    await _prefs.remove('font_tuning');
  }

  Future<void> setLoadOriginImage(bool value) async {
    if (loadOriginImage == value) return;
    loadOriginImage = value;
    notifyListeners();
    await _prefs.setBool('load_origin_image', value);
  }

  Future<void> setShowBothUsernameAndNickname(bool value) async {
    if (showBothUsernameAndNickname == value) return;
    showBothUsernameAndNickname = value;
    notifyListeners();
    await _prefs.setBool('show_both_username_and_nickname', value);
  }

  Future<void> setShowThreadAbstract(bool value) async {
    if (showThreadAbstract == value) return;
    showThreadAbstract = value;
    notifyListeners();
    await _prefs.setBool('show_thread_abstract', value);
  }

  Future<void> setShowSingleLineTitle(bool value) async {
    if (showSingleLineTitle == value) return;
    showSingleLineTitle = value;
    notifyListeners();
    await _prefs.setBool('show_single_line_title', value);
  }

  Future<void> setConfirmBeforeLike(bool value) async {
    if (confirmBeforeLike == value) return;
    confirmBeforeLike = value;
    notifyListeners();
    await _prefs.setBool('confirm_before_like', value);
  }

  Future<void> setQuickSwitchAccount(bool value) async {
    if (quickSwitchAccount == value) return;
    quickSwitchAccount = value;
    notifyListeners();
    await _prefs.setBool('quick_switch_account', value);
  }

  Future<void> setPostOrReplyWarning(bool value) async {
    if (postOrReplyWarning == value) return;
    postOrReplyWarning = value;
    notifyListeners();
    await _prefs.setBool('post_or_reply_warning', value);
  }

  Future<void> setPrivateMessageWarning(bool value) async {
    if (privateMessageWarning == value) return;
    privateMessageWarning = value;
    notifyListeners();
    await _prefs.setBool('private_message_warning', value);
  }

  Future<void> setProfileTabAvatar(bool value) async {
    if (profileTabAvatar == value) return;
    profileTabAvatar = value;
    notifyListeners();
    await _prefs.setBool('profile_tab_avatar', value);
  }

  Future<void> setHideReply(bool value) async {
    if (hideReply == value) return;
    hideReply = value;
    notifyListeners();
    await _prefs.setBool('hide_reply', value);
  }

  Future<void> setHideMedia(bool value) async {
    if (hideMedia == value) return;
    hideMedia = value;
    notifyListeners();
    await _prefs.setBool('hide_media', value);
  }

  Future<void> setHideFeedEntry(bool value) async {
    if (hideFeedEntry == value) return;
    hideFeedEntry = value;
    notifyListeners();
    await _prefs.setBool('hide_feed_entry', value);
  }

  Future<void> setHideReplyComposer(bool value) async {
    if (hideReplyComposer == value) return;
    hideReplyComposer = value;
    notifyListeners();
    await _prefs.setBool('hide_reply_composer', value);
  }

  Future<void> setForumListSingle(bool value) async {
    if (forumListSingle == value) return;
    forumListSingle = value;
    notifyListeners();
    await _prefs.setBool('forum_list_single', value);
  }

  Future<void> setCommentStyle(CommentStyle value) async {
    if (commentStyle == value) return;
    commentStyle = value;
    notifyListeners();
    await _prefs.setInt('comment_style', value.index);
  }

  Future<void> setSwipeSwitchFeed(bool value) async {
    if (swipeSwitchFeed == value) return;
    swipeSwitchFeed = value;
    notifyListeners();
    await _prefs.setBool('swipe_switch_feed', value);
  }

  Future<void> setHomeShowHistoryForum(bool value) async {
    if (homeShowHistoryForum == value) return;
    homeShowHistoryForum = value;
    notifyListeners();
    await _prefs.setBool('home_show_history_forum', value);
  }

  Future<void> setUseWebView(bool value) async {
    if (useWebView == value) return;
    useWebView = value;
    notifyListeners();
    await _prefs.setBool('use_webview', value);
  }

  Future<void> setPredictiveBack(bool value) async {
    if (predictiveBack == value) return;
    predictiveBack = value;
    notifyListeners();
    await _prefs.setBool('predictive_back', value);
  }

  Future<void> setAutoHideBars(bool value) async {
    if (autoHideBars == value) return;
    autoHideBars = value;
    notifyListeners();
    await _prefs.setBool('auto_hide_bars', value);
  }

  Future<void> setKeepTopBar(bool value) async {
    if (keepTopBar == value) return;
    keepTopBar = value;
    notifyListeners();
    await _prefs.setBool('keep_top_bar', value);
  }

  /// 顶栏是否允许随滚动收起：两个开关都放开才收。
  bool get topBarHidesOnScroll => autoHideBars && !keepTopBar;

  Future<void> setStartTab(int value) async {
    final next = value.clamp(0, 3);
    if (startTab == next) return;
    startTab = next;
    notifyListeners();
    await _prefs.setInt('start_tab', startTab);
  }

  Future<void> setDockTabs(List<DockTab> order) async {
    final next = normalizeDockTabOrder(order);
    if (listEquals(next, dockTabs)) return;
    dockTabs = next;
    notifyListeners();
    await _prefs.setStringList('dock_tabs', [for (final tab in next) tab.name]);
  }

  Future<void> resetDockTabs() => setDockTabs(defaultDockTabOrder);

  /// 实际渲染到底栏的格子：隐藏「动态」入口时把它从顺序里剔掉。
  ///
  /// [dockTabs] 仍然保存完整四格顺序，关掉开关后原位置立刻回来。
  List<DockTab> get visibleDockTabs => hideFeedEntry
      ? [
          for (final tab in dockTabs)
            if (tab != DockTab.feed) tab,
        ]
      : dockTabs;

  /// 底栏是否还留着「动态」这一格。
  bool get hasFeedEntry => !hideFeedEntry;

  Future<void> setDefaultFeedTab(int value) async {
    final next = value.clamp(0, 2);
    if (defaultFeedTab == next) return;
    defaultFeedTab = next;
    notifyListeners();
    await _prefs.setInt('default_feed_tab', defaultFeedTab);
  }

  Future<void> setFeedAutoRefresh(FeedAutoRefresh value) async {
    if (feedAutoRefresh == value) return;
    feedAutoRefresh = value;
    notifyListeners();
    await _prefs.setInt('feed_auto_refresh_minutes', value.minutes);
  }

  Future<void> setEnableBlock(bool value) async {
    if (enableBlock == value) return;
    enableBlock = value;
    notifyListeners();
    await _prefs.setBool('enable_block', value);
  }

  Future<void> setBlockVideoThread(bool value) async {
    if (blockVideoThread == value) return;
    blockVideoThread = value;
    notifyListeners();
    await _prefs.setBool('block_video_thread', value);
  }

  Future<void> setAutoSign(bool value) async {
    if (autoSign == value) return;
    autoSign = value;
    notifyListeners();
    await _prefs.setBool('auto_sign', value);
  }

  Future<void> setAutoSignTime(int hour, int minute) async {
    autoSignHour = hour.clamp(0, 23);
    autoSignMinute = minute.clamp(0, 59);
    notifyListeners();
    await _prefs.setInt('auto_sign_hour', autoSignHour);
    await _prefs.setInt('auto_sign_minute', autoSignMinute);
  }

  Future<void> setOkSignUseOfficial(bool value) async {
    if (okSignUseOfficial == value) return;
    okSignUseOfficial = value;
    notifyListeners();
    await _prefs.setBool('oksign_use_official', value);
  }

  /// 记录最近一次自动签到的日期（`YYYY-MM-DD`）与结果摘要，用于每日去重与设置页展示。
  Future<void> recordAutoSignResult({
    required String date,
    required String summary,
  }) async {
    autoSignLastDate = date;
    autoSignLastSummary = summary;
    notifyListeners();
    await _prefs.setString('auto_sign_last_date', date);
    await _prefs.setString('auto_sign_last_summary', summary);
  }

  /// 后台 isolate 落盘后重读磁盘状态，保证前台 UI 立即同步。
  Future<void> reloadFromDisk() async {
    await _prefs.reload();
    _load();
    notifyListeners();
  }

  Future<void> setNotifyReplies(bool value) async {
    if (notifyReplies == value) return;
    notifyReplies = value;
    notifyListeners();
    await _prefs.setBool('notify_replies', value);
  }

  Future<void> setNotifyAt(bool value) async {
    if (notifyAt == value) return;
    notifyAt = value;
    notifyListeners();
    await _prefs.setBool('notify_at', value);
  }

  Future<void> setNotifyBanner(bool value) async {
    if (notifyBanner == value) return;
    notifyBanner = value;
    notifyListeners();
    await _prefs.setBool('notify_banner', value);
  }

  Future<void> setNotifySystem(bool value) async {
    if (notifySystem == value) return;
    notifySystem = value;
    notifyListeners();
    await _prefs.setBool('notify_system', value);
  }

  Future<void> setNotifyInterval(NotifyInterval value) async {
    if (notifyInterval == value) return;
    notifyInterval = value;
    notifyListeners();
    await _prefs.setInt('notify_interval', value.minutes);
  }

  Future<void> setDefaultSortType(int value) async {
    final next = value.clamp(0, 1);
    if (defaultSortType == next) return;
    defaultSortType = next;
    notifyListeners();
    await _prefs.setInt('default_sort_type', defaultSortType);
  }

  Future<void> setFeedAnchor(String value) async {
    feedAnchor = value;
    await _prefs.setString('feed_anchor', value);
  }

  Future<void> setUseHttps(bool value) async {
    if (useHttps == value) return;
    useHttps = value;
    notifyListeners();
    await _prefs.setBool('use_https', value);
  }
}
