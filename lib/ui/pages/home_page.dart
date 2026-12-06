import 'dart:async';

import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/models.dart';
import '../../data/repo.dart';
import '../../data/settings.dart';
import '../../data/store.dart';
import '../../data/tab_cache.dart';
import '../chrome.dart';
import '../routes.dart';
import '../widgets/common.dart';
import '../widgets/forum_card.dart';
import '../widgets/glyphs.dart';
import '../widgets/press_scale.dart';
import '../widgets/refresh.dart';
import '../widgets/visited_forums_bar.dart';

/// 首页：进吧（关注列表）与发现（热议）两栏，顶栏分段切换。
///
/// 「推荐 / 关注」已合并到独立的「动态」标签；双击底栏「首页」刷新当前这一栏。
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final ScrollController _scroll = ScrollController();
  ChromeController? _chrome;
  int _lastHomeRefresh = 0;

  List<FollowedForum> _forums = [];
  bool _forumsInitialized = false;
  bool _forumsLoading = false;
  String? _forumsError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _chrome = context.read<ChromeController>();
      _lastHomeRefresh = _chrome!.homeRefreshCount;
      _chrome!.addListener(_onChromeChange);
      unawaited(_restoreOrLoadForums());
    });
  }

  String get _accountKey => context.read<FrostedStore>().activeUid ?? 'guest';

  Future<void> _restoreOrLoadForums() async {
    final repo = context.read<TiebaRepo>();
    if (!repo.isLoggedIn) {
      if (mounted) {
        setState(() {
          _forums = [];
          _forumsLoading = false;
        });
      }
      return;
    }
    final cached = await TabSnapshotCache.instance.readFollowedForums(
      _accountKey,
    );
    if (!mounted) return;
    if (cached != null) {
      setState(() {
        // 快照始终保持无置顶的服务端原序，展示时再按置顶实时拆区，
        // 这样取消置顶同等级贴吧后会立刻回到它原本的同级位置。
        _forums = sortFollowedForums(cached, const {});
        _forumsInitialized = true;
        _forumsLoading = false;
        _forumsError = null;
      });
      return;
    }
    await _loadForums();
  }

  @override
  void dispose() {
    _chrome?.removeListener(_onChromeChange);
    _scroll.dispose();
    super.dispose();
  }

  void _onChromeChange() {
    if (!mounted) return;
    final count = context.read<ChromeController>().homeRefreshCount;
    if (count == _lastHomeRefresh) return;
    _lastHomeRefresh = count;
    if (_scroll.hasClients && _scroll.offset > 0) {
      _scroll.animateTo(
        0,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
    }
    unawaited(_loadForums());
  }

  Future<void> _loadForums() async {
    final repo = context.read<TiebaRepo>();
    if (!repo.isLoggedIn) {
      setState(() {
        _forums = [];
        _forumsLoading = false;
      });
      return;
    }
    setState(() {
      _forumsLoading = _forums.isEmpty;
      _forumsError = null;
    });
    try {
      final list = await repo.getFollowedForums(applyPins: false);
      if (!mounted) return;
      setState(() {
        _forums = list;
        _forumsInitialized = true;
        _forumsLoading = false;
      });
      unawaited(
        TabSnapshotCache.instance.saveFollowedForums(_accountKey, list),
      );
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _forumsError = cleanError(e);
        _forumsInitialized = true;
        _forumsLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final chrome = context.read<ChromeController>();
    final (:isLoggedIn, topVersion: _, visitedVersion: _) = context
        .select<
          FrostedStore,
          ({bool isLoggedIn, int topVersion, int visitedVersion})
        >(
          (s) => (
            isLoggedIn: s.isLoggedIn,
            topVersion: s.topForumsVersion,
            visitedVersion: s.visitedForumsVersion,
          ),
        );
    final (:forumListSingle, :homeShowHistoryForum, :autoHideBars) = context
        .select<
          FrostedSettings,
          ({bool forumListSingle, bool homeShowHistoryForum, bool autoHideBars})
        >(
          (s) => (
            forumListSingle: s.forumListSingle,
            homeShowHistoryForum: s.homeShowHistoryForum,
            autoHideBars: s.topBarHidesOnScroll,
          ),
        );
    final store = context.read<FrostedStore>();
    final settings = context.read<FrostedSettings>();

    return PrismScaffold(
      bar: FrostedAppBar(
        bindChrome: true,
        title: Text(
          '关注贴吧',
          style: AppTextStyle.title3
              .of(context)
              .copyWith(
                color: context.colorScheme.onSurface,
                fontWeight: FontWeight.w600,
              ),
        ),
        actions: [
          PressScale(
            scale: 0.92,
            child: IconButton(
              onPressed: () => settings.setForumListSingle(!forumListSingle),
              tooltip: forumListSingle ? '切换为网格排列' : '切换为单列排列',
              icon: GlyphIcon(
                forumListSingle
                    ? FrostedGlyphs.layoutGrid
                    : FrostedGlyphs.layoutList,
                size: 20,
              ),
            ),
          ),
          PressScale(
            scale: 0.92,
            child: IconButton(
              onPressed: () => openSearch(context),
              tooltip: '搜索',
              icon: const GlyphIcon(FrostedGlyphs.search, size: 20),
            ),
          ),
          if (isLoggedIn)
            PressScale(
              scale: 0.92,
              child: IconButton(
                onPressed: () => runOneClickOkSign(context),
                tooltip: '一键签到',
                icon: const GlyphIcon(FrostedGlyphs.calendarCheck, size: 20),
              ),
            ),
          PressScale(
            scale: 0.92,
            child: IconButton(
              onPressed: () => openSettings(context),
              tooltip: '设置',
              icon: const GlyphIcon(FrostedGlyphs.wrench, size: 20),
            ),
          ),
        ],
      ),
      body: ChromeScrollListener(
        onHiddenChanged: chrome.setHidden,
        enabled: autoHideBars,
        child: FrostedRefresh(
          topInset: pageTopInset(context),
          onRefresh: _loadForums,
          child: _buildForums(
            context,
            store: store,
            isLoggedIn: isLoggedIn,
            forumListSingle: forumListSingle,
            homeShowHistoryForum: homeShowHistoryForum,
          ),
        ),
      ),
    );
  }

  Widget _buildForums(
    BuildContext context, {
    required FrostedStore store,
    required bool isLoggedIn,
    required bool forumListSingle,
    required bool homeShowHistoryForum,
  }) {
    final top = pageTopInset(context);
    final bottom = pageBottomInset(context);

    if (!isLoggedIn) {
      return FrostedEmpty(
        title: '登录后查看关注的贴吧',
        message: '也可直接搜索任意贴吧浏览，无需登录',
        icon: FrostedGlyphs.forum,
        action: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            FilledButton(
              onPressed: () => openLogin(context),
              child: const Text('登录贴吧'),
            ),
            const SizedBox(width: 10),
            TextButton(
              onPressed: () => openSearch(context),
              child: const Text('搜索贴吧'),
            ),
          ],
        ),
      );
    }
    if (!_forumsInitialized && _forums.isEmpty) {
      return const SizedBox.shrink();
    }
    if (_forumsLoading && _forums.isEmpty) {
      return const FrostedLoading(label: '加载贴吧列表中...');
    }
    if (_forumsError != null && _forums.isEmpty) {
      return FrostedEmpty(
        title: '获取贴吧列表失败',
        message: _forumsError,
        icon: FrostedGlyphs.forum,
        action: FilledButton(onPressed: _loadForums, child: const Text('重试')),
      );
    }
    if (_forums.isEmpty) {
      return FrostedEmpty(
        title: '还没有关注的贴吧',
        message: '去搜搜感兴趣的贴吧并关注吧',
        icon: FrostedGlyphs.forum,
        action: FilledButton(
          onPressed: () => openSearch(context),
          child: const Text('搜索贴吧'),
        ),
      );
    }

    final header = homeShowHistoryForum && store.visitedForums.isNotEmpty
        ? VisitedForumsBar(
            forums: store.visitedForums,
            onForumTap: (r) => openForum(context, r.itemId),
            onOpenAll: () => openHistory(context),
          )
        : null;

    // 每次构建按最新置顶集合做稳定重排，确保从吧内页置顶/取消置顶返回首页后立即生效。
    final orderedForums = sortFollowedForums(_forums, store.topForums);
    final pinnedForums = <FollowedForum>[
      for (final f in orderedForums)
        if (store.isTopForum(f.forumName)) f,
    ];
    final normalForums = <FollowedForum>[
      for (final f in orderedForums)
        if (!store.isTopForum(f.forumName)) f,
    ];

    Future<void> showForumActions(FollowedForum f, bool pinned) async {
      HapticFeedback.mediumImpact();
      final picked = await showFrostedChoices<String>(
        context,
        title: '${f.forumName}吧',
        choices: [
          FrostedChoice(
            value: 'pin',
            label: pinned ? '取消置顶' : '置顶此吧',
            subtitle: pinned ? '移回按等级排列的关注列表' : '固定在首页最上方，随时直达',
            leading: GlyphIcon(
              FrostedGlyphs.pin,
              size: 18,
              color: pinned
                  ? context.colorScheme.onSurfaceVariant
                  : context.colorScheme.primary,
            ),
          ),
          if (f.forumId > 0)
            const FrostedChoice(
              value: 'detail',
              label: '查看吧资料',
              leading: GlyphIcon(FrostedGlyphs.info, size: 18),
            ),
          const FrostedChoice(
            value: 'copy',
            label: '复制吧名',
            leading: GlyphIcon(FrostedGlyphs.copy, size: 18),
          ),
        ],
      );
      if (picked == null || !context.mounted) return;
      switch (picked) {
        case 'pin':
          await store.toggleTopForum(f.forumName);
          if (!context.mounted) return;
          showFrostedToast(
            context,
            pinned ? '已取消置顶 ${f.forumName}吧' : '已置顶 ${f.forumName}吧',
          );
        case 'detail':
          await openForumDetail(
            context,
            forumId: f.forumId,
            forumName: f.forumName,
          );
        case 'copy':
          await Clipboard.setData(ClipboardData(text: '${f.forumName}吧'));
          if (context.mounted) showFrostedToast(context, '已复制吧名');
      }
    }

    Widget buildForumItem(FollowedForum f, {required bool compact}) {
      final pinned = store.isTopForum(f.forumName);
      return ForumCard(
        key: ValueKey('forum-${f.forumId}-${f.forumName}'),
        name: f.forumName,
        avatar: f.avatar,
        subtitle: f.curScore > 0 ? '经验 ${f.curScore}/${f.levelUpScore}' : '',
        levelId: f.levelId,
        // 头衔并进等级徽章，副标题只留经验进度。
        levelName: f.levelName,
        isSigned: f.isSign,
        isPinned: pinned,
        compact: compact,
        onTap: () => openForum(context, f.forumName, initialAvatar: f.avatar),
        onLongPress: () => unawaited(showForumActions(f, pinned)),
      );
    }

    Widget buildSectionHeader(String label, {required double topPad}) =>
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(18, topPad, 18, 6),
            child: Text(
              label,
              style: AppTextStyle.caption1
                  .of(context)
                  .copyWith(
                    color: context.colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ),
        );

    Widget buildForumSliver(
      List<FollowedForum> items, {
      required bool compact,
      required EdgeInsets padding,
    }) {
      if (compact) {
        // 双排＝每行两张卡片，和单排是同一套排版，只是尺寸收小一号。
        // 用按行切分的列表而不是固定格高的 Grid：卡片高度随字号和头衔长短
        // 自然变化，不会因为写死格高把内容挤出去。
        final rows = (items.length + 1) ~/ 2;
        return SliverPadding(
          padding: padding,
          sliver: SliverList.separated(
            itemCount: rows,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (_, row) {
              final right = row * 2 + 1;
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: buildForumItem(items[row * 2], compact: true),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: right < items.length
                        ? buildForumItem(items[right], compact: true)
                        : const SizedBox.shrink(),
                  ),
                ],
              );
            },
          ),
        );
      }
      return SliverPadding(
        padding: padding,
        sliver: SliverList.separated(
          itemCount: items.length,
          separatorBuilder: (_, _) => const SizedBox(height: 8),
          itemBuilder: (_, idx) => buildForumItem(items[idx], compact: false),
        ),
      );
    }

    final compact = !forumListSingle;
    final hasPinned = pinnedForums.isNotEmpty;
    final hasNormal = normalForums.isNotEmpty;
    final slivers = <Widget>[
      if (header != null)
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(14, top + 8, 14, 0),
            child: header,
          ),
        ),
      if (hasPinned) ...[
        buildSectionHeader(
          '置顶贴吧 (${pinnedForums.length})',
          topPad: header != null ? 10 : top + 8,
        ),
        buildForumSliver(
          pinnedForums,
          compact: compact,
          padding: EdgeInsets.fromLTRB(14, 0, 14, hasNormal ? 6 : bottom),
        ),
      ],
      if (hasNormal) ...[
        if (hasPinned) buildSectionHeader('关注贴吧', topPad: 8),
        buildForumSliver(
          normalForums,
          compact: compact,
          padding: EdgeInsets.fromLTRB(
            14,
            hasPinned ? 0 : (header != null ? 8 : top + 8),
            14,
            bottom,
          ),
        ),
      ],
    ];

    // 网格固定两列：自适应列宽在窄屏会挤成三列，吧名被截成「xperi…」这种。
    final listWidget = CustomScrollView(
      key: ValueKey(compact ? 'home-forums-grid' : 'home-forums-list'),
      controller: _scroll,
      scrollCacheExtent: const ScrollCacheExtent.pixels(600),
      slivers: slivers,
    );

    return AnimatedSwitcher(
      duration: context.disableAnimations
          ? Duration.zero
          : const Duration(milliseconds: 200),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeOutCubic,
      child: listWidget,
    );
  }
}
