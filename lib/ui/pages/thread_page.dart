import 'dart:async';

import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../core/html_text.dart';
import '../../data/models.dart';
import '../../data/native_channels.dart';
import '../../data/repo.dart';
import '../../data/settings.dart';
import '../../data/store.dart';
import '../chrome.dart';
import '../routes.dart';
import '../theme.dart';
import '../thread_images.dart';
import '../widgets/common.dart';
import '../widgets/copy_dialog.dart';
import '../widgets/glyphs.dart';
import '../widgets/post_tile.dart';
import '../widgets/press_scale.dart';
import '../widgets/refresh.dart';
import '../widgets/remote_image.dart';
import '../widgets/segmented_capsule.dart';
import '../widgets/skeleton.dart';

/// 帖子详情页（核心）：主楼 + 楼层列表 + 只看楼主 + 排序切换 + 投票 + 收藏/点赞 + 底部回复栏。
class ThreadPage extends StatefulWidget {
  const ThreadPage({
    super.key,
    required this.threadId,
    this.forumId = 0,
    this.forumName = '',
    this.forumAvatar = '',
    this.initialPostId,
    this.initialSubPostId,
    this.initialTitle = '',
    this.fromStore = false,
    this.focusReplies = false,
  });

  final int threadId;
  final int forumId;
  final String forumName;

  /// 上一页已知的吧头像，进来就能画出来，不必等帖内接口返回。
  final String forumAvatar;
  final int? initialPostId;
  final int? initialSubPostId;
  final String initialTitle;
  final bool fromStore;

  /// 首屏加载完直接滚到回复区（信息流点「评论」进来时用）。
  final bool focusReplies;

  @override
  State<ThreadPage> createState() => _ThreadPageState();
}

class _ThreadPageState extends State<ThreadPage> {
  final ScrollController _scroll = ScrollController();
  final GlobalKey _repliesKey = GlobalKey();
  final GlobalKey _jumpPostKey = GlobalKey();

  TiebaThread _thread = const TiebaThread(id: 0);
  TiebaForum _forum = const TiebaForum();

  /// 本页自己的顶栏/底栏收起状态。
  ///
  /// 用局部 ValueNotifier 驱动顶/底栏滑出隐藏，切换显隐时不重建帖子列表树；
  /// 同时不复用全局 [ChromeController]，避免滚动详情页藏掉主壳底栏。
  final ValueNotifier<bool> _barHidden = ValueNotifier<bool>(false);
  TiebaPageInfo _pageInfo = const TiebaPageInfo();
  TiebaPost? _firstFloor;
  List<TiebaPost> _posts = [];
  String _tbs = '';

  int _sortType = 0; // 0=正序, 1=倒序, 2=热门
  bool _seeLz = false;
  int _currentPage = 1;

  /// 从消息/链接进来时要定位的楼层 id，渲染后滚到它。
  int _jumpPostId = 0;

  /// 当前已加载的最小页码。跳楼进来时可能不是第 1 页，这时要在楼层上方
  /// 提供「加载之前的楼层」。
  int _lowestPage = 1;
  bool _loadingPrev = false;

  /// 只自动定位一次，之后用户自己滚。
  bool _focusedReplies = false;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;

  /// 加载下一页失败时的原因：给底部一个「点击重试」，别让用户以为楼层到底了。
  String? _loadMoreError;

  @override
  void initState() {
    super.initState();
    _thread = TiebaThread(
      id: widget.threadId,
      threadId: widget.threadId,
      title: widget.initialTitle,
      forumId: widget.forumId,
      forumName: widget.forumName,
    );
    _forum = TiebaForum(id: widget.forumId, name: widget.forumName);
    _scroll.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_initialLoad());
    });
  }

  /// 首屏：带楼层 id 进来时先把 pid 换成楼层号，再定位到楼层所在页。
  ///
  /// pb/page 的 `pid` 只是「从这条之后开始」的游标，`jumpfloor` 对后面的页
  /// 也不生效，所以先用楼层接口把 pid 解析成楼层号，再按楼层号二分出页码。
  Future<void> _initialLoad() async {
    final postId = widget.initialPostId ?? 0;
    if (postId <= 0) {
      await _load(page: 1, reset: true);
      return;
    }
    final resolved = await _resolveTarget(postId);
    if (!mounted) return;
    if (resolved.floor <= 0) {
      // 拿不到楼层就退回按 pid 拉取，至少能落在附近。
      await _load(page: 1, postId: postId, reset: true);
      return;
    }
    _jumpPostId = resolved.postId;
    final page = await _locatePageForFloor(resolved.floor);
    if (!mounted) return;
    await _load(page: page, jumpFloorNum: resolved.floor, reset: true);
  }

  Future<({int floor, int postId})> _resolveTarget(int postId) async {
    try {
      final res = await context.read<TiebaRepo>().getSubPosts(
        threadId: widget.threadId,
        postId: postId,
      );
      final post = res.post;
      if (post != null && post.floor > 0) {
        return (floor: post.floor, postId: post.id);
      }
    } on Object {
      // 忽略：走 pid 兜底
    }
    return (floor: 0, postId: 0);
  }

  /// 按楼层号找出它所在的页码：楼层在页内递增，直接二分。
  Future<int> _locatePageForFloor(int floor) async {
    final repo = context.read<TiebaRepo>();
    Future<({List<TiebaPost> posts, int total})?> fetch(int page) async {
      try {
        final res = await repo.getThreadPage(
          threadId: widget.threadId,
          page: page,
          seeLz: _seeLz,
          sortType: _sortType,
          forumId: _forum.id > 0 ? _forum.id : widget.forumId,
          mark: widget.fromStore,
        );
        return (posts: res.posts, total: res.page.effectiveTotalPage);
      } on Object {
        return null;
      }
    }

    final first = await fetch(1);
    if (first == null) return 1;
    if (first.posts.any((p) => p.floor == floor)) return 1;

    var lo = 2;
    var hi = first.total;
    while (lo <= hi) {
      final mid = (lo + hi) ~/ 2;
      final probe = await fetch(mid);
      if (probe == null || probe.posts.isEmpty) break;
      final floors = [
        for (final p in probe.posts)
          if (p.floor > 0) p.floor,
      ]..sort();
      if (floors.isEmpty) break;
      if (floor < floors.first) {
        hi = mid - 1;
      } else if (floor > floors.last) {
        lo = mid + 1;
      } else {
        return mid;
      }
    }
    return 1;
  }

  /// 把定位到的楼层滚到可视区顶部附近。
  ///
  /// 回复区是懒加载的 SliverList，目标楼层可能还没被构建出来，
  /// 所以先跳到回复区顶部，再逐屏往下找，找到后才做精确对齐。
  Future<void> _revealJumpPost() async {
    if (!mounted) return;
    if (!_posts.any((p) => p.id == _jumpPostId)) {
      _scrollToReplies();
      return;
    }
    _scrollToReplies();
    for (var step = 0; step < 12; step++) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || !_scroll.hasClients) return;
      final ctx = _jumpPostKey.currentContext;
      if (ctx != null) {
        if (!ctx.mounted) return;
        await Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          alignment: 0.06,
        );
        return;
      }
      final position = _scroll.position;
      final next = _scroll.offset + position.viewportDimension * 0.8;
      if (_scroll.offset >= position.maxScrollExtent - 1) return;
      _scroll.jumpTo(next.clamp(0.0, position.maxScrollExtent));
    }
  }

  /// 把回复区顶到可视区顶部（首次聚焦回复区或切换排序时用）。
  ///
  /// 用 [_repliesKey] 的偏移量而不是估算高度：主楼长短差别很大，估算会飘。
  void _scrollToReplies() {
    _barHidden.value = false;
    final ctx = _repliesKey.currentContext;
    if (ctx == null || !_scroll.hasClients) return;
    final box = ctx.findRenderObject();
    if (box is! RenderBox) return;
    final target =
        _scroll.offset +
        box.localToGlobal(Offset.zero).dy -
        pageTopInset(context) -
        8;
    _scroll.jumpTo(target.clamp(0.0, _scroll.position.maxScrollExtent));
  }

  @override
  void dispose() {
    _barHidden.dispose();
    _scroll.dispose();
    super.dispose();
  }

  bool get _isDesc => _sortType == 1;

  /// 倒序是从最后一页往前翻，所以「还有没有下一批」得看剩下几页可以往回走，
  /// 而不是服务端在正序意义下报的 hasMore。
  bool get _hasMoreInDirection =>
      _isDesc ? _currentPage > 1 : _pageInfo.hasMoreAfter(_currentPage);

  bool _loadMoreQueued = false;

  void _onScroll() {
    if (!_scroll.hasClients || _loadMoreQueued) return;
    if (_scroll.offset < _scroll.position.maxScrollExtent - 360) return;
    if (_loading || _loadingMore || _loadMoreError != null) return;
    if (!_hasMoreInDirection) return;
    _loadMoreQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadMoreQueued = false;
      if (!mounted || _loading || _loadingMore || _loadMoreError != null) {
        return;
      }
      if (!_hasMoreInDirection) return;
      unawaited(
        _load(
          page: _isDesc ? _currentPage - 1 : _currentPage + 1,
          reset: false,
        ),
      );
    });
  }

  /// 往上补一页更早的楼层（跳楼进来时用）。
  Future<void> _loadPreviousFloors() async {
    if (_loadingPrev || _lowestPage <= 1) return;
    final targetPage = _lowestPage - 1;
    setState(() => _loadingPrev = true);
    try {
      final res = await context.read<TiebaRepo>().getThreadPage(
        threadId: widget.threadId,
        page: targetPage,
        seeLz: _seeLz,
        sortType: _sortType,
        forumId: _forum.id > 0 ? _forum.id : widget.forumId,
        mark: widget.fromStore,
      );
      if (!mounted) return;
      final older = res.posts.where((p) => p.floor != 1).toList();
      setState(() {
        final seen = _posts.map((p) => p.id).toSet();
        _posts = [
          for (final p in older)
            if (seen.add(p.id)) p,
          ..._posts,
        ];
        _lowestPage = targetPage;
        _loadingPrev = false;
      });
      // 前面插了一页，重新把定位楼层滚回可视区，别让读者丢失位置。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_revealJumpPost());
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _loadingPrev = false);
      showFrostedToast(context, cleanError(e), level: BannerLevel.error);
    }
  }

  Future<void> _load({
    required int page,
    int postId = 0,
    int jumpFloorNum = 0,
    required bool reset,
    bool scrollToReplies = false,
  }) async {
    if (reset) {
      setState(() {
        _loading = _posts.isEmpty;
        _error = null;
        _loadMoreError = null;
      });
    } else {
      setState(() {
        _loadingMore = true;
        _loadMoreError = null;
      });
    }

    try {
      final res = await context.read<TiebaRepo>().getThreadPage(
        threadId: widget.threadId,
        page: page,
        postId: postId,
        seeLz: _seeLz,
        sortType: _sortType,
        forumId: _forum.id > 0 ? _forum.id : widget.forumId,
        mark: widget.fromStore,
        jumpFloorNum: jumpFloorNum,
      );
      if (!mounted) return;
      final replies = res.posts.where((p) => p.floor != 1).toList();
      setState(() {
        if (res.thread.effectiveId > 0) _thread = res.thread;
        if (res.forum.name.isNotEmpty) _forum = res.forum;
        _pageInfo = res.page;
        if (res.tbs.isNotEmpty) _tbs = res.tbs;
        if (res.firstFloorPost != null) _firstFloor = res.firstFloorPost;
        if (reset) {
          _posts = replies;
        } else {
          final seen = _posts.map((p) => p.id).toSet();
          _posts = [
            ..._posts,
            for (final p in replies)
              if (seen.add(p.id)) p,
          ];
        }
        _currentPage = jumpFloorNum > 0
            ? page
            : reset
            ? (res.page.currentPage > 0 ? res.page.currentPage : page)
            // 翻页时至少推进到刚请求的那一页，免得服务端回显旧页码后重复请求同一页。
            : (res.page.currentPage > page ? res.page.currentPage : page);
        if (reset) {
          // 跳楼进来时可能落在中间某页，记住最早加载到哪一页。
          _lowestPage = jumpFloorNum > 0 ? page : 1;
        }
        _loading = false;
        _loadingMore = false;
      });
      if (scrollToReplies) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _scrollToReplies();
        });
      } else if (reset && widget.focusReplies && !_focusedReplies) {
        _focusedReplies = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _scrollToReplies();
        });
      } else if (reset && _jumpPostId > 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _revealJumpPost();
        });
      }
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _error = cleanError(e);
        if (!reset) _loadMoreError = _error;
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  int get _lzUserId => _firstFloor?.author.id ?? _thread.author.id;
  int get _effectiveForumId => _forum.id > 0 ? _forum.id : _thread.forumId;
  String get _effectiveForumName =>
      _forum.name.isNotEmpty ? _forum.name : _thread.forumName;

  int get _myUid => int.tryParse(context.read<FrostedStore>().uid) ?? 0;

  /// 我在本帖所在的吧是不是吧务。只有我自己的楼层带上吧务标时才认，
  /// 没在吧里发过言就看不出来，那种情况只给「举报」，删帖走吧务后台。
  bool get _iAmBawu {
    final uid = _myUid;
    return uid > 0 && _posts.any((p) => p.authorId == uid && p.author.isBawu);
  }

  bool get _threadMine => _myUid > 0 && _lzUserId == _myUid;

  /// 举报 / 删帖时用的 tbs：优先用帖子页下发的，退回账号里的。
  String? get _tbsOverride => _tbs.isEmpty ? null : _tbs;

  Future<void> _report({required int postId}) async {
    try {
      final url = await context.read<TiebaRepo>().reportUrl(postId: postId);
      if (!mounted) return;
      if (url.isEmpty) {
        showFrostedToast(context, '举报页暂不可用', level: BannerLevel.error);
        return;
      }
      await openWeb(context, url, title: '举报');
    } on Object catch (e) {
      if (mounted) {
        showFrostedToast(context, cleanError(e), level: BannerLevel.error);
      }
    }
  }

  Future<void> _deletePost(TiebaPost post, {required bool mine}) async {
    final ok = await showFrostedConfirm(
      context,
      title: '删除这条回复？',
      message: mine ? '删除后无法恢复' : '以吧务身份删除这条回复',
      confirmText: '删除',
      destructive: true,
    );
    if (ok != true || !mounted) return;
    try {
      await context.read<TiebaRepo>().deletePost(
        forumId: _effectiveForumId,
        forumName: _effectiveForumName,
        threadId: widget.threadId,
        postId: post.id,
        mine: mine,
        tbsOverride: _tbsOverride,
      );
      if (!mounted) return;
      setState(() => _posts.removeWhere((p) => p.id == post.id));
      showFrostedToast(context, '已删除');
    } on Object catch (e) {
      if (mounted) {
        showFrostedToast(context, cleanError(e), level: BannerLevel.error);
      }
    }
  }

  Future<void> _deleteThread({required bool mine}) async {
    final ok = await showFrostedConfirm(
      context,
      title: '删除主题帖？',
      message: mine ? '删除后无法恢复' : '以吧务身份删除整个主题帖',
      confirmText: '删除',
      destructive: true,
    );
    if (ok != true || !mounted) return;
    try {
      await context.read<TiebaRepo>().deleteThread(
        forumId: _effectiveForumId,
        forumName: _effectiveForumName,
        threadId: widget.threadId,
        mine: mine,
        tbsOverride: _tbsOverride,
      );
      if (!mounted) return;
      showFrostedToast(context, '已删除');
      Navigator.of(context).maybePop();
    } on Object catch (e) {
      if (mounted) {
        showFrostedToast(context, cleanError(e), level: BannerLevel.error);
      }
    }
  }

  /// 吧头像优先取帖内拉到的 `TiebaForum`，其次用上一页带过来的，最后退回帖子自带的
  /// `forumAvatar`；全空时胶囊显示占位块。
  String get _effectiveForumAvatar {
    if (_forum.avatar.isNotEmpty) return _forum.avatar;
    if (widget.forumAvatar.isNotEmpty) return widget.forumAvatar;
    return _thread.forumAvatar;
  }

  Future<void> _toggleCollect() async {
    if (!await ensureLoggedIn(context, reason: '登录后即可收藏帖子')) return;
    if (!mounted) return;
    final nextCollect = !_thread.isCollected;
    final prev = _thread;
    setState(() {
      _thread = _thread.copyWith(collectStatus: nextCollect ? 1 : 0);
    });
    HapticFeedback.lightImpact();
    try {
      await context.read<TiebaRepo>().toggleThreadStore(
        threadId: widget.threadId,
        postId: _firstFloor?.id ?? _thread.firstPostId,
        forumId: _effectiveForumId,
        collect: nextCollect,
      );
      if (mounted) {
        showFrostedToast(context, nextCollect ? '已收藏' : '已取消收藏');
      }
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _thread = prev);
      unawaited(handleWriteFailure(context, e));
    }
  }

  Future<void> _togglePostAgree(TiebaPost post, {required bool isFirst}) async {
    if (!await ensureLoggedIn(context, reason: '登录后即可点赞')) return;
    if (!mounted) return;
    final nextAgree = !post.agree.isAgreed;
    final updated = post.copyWith(agree: post.agree.toggleAgree());
    setState(() {
      if (isFirst) {
        _firstFloor = updated;
      } else {
        final idx = _posts.indexWhere((p) => p.id == post.id);
        if (idx >= 0) _posts[idx] = updated;
      }
    });
    try {
      await context.read<TiebaRepo>().opAgree(
        threadId: widget.threadId,
        postId: post.id,
        agree: nextAgree,
        objType: isFirst ? 3 : 1,
      );
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        if (isFirst) {
          _firstFloor = post;
        } else {
          final idx = _posts.indexWhere((p) => p.id == post.id);
          if (idx >= 0) _posts[idx] = post;
        }
      });
      showFrostedToast(context, cleanError(e), level: BannerLevel.error);
    }
  }

  /// 整条帖子（主楼 + 已加载楼层）的图片，按楼层顺序摊平。
  List<RichImageNode> get _threadImages =>
      imagesInPosts([?_firstFloor, ..._posts]);

  /// 点任意一张图都进同一个看图页：左右滑就是按楼层顺序翻完整条帖子。
  void _openThreadImage(List<RichImageNode> images, int index) {
    final all = _threadImages;
    openImageViewer(
      context,
      images: all.isEmpty ? images : all,
      initialIndex: threadImageIndex(all, images, index),
      hasMore: _hasMoreInDirection,
      onLoadMore: _loadMoreThreadImages,
    );
  }

  /// 看图页滑到末尾时调用：把下一批楼层拉进来，只回传新增的图片。
  ///
  /// 一页可能全是文字，所以最多连着补几页，直到真的补出图片或后面没有了。
  Future<({List<RichImageNode> images, bool hasMore})>
  _loadMoreThreadImages() async {
    for (var attempt = 0; attempt < 5; attempt++) {
      if (!_hasMoreInDirection) break;
      final page = _isDesc ? _currentPage - 1 : _currentPage + 1;
      if (page < 1) break;
      final before = _threadImages.length;
      await _load(page: page, reset: false);
      if (!mounted || _loadMoreError != null) break;
      final all = _threadImages;
      if (all.length > before) {
        return (images: all.sublist(before), hasMore: _hasMoreInDirection);
      }
    }
    return (images: const <RichImageNode>[], hasMore: _hasMoreInDirection);
  }

  Future<void> _openReplyEditor({TiebaPost? quotePost}) async {
    if (context.read<FrostedSettings>().hideReplyComposer) {
      showFrostedToast(context, '回帖入口已隐藏，可在「设置 → 自定义显示」重新开启');
      return;
    }
    if (!await ensureLoggedIn(context, reason: '登录后即可回复帖子')) return;
    if (!mounted) return;
    final ok = await openReply(
      context,
      forumId: _effectiveForumId,
      forumName: _effectiveForumName,
      threadId: widget.threadId,
      quotePostId: quotePost?.id,
      replyUid: quotePost?.author.id,
      replyUserName: quotePost?.author.displayName,
      tbs: _tbs,
    );
    if (ok == true && mounted) {
      unawaited(_load(page: _currentPage, reset: true));
    }
  }

  Future<void> _showThreadActions() async {
    final picked = await showFrostedChoices<String>(
      context,
      title: '帖子操作',
      choices: [
        FrostedChoice(
          value: 'lz',
          label: _seeLz ? '查看全部楼层' : '只看楼主',
          selected: _seeLz,
        ),
        const FrostedChoice(value: 'jump', label: '跳页'),
        if (_effectiveForumName.isNotEmpty)
          FrostedChoice(value: 'forum', label: '进入 $_effectiveForumName吧'),
        const FrostedChoice(value: 'copy_text', label: '复制'),
        const FrostedChoice(value: 'copy', label: '复制链接'),
        const FrostedChoice(value: 'share', label: '分享帖子'),
        const FrostedChoice(value: 'report', label: '举报帖子'),
        if (_threadMine)
          const FrostedChoice(
            value: 'delete_thread',
            label: '删除我的主题帖',
            destructive: true,
          )
        else if (_iAmBawu)
          const FrostedChoice(
            value: 'delete_thread_bawu',
            label: '吧务删除主题帖',
            destructive: true,
          ),
      ],
    );
    if (picked == null || !mounted) return;
    final url = 'https://tieba.baidu.com/p/${widget.threadId}';
    switch (picked) {
      case 'lz':
        setState(() {
          _seeLz = !_seeLz;
          _posts = [];
        });
        unawaited(_load(page: 1, reset: true));
      case 'jump':
        final total = _pageInfo.effectiveTotalPage;
        final raw = await showFrostedInputDialog(
          context,
          title: '跳转到指定页 (1 - $total)',
          initial: '$_currentPage',
          hint: '输入页码',
        );
        final target = int.tryParse(raw ?? '');
        if (target != null && target >= 1 && target <= total && mounted) {
          setState(() => _posts = []);
          unawaited(_load(page: target, reset: true));
        }
      case 'forum':
        await openForum(context, _effectiveForumName);
      case 'copy_text':
        await showCopyTextDialog(
          context,
          [
            _thread.displayTitle,
            if (_firstFloor != null) richTextToPlainText(_firstFloor!.content),
          ].where((e) => e.isNotEmpty).join('\n'),
        );
      case 'copy':
        await Clipboard.setData(ClipboardData(text: url));
        if (mounted) showFrostedToast(context, '已复制链接');
      case 'share':
        await NativeChannels.shareText(
          '${_thread.displayTitle}\n$url',
          subject: _thread.displayTitle,
        );
      case 'report':
        final postId = _thread.firstPostId > 0
            ? _thread.firstPostId
            : (_firstFloor?.id ?? 0);
        if (postId <= 0) {
          showFrostedToast(context, '还拿不到主题帖楼层', level: BannerLevel.error);
          return;
        }
        await _report(postId: postId);
      case 'delete_thread':
        await _deleteThread(mine: true);
      case 'delete_thread_bawu':
        await _deleteThread(mine: false);
    }
  }

  Future<void> _showPostActions(TiebaPost post) async {
    final mine = _myUid > 0 && post.authorId == _myUid;
    final isOp = post.floor == 1;
    final replyEnabled = !context.read<FrostedSettings>().hideReplyComposer;
    final picked = await showFrostedChoices<String>(
      context,
      title: '${post.floor}楼 · ${post.author.displayName}',
      choices: [
        if (replyEnabled) const FrostedChoice(value: 'reply', label: '回复此楼'),
        // 主楼没有楼中楼，别给一个点进去空空如也的入口。
        if (!isOp) const FrostedChoice(value: 'subposts', label: '查看楼中楼'),
        const FrostedChoice(value: 'author', label: '查看作者主页'),
        const FrostedChoice(value: 'copy_text', label: '复制'),
        const FrostedChoice(value: 'copy', label: '复制楼层链接'),
        const FrostedChoice(value: 'report', label: '举报此楼'),
        if (mine && !isOp)
          const FrostedChoice(
            value: 'delete',
            label: '删除我的回复',
            destructive: true,
          )
        else if (mine && isOp)
          const FrostedChoice(
            value: 'delete_thread',
            label: '删除我的主题帖',
            destructive: true,
          )
        else if (_iAmBawu)
          FrostedChoice(
            value: 'delete_bawu',
            label: isOp ? '吧务删除主题帖' : '吧务删除此楼',
            destructive: true,
          ),
      ],
    );
    if (picked == null || !mounted) return;
    switch (picked) {
      case 'reply':
        await _openReplyEditor(quotePost: post);
      case 'subposts':
        await openSubPosts(
          context,
          threadId: widget.threadId,
          postId: post.id,
          forumId: _effectiveForumId,
          forumName: _effectiveForumName,
          lzUserId: _lzUserId,
          tbs: _tbs,
          initialPost: post,
        );
      case 'author':
        if (post.author.id > 0) {
          await openUserProfile(
            context,
            uid: post.author.id,
            portrait: post.author.portrait,
            initialName: post.author.displayName,
          );
        }
      case 'copy_text':
        // 首楼的标题并进了正文首行，复制时按「标题 + 正文」拼回去。
        await _copyPost(post);
      case 'copy':
        final link =
            'https://tieba.baidu.com/p/${widget.threadId}?pid=${post.id}';
        await Clipboard.setData(ClipboardData(text: link));
        if (mounted) showFrostedToast(context, '已复制楼层链接');
      case 'report':
        await _report(postId: post.id);
      case 'delete':
        await _deletePost(post, mine: true);
      case 'delete_thread':
        await _deleteThread(mine: true);
      case 'delete_bawu':
        if (isOp) {
          await _deleteThread(mine: false);
        } else {
          await _deletePost(post, mine: false);
        }
    }
  }

  /// 与 TiebaLite 一致：首楼复制「标题 + 正文」，其余楼层只复制正文。
  String _copyTextOf(TiebaPost post) {
    final body = richTextToPlainText(post.content);
    if (post.floor != 1) return body;
    return [_thread.displayTitle, body].where((e) => e.isNotEmpty).join('\n');
  }

  /// 打开「复制」面板：正文可长按框选，也可以一键复制全部。
  Future<void> _copyPost(TiebaPost post) =>
      showCopyTextDialog(context, _copyTextOf(post));

  /// 下一页没加载出来时给一个可点的胶囊，别让用户以为楼层就到这里。
  Widget _buildLoadMoreRetry(BuildContext context, ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Center(
        child: PressScale(
          scale: 0.98,
          child: FrostedTapSurface(
            onPressed: () {
              final next = _isDesc ? _currentPage - 1 : _currentPage + 1;
              if (next < 1) return;
              unawaited(_load(page: next, reset: false));
            },
            pill: true,
            fill: context.surfaceLevel.next.colorOf(scheme),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  GlyphIcon(
                    FrostedGlyphs.refresh,
                    size: 14,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '加载失败，点击重试',
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 跳楼进来后，在楼层上方提示「还能往上加载更早的楼层」。
  Widget _buildLoadPreviousFloors(BuildContext context, ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
      child: PressScale(
        scale: 0.98,
        enabled: !_loadingPrev,
        child: FrostedTapSurface(
          onPressed: _loadingPrev ? null : _loadPreviousFloors,
          pill: true,
          fill: context.surfaceLevel.next.colorOf(scheme),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (_loadingPrev)
                  const ActivityIndicator(size: 14)
                else
                  Transform.flip(
                    flipY: true,
                    child: GlyphIcon(
                      Glyphs.chevronDown,
                      size: 14,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                const SizedBox(width: 6),
                Text(
                  _loadingPrev ? '正在加载之前的楼层…' : '点击加载之前的楼层',
                  style: AppTextStyle.footnote
                      .of(context)
                      .copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 帖内动作：只看楼主 / 收藏 / 更多。顶栏与回复区顶栏共用同一份。
  List<Widget> _threadActions(ColorScheme scheme) => [
    PressScale(
      scale: 0.92,
      child: IconButton(
        onPressed: () {
          setState(() {
            _seeLz = !_seeLz;
            _posts = [];
          });
          unawaited(_load(page: 1, reset: true));
        },
        tooltip: _seeLz ? '查看全部' : '只看楼主',
        icon: GlyphIcon(
          FrostedGlyphs.person,
          size: 20,
          color: _seeLz ? scheme.primary : scheme.onSurface,
          fill: _seeLz ? 1 : 0,
        ),
      ),
    ),
    PressScale(
      scale: 0.92,
      child: IconButton(
        onPressed: _toggleCollect,
        tooltip: _thread.isCollected ? '取消收藏' : '收藏',
        icon: context.disableAnimations
            ? GlyphIcon(
                FrostedGlyphs.bookmark,
                size: 20,
                color: _thread.isCollected ? scheme.primary : scheme.onSurface,
                fill: _thread.isCollected ? 1 : 0,
              )
            : IconTheme(
                data: IconThemeData(
                  size: 20,
                  color: _thread.isCollected
                      ? scheme.primary
                      : scheme.onSurface,
                ),
                child: AnimatedGlyph(
                  glyph: FrostedGlyphs.bookmark,
                  filled: _thread.isCollected,
                ),
              ),
      ),
    ),
    PressScale(
      scale: 0.92,
      child: IconButton(
        onPressed: _showThreadActions,
        tooltip: '更多',
        icon: const GlyphIcon(FrostedGlyphs.more, size: 20),
      ),
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final (
      :hideReplyComposer,
      :hideReply,
      :autoHideBars,
      :commentStyle,
      :showUsername,
      :hideMedia,
    ) = context
        .select<
          FrostedSettings,
          ({
            bool hideReplyComposer,
            bool hideReply,
            bool autoHideBars,
            CommentStyle commentStyle,
            bool showUsername,
            bool hideMedia,
          })
        >(
          (s) => (
            hideReplyComposer: s.hideReplyComposer,
            hideReply: s.hideReply,
            autoHideBars: s.topBarHidesOnScroll,
            commentStyle: s.commentStyle,
            showUsername: s.showBothUsernameAndNickname,
            hideMedia: s.hideMedia,
          ),
        );
    final topBarHidesOnScroll = autoHideBars;
    final replyEnabled = !hideReplyComposer;
    final title = _effectiveForumName.isNotEmpty
        ? '$_effectiveForumName吧'
        : '帖子详情';

    return FrostedPage(
      title: title,
      centerTitle: true,
      hiddenListenable: _barHidden,
      titleWidget: _ForumTitlePill(
        forumName: _effectiveForumName,
        avatar: _effectiveForumAvatar,
        fallback: title,
        onTap: _effectiveForumName.isEmpty
            ? null
            : () => openForum(
                context,
                _effectiveForumName,
                initialAvatar: _effectiveForumAvatar,
              ),
      ),
      // 收藏 / 只看楼主 / 更多 已下移到底栏；「隐藏回复」时回复区整块不渲染，
      // 动作仍留在顶栏，否则帖内就没有入口了。
      actions: hideReply ? _threadActions(scheme) : const [],
      foot: _BottomReplyBar(
        replyEnabled: replyEnabled && !hideReply,
        onReplyTap: () => _openReplyEditor(),
        actions: hideReply ? const [] : _threadActions(scheme),
        sortValue: hideReply ? null : _sortType,
        sortOptions: _sortOptions,
        onSortChanged: _changeSort,
      ),
      body: ChromeScrollListener(
        // 底栏不参与滚动隐藏，这里只管顶栏。
        enabled: topBarHidesOnScroll,
        onHiddenChanged: (hidden) {
          if (mounted && hidden != _barHidden.value) {
            _barHidden.value = hidden;
          }
        },
        child: FrostedRefresh(
          topInset: pageTopInset(context),
          onRefresh: () => _load(page: 1, reset: true),
          child: _buildBody(
            context,
            scheme,
            hideReply: hideReply,
            replyEnabled: replyEnabled,
            commentStyle: commentStyle,
            showUsername: showUsername,
            hideMedia: hideMedia,
          ),
        ),
      ),
    );
  }

  /// 排序选项：底部弹出菜单与宽屏分段控件共用同一份。
  static const List<(int, String)> _sortOptions = [
    (0, '正序'),
    (1, '倒序'),
    (2, '热门'),
  ];

  void _changeSort(int v) {
    if (v == _sortType) return;
    _jumpPostId = 0;
    setState(() {
      _sortType = v;
      _posts = [];
    });
    _scrollToReplies();
    // 倒序从最后一页进，直接就是最新回复；正序/热门从第一页。
    final last = _pageInfo.effectiveTotalPage;
    final target = v == 1 && last > 0 ? last : 1;
    unawaited(_load(page: target, reset: true, scrollToReplies: true));
  }

  Widget _buildBody(
    BuildContext context,
    ColorScheme scheme, {
    required bool hideReply,
    required bool replyEnabled,
    required CommentStyle commentStyle,
    required bool showUsername,
    required bool hideMedia,
  }) {
    final top = pageTopInset(context);
    if (_loading && _firstFloor == null && _posts.isEmpty) {
      return FeedSkeletonList(topInset: top, count: 4);
    }
    if (_error != null && _firstFloor == null && _posts.isEmpty) {
      return FrostedEmpty(
        title: '加载帖子失败',
        message: _error,
        icon: FrostedGlyphs.forum,
        action: FilledButton(
          onPressed: () => _load(page: 1, reset: true),
          child: const Text('重试'),
        ),
      );
    }

    final bottomPad = MediaQuery.paddingOf(context).bottom + 96;
    return CustomScrollView(
      controller: _scroll,
      scrollCacheExtent: const ScrollCacheExtent.pixels(600),
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(14, top + 8, 14, 0),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_firstFloor != null) ...[
                  PostTile(
                    key: ValueKey('post-1-${_firstFloor!.id}'),
                    post: _firstFloor!,
                    lzUserId: _lzUserId,
                    isFirstFloor: true,
                    replyCount: _thread.replyNum,
                    // 标题并进主楼正文首行，不再单独占一块。
                    leadingTitle: _thread.displayTitle,
                    commentStyle: commentStyle,
                    showUsername: showUsername,
                    hideMedia: hideMedia,
                    onAuthorTap: _firstFloor!.author.id > 0
                        ? () => openUserProfile(
                            context,
                            uid: _firstFloor!.author.id,
                            portrait: _firstFloor!.author.portrait,
                            initialName: _firstFloor!.author.displayName,
                          )
                        : null,
                    onAgreeTap: () =>
                        _togglePostAgree(_firstFloor!, isFirst: true),
                    onReplyTap: replyEnabled ? () => _openReplyEditor() : null,
                    // 主楼也走同一套楼层菜单，否则「复制 / 举报」只有楼层能用。
                    onCopyTap: () => _copyPost(_firstFloor!),
                    onMoreTap: () => _showPostActions(_firstFloor!),
                    onLinkTap: (url) => openTiebaUrl(context, url),
                    onAtTap: (uid, name) =>
                        openUserProfile(context, uid: uid, initialName: name),
                    onImageTap: _openThreadImage,
                    onVideoTap: (v) =>
                        openVideoPlayer(context, videoUrl: v.videoUrl),
                  ),
                  const SizedBox(height: 12),
                ],
                if (_thread.poll != null &&
                    _thread.poll!.options.isNotEmpty) ...[
                  _PollCard(
                    poll: _thread.poll!,
                    onVote: (optionIds) async {
                      if (!await ensureLoggedIn(context, reason: '登录后即可参与投票')) {
                        return;
                      }
                      if (!context.mounted) return;
                      final repo = context.read<TiebaRepo>();
                      try {
                        await repo.votePoll(
                          forumId: _effectiveForumId,
                          threadId: widget.threadId,
                          optionIds: optionIds,
                        );
                        if (context.mounted) {
                          showFrostedToast(context, '投票成功');
                          unawaited(_load(page: 1, reset: true));
                        }
                      } on Object catch (e) {
                        if (context.mounted) {
                          showFrostedToast(
                            context,
                            cleanError(e),
                            level: BannerLevel.error,
                          );
                        }
                      }
                    },
                  ),
                  const SizedBox(height: 12),
                ],
                // 只看楼主 / 收藏 / 更多 与 正序/倒序/热门 已下移到底栏，
                // 这里只留一个锚点，滚动定位「回复区顶部」还靠它。
                if (!hideReply) SizedBox(height: 0, key: _repliesKey),
              ],
            ),
          ),
        ),
        if (!hideReply) ...[
          if (_posts.isEmpty && _loading)
            SliverToBoxAdapter(
              child: SizedBox(
                height: (MediaQuery.sizeOf(context).height - top - 160).clamp(
                  180.0,
                  double.infinity,
                ),
                child: const FrostedLoading(),
              ),
            )
          else if (_posts.isEmpty && !_loading)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: 14, vertical: 36),
                child: FrostedEmpty(
                  title: '还没有回复',
                  message: '来做第一个评论的吧友吧',
                  icon: FrostedGlyphs.comment,
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              sliver: SliverList.separated(
                itemCount: _posts.length,
                separatorBuilder: (_, _) => SizedBox(
                  height: commentStyle == CommentStyle.merged ? 18 : 10,
                ),
                itemBuilder: (context, i) {
                  final post = _posts[i];
                  final tile = PostTile(
                    key: ValueKey('post-${post.id}'),
                    post: post,
                    lzUserId: _lzUserId,
                    commentStyle: commentStyle,
                    showUsername: showUsername,
                    hideMedia: hideMedia,
                    onAuthorTap: post.author.id > 0
                        ? () => openUserProfile(
                            context,
                            uid: post.author.id,
                            portrait: post.author.portrait,
                            initialName: post.author.displayName,
                          )
                        : null,
                    onAgreeTap: () => _togglePostAgree(post, isFirst: false),
                    onReplyTap: replyEnabled
                        ? () => _openReplyEditor(quotePost: post)
                        : null,
                    onCopyTap: () => _copyPost(post),
                    onSubPostsTap: () => openSubPosts(
                      context,
                      threadId: widget.threadId,
                      postId: post.id,
                      forumId: _effectiveForumId,
                      forumName: _effectiveForumName,
                      lzUserId: _lzUserId,
                      tbs: _tbs,
                      initialPost: post,
                    ),
                    onMoreTap: () => _showPostActions(post),
                    onLinkTap: (url) => openTiebaUrl(context, url),
                    onAtTap: (uid, name) =>
                        openUserProfile(context, uid: uid, initialName: name),
                    onImageTap: _openThreadImage,
                    onVideoTap: (v) =>
                        openVideoPlayer(context, videoUrl: v.videoUrl),
                  );
                  if (post.id == _jumpPostId) {
                    final jumped = KeyedSubtree(key: _jumpPostKey, child: tile);
                    if (_lowestPage <= 1) return jumped;
                    // 跳楼进来时，在目标楼层上方给一条「加载更早楼层」的入口。
                    return Column(
                      children: [
                        _buildLoadPreviousFloors(context, scheme),
                        jumped,
                      ],
                    );
                  }
                  return tile;
                },
              ),
            ),
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(14, 0, 14, bottomPad),
              child: _loadingMore
                  ? const Padding(
                      padding: EdgeInsets.symmetric(vertical: 16),
                      child: FrostedLoading(),
                    )
                  : _loadMoreError != null
                  ? _buildLoadMoreRetry(context, scheme)
                  : (!_hasMoreInDirection && _posts.isNotEmpty)
                  ? Padding(
                      padding: const EdgeInsets.symmetric(vertical: 18),
                      child: Center(
                        child: Text(
                          '— 到底了 —',
                          style: AppTextStyle.caption1
                              .of(context)
                              .copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ),
        ] else
          SliverToBoxAdapter(child: SizedBox(height: bottomPad)),
      ],
    );
  }
}

/// 帖子页底栏：回复入口居中，帖内动作在左、排序在右。
///
/// 底栏不随滚动隐藏（顶栏可以），所以这里不接任何 `hiddenListenable`。
///
/// 宽屏一行：动作、居中的回复框、右侧分段排序。
/// 窄屏同样一行，但排序换成弹出式（一颗显示当前排序的按钮），
/// 回复框收成「发言」按钮——三段并排在手机上会把文字挤没。
class _BottomReplyBar extends StatelessWidget {
  const _BottomReplyBar({
    required this.replyEnabled,
    required this.onReplyTap,
    required this.actions,
    required this.sortValue,
    required this.sortOptions,
    required this.onSortChanged,
  });

  /// 「隐藏回帖功能」关掉时只留动作与排序，不再摆一个点了没用的输入条。
  final bool replyEnabled;
  final VoidCallback onReplyTap;

  /// 只看楼主 / 收藏 / 更多。
  final List<Widget> actions;

  /// 当前排序；「隐藏回复」时为 null（整块不显示）。
  final int? sortValue;

  final List<(int, String)> sortOptions;
  final ValueChanged<int> onSortChanged;

  /// 一行放得下动作、回复框、分段排序的最小宽度。
  static const double _singleRowMinWidth = 520;

  /// 宽屏时排序控件的宽度。
  static const double _sortWidthWide = 176;

  /// 回复框最长拉到这么宽，再宽就在两侧留白、居中显示。
  static const double _replyBoxMaxWidth = 460;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final bottom = MediaQuery.paddingOf(context).bottom;
    final sortValue = this.sortValue;

    final replyBox = replyEnabled
        ? ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _replyBoxMaxWidth),
            child: SizedBox(
              width: double.infinity,
              child: FrostedTapSurface(
                onPressed: onReplyTap,
                pill: true,
                fill: SurfaceLevel.card.colorOf(scheme),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  child: Text(
                    '说点什么...',
                    textAlign: TextAlign.center,
                    style: AppTextStyle.subheadline
                        .of(context)
                        .copyWith(color: scheme.onSurfaceVariant),
                  ),
                ),
              ),
            ),
          )
        : null;

    return FrostedBlurBar(
      child: Padding(
        padding: EdgeInsets.fromLTRB(10, 8, 10, bottom + 8),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= _singleRowMinWidth;
            if (wide) {
              // 宽屏：动作在左、回复框居中、排序在右。
              //
              // 居中用 `heightFactor: 1`：底栏拿到的是松约束（最大高度是整个
              // 页面），不钉住高度的话 [Center] 会撑满整页，底栏变成一堵满屏
              // 的毛玻璃把正文全挡住、也不贴底。
              return Row(
                children: [
                  ...actions,
                  Expanded(
                    child: replyBox == null
                        ? const SizedBox.shrink()
                        : Center(heightFactor: 1, child: replyBox),
                  ),
                  if (sortValue != null)
                    SizedBox(
                      width: _sortWidthWide,
                      child: FrostedSegmentedControl<int>(
                        value: sortValue,
                        onChanged: onSortChanged,
                        segments: sortOptions,
                      ),
                    ),
                ],
              );
            }
            // 窄屏：仍然一行。排序收成弹出式按钮，回复框收成「发言」。
            return Row(
              children: [
                ...actions,
                const Spacer(),
                if (sortValue != null)
                  _SortMenuButton(
                    value: sortValue,
                    options: sortOptions,
                    onChanged: onSortChanged,
                  ),
                if (replyBox != null) ...[
                  const SizedBox(width: 8),
                  _SpeakButton(onPressed: onReplyTap),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

/// 窄屏底栏上的排序入口：显示当前排序，点开在它上方弹出菜单。
class _SortMenuButton extends StatelessWidget {
  const _SortMenuButton({
    required this.value,
    required this.options,
    required this.onChanged,
  });

  final int value;
  final List<(int, String)> options;
  final ValueChanged<int> onChanged;

  String get _label {
    for (final (v, label) in options) {
      if (v == value) return label;
    }
    return options.isEmpty ? '' : options.first.$2;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return PopupAnchor(
      // 底栏贴着屏幕底边，菜单往上弹才不会被裁掉（默认就是 overAnchorEnd）。
      targetBuilder: (open) => FrostedTapSurface(
        onPressed: open,
        pill: true,
        fill: SurfaceLevel.card.colorOf(scheme),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _label,
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(
                      color: scheme.onSurface,
                      fontWeight: FontWeight.w600,
                    ),
              ),
              const SizedBox(width: 2),
              GlyphIcon(
                Glyphs.chevronDown,
                size: 14,
                color: scheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
      popupBuilder: (_) => PopupMenu(
        items: [
          for (final (v, label) in options)
            PopupMenuItem(
              label: label,
              checked: v == value,
              onPressed: () {
                if (v != value) onChanged(v);
              },
            ),
        ],
      ),
    );
  }
}

/// 窄屏底栏上的「发言」按钮，代替占一整行的回复框。
class _SpeakButton extends StatelessWidget {
  const _SpeakButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return FrostedTapSurface(
      onPressed: onPressed,
      pill: true,
      fill: scheme.primary.withValues(alpha: 0.14),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Text(
          '发言',
          style: AppTextStyle.subheadline
              .of(context)
              .copyWith(color: scheme.primary, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }
}

class _PollCard extends StatefulWidget {
  const _PollCard({required this.poll, required this.onVote});

  final TiebaPoll poll;
  final Future<void> Function(List<int> optionIds) onVote;

  @override
  State<_PollCard> createState() => _PollCardState();
}

class _PollCardState extends State<_PollCard> {
  final Set<int> _selected = {};
  bool _submitting = false;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final poll = widget.poll;
    final total = poll.totalPoll > 0 ? poll.totalPoll : poll.totalNum;

    return FrostedCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                poll.title.isNotEmpty ? poll.title : '投票',
                style: AppTextStyle.headline
                    .of(context)
                    .copyWith(fontWeight: FontWeight.w600),
              ),
              const SizedBox(width: 8),
              FrostedTag(label: poll.isMulti ? '多选' : '单选'),
              const Spacer(),
              Text(
                '${formatCount(total)} 票',
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (final opt in poll.options) ...[
            Builder(
              builder: (innerContext) {
                final chosen = _selected.contains(opt.id);
                final ratio = total > 0
                    ? (opt.num / total).clamp(0.0, 1.0)
                    : 0.0;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: FrostedTapSurface(
                    onPressed: poll.isPolled || _submitting
                        ? null
                        : () {
                            setState(() {
                              if (poll.isMulti) {
                                if (chosen) {
                                  _selected.remove(opt.id);
                                } else {
                                  _selected.add(opt.id);
                                }
                              } else {
                                _selected
                                  ..clear()
                                  ..add(opt.id);
                              }
                            });
                          },
                    radius: AppCorner.sm,
                    fill: chosen
                        ? scheme.primary.withValues(alpha: 0.16)
                        : innerContext.surfaceLevel.next.colorOf(scheme),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              opt.text,
                              style: AppTextStyle.subheadline.of(innerContext),
                            ),
                          ),
                          if (poll.isPolled)
                            Text(
                              '${(ratio * 100).round()}% (${opt.num})',
                              style: AppTextStyle.caption1
                                  .of(innerContext)
                                  .copyWith(color: scheme.primary),
                            )
                          else if (chosen)
                            GlyphIcon(
                              Glyphs.check,
                              size: 16,
                              color: scheme.primary,
                            ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ],
          if (!poll.isPolled)
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton(
                onPressed: _selected.isEmpty || _submitting
                    ? null
                    : () async {
                        setState(() => _submitting = true);
                        await widget.onVote(_selected.toList());
                        if (mounted) setState(() => _submitting = false);
                      },
                child: Text(_submitting ? '提交中...' : '投票'),
              ),
            ),
        ],
      ),
    );
  }
}

/// 顶栏中央的吧名胶囊：头像 + 吧名，点击进吧。
///
/// 对齐 TiebaLite `ThreadPage` 的 `TopBar`——吧名在那里就是一个带底色的可点胶囊，
/// 而不是纯文本标题，这样「进吧」这件事在页面上有明确入口。
class _ForumTitlePill extends StatelessWidget {
  const _ForumTitlePill({
    required this.forumName,
    required this.avatar,
    required this.fallback,
    this.onTap,
  });

  final String forumName;
  final String avatar;
  final String fallback;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    if (onTap == null) {
      return Text(fallback, maxLines: 1, overflow: TextOverflow.ellipsis);
    }
    return PressScale(
      scale: 0.95,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.fromLTRB(3, 3, 12, 3),
          decoration: ShapeDecoration(
            color: scheme.surfaceContainerHighest,
            shape: AppShape.full,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              RemoteImage(
                url: avatar,
                width: 26,
                height: 26,
                radius: AppCorner.full,
                placeholderColor: scheme.surfaceContainerHigh,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  '$forumName吧',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.footnote
                      .of(context)
                      .copyWith(
                        color: scheme.onSurface,
                        fontWeight: FontWeight.w600,
                      ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
