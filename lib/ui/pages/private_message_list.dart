import 'dart:async';

import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/im_center.dart';
import '../../data/im_socket.dart';
import '../../data/local_db.dart';
import '../../data/models.dart';
import '../../data/repo.dart';
import '../routes.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/refresh.dart';
import '../widgets/remote_image.dart';
import '../widgets/user_list.dart';

/// 独立的本地私信会话列表页（供 `openPrivateMessages(context)` 无指定 `uid` 时进入）。
class PrivateMessageListPage extends StatefulWidget {
  const PrivateMessageListPage({super.key});

  @override
  State<PrivateMessageListPage> createState() => _PrivateMessageListPageState();
}

class _PrivateMessageListPageState extends State<PrivateMessageListPage> {
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(context.read<ImCenter>().ensureConnected(syncAfterConnect: true));
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final top = pageTopInset(context);
    final bottom = MediaQuery.paddingOf(context).bottom + 24;
    return FrostedPage(
      title: '私信',
      actions: [
        IconButton(
          onPressed: () => unawaited(showNewPrivateMessagePicker(context)),
          tooltip: '发起私信',
          icon: const GlyphIcon(FrostedGlyphs.add, size: 22),
        ),
        IconButton(
          onPressed: () => unawaited(openPrivateMessagesWeb(context)),
          tooltip: '网页版私信',
          icon: const GlyphIcon(FrostedGlyphs.openExternal, size: 19),
        ),
      ],
      body: FrostedRefresh(
        topInset: top,
        onRefresh: () => context.read<ImCenter>().syncNow(announce: false),
        child: PrivateMessageListView(
          scrollController: _scroll,
          isLoggedIn: true,
          topInset: top,
          bottomInset: bottom,
        ),
      ),
    );
  }
}

/// 本地私信会话列表视图（嵌入消息页第三分栏）。
///
/// 宽屏平板点击会话时通过 [openPrivateChat] 在右栏打开 [ChatPage]；
/// 同时保留「发起新私信」与「网页版兜底」入口。
class PrivateMessageListView extends StatelessWidget {
  const PrivateMessageListView({
    super.key,
    required this.scrollController,
    required this.isLoggedIn,
    required this.topInset,
    required this.bottomInset,
  });

  final ScrollController scrollController;
  final bool isLoggedIn;
  final double topInset;
  final double bottomInset;

  @override
  Widget build(BuildContext context) {
    if (!isLoggedIn) {
      return FrostedEmpty(
        title: '登录后收发本地私信',
        message: '直连贴吧私信通道，离线也能回看本机聊天记录',
        icon: FrostedGlyphs.comment,
        action: FilledButton(
          onPressed: () => openLogin(context),
          child: const Text('登录贴吧'),
        ),
      );
    }

    final im = context.watch<ImCenter>();
    final conversations = im.conversations;
    final pane = DetailPaneScope.maybeOf(context);
    final selectedKey = pane?.selection;

    final statusBanner = _buildStatusBanner(context, im);
    if (conversations.isEmpty) {
      return LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          controller: scrollController,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(14, topInset + 8, 14, bottomInset),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: (constraints.maxHeight - topInset - bottomInset - 16)
                  .clamp(0.0, double.infinity),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (statusBanner != null) ...[
                  statusBanner,
                  const SizedBox(height: 16),
                ],
                FrostedEmpty(
                  title: '暂无本地私信会话',
                  message: '收到新私信或主动给吧友发消息后会保存在本地；更早的历史记录可在网页版查看',
                  icon: FrostedGlyphs.comment,
                  action: Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      FilledButton(
                        onPressed: () =>
                            unawaited(showNewPrivateMessagePicker(context)),
                        child: const Text('发起私信'),
                      ),
                      TextButton(
                        onPressed: () =>
                            unawaited(openPrivateMessagesWeb(context)),
                        child: const Text('网页版查看旧记录'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final headerOffset = statusBanner == null ? 0 : 1;
    return ListView.separated(
      controller: scrollController,
      scrollCacheExtent: const ScrollCacheExtent.pixels(600),
      padding: EdgeInsets.fromLTRB(14, topInset + 8, 14, bottomInset),
      itemCount: conversations.length + headerOffset,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, idx) {
        if (headerOffset == 1 && idx == 0) {
          return statusBanner!;
        }
        final conv = conversations[idx - headerOffset];
        final isSelected = selectedKey == 'dm:${conv.peerUid}';
        return _ConversationTile(
          conversation: conv,
          selected: isSelected,
          onTap: () => unawaited(
            openPrivateChat(
              context,
              uid: conv.peerUid,
              name: conv.peerName,
              nameShow: conv.peerNameShow,
              portrait: conv.peerPortrait,
              preferDetailPane: true,
            ),
          ),
          onLongPress: () => unawaited(_showConversationMenu(context, conv)),
        );
      },
    );
  }

  Widget? _buildStatusBanner(BuildContext context, ImCenter im) {
    final scheme = context.colorScheme;
    if (im.connectionState == ImConnectionState.connected && !im.syncing) {
      return null;
    }
    final String text;
    final bool isError;
    if (im.syncing) {
      text = '正在同步新私信…';
      isError = false;
    } else if (im.connectionState == ImConnectionState.connecting) {
      text = '正在连接贴吧私信服务…';
      isError = false;
    } else if (im.connectionState == ImConnectionState.reconnecting) {
      text = '私信连接重连中…';
      isError = false;
    } else if (im.authRejected) {
      text = '登录态已失效，点此重新登录账号';
      isError = true;
    } else {
      text = im.lastError != null
          ? '私信未连接：${im.lastError}（点此重连）'
          : '私信尚未连接（点此连接）';
      isError = true;
    }

    return FrostedTapSurface(
      onPressed: () => im.authRejected
          ? unawaited(openLogin(context))
          : unawaited(im.ensureConnected(syncAfterConnect: true)),
      fill: isError
          ? scheme.errorContainer
          : SurfaceLevel.card.colorOf(scheme),
      radius: AppCorner.md,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        child: Row(
          children: [
            if (!isError) ...[
              const ActivityIndicator(size: 14),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: Text(
                text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.caption1.of(context).copyWith(
                  color: isError
                      ? scheme.onErrorContainer
                      : scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showConversationMenu(
    BuildContext context,
    ImConversationRecord conv,
  ) async {
    final im = context.read<ImCenter>();
    final picked = await showFrostedChoices<String>(
      context,
      title: conv.displayName,
      choices: [
        FrostedChoice(
          value: 'pin',
          label: conv.pinned ? '取消置顶' : '置顶会话',
          leading: const GlyphIcon(FrostedGlyphs.pin, size: 18),
        ),
        if (conv.unreadCount > 0)
          const FrostedChoice(
            value: 'read',
            label: '标记为已读',
            leading: GlyphIcon(FrostedGlyphs.signIn, size: 18),
          ),
        const FrostedChoice(
          value: 'profile',
          label: '查看对方主页',
          leading: GlyphIcon(FrostedGlyphs.person, size: 18),
        ),
        const FrostedChoice(
          value: 'delete',
          label: '删除本地会话',
          leading: GlyphIcon(FrostedGlyphs.delete, size: 18),
          destructive: true,
        ),
      ],
    );
    if (picked == null || !context.mounted) return;
    switch (picked) {
      case 'pin':
        await im.setPinned(conv.peerUid, !conv.pinned);
      case 'read':
        await im.markConversationRead(conv.peerUid);
      case 'profile':
        unawaited(
          openUserProfile(
            context,
            uid: conv.peerUid,
            portrait: conv.peerPortrait,
            initialName: conv.displayName,
          ),
        );
      case 'delete':
        final ok = await showFrostedConfirm(
          context,
          title: '删除本地会话',
          message: '将移除与「${conv.displayName}」的本地会话及聊天记录，确定吗？',
          confirmText: '删除',
          destructive: true,
        );
        if (ok == true && context.mounted) {
          await im.deleteConversation(conv.peerUid);
        }
    }
  }
}

class _ConversationTile extends StatelessWidget {
  const _ConversationTile({
    required this.conversation,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
  });

  final ImConversationRecord conversation;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final fill = selected
        ? scheme.primary.withValues(alpha: 0.14)
        : SurfaceLevel.card.colorOf(scheme);

    return FrostedCard(
      onPressed: onTap,
      onLongPress: onLongPress,
      fill: fill,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          Avatar(url: conversation.peerPortrait, size: 44),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (conversation.pinned) ...[
                      GlyphIcon(
                        FrostedGlyphs.pin,
                        size: 13,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 4),
                    ],
                    Expanded(
                      child: Text(
                        conversation.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.subheadline.of(context).copyWith(
                          color: scheme.onSurface,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (conversation.lastTime > 0) ...[
                      const SizedBox(width: 8),
                      Text(
                        formatTiebaTime(conversation.lastTime),
                        style: AppTextStyle.caption2.of(context).copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 5),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        conversation.lastContent.isEmpty
                            ? '暂无消息'
                            : conversation.previewText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.footnote.of(context).copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (conversation.unreadCount > 0) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: ShapeDecoration(
                          color: scheme.primary,
                          shape: AppShape.full,
                        ),
                        child: Text(
                          conversation.unreadCount > 99
                              ? '99+'
                              : '${conversation.unreadCount}',
                          style: AppTextStyle.caption2.of(context).copyWith(
                            color: scheme.onPrimary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 「发起私信」选人弹窗：支持搜吧友昵称/用户名，也支持直接输入数字 UID。
Future<void> showNewPrivateMessagePicker(BuildContext context) async {
  final picked = await showFloatingDialog<({int uid, String name, String nameShow, String portrait})>(
    context: context,
    child: const _NewPrivateMessageDialog(),
  );
  if (picked == null || !context.mounted) return;
  await openPrivateChat(
    context,
    uid: picked.uid,
    name: picked.name,
    nameShow: picked.nameShow,
    portrait: picked.portrait,
    preferDetailPane: true,
  );
}

class _NewPrivateMessageDialog extends StatefulWidget {
  const _NewPrivateMessageDialog();

  @override
  State<_NewPrivateMessageDialog> createState() =>
      _NewPrivateMessageDialogState();
}

class _NewPrivateMessageDialogState extends State<_NewPrivateMessageDialog> {
  final TextEditingController _query = TextEditingController();
  List<SearchUserItem> _results = const [];
  bool _searching = false;
  String? _error;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final kw = _query.text.trim();
    if (kw.isEmpty) return;
    setState(() {
      _searching = true;
      _error = null;
    });
    try {
      final list = await context.read<TiebaRepo>().searchUser(kw);
      if (!mounted) return;
      setState(() {
        _results = list;
        _searching = false;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _error = cleanError(e);
        _searching = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final numericUid = int.tryParse(_query.text.trim());
    final screen = MediaQuery.sizeOf(context);
    final width = (screen.width - 72).clamp(260.0, 420.0);

    return AlertDialog(
      title: '发起私信',
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        if (numericUid != null && numericUid > 0)
          TextButton(
            onPressed: () => Navigator.of(context).pop((
              uid: numericUid,
              name: '',
              nameShow: '',
              portrait: '',
            )),
            child: Text('直连 UID $numericUid'),
          ),
      ],
      child: SizedBox(
        width: width,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: ShapeDecoration(
                      color: SurfaceLevel.card.next.colorOf(scheme),
                      shape: AppShape.all(AppCorner.md),
                    ),
                    child: TextField(
                      controller: _query,
                      autofocus: true,
                      textInputAction: TextInputAction.search,
                      onChanged: (_) => setState(() {}),
                      onSubmitted: (_) => unawaited(_search()),
                      decoration: const InputDecoration.collapsed(
                        hintText: '昵称或 UID',
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FrostedTapSurface(
                  onPressed: _searching ? null : () => unawaited(_search()),
                  pill: true,
                  fill: scheme.primary,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    child: Text(
                      '搜索',
                      style: AppTextStyle.footnote.of(context).copyWith(
                        color: scheme.onPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (_searching)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 20),
                child: FrostedLoading(label: '搜索吧友中…'),
              )
            else if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  _error!,
                  style: AppTextStyle.footnote
                      .of(context)
                      .copyWith(color: scheme.error),
                ),
              )
            else if (_results.isNotEmpty)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 280),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: _results.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (_, idx) {
                    final u = _results[idx];
                    return UserListTile(
                      name: u.displayName,
                      portrait: u.portrait,
                      subtitle: u.intro,
                      onTap: u.uid > 0
                          ? () => Navigator.of(context).pop((
                              uid: u.uid,
                              name: u.name,
                              nameShow: u.showNickname,
                              portrait: u.portrait,
                            ))
                          : null,
                    );
                  },
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  '搜索昵称后点击吧友进入聊天，也可直接输入纯数字 UID。',
                  style: AppTextStyle.caption1.of(context).copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
