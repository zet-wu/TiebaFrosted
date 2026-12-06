import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:image_picker/image_picker.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../core/emoticons.dart';
import '../../core/html_text.dart';
import '../../data/im_center.dart';
import '../../data/im_proto.dart';
import '../../data/im_socket.dart';
import '../../data/local_db.dart';
import '../../data/repo.dart';
import '../../data/store.dart';
import '../official_client.dart';
import '../routes.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/copy_dialog.dart';
import '../widgets/glyphs.dart';
import '../widgets/press_scale.dart';
import '../widgets/remote_image.dart';
import '../widgets/rich_text.dart';

/// 本地私信聊天页（直连贴吧 IM WebSocket + 本地 SQLite 持久化）。
///
/// 列表采用 `reverse: true`，index 0 对应最新一条消息；支持贴吧经典表情、
/// 链接识别直跳、已读回执、失败重试、草稿自动暂存以及平板双栏切换会话。
class ChatPage extends StatefulWidget {
  const ChatPage({
    super.key,
    required this.peerUid,
    this.initialName = '',
    this.initialNameShow = '',
    this.initialPortrait = '',
  });

  final int peerUid;
  final String initialName;
  final String initialNameShow;
  final String initialPortrait;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final TextEditingController _input = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  bool _loading = true;
  bool _loadingMore = false;
  bool _loadMoreQueued = false;
  bool _atStart = false;
  bool _showEmojis = false;
  bool _sending = false;
  bool _peerChatBlocked = false;
  ImCenter? _im;
  LocalDb? _db;
  String _draftAccountUid = '';

  String _draftKeyFor(String accountUid, int peerUid) =>
      'dm_${accountUid}_$peerUid';

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocusChange);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _im = context.read<ImCenter>();
      _db = context.read<LocalDb>();
      unawaited(_activatePeer(widget.peerUid));
    });
  }

  @override
  void didUpdateWidget(covariant ChatPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.peerUid != widget.peerUid) {
      _saveDraftSync(oldWidget.peerUid);
      _input.clear();
      setState(() {
        _loading = true;
        _loadingMore = false;
        _atStart = false;
        _showEmojis = false;
        _peerChatBlocked = false;
      });
      unawaited(_activatePeer(widget.peerUid));
    }
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChange);
    _saveDraftSync(widget.peerUid);
    _im?.setActiveChatPeer(null);
    _input.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onFocusChange() {
    if (_focusNode.hasFocus && _showEmojis && mounted) {
      setState(() => _showEmojis = false);
    }
  }

  Future<void> _activatePeer(int peerUid) async {
    final im = _im ?? context.read<ImCenter>();
    final store = context.read<FrostedStore>();
    _draftAccountUid = store.uid;

    // 只在已有会话时顺手补齐头像/昵称，避免仅仅点开看一眼就落出一条「暂无消息」的空会话。
    if (im.conversationOf(peerUid) != null) {
      await im.openOrCreateConversation(
        peerUid: peerUid,
        peerName: widget.initialName,
        peerNameShow: widget.initialNameShow,
        peerPortrait: widget.initialPortrait,
      );
    }
    im.setActiveChatPeer(peerUid);
    final loaded = await im.loadMessages(peerUid, limit: 30);
    await _restoreDraft(peerUid);
    if (!mounted || widget.peerUid != peerUid) return;
    setState(() {
      _loading = false;
      _atStart = loaded.length < 30;
    });
    if (store.isLoggedIn) {
      unawaited(im.ensureConnected(syncAfterConnect: true));
    }
  }

  Future<void> _restoreDraft(int peerUid) async {
    final db = _db ?? context.read<LocalDb>();
    if (_draftAccountUid.isEmpty) return;
    final draft = await db.getDraft(_draftKeyFor(_draftAccountUid, peerUid));
    if (!mounted || widget.peerUid != peerUid || draft == null) return;
    if (_input.text.isEmpty && draft.content.isNotEmpty) {
      _input.text = draft.content;
    }
  }

  void _saveDraftSync(int peerUid) {
    final db = _db;
    if (db == null || _draftAccountUid.isEmpty) return;
    final key = _draftKeyFor(_draftAccountUid, peerUid);
    final text = _input.text.trim();
    if (text.isEmpty) {
      unawaited(db.deleteDraft(key));
    } else {
      unawaited(
        db.saveDraft(
          DraftRecord(
            key: key,
            content: text,
            updatedAt: DateTime.now().millisecondsSinceEpoch,
          ),
        ),
      );
    }
  }

  void _scheduleLoadMore() {
    if (_loadMoreQueued || _loadingMore || _atStart) return;
    _loadMoreQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadMoreQueued = false;
      if (mounted) unawaited(_loadMore());
    });
  }

  Future<void> _loadMore() async {
    if (_loadingMore || _atStart) return;
    setState(() => _loadingMore = true);
    try {
      final count = await context.read<ImCenter>().loadMoreMessages(
        widget.peerUid,
        limit: 30,
      );
      if (!mounted) return;
      setState(() {
        _loadingMore = false;
        if (count < 30) _atStart = true;
      });
    } on Object {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _sending) return;
    final warning = await showPrivateMessageWarning(
      context,
      peerUid: widget.peerUid,
    );
    if (warning != WriteWarningChoice.stay || !mounted) return;
    final im = context.read<ImCenter>();
    final conv = im.conversationOf(widget.peerUid);
    _input.clear();
    if (_draftAccountUid.isNotEmpty) {
      unawaited(
        context.read<LocalDb>().deleteDraft(
          _draftKeyFor(_draftAccountUid, widget.peerUid),
        ),
      );
    }
    setState(() => _sending = true);
    try {
      final result = await im.sendText(
        peerUid: widget.peerUid,
        text: text,
        peerName: conv?.peerName ?? widget.initialName,
        peerNameShow: conv?.peerNameShow ?? widget.initialNameShow,
        peerPortrait: conv?.peerPortrait ?? widget.initialPortrait,
      );
      if (!mounted) return;
      if (result.status == ImMessageStatus.failed &&
          result.failReason.isNotEmpty) {
        showFrostedToast(context, result.failReason, level: BannerLevel.error);
      }
    } on Object catch (e) {
      if (mounted) {
        showFrostedToast(context, cleanError(e), level: BannerLevel.error);
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _insertEmoji(TiebaEmoticon emo) {
    final text = _input.text;
    final sel = _input.selection;
    final insert = emo.insertText;
    if (sel.isValid && sel.start >= 0 && sel.end >= 0) {
      final next = text.replaceRange(sel.start, sel.end, insert);
      _input.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(offset: sel.start + insert.length),
      );
    } else {
      _input.text = '$text$insert';
      _input.selection = TextSelection.collapsed(offset: _input.text.length);
    }
  }

  void _toggleEmojis() {
    if (_showEmojis) {
      setState(() => _showEmojis = false);
    } else {
      _focusNode.unfocus();
      setState(() => _showEmojis = true);
    }
  }

  Future<({int width, int height})> _imageSize(File file) async {
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(await file.readAsBytes());
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      return (width: descriptor.width, height: descriptor.height);
    } on Object {
      return (width: 1080, height: 1080);
    } finally {
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  Future<void> _pickAndSendImage() async {
    if (_sending) return;
    final warning = await showPrivateMessageWarning(
      context,
      peerUid: widget.peerUid,
    );
    if (warning != WriteWarningChoice.stay || !mounted) return;
    final picked = await ImagePicker().pickImage(source: ImageSource.gallery);
    if (picked == null || !mounted) return;
    final file = File(picked.path);
    final dims = await _imageSize(file);
    if (!mounted) return;
    final im = context.read<ImCenter>();
    final conv = im.conversationOf(widget.peerUid);
    setState(() {
      _sending = true;
      _showEmojis = false;
    });
    try {
      final result = await im.sendImage(
        peerUid: widget.peerUid,
        file: file,
        width: dims.width,
        height: dims.height,
        peerName: conv?.peerName ?? widget.initialName,
        peerNameShow: conv?.peerNameShow ?? widget.initialNameShow,
        peerPortrait: conv?.peerPortrait ?? widget.initialPortrait,
      );
      if (!mounted) return;
      if (result.status == ImMessageStatus.failed &&
          result.failReason.isNotEmpty) {
        showFrostedToast(context, result.failReason, level: BannerLevel.error);
      }
    } on Object catch (e) {
      if (mounted) {
        showFrostedToast(context, cleanError(e), level: BannerLevel.error);
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  /// 收集当前会话所有带远端链接的图片，点击任意一张可直接在看图器中连翻与保存原图。
  void _openChatImageViewer(
    List<ImMessageRecord> messages,
    ImImagePayload target,
  ) {
    final allNodes = <RichImageNode>[];
    var initialIndex = 0;
    for (final m in messages.reversed) {
      if (!m.isImage) continue;
      for (final img in parseImImagePayloads(m.content)) {
        if (!img.hasRemoteUrl) continue;
        if (img.viewerUrl == target.viewerUrl &&
            img.thumbUrl == target.thumbUrl) {
          initialIndex = allNodes.length;
        }
        allNodes.add(
          RichImageNode(
            url: img.thumbUrl,
            originUrl: img.viewerUrl,
            width: img.bigWidth > 0 ? img.bigWidth : img.displayWidth,
            height: img.bigHeight > 0 ? img.bigHeight : img.displayHeight,
          ),
        );
      }
    }
    if (allNodes.isEmpty) return;
    unawaited(
      openImageViewer(context, images: allNodes, initialIndex: initialIndex),
    );
  }

  Future<void> _showMoreMenu(ImConversationRecord? conv) async {
    final picked = await showFrostedChoices<String>(
      context,
      title: _peerTitle(conv),
      choices: [
        const FrostedChoice(
          value: 'profile',
          label: '查看对方主页',
          leading: GlyphIcon(FrostedGlyphs.person, size: 18),
        ),
        FrostedChoice(
          value: 'block_chat',
          label: _peerChatBlocked ? '恢复对方私信权限' : '禁止对方给我发私信',
          subtitle: '同步到贴吧服务端隐私黑名单',
          leading: const GlyphIcon(FrostedGlyphs.shield, size: 18),
        ),
        const FrostedChoice(
          value: 'web',
          label: '在网页版中查看',
          subtitle: '查看历史云端记录或图片私信',
          leading: GlyphIcon(FrostedGlyphs.openExternal, size: 18),
        ),
        const FrostedChoice(
          value: 'clear',
          label: '清空本地聊天记录',
          leading: GlyphIcon(FrostedGlyphs.delete, size: 18),
          destructive: true,
        ),
      ],
    );
    if (picked == null || !mounted) return;
    switch (picked) {
      case 'profile':
        unawaited(
          openUserProfile(
            context,
            uid: widget.peerUid,
            portrait: conv?.peerPortrait ?? widget.initialPortrait,
            initialName: _peerTitle(conv),
          ),
        );
      case 'block_chat':
        await _toggleBlockChat();
      case 'web':
        await openPrivateMessagesWeb(context, uid: widget.peerUid);
      case 'clear':
        final ok = await showFrostedConfirm(
          context,
          title: '清空本地聊天记录',
          message: '仅删除本设备中与「${_peerTitle(conv)}」的私信副本，不会影响贴吧服务器。',
          confirmText: '清空',
          destructive: true,
        );
        if (ok == true && mounted) {
          await context.read<ImCenter>().clearMessages(widget.peerUid);
          if (mounted) showFrostedToast(context, '已清空本地记录');
        }
    }
  }

  Future<void> _toggleBlockChat() async {
    final next = !_peerChatBlocked;
    try {
      await context.read<TiebaRepo>().setUserChatBlocked(
        targetUid: widget.peerUid,
        blocked: next,
      );
      if (!mounted) return;
      setState(() => _peerChatBlocked = next);
      showFrostedToast(context, next ? '已禁止对方给你发私信' : '已恢复对方私信权限');
    } on Object catch (e) {
      if (mounted) {
        showFrostedToast(context, cleanError(e), level: BannerLevel.error);
      }
    }
  }

  Future<void> _showMessageMenu(
    ImMessageRecord msg,
    List<ImMessageRecord> allMessages,
  ) async {
    final images = msg.isImage ? parseImImagePayloads(msg.content) : const <ImImagePayload>[];
    final firstImg = images.isNotEmpty && images.first.hasRemoteUrl
        ? images.first
        : null;
    final picked = await showFrostedChoices<String>(
      context,
      title: '消息操作',
      choices: [
        if (msg.isPlainText || msg.isSystemNotice) ...[
          const FrostedChoice(
            value: 'copy',
            label: '复制全文',
            leading: GlyphIcon(FrostedGlyphs.copy, size: 18),
          ),
          const FrostedChoice(
            value: 'select',
            label: '自由选取文字',
            leading: GlyphIcon(FrostedGlyphs.edit, size: 18),
          ),
        ] else if (firstImg != null)
          const FrostedChoice(
            value: 'view_image',
            label: '查看大图 / 保存原图',
            leading: GlyphIcon(FrostedGlyphs.image, size: 18),
          )
        else
          const FrostedChoice(
            value: 'web',
            label: '在网页版中查看',
            leading: GlyphIcon(FrostedGlyphs.openExternal, size: 18),
          ),
        if (msg.status == ImMessageStatus.failed)
          const FrostedChoice(
            value: 'retry',
            label: '重新发送',
            leading: GlyphIcon(FrostedGlyphs.refresh, size: 18),
          ),
        const FrostedChoice(
          value: 'delete',
          label: '删除本地消息',
          leading: GlyphIcon(FrostedGlyphs.delete, size: 18),
          destructive: true,
        ),
      ],
    );
    if (picked == null || !mounted) return;
    switch (picked) {
      case 'copy':
        final copyText = msg.isSystemNotice
            ? parseImSystemNoticeText(msg.content)
            : msg.content;
        await Clipboard.setData(ClipboardData(text: copyText));
        if (mounted) showFrostedToast(context, '已复制');
      case 'select':
        final selectText = msg.isSystemNotice
            ? parseImSystemNoticeText(msg.content)
            : msg.content;
        await showCopyTextDialog(context, selectText);
      case 'view_image':
        if (firstImg != null) _openChatImageViewer(allMessages, firstImg);
      case 'web':
        await openPrivateMessagesWeb(context, uid: widget.peerUid);
      case 'retry':
        await context.read<ImCenter>().retryMessage(msg);
      case 'delete':
        await context.read<ImCenter>().deleteLocalMessage(
          widget.peerUid,
          msg.localId,
        );
    }
  }

  String _peerTitle(ImConversationRecord? conv) {
    if (conv != null && conv.displayName.isNotEmpty) return conv.displayName;
    if (widget.initialNameShow.isNotEmpty) return widget.initialNameShow;
    if (widget.initialName.isNotEmpty) return widget.initialName;
    return '贴吧用户 ${widget.peerUid}';
  }

  String _peerPortrait(ImConversationRecord? conv) {
    if (conv != null && conv.peerPortrait.isNotEmpty) return conv.peerPortrait;
    return widget.initialPortrait;
  }

  String? _statusSubtitle(ImConnectionState state) => switch (state) {
    ImConnectionState.connected => null,
    ImConnectionState.connecting => '连接私信通道中…',
    ImConnectionState.reconnecting => '正在重连…',
    ImConnectionState.disconnected => '未连接 · 点刷新重试',
  };

  @override
  Widget build(BuildContext context) {
    final im = context.watch<ImCenter>();
    final conv = im.conversationOf(widget.peerUid);
    final messages = im.messagesOf(widget.peerUid);
    final ownPortrait = context.select<FrostedStore, String>(
      (s) => s.currentAccount?.portrait ?? '',
    );
    final ownUid = int.tryParse(context.select<FrostedStore, String>((s) => s.uid)) ?? 0;
    final title = _peerTitle(conv);
    final portrait = _peerPortrait(conv);
    final subtitle = _statusSubtitle(im.connectionState);
    final scheme = context.colorScheme;
    final pane = DetailPaneScope.maybeOf(context);
    final isDetailRoot =
        pane != null && pane.owns(context) && !Navigator.of(context).canPop();

    return FrostedPage(
      title: title,
      leading: isDetailRoot
          ? FrostedBackButton(onPressed: pane.clear)
          : null,
      resizeToAvoidBottomInset: true,
      titleWidget: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => openUserProfile(
          context,
          uid: widget.peerUid,
          portrait: portrait,
          initialName: title,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Avatar(url: portrait, size: 30),
            const SizedBox(width: 9),
            Flexible(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyle.subheadline.of(context).copyWith(
                      color: scheme.onSurface,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (subtitle != null)
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.caption2.of(context).copyWith(
                        color: im.connectionState == ImConnectionState.disconnected
                            ? scheme.error
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        IconButton(
          onPressed: () => unawaited(im.syncNow(announce: false)),
          tooltip: '同步消息',
          icon: const GlyphIcon(FrostedGlyphs.refresh, size: 20),
        ),
        IconButton(
          onPressed: () => unawaited(_showMoreMenu(conv)),
          tooltip: '更多',
          icon: const GlyphIcon(FrostedGlyphs.more, size: 20),
        ),
      ],
      body: Column(
        children: [
          if (im.connectionState == ImConnectionState.disconnected &&
              im.lastError != null)
            Padding(
              padding: EdgeInsets.fromLTRB(14, pageTopInset(context) + 4, 14, 0),
              child: FrostedTapSurface(
                onPressed: () => im.authRejected
                    ? unawaited(openLogin(context))
                    : unawaited(im.ensureConnected(syncAfterConnect: true)),
                fill: scheme.errorContainer,
                radius: AppCorner.md,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          im.authRejected
                              ? '登录态已失效，点此重新登录账号'
                              : '私信连接断开：${im.lastError}（点此重连）',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.caption1.of(context).copyWith(
                            color: scheme.onErrorContainer,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          Expanded(
            child: _buildMessages(
              context,
              messages: messages,
              peerPortrait: portrait,
              ownPortrait: ownPortrait,
              ownUid: ownUid,
              peerReadMsgId: conv?.peerReadMsgId ?? 0,
              hasTopBanner:
                  im.connectionState == ImConnectionState.disconnected &&
                  im.lastError != null,
            ),
          ),
          _buildComposer(context),
        ],
      ),
    );
  }

  Widget _buildMessages(
    BuildContext context, {
    required List<ImMessageRecord> messages,
    required String peerPortrait,
    required String ownPortrait,
    required int ownUid,
    required int peerReadMsgId,
    required bool hasTopBanner,
  }) {
    if (_loading) {
      return const FrostedLoading(label: '加载私信记录中…');
    }
    if (messages.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(top: hasTopBanner ? 0 : pageTopInset(context)),
        child: FrostedEmpty(
          title: '还没有本地聊天记录',
          message: '打个招呼开始本地对话，或点击下方按钮在网页版查看更早的历史记录',
          icon: FrostedGlyphs.comment,
          action: TextButton(
            onPressed: () =>
                openPrivateMessagesWeb(context, uid: widget.peerUid),
            child: const Text('在网页版查看历史记录'),
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxBubbleWidth = (constraints.maxWidth * 0.72).clamp(180.0, 460.0);
        return NotificationListener<ScrollNotification>(
          onNotification: (notification) {
            if (notification.metrics.axis == Axis.vertical &&
                notification.metrics.pixels >
                    notification.metrics.maxScrollExtent - 200) {
              _scheduleLoadMore();
            }
            return false;
          },
          child: ListView.builder(
            reverse: true,
            padding: EdgeInsets.fromLTRB(
              14,
              hasTopBanner ? 10 : pageTopInset(context) + 6,
              14,
              12,
            ),
            itemCount: messages.length + 1,
            itemBuilder: (context, index) {
              if (index >= messages.length) {
                if (_loadingMore) {
                  return const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Center(child: ActivityIndicator(size: 16)),
                  );
                }
                return const SizedBox(height: 8);
              }
              final msg = messages[index];
              // reverse=true：index+1 是更早的一条消息；间隔 >5 分钟或最旧一条显示时间头。
              final older = index + 1 < messages.length ? messages[index + 1] : null;
              final showTime =
                  older == null || (msg.createTime - older.createTime).abs() >= 300;
              final readByPeer =
                  msg.isMine &&
                  msg.status == ImMessageStatus.sent &&
                  msg.serverMsgId > 0 &&
                  peerReadMsgId >= msg.serverMsgId;

              return Column(
                key: ValueKey('im-msg-${msg.localId}'),
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (showTime && msg.createTime > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: 8, bottom: 6),
                      child: Text(
                        formatTiebaTime(msg.createTime),
                        style: AppTextStyle.caption2.of(context).copyWith(
                          color: context.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  _ChatBubble(
                    message: msg,
                    maxWidth: maxBubbleWidth,
                    peerPortrait: peerPortrait,
                    ownPortrait: ownPortrait,
                    readByPeer: readByPeer,
                    onPeerAvatarTap: () => openUserProfile(
                      context,
                      uid: widget.peerUid,
                      portrait: peerPortrait,
                    ),
                    onOwnAvatarTap: ownUid > 0
                        ? () => openUserProfile(
                            context,
                            uid: ownUid,
                            portrait: ownPortrait,
                          )
                        : null,
                    onLongPress: () =>
                        unawaited(_showMessageMenu(msg, messages)),
                    onRetry: msg.status == ImMessageStatus.failed
                        ? () => unawaited(context.read<ImCenter>().retryMessage(msg))
                        : null,
                    onImageTap: (img) => _openChatImageViewer(messages, img),
                    onOpenWeb: () =>
                        unawaited(openPrivateMessagesWeb(context, uid: widget.peerUid)),
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildComposer(BuildContext context) {
    final scheme = context.colorScheme;
    final bottom = MediaQuery.paddingOf(context).bottom;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: EdgeInsets.fromLTRB(10, 8, 10, _showEmojis ? 8 : 8 + bottom),
          decoration: BoxDecoration(
            color: SurfaceLevel.card.colorOf(scheme),
            border: Border(
              top: BorderSide(
                color: scheme.outlineVariant.withValues(alpha: 0.45),
                width: 0.5,
              ),
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              IconButton(
                key: const ValueKey('chat-pick-image'),
                onPressed: _sending ? null : () => unawaited(_pickAndSendImage()),
                tooltip: '发送图片',
                icon: GlyphIcon(
                  FrostedGlyphs.image,
                  size: 22,
                  color: _sending ? scheme.outline : scheme.onSurfaceVariant,
                ),
              ),
              IconButton(
                onPressed: _toggleEmojis,
                tooltip: '表情',
                icon: GlyphIcon(
                  FrostedGlyphs.emoji,
                  size: 22,
                  color: _showEmojis ? scheme.primary : scheme.onSurfaceVariant,
                ),
              ),
              Expanded(
                child: Container(
                  constraints: const BoxConstraints(
                    minHeight: 40,
                    maxHeight: 120,
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  decoration: ShapeDecoration(
                    color: SurfaceLevel.card.next.colorOf(scheme),
                    shape: AppShape.all(AppCorner.lg),
                  ),
                  child: TextField(
                    key: const ValueKey('chat-input'),
                    controller: _input,
                    focusNode: _focusNode,
                    minLines: 1,
                    maxLines: 5,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => unawaited(_send()),
                    decoration: const InputDecoration.collapsed(
                      hintText: '发私信…',
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              IconButton(
                key: const ValueKey('chat-send'),
                onPressed: _sending ? null : () => unawaited(_send()),
                tooltip: '发送',
                icon: GlyphIcon(
                  FrostedGlyphs.send,
                  size: 22,
                  color: _sending ? scheme.onSurfaceVariant : scheme.primary,
                ),
              ),
            ],
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          child: _showEmojis
              ? Container(
                  height: 210 + bottom,
                  color: SurfaceLevel.card.colorOf(scheme),
                  padding: EdgeInsets.fromLTRB(10, 8, 10, 8 + bottom),
                  child: GridView.builder(
                    padding: EdgeInsets.zero,
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 7,
                          mainAxisSpacing: 6,
                          crossAxisSpacing: 6,
                        ),
                    itemCount: TiebaEmoticons.all.length,
                    itemBuilder: (_, idx) {
                      final emo = TiebaEmoticons.all[idx];
                      return PressScale(
                        scale: 0.9,
                        child: FrostedTapSurface(
                          onPressed: () => _insertEmoji(emo),
                          radius: AppCorner.sm,
                          fill: SurfaceLevel.card.next.colorOf(scheme),
                          child: Padding(
                            padding: const EdgeInsets.all(6),
                            child: RemoteImage(
                              url: emo.imageUrl,
                              fit: BoxFit.contain,
                              transparentPlaceholder: true,
                              fadeIn: false,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}

class _ChatBubble extends StatelessWidget {
  const _ChatBubble({
    required this.message,
    required this.maxWidth,
    required this.peerPortrait,
    required this.ownPortrait,
    required this.readByPeer,
    required this.onPeerAvatarTap,
    required this.onLongPress,
    required this.onOpenWeb,
    this.onImageTap,
    this.onOwnAvatarTap,
    this.onRetry,
  });

  final ImMessageRecord message;
  final double maxWidth;
  final String peerPortrait;
  final String ownPortrait;
  final bool readByPeer;
  final VoidCallback onPeerAvatarTap;
  final VoidCallback? onOwnAvatarTap;
  final VoidCallback onLongPress;
  final VoidCallback? onRetry;
  final ValueChanged<ImImagePayload>? onImageTap;
  final VoidCallback onOpenWeb;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    if (message.isSystemNotice) {
      final noticeText = parseImSystemNoticeText(message.content);
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
        child: Center(
          child: GestureDetector(
            onLongPress: onLongPress,
            child: Container(
              constraints: BoxConstraints(maxWidth: maxWidth + 60),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: ShapeDecoration(
                color: SurfaceLevel.card.colorOf(scheme),
                shape: AppShape.all(AppCorner.md),
              ),
              child: Text(
                noticeText.isEmpty ? '系统提示' : noticeText,
                textAlign: TextAlign.center,
                style: AppTextStyle.caption1.of(context).copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.4,
                ),
              ),
            ),
          ),
        ),
      );
    }
    final mine = message.isMine;
    final textColor = mine ? scheme.onPrimary : scheme.onSurface;
    final bubbleFill = mine
        ? scheme.primary
        : SurfaceLevel.card.colorOf(scheme);

    final images = message.isImage
        ? parseImImagePayloads(message.content)
        : const <ImImagePayload>[];
    final Widget bubbleSurface;
    if (images.isNotEmpty) {
      bubbleSurface = _buildImageBubble(context, scheme, images.first);
    } else {
      final Widget body;
      if (message.isPlainText) {
        final nodes = parseTiebaPlainText(message.content);
        body = TiebaRichContent(
          nodes: nodes.isEmpty ? [RichTextNode(message.content)] : nodes,
          linkColor: mine ? scheme.onPrimary : scheme.primary,
          style: AppTextStyle.body.of(context).copyWith(
            color: textColor,
            height: 1.38,
          ),
          onLinkTap: (url) => unawaited(openTiebaUrl(context, url)),
        );
      } else {
        body = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              imMessagePreview(message.msgType, message.content),
              style: AppTextStyle.body.of(context).copyWith(
                color: textColor,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            GestureDetector(
              onTap: onOpenWeb,
              child: Text(
                '点此在网页版查看详情 →',
                style: AppTextStyle.caption1.of(context).copyWith(
                  color: mine ? scheme.onPrimary : scheme.primary,
                  decoration: TextDecoration.underline,
                ),
              ),
            ),
          ],
        );
      }
      bubbleSurface = GestureDetector(
        onLongPress: onLongPress,
        child: Container(
          constraints: BoxConstraints(maxWidth: maxWidth),
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
          decoration: ShapeDecoration(
            color: bubbleFill,
            shape: AppShape.all(AppCorner.lg),
          ),
          child: body,
        ),
      );
    }

    final bubble = Column(
      crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      children: [
        bubbleSurface,
        if (mine) ...[
          const SizedBox(height: 3),
          _buildMineStatus(context, scheme),
        ],
      ],
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        mainAxisAlignment: mine ? MainAxisAlignment.end : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!mine) ...[
            Avatar(url: peerPortrait, size: 34, onTap: onPeerAvatarTap),
            const SizedBox(width: 8),
          ],
          Flexible(child: bubble),
          if (mine) ...[
            const SizedBox(width: 8),
            Avatar(url: ownPortrait, size: 34, onTap: onOwnAvatarTap),
          ],
        ],
      ),
    );
  }

  Widget _buildImageBubble(
    BuildContext context,
    ColorScheme scheme,
    ImImagePayload img,
  ) {
    final capWidth = math.min(maxWidth, 232.0);
    const maxHeight = 290.0;
    const minSide = 96.0;
    final ratio = (img.displayWidth > 0 && img.displayHeight > 0)
        ? (img.displayWidth / img.displayHeight).clamp(0.45, 2.2)
        : 0.75;
    double w;
    double h;
    if (ratio >= 1.0) {
      w = capWidth;
      h = (w / ratio).clamp(minSide, maxHeight);
    } else {
      h = math.min(maxHeight, capWidth / ratio);
      w = (h * ratio).clamp(minSide, capWidth);
    }

    final Widget imageWidget;
    if (img.hasRemoteUrl) {
      imageWidget = RemoteImage(
        url: img.thumbUrl,
        width: w,
        height: h,
        fit: BoxFit.cover,
      );
    } else if (img.localPath.isNotEmpty) {
      imageWidget = Image.file(
        File(img.localPath),
        width: w,
        height: h,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => Container(
          width: w,
          height: h,
          alignment: Alignment.center,
          color: SurfaceLevel.card.colorOf(scheme),
          child: const GlyphIcon(FrostedGlyphs.image, size: 28),
        ),
      );
    } else {
      imageWidget = Container(
        width: w,
        height: h,
        alignment: Alignment.center,
        color: SurfaceLevel.card.colorOf(scheme),
        child: const GlyphIcon(FrostedGlyphs.image, size: 28),
      );
    }

    return GestureDetector(
      onTap: img.hasRemoteUrl && onImageTap != null
          ? () => onImageTap!(img)
          : null,
      onLongPress: onLongPress,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppCorner.lg),
        child: SizedBox(
          width: w,
          height: h,
          child: Stack(
            fit: StackFit.expand,
            children: [
              imageWidget,
              if (message.status == ImMessageStatus.sending)
                const ColoredBox(
                  color: Color(0x66000000),
                  child: Center(child: ActivityIndicator(size: 20)),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMineStatus(BuildContext context, ColorScheme scheme) {
    if (message.status == ImMessageStatus.sending) {
      return Text(
        '发送中…',
        style: AppTextStyle.caption2.of(context).copyWith(
          color: scheme.onSurfaceVariant,
        ),
      );
    }
    if (message.status == ImMessageStatus.failed) {
      final readable = TiebaImProto.parseImReadableError(message.failReason);
      final label = readable.isNotEmpty
          ? '发送失败：$readable（点此重试）'
          : '发送失败，点此重试';
      return GestureDetector(
        onTap: onRetry,
        child: Text(
          label,
          textAlign: TextAlign.right,
          style: AppTextStyle.caption2.of(context).copyWith(
            color: scheme.error,
          ),
        ),
      );
    }
    if (readByPeer) {
      return Text(
        '已读',
        style: AppTextStyle.caption2.of(context).copyWith(
          color: scheme.primary,
        ),
      );
    }
    return const SizedBox.shrink();
  }
}
