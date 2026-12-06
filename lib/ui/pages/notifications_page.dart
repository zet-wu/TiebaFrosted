import 'dart:async';

import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/im_center.dart';
import '../../data/models.dart';
import '../../data/notice_center.dart';
import '../../data/repo.dart';
import '../../data/settings.dart';
import '../../data/store.dart';
import '../../data/tab_cache.dart';
import '../chrome.dart';
import '../routes.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/notice_card.dart';
import '../widgets/refresh.dart';
import '../widgets/segmented_capsule.dart';
import 'private_message_list.dart';

/// 消息中心：回复我 / @提到 / 私信。
///
/// 三个分栏各自保活，回复与 @提到接入本地快照缓存，私信直连本地 IM 中枢；
/// 首次切换不重载，支持下拉与底栏双击回顶刷新。
class NotificationsPage extends StatefulWidget {
  const NotificationsPage({super.key});

  @override
  State<NotificationsPage> createState() => _NotificationsPageState();
}

class _NotifyTabState {
  final ScrollController scroll = ScrollController();
  List<NotificationItem> items = [];
  bool loading = false;
  bool loadingMore = false;
  bool loadMoreQueued = false;
  bool hasMore = false;
  bool loadedOnce = false;
  int page = 1;
  String? error;

  void dispose() => scroll.dispose();
}

class _NotificationsPageState extends State<NotificationsPage> {
  final List<_NotifyTabState> _states = [_NotifyTabState(), _NotifyTabState()];
  final ScrollController _dmScroll = ScrollController();
  ChromeController? _chrome;
  int _lastNotifyRefresh = 0;
  int _tab = 0; // 0=回复我的, 1=@我的, 2=私信

  String get _accountKey => context.read<FrostedStore>().activeUid ?? 'guest';

  @override
  void initState() {
    super.initState();
    _states[0].scroll.addListener(() => _onScroll(0));
    _states[1].scroll.addListener(() => _onScroll(1));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _chrome = context.read<ChromeController>();
      _lastNotifyRefresh = _chrome!.notificationsRefreshCount;
      _chrome!.addListener(_onChromeChange);
      if (context.read<FrostedStore>().isLoggedIn) {
        unawaited(_restoreOrLoad(0));
      }
    });
  }

  @override
  void dispose() {
    _chrome?.removeListener(_onChromeChange);
    for (final s in _states) {
      s.dispose();
    }
    _dmScroll.dispose();
    super.dispose();
  }

  void _onChromeChange() {
    if (!mounted) return;
    final count = context.read<ChromeController>().notificationsRefreshCount;
    if (count == _lastNotifyRefresh) return;
    _lastNotifyRefresh = count;
    final scroll = _tab == 2 ? _dmScroll : _states[_tab].scroll;
    if (scroll.hasClients && scroll.offset > 0) {
      scroll.animateTo(
        0,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
    }
    if (_tab == 2) {
      unawaited(context.read<ImCenter>().syncNow(announce: false));
    } else {
      unawaited(_load(_tab, refresh: true));
    }
  }

  void _onScroll(int tab) {
    final st = _states[tab];
    if (!st.scroll.hasClients || st.loadMoreQueued) return;
    if (st.scroll.offset >= st.scroll.position.maxScrollExtent - 300 &&
        st.hasMore &&
        !st.loading &&
        !st.loadingMore) {
      st.loadMoreQueued = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        st.loadMoreQueued = false;
        if (!mounted || !st.hasMore || st.loading || st.loadingMore) return;
        unawaited(_load(tab, refresh: false));
      });
    }
  }

  Future<void> _restoreOrLoad(int tab) async {
    final st = _states[tab];
    if (st.loadedOnce) return;
    final repo = context.read<TiebaRepo>();
    if (!repo.isLoggedIn) {
      if (mounted) {
        setState(() {
          st.items = [];
          st.loading = false;
          st.loadedOnce = true;
        });
      }
      return;
    }
    final cached = await TabSnapshotCache.instance.readNotifications(
      _accountKey,
      tab: tab,
    );
    if (!mounted) return;
    if (cached != null) {
      setState(() {
        st.items = cached.items;
        st.hasMore = cached.hasMore;
        st.loading = false;
        st.error = null;
        st.loadedOnce = true;
      });
      return;
    }
    await _load(tab, refresh: true);
  }

  Future<void> _load(int tab, {required bool refresh}) async {
    final st = _states[tab];
    final repo = context.read<TiebaRepo>();
    if (!repo.isLoggedIn) {
      setState(() {
        st.items = [];
        st.loading = false;
        st.loadedOnce = true;
      });
      return;
    }
    if (refresh) {
      setState(() {
        st.loading = st.items.isEmpty;
        st.error = null;
      });
    } else {
      setState(() => st.loadingMore = true);
    }
    try {
      final nextPage = refresh ? 1 : st.page + 1;
      final res = tab == 0
          ? await repo.getReplyMe(page: nextPage)
          : await repo.getAtMe(page: nextPage);
      if (!mounted) return;
      setState(() {
        st.items = refresh ? res.items : [...st.items, ...res.items];
        st.page = nextPage;
        st.hasMore = res.hasMore;
        st.loading = false;
        st.loadingMore = false;
        st.loadedOnce = true;
      });
      unawaited(
        TabSnapshotCache.instance.saveNotifications(
          _accountKey,
          tab: tab,
          items: st.items,
          hasMore: st.hasMore,
        ),
      );
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        st.error = cleanError(e);
        st.loading = false;
        st.loadingMore = false;
        st.loadedOnce = true;
      });
    }
  }

  void _switchTab(int next) {
    if (next == _tab) return;
    setState(() => _tab = next);
    context.read<ChromeController>().setHidden(false);
    if (!context.read<FrostedStore>().isLoggedIn) return;
    if (next == 2) {
      unawaited(context.read<ImCenter>().ensureConnected(syncAfterConnect: true));
    } else if (!_states[next].loadedOnce) {
      unawaited(_restoreOrLoad(next));
    }
  }

  Widget _buildTab(
    BuildContext context,
    int tab,
    bool isLoggedIn,
    double top,
    double bottom,
  ) {
    if (!isLoggedIn) {
      return FrostedEmpty(
        title: '登录后查看消息通知',
        message: '查看回复我的帖子、楼中楼与 @提及',
        icon: FrostedGlyphs.bell,
        action: FilledButton(
          onPressed: () => openLogin(context),
          child: const Text('登录贴吧'),
        ),
      );
    }
    final st = _states[tab];
    if (!st.loadedOnce && !st.loading && st.items.isEmpty) {
      return const SizedBox.shrink();
    }
    if (st.loading && st.items.isEmpty) {
      return const FrostedLoading(label: '加载消息中...');
    }
    if (st.error != null && st.items.isEmpty) {
      return FrostedEmpty(
        title: '加载消息失败',
        message: st.error,
        icon: FrostedGlyphs.bell,
        action: FilledButton(
          onPressed: () => _load(tab, refresh: true),
          child: const Text('重试'),
        ),
      );
    }
    if (st.items.isEmpty) {
      return const FrostedEmpty(
        title: '暂无新消息',
        message: '有新回复或 @提醒时会显示在这里',
        icon: FrostedGlyphs.bell,
      );
    }
    return ListView.separated(
      controller: st.scroll,
      scrollCacheExtent: const ScrollCacheExtent.pixels(600),
      padding: EdgeInsets.fromLTRB(14, top + 8, 14, bottom),
      itemCount: st.items.length + (st.loadingMore ? 1 : 0),
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, idx) {
        if (idx >= st.items.length) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: FrostedLoading(),
          );
        }
        final item = st.items[idx];
        final notice = NoticeItem.fromNotification(
          item,
          tab == 0 ? NoticeKind.reply : NoticeKind.at,
        );
        return NoticeCard(
          item: item,
          onTap: () {
            // 在消息页读过的，通知中心就不再算未读。
            if (notice != null) {
              context.read<NoticeCenter>().markSeen(notice.id);
            }
            openThread(
              context,
              threadId: item.threadId,
              forumName: item.forumName,
              postId: item.postId > 0 ? item.postId : null,
              initialTitle: item.title,
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final chrome = context.read<ChromeController>();
    final isLoggedIn = context.select<FrostedStore, bool>((s) => s.isLoggedIn);
    final unreadDm = context.select<ImCenter, int>((c) => c.totalUnreadCount);
    final top = pageTopInset(context);
    final bottom = pageBottomInset(context);
    final dmLabel = unreadDm > 0
        ? '私信 ${unreadDm > 99 ? "99+" : unreadDm}'
        : '私信';

    return PrismScaffold(
      bar: FrostedAppBar(
        bindChrome: true,
        title: SizedBox(
          width: 244,
          child: FrostedSegmentedControl<int>(
            value: _tab,
            onChanged: _switchTab,
            segments: [(0, '回复我'), (1, '@提到'), (2, dmLabel)],
          ),
        ),
        actions: _tab == 2 && isLoggedIn
            ? [
                IconButton(
                  onPressed: () =>
                      unawaited(showNewPrivateMessagePicker(context)),
                  tooltip: '发起私信',
                  icon: const GlyphIcon(FrostedGlyphs.add, size: 22),
                ),
                IconButton(
                  onPressed: () => unawaited(openPrivateMessagesWeb(context)),
                  tooltip: '网页版私信',
                  icon: const GlyphIcon(FrostedGlyphs.openExternal, size: 19),
                ),
              ]
            : const [],
      ),
      body: ChromeScrollListener(
        onHiddenChanged: chrome.setHidden,
        enabled: context.select<FrostedSettings, bool>(
          (s) => s.topBarHidesOnScroll,
        ),
        child: FrostedRefresh(
          topInset: top,
          onRefresh: () => _tab == 2
              ? context.read<ImCenter>().syncNow(announce: false)
              : _load(_tab, refresh: true),
          child: IndexedStack(
            index: _tab,
            children: [
              _buildTab(context, 0, isLoggedIn, top, bottom),
              _buildTab(context, 1, isLoggedIn, top, bottom),
              PrivateMessageListView(
                scrollController: _dmScroll,
                isLoggedIn: isLoggedIn,
                topInset: top,
                bottomInset: bottom,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
