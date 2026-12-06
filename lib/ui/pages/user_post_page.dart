import 'dart:async';

import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/models.dart';
import '../../data/repo.dart';
import '../routes.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/refresh.dart';
import '../widgets/rich_text.dart';
import '../widgets/segmented_capsule.dart';

/// TA 的帖子 / 回复列表页。
class UserPostPage extends StatefulWidget {
  const UserPostPage({
    super.key,
    required this.uid,
    this.title = '帖子与回复',
    this.initialThreads = true,
  });

  final int uid;
  final String title;
  final bool initialThreads;

  @override
  State<UserPostPage> createState() => _UserPostPageState();
}

class _UserPostPageState extends State<UserPostPage> {
  final ScrollController _scroll = ScrollController();
  late bool _isThread = widget.initialThreads;
  List<UserPostItem> _items = [];
  int _page = 1;
  bool _hasMore = true;
  bool _hidePost = false;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => unawaited(_load(refresh: true)),
    );
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  bool _loadMoreQueued = false;

  void _onScroll() {
    if (!_scroll.hasClients || _loadMoreQueued) return;
    if (_scroll.offset >= _scroll.position.maxScrollExtent - 300 &&
        _hasMore &&
        !_loading &&
        !_loadingMore) {
      _loadMoreQueued = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _loadMoreQueued = false;
        if (!mounted || !_hasMore || _loading || _loadingMore) return;
        unawaited(_load(refresh: false));
      });
    }
  }

  Future<void> _load({required bool refresh}) async {
    if (refresh) {
      setState(() {
        _loading = _items.isEmpty;
        _error = null;
      });
    } else {
      setState(() => _loadingMore = true);
    }
    try {
      final nextPage = refresh ? 1 : _page + 1;
      final res = await context.read<TiebaRepo>().getUserPostsPage(
        uid: widget.uid,
        page: nextPage,
        isThread: _isThread,
      );
      if (!mounted) return;
      setState(() {
        if (refresh) {
          _items = res.items;
          _hidePost = res.hidePost;
          // 服务端按原始回复条数分页后再按主题帖聚合，单页聚合条数常少于 10，
          // 只要本页非空且未隐藏就可以继续往后翻，与 TiebaLite 一致。
          _hasMore = !res.hidePost && res.items.isNotEmpty;
        } else {
          final seen = {for (final e in _items) '${e.threadId}_${e.postId}'};
          final added = [
            for (final e in res.items)
              if (seen.add('${e.threadId}_${e.postId}')) e,
          ];
          _items = [..._items, ...added];
          _hasMore = !res.hidePost && added.isNotEmpty;
        }
        _page = nextPage;
        _loading = false;
        _loadingMore = false;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _error = cleanError(e);
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  /// 回复条目下发的标题是「回复：<原帖标题>」，列表里只留原帖标题本身。
  String _displayTitle(UserPostItem item) {
    var title = item.title.trim();
    for (final prefix in const ['回复：', '回复:']) {
      if (title.startsWith(prefix)) {
        title = title.substring(prefix.length).trim();
        break;
      }
    }
    return title;
  }

  Future<void> _openItem(UserPostItem item, {UserPostReply? reply}) {
    final targetReply =
        reply ?? (item.replies.length == 1 ? item.replies.first : null);
    if (!_isThread &&
        targetReply != null &&
        targetReply.isSubPost &&
        targetReply.postId > 0) {
      return openSubPosts(
        context,
        threadId: item.threadId,
        postId: 0,
        subPostId: targetReply.postId,
        forumId: item.forumId,
        forumName: item.forumName,
      );
    }
    final targetPostId = (targetReply?.postId ?? 0) > 0
        ? targetReply!.postId
        : item.postId;
    return openThread(
      context,
      threadId: item.threadId,
      forumId: item.forumId,
      forumName: item.forumName,
      postId: targetPostId > 0 ? targetPostId : null,
      initialTitle: _displayTitle(item),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return FrostedPage(
      title: widget.title,
      body: Padding(
        padding: EdgeInsets.only(top: pageTopInset(context)),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
              child: FrostedSegmentedControl<bool>(
                value: _isThread,
                onChanged: (v) {
                  if (v == _isThread) return;
                  setState(() {
                    _isThread = v;
                    _items = [];
                    _hidePost = false;
                    _hasMore = true;
                  });
                  unawaited(_load(refresh: true));
                },
                segments: const [
                  (true, '主题帖'),
                  (false, '回复'),
                ],
              ),
            ),
            Expanded(
              child: FrostedRefresh(
                onRefresh: () => _load(refresh: true),
                child: _loading && _items.isEmpty
                    ? const FrostedLoading(label: '加载中...')
                    : _error != null && _items.isEmpty
                        ? FrostedEmpty(
                            title: '加载失败',
                            message: _error,
                            icon: FrostedGlyphs.comment,
                            action: FilledButton(
                              onPressed: () => _load(refresh: true),
                              child: const Text('重试'),
                            ),
                          )
                        : _items.isEmpty
                            ? FrostedEmpty(
                                title: _hidePost
                                    ? (_isThread ? '对方已隐藏主题帖' : '对方已隐藏回复')
                                    : (_isThread ? '暂无主题帖' : '暂无回复'),
                                message: _hidePost
                                    ? '该用户开启了隐私设置，暂不支持查看'
                                    : null,
                                icon: FrostedGlyphs.comment,
                              )
                            : ListView.separated(
                                controller: _scroll,
                                scrollCacheExtent:
                                    const ScrollCacheExtent.pixels(600),
                                padding: EdgeInsets.fromLTRB(
                                  14,
                                  4,
                                  14,
                                  MediaQuery.paddingOf(context).bottom + 24,
                                ),
                                itemCount:
                                    _items.length + (_loadingMore ? 1 : 0),
                                separatorBuilder: (_, _) =>
                                    const SizedBox(height: 10),
                                itemBuilder: (context, idx) {
                                  if (idx >= _items.length) {
                                    return const Padding(
                                      padding: EdgeInsets.symmetric(
                                        vertical: 16,
                                      ),
                                      child: FrostedLoading(),
                                    );
                                  }
                                  final item = _items[idx];
                                  final title = _displayTitle(item);
                                  final groupedReplies = !_isThread &&
                                      item.replies.length > 1;
                                  final visibleReplies = groupedReplies
                                      ? item.replies.take(5).toList()
                                      : const <UserPostReply>[];
                                  final extraReplyCount = groupedReplies
                                      ? item.replies.length -
                                          visibleReplies.length
                                      : 0;
                                  return FrostedCard(
                                    onPressed: () => _openItem(item),
                                    child: Column(
                                      // 卡片内容比卡片窄时 CardSurface 会把它居中，
                                      // 短标题的回复会歪到中间；拉满宽度靠左排。
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        Text(
                                          title.isNotEmpty
                                              ? title
                                              : item.abstractText,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: AppTextStyle.headline
                                              .of(context)
                                              .copyWith(
                                                fontWeight: FontWeight.w600,
                                              ),
                                        ),
                                        if (groupedReplies) ...[
                                          const SizedBox(height: 6),
                                          for (var i = 0;
                                              i < visibleReplies.length;
                                              i++) ...[
                                            if (i > 0)
                                              Padding(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  vertical: 4,
                                                ),
                                                child: ColoredBox(
                                                  color: scheme.outlineVariant
                                                      .withValues(alpha: 0.45),
                                                  child: const SizedBox(
                                                    height: 0.5,
                                                    width: double.infinity,
                                                  ),
                                                ),
                                              ),
                                            _GroupedReplyRow(
                                              reply: visibleReplies[i],
                                              onTap: () => _openItem(
                                                item,
                                                reply: visibleReplies[i],
                                              ),
                                            ),
                                          ],
                                          if (extraReplyCount > 0) ...[
                                            const SizedBox(height: 4),
                                            Text(
                                              '还有 $extraReplyCount 条回复',
                                              style: AppTextStyle.caption1
                                                  .of(context)
                                                  .copyWith(
                                                    color:
                                                        scheme.onSurfaceVariant,
                                                  ),
                                            ),
                                          ],
                                        ] else if (item
                                                .abstractText.isNotEmpty &&
                                            item.abstractText != title) ...[
                                          const SizedBox(height: 6),
                                          Text(
                                            item.abstractText,
                                            maxLines: 3,
                                            overflow: TextOverflow.ellipsis,
                                            style: AppTextStyle.subheadline
                                                .of(context)
                                                .copyWith(
                                                  color:
                                                      scheme.onSurfaceVariant,
                                                ),
                                          ),
                                        ],
                                        if (item.images.isNotEmpty) ...[
                                          const SizedBox(height: 8),
                                          TiebaImageGrid(
                                            images: item.images,
                                            maxDisplay: 3,
                                            onTap: (i) => openImageViewer(
                                              context,
                                              images: item.images,
                                              initialIndex: i,
                                            ),
                                          ),
                                        ],
                                        const SizedBox(height: 8),
                                        Text(
                                          joinMeta([
                                            if (!_isThread &&
                                                item.replies.length == 1 &&
                                                item.replies.first.isSubPost)
                                              '楼中楼',
                                            if (item.forumName.isNotEmpty)
                                              '${item.forumName}吧',
                                            if (item.createTime > 0)
                                              formatTiebaTime(item.createTime),
                                            if (item.replyNum > 0)
                                              '${formatCount(item.replyNum)}回复',
                                          ]),
                                          style: AppTextStyle.caption1
                                              .of(context)
                                              .copyWith(
                                                color: scheme.onSurfaceVariant,
                                              ),
                                        ),
                                      ],
                                    ),
                                  );
                                },
                              ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GroupedReplyRow extends StatelessWidget {
  const _GroupedReplyRow({required this.reply, required this.onTap});

  final UserPostReply reply;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final subMeta = joinMeta([
      if (reply.isSubPost) '楼中楼',
      if (reply.createTime > 0) formatTiebaTime(reply.createTime),
    ]);
    return FrostedTapSurface(
      onPressed: onTap,
      radius: AppCorner.sm,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (reply.text.isNotEmpty)
              Text(
                reply.text,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.subheadline
                    .of(context)
                    .copyWith(color: scheme.onSurfaceVariant),
              ),
            if (subMeta.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                subMeta,
                style: AppTextStyle.caption2
                    .of(context)
                    .copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
