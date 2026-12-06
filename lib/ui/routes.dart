import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../core/html_text.dart';
import '../core/links.dart';
import '../data/local_db.dart';
import '../data/models.dart';
import '../data/native_channels.dart';
import '../data/oksign_notifier.dart';
import '../data/repo.dart';
import '../data/settings.dart';
import '../data/store.dart';
import 'chrome.dart';
import 'nav.dart';
import 'official_client.dart';
import 'pages/about_page.dart';
import 'pages/chat_page.dart';
import 'pages/dock_glass_settings_page.dart';
import 'pages/edit_profile_page.dart';
import 'pages/follow_list_page.dart';
import 'pages/forum_detail_page.dart';
import 'pages/forum_page.dart';
import 'pages/forum_rule_page.dart';
import 'pages/history_page.dart';
import 'pages/hot_topic_detail_page.dart';
import 'pages/hot_topic_list_page.dart';
import 'pages/image_viewer_page.dart';
import 'pages/login_page.dart';
import 'pages/notice_center_page.dart';
import 'pages/private_message_list.dart';
import 'pages/reply_page.dart';
import 'pages/search_forum_page.dart';
import 'pages/search_page.dart';
import 'pages/search_thread_page.dart';
import 'pages/search_user_page.dart';
import 'pages/settings_account_page.dart';
import 'pages/settings_block_page.dart';
import 'pages/settings_custom_page.dart';
import 'pages/settings_dock_page.dart';
import 'pages/settings_font_page.dart';
import 'pages/settings_habit_page.dart';
import 'pages/settings_more_page.dart';
import 'pages/settings_oksign_page.dart';
import 'pages/settings_page.dart';
import 'pages/settings_theme_page.dart';
import 'pages/subposts_page.dart';
import 'pages/thread_page.dart';
import 'pages/thread_store_page.dart';
import 'pages/user_like_forum_page.dart';
import 'pages/user_post_page.dart';
import 'pages/user_profile_page.dart';
import 'pages/video_page.dart';
import 'pages/web_page.dart';
import 'widgets/common.dart';
import 'widgets/copy_dialog.dart';

Future<void> openForum(
  BuildContext context,
  String forumName, {
  String initialAvatar = '',
}) {
  if (forumName.trim().isEmpty) return Future.value();
  return openDetail(
    context,
    ForumPage(forumName: forumName.trim(), initialAvatar: initialAvatar),
    selection: 'forum:${forumName.trim()}',
  );
}

Future<void> openForumDetail(
  BuildContext context, {
  required int forumId,
  required String forumName,
}) =>
    pushPage(context, ForumDetailPage(forumId: forumId, forumName: forumName));

Future<void> openForumRule(
  BuildContext context, {
  required int forumId,
  required String forumName,
}) => pushPage(context, ForumRulePage(forumId: forumId, forumName: forumName));

/// 打开官方吧务后台（删帖、封禁、申诉都在里面）。非吧务打开会被网站提示无权限。
Future<void> openBawuConsole(BuildContext context, String forumName) {
  final name = forumName.trim();
  if (name.isEmpty) return Future.value();
  return openWeb(
    context,
    'https://tieba.baidu.com/bawu2/platform/index'
    '?word=${Uri.encodeQueryComponent(name)}',
    title: '$name吧 · 吧务管理',
  );
}

Future<void> openThread(
  BuildContext context, {
  required int threadId,
  int forumId = 0,
  String forumName = '',
  String forumAvatar = '',
  int? postId,
  int? subPostId,
  String initialTitle = '',
  bool fromStore = false,
  bool focusReplies = false,
}) => openDetail(
  context,
  ThreadPage(
    threadId: threadId,
    forumId: forumId,
    forumName: forumName,
    forumAvatar: forumAvatar,
    focusReplies: focusReplies,
    initialPostId: postId,
    initialSubPostId: subPostId,
    initialTitle: initialTitle,
    fromStore: fromStore,
  ),
  selection: 'thread:$threadId',
);

Future<void> openSubPosts(
  BuildContext context, {
  required int threadId,
  required int postId,
  int forumId = 0,
  String forumName = '',
  int lzUserId = 0,
  int subPostId = 0,
  String tbs = '',
  TiebaPost? initialPost,
}) => openDetail(
  context,
  SubPostsPage(
    threadId: threadId,
    postId: postId,
    forumId: forumId,
    forumName: forumName,
    lzUserId: lzUserId,
    subPostId: subPostId,
    tbs: tbs,
    initialPost: initialPost,
  ),
  selection: 'subposts:$threadId:$postId',
);

Future<bool?> openReply(
  BuildContext context, {
  required int forumId,
  required String forumName,
  required int threadId,
  int? quotePostId,
  int? subPostId,
  int? replyUid,
  String? replyUserName,
  String tbs = '',
}) async {
  if (context.read<FrostedSettings>().hideReplyComposer) {
    showFrostedToast(context, '回帖入口已隐藏，可在「设置 → 自定义显示」重新开启');
    return null;
  }
  final warning = await showWriteWarning(
    context,
    newThread: false,
    threadId: threadId,
    postId: quotePostId,
    forumName: forumName,
  );
  if (warning != WriteWarningChoice.stay || !context.mounted) return null;
  return pushPage<bool>(
    context,
    ReplyPage(
      mode: ReplyMode.reply,
      forumId: forumId,
      forumName: forumName,
      threadId: threadId,
      quotePostId: quotePostId,
      subPostId: subPostId,
      replyUid: replyUid,
      replyUserName: replyUserName,
      tbs: tbs,
    ),
  );
}

Future<bool?> openComposeThread(
  BuildContext context, {
  required int forumId,
  required String forumName,
  String tbs = '',
}) async {
  final warning = await showWriteWarning(
    context,
    newThread: true,
    threadId: 0,
    forumName: forumName,
  );
  if (warning != WriteWarningChoice.stay || !context.mounted) return null;
  return pushPage<bool>(
    context,
    ReplyPage(
      mode: ReplyMode.newThread,
      forumId: forumId,
      forumName: forumName,
      tbs: tbs,
    ),
  );
}

Future<void> openSearch(
  BuildContext context, {
  String initialQuery = '',
  String? forumName,
}) => pushPage(
  context,
  SearchPage(initialQuery: initialQuery, forumName: forumName),
);

Future<void> openSearchForum(BuildContext context, String keyword) =>
    pushPage(context, SearchForumPage(keyword: keyword));

Future<void> openSearchThread(
  BuildContext context,
  String keyword, {
  String? forumName,
}) =>
    pushPage(context, SearchThreadPage(keyword: keyword, forumName: forumName));

Future<void> openSearchUser(BuildContext context, String keyword) =>
    pushPage(context, SearchUserPage(keyword: keyword));

Future<void> openUserProfile(
  BuildContext context, {
  int? uid,
  String portrait = '',
  String initialName = '',
}) => openDetail(
  context,
  UserProfilePage(uid: uid, portrait: portrait, initialName: initialName),
  selection: 'user:$uid',
);

Future<void> openFollowList(
  BuildContext context, {
  int? uid,
  String title = '关注列表',
  bool isFans = false,
}) => pushPage(context, FollowListPage(uid: uid, title: title, isFans: isFans));

/// 贴吧网页版私信地址（用于历史漫游与富媒体私信兜底）。
///
/// 带 [uid] 时顺手拼上 `uid` 参数：网页端认它就直接落到与该吧友的会话，
/// 不认也只是停在私信中心，不会开错人。
String privateMessageUrl({int uid = 0}) {
  const base = 'https://tieba.baidu.com/im/pcmsg';
  if (uid <= 0) return base;
  return Uri.parse(base).replace(queryParameters: {'uid': '$uid'}).toString();
}

Future<bool> _ensureLoggedInForDm(BuildContext context) async {
  final store = context.read<FrostedStore>();
  if (store.isLoggedIn) return true;
  final ok = await showFrostedConfirm(
    context,
    title: '需要登录',
    message: '私信需要贴吧账号登录后才能收发',
    confirmText: '去登录',
  );
  if (ok != true || !context.mounted) return false;
  final loggedIn = await openLogin(context);
  return loggedIn == true && context.mounted;
}

/// 打开本地私信聊天页（直连贴吧 IM WebSocket + 本地 SQLite 持久化）。
///
/// [preferDetailPane] 为 true 时在平板宽屏走右栏展示（消息页私信分栏点会话）；
/// 从他人主页进入时若已在右栏内则留在右栏下钻，否则整页推入。
Future<void> openPrivateChat(
  BuildContext context, {
  required int uid,
  String name = '',
  String nameShow = '',
  String portrait = '',
  bool preferDetailPane = false,
}) async {
  if (uid <= 0) return;
  if (!await _ensureLoggedInForDm(context) || !context.mounted) return;
  final page = ChatPage(
    key: ValueKey('chat-$uid'),
    peerUid: uid,
    initialName: name,
    initialNameShow: nameShow,
    initialPortrait: portrait,
  );
  final pane = DetailPaneScope.maybeOf(context);
  if (preferDetailPane || (pane != null && pane.owns(context))) {
    await openDetail(context, page, selection: 'dm:$uid');
  } else {
    await pushPage(context, page);
  }
}

/// 打开本地私信入口：带 [uid] 直达本地聊天页，不带 [uid] 进本地私信列表页。
Future<void> openPrivateMessages(
  BuildContext context, {
  int uid = 0,
  String name = '',
  String nameShow = '',
  String portrait = '',
}) async {
  if (uid > 0) {
    await openPrivateChat(
      context,
      uid: uid,
      name: name,
      nameShow: nameShow,
      portrait: portrait,
    );
    return;
  }
  if (!await _ensureLoggedInForDm(context) || !context.mounted) return;
  await pushPage(context, const PrivateMessageListPage());
}

/// 网页版私信兜底（内置浏览器，用于查看云端历史漫游或图片/语音私信）。
Future<void> openPrivateMessagesWeb(BuildContext context, {int uid = 0}) async {
  if (!await _ensureLoggedInForDm(context) || !context.mounted) return;
  await context.read<FrostedStore>().cookies.pushToWebView();
  if (!context.mounted) return;
  await openWeb(context, privateMessageUrl(uid: uid), title: '网页版私信');
}

Future<void> openUserPost(
  BuildContext context, {
  required int uid,
  String title = '帖子与回复',
  bool initialThreads = true,
}) => pushPage(
  context,
  UserPostPage(uid: uid, title: title, initialThreads: initialThreads),
);

Future<void> openUserLikeForum(
  BuildContext context, {
  required int uid,
  String title = '关注的吧',
}) => pushPage(context, UserLikeForumPage(uid: uid, title: title));

Future<bool?> openEditProfile(
  BuildContext context, {
  required TiebaUser user,
}) => pushPage<bool>(context, EditProfilePage(user: user));

Future<void> openHistory(BuildContext context) =>
    pushPage(context, const HistoryPage());

Future<void> openThreadStore(BuildContext context) =>
    pushPage(context, const ThreadStorePage());

Future<void> openHotTopicList(BuildContext context) =>
    pushPage(context, const HotTopicListPage());

Future<void> openHotTopicDetail(
  BuildContext context, {
  required int topicId,
  required String topicName,
}) => openDetail(
  context,
  HotTopicDetailPage(topicId: topicId, topicName: topicName),
  selection: 'topic:$topicId',
);

Future<void> openImageViewer(
  BuildContext context, {
  required List<RichImageNode> images,
  int initialIndex = 0,
  bool hasMore = false,
  ImageBatchLoader? onLoadMore,
}) => pushLightboxPage(
  context,
  ImageViewerPage(
    images: images,
    initialIndex: initialIndex,
    hasMore: hasMore,
    onLoadMore: onLoadMore,
  ),
);

Future<void> openVideoPlayer(
  BuildContext context, {
  required String videoUrl,
  String title = '视频播放',
}) => pushPage(
  context,
  VideoPage(videoUrl: videoUrl, title: title),
  // 播放器是沉浸式的整页黑底画布，不进限宽内容列。
  capped: false,
);

/// 打开登录页。
///
/// 这里禁用侧滑返回：登录页主体是 WebView，百度在网页登录里会弹「转动验证码」，
/// 需要左右拖动拼图；而卡片路由的侧滑返回是「页面上任意位置横拖即返回」，
/// 会把验证码的拖动直接吃成返回，人被弹回上一页、登录页的进度也全丢。
/// 需要退出时用左上角返回箭头或系统返回键。
Future<bool?> openLogin(BuildContext context, {bool fresh = false}) =>
    pushPage<bool>(context, LoginPage(fresh: fresh), dragBack: false);

Future<void> openWeb(BuildContext context, String url, {String? title}) =>
    // 同理：内置浏览器里的横向拖动（滑块、图片、站内控件）不该被识别成返回。
    pushPage(context, WebPage(url: url, initialTitle: title), dragBack: false);

Future<void> openSettings(BuildContext context) =>
    pushPage(context, const SettingsPage());

/// 通知中心：回复与 @提到 合成一条时间线，未读按账号记在本地。
Future<void> openNoticeCenter(BuildContext context) =>
    pushPage(context, const NoticeCenterPage());

Future<void> openSettingsTheme(BuildContext context) =>
    pushPage(context, const SettingsThemePage());

Future<void> openDockGlassSettings(BuildContext context) =>
    pushPage(context, const DockGlassSettingsPage(), dragBack: false);

Future<void> openSettingsAccount(BuildContext context) =>
    pushPage(context, const SettingsAccountPage());

Future<void> openSettingsBlock(BuildContext context) =>
    pushPage(context, const SettingsBlockPage());

Future<void> openSettingsHabit(BuildContext context) =>
    pushPage(context, const SettingsHabitPage());

Future<void> openSettingsOkSign(BuildContext context) =>
    pushPage(context, const SettingsOkSignPage());

Future<void> openSettingsMore(BuildContext context) =>
    pushPage(context, const SettingsMorePage());

Future<void> openSettingsCustom(BuildContext context) =>
    pushPage(context, const SettingsCustomPage());

Future<void> openSettingsDock(BuildContext context) =>
    pushPage(context, const SettingsDockPage());

Future<void> openSettingsFont(BuildContext context) =>
    pushPage(context, const SettingsFontPage());

Future<void> openAbout(BuildContext context) =>
    pushPage(context, const AboutPage());

/// 统一贴吧链接分发器（支持帖子、贴吧、用户与外部网页）。
///
/// 站外链接按「使用内置浏览器」设置决定去处：开着进 [WebPage]，关掉交给系统浏览器。
Future<void> openTiebaUrl(BuildContext context, String rawUrl) {
  final parsed = parseTiebaLink(rawUrl);
  return switch (parsed) {
    TiebaThreadLink(:final threadId, :final postId, :final subPostId) =>
      openThread(
        context,
        threadId: threadId,
        postId: postId,
        subPostId: subPostId,
      ),
    TiebaForumLink(:final forumName) => openForum(context, forumName),
    TiebaUserLink(:final uid, :final portrait) => openUserProfile(
      context,
      uid: uid,
      portrait: portrait ?? '',
    ),
    TiebaWebLink(:final url) => openExternalUrl(context, url),
  };
}

/// 打开站外链接：内置浏览器或系统浏览器，取决于设置。
Future<void> openExternalUrl(BuildContext context, String url) async {
  final trimmed = url.trim();
  if (trimmed.isEmpty) return;
  final scheme = Uri.tryParse(trimmed)?.scheme.toLowerCase() ?? '';
  // 非 http(s) 的（mailto:、tg: 之类）只有系统能处理。
  if (scheme != 'http' && scheme != 'https') {
    await NativeChannels.openInBrowser(trimmed);
    return;
  }
  if (context.read<FrostedSettings>().useWebView) {
    await openWeb(context, trimmed);
    return;
  }
  final ok = await NativeChannels.openInBrowser(trimmed);
  if (!ok && context.mounted) {
    showFrostedToast(context, '没有找到可用的系统浏览器');
  }
}

/// 帖子卡片长按快捷操作菜单。返回 true 表示列表里的这条帖子已被删除。
Future<bool> showThreadContextMenu(
  BuildContext context,
  TiebaThread thread,
) async {
  final store = context.read<FrostedStore>();
  final repo = context.read<TiebaRepo>();
  final myUid = int.tryParse(store.uid) ?? 0;
  final mine =
      myUid > 0 && (thread.authorId == myUid || thread.author.id == myUid);
  final choices = <FrostedChoice<String>>[
    const FrostedChoice(value: 'copy_text', label: '复制'),
    const FrostedChoice(value: 'copy_link', label: '复制帖子链接'),
    const FrostedChoice(value: 'share', label: '分享帖子'),
    if (thread.forumName.isNotEmpty)
      FrostedChoice(value: 'open_forum', label: '进入 ${thread.forumName}吧'),
    const FrostedChoice(value: 'report_thread', label: '举报帖子'),
    if (mine)
      const FrostedChoice(
        value: 'delete_thread',
        label: '删除我的帖子',
        destructive: true,
      ),
    if (thread.author.id > 0)
      FrostedChoice(
        value: 'block_user',
        label: '屏蔽作者 ${thread.author.displayName}',
        destructive: true,
      ),
    if (thread.forumName.isNotEmpty)
      FrostedChoice(
        value: 'block_forum',
        label: '屏蔽 ${thread.forumName}吧',
        destructive: true,
      ),
  ];
  final picked = await showFrostedChoices<String>(
    context,
    title: thread.displayTitle.isNotEmpty ? thread.displayTitle : '帖子操作',
    choices: choices,
  );
  if (picked == null || !context.mounted) return false;
  final url = 'https://tieba.baidu.com/p/${thread.effectiveId}';
  switch (picked) {
    case 'copy_text':
      await showCopyTextDialog(
        context,
        [
          thread.displayTitle,
          thread.abstractText,
        ].map((e) => e.trim()).where((e) => e.isNotEmpty).join('\n'),
      );
    case 'copy_link':
      await Clipboard.setData(ClipboardData(text: url));
      if (context.mounted) showFrostedToast(context, '已复制链接');
    case 'share':
      await NativeChannels.shareText(
        '${thread.displayTitle}\n$url',
        subject: thread.displayTitle,
      );
    case 'open_forum':
      await openForum(context, thread.forumName);
    case 'report_thread':
      if (thread.firstPostId <= 0) {
        if (context.mounted) {
          showFrostedToast(context, '需要先打开帖子才能举报', level: BannerLevel.error);
        }
        return false;
      }
      try {
        final reportUrl = await repo.reportUrl(postId: thread.firstPostId);
        if (!context.mounted) return false;
        if (reportUrl.isEmpty) {
          showFrostedToast(context, '举报页暂不可用', level: BannerLevel.error);
          return false;
        }
        await openWeb(context, reportUrl, title: '举报');
      } on Object catch (e) {
        if (context.mounted) {
          showFrostedToast(context, cleanError(e), level: BannerLevel.error);
        }
      }
    case 'delete_thread':
      final ok = await showFrostedConfirm(
        context,
        title: '删除主题帖？',
        message: '删除后无法恢复',
        confirmText: '删除',
        destructive: true,
      );
      if (ok != true || !context.mounted) return false;
      try {
        await repo.deleteThread(
          forumId: thread.forumId,
          forumName: thread.forumName,
          threadId: thread.effectiveId,
          mine: true,
        );
        if (context.mounted) showFrostedToast(context, '已删除');
        return true;
      } on Object catch (e) {
        if (context.mounted) {
          showFrostedToast(context, cleanError(e), level: BannerLevel.error);
        }
      }
    case 'block_user':
      await store.addBlockRule(
        type: BlockRuleType.user,
        value: thread.author.displayName,
      );
      if (context.mounted) {
        showFrostedToast(
          context,
          '已屏蔽 ${thread.author.displayName}',
          level: BannerLevel.info,
        );
      }
    case 'block_forum':
      await store.addBlockRule(
        type: BlockRuleType.forum,
        value: thread.forumName,
      );
      if (context.mounted) {
        showFrostedToast(
          context,
          '已屏蔽 ${thread.forumName}吧',
          level: BannerLevel.info,
        );
      }
  }
  return false;
}

/// 辅助检查登录态，未登录时引导前往登录页。
///
/// 已登录但凭据不全（最常见的是只粘贴了 BDUSS）时会尝试用 WebView Cookie 罐
/// 补齐 STOKEN / z_id 并刷新 tbs；补不齐就提示重新登录，否则后面的写请求只会
/// 拿到一句服务端的「用户未登录或登录失败」。
Future<bool> ensureLoggedIn(BuildContext context, {String? reason}) async {
  final repo = context.read<TiebaRepo>();
  if (!repo.isLoggedIn) {
    final ok = await showFrostedConfirm(
      context,
      title: '需要登录',
      message: reason ?? '请先登录百度贴吧账号以继续此操作',
      confirmText: '去登录',
    );
    if (ok == true && context.mounted) {
      final loggedIn = await openLogin(context);
      if (loggedIn != true) return false;
      if (!context.mounted) return false;
      return _ensureWritableSession(context, repo);
    }
    return false;
  }
  return _ensureWritableSession(context, repo);
}

/// 写操作失败的统一收尾：登录态问题直接把「清空旧 Cookie 重新登录」摆出来。
///
/// 收藏、回帖这些动作失败时，用户最需要的是一个能点的出路；会话被服务端判死
/// 时不清 Cookie 重登也没用（passport 会复用那份失效的 STOKEN）。
Future<void> handleWriteFailure(BuildContext context, Object error) async {
  if (!context.mounted) return;
  showFrostedToast(context, cleanError(error), level: BannerLevel.error);
  if (error is! TiebaApiException || !error.isLoginFailure) return;
  if (!context.mounted) return;
  final ok = await showFrostedConfirm(
    context,
    title: '需要重新登录',
    message: error is TiebaSessionRejectedException
        ? '会先清空旧的百度 Cookie 再登录，否则会继续复用那份已经失效的会话。'
        : '登录凭据不完整，重新登录一次即可。',
    confirmText: '去登录',
    cancelText: '稍后',
  );
  if (ok == true && context.mounted) {
    await openLogin(context, fresh: true);
  }
}

/// 写操作前的登录态兜底：凭据不全时给一条能照着做的提示并引导重新登录。
Future<bool> _ensureWritableSession(
  BuildContext context,
  TiebaRepo repo,
) async {
  try {
    await repo.ensureWritableSession();
    return true;
  } on Object catch (e) {
    if (!context.mounted) return false;
    final ok = await showFrostedConfirm(
      context,
      title: '登录凭据不完整',
      message: cleanError(e),
      confirmText: '重新登录',
      cancelText: '稍后',
    );
    if (ok == true && context.mounted) {
      // 清掉旧会话再登录：不清的话 passport 会复用那个已经失效的 STOKEN。
      final loggedIn = await openLogin(context, fresh: true);
      return loggedIn == true;
    }
    return false;
  }
}

bool _okSignRunning = false;

/// 顶栏「一键签到」：点一下直接全签，进度与结果落在通知栏，
/// 与 TiebaLite 的 `OKSignService` 一致。
///
/// 设置 → 账号与内容 →「自动签到与一键全签」仍是同一能力的可视化版本
/// （带逐吧日志与定时设置），这里是它的快捷入口。
Future<void> runOneClickOkSign(BuildContext context) async {
  if (_okSignRunning) {
    showFrostedToast(context, '签到正在进行中…');
    return;
  }
  if (!await ensureLoggedIn(context, reason: '登录后即可一键全签')) return;
  if (!context.mounted) return;

  final repo = context.read<TiebaRepo>();
  final accent = context.colorScheme.primary;

  _okSignRunning = true;
  await okSignNotifier.show(
    title: '一键签到',
    text: '正在获取关注贴吧列表…',
    accent: accent,
    ongoing: true,
  );

  try {
    final result = await repo.okSignAll(
      onProgress: (current, total, forum, status) {
        // 回调是同步的，通知更新不必阻塞签到节奏。
        unawaited(
          okSignNotifier.show(
            title: total > 0 ? '一键签到 $current/$total' : '一键签到',
            text: '$forum · $status',
            accent: accent,
            ongoing: true,
          ),
        );
      },
    );
    final summary = result.total == 0
        ? '还没有关注任何贴吧'
        : '共 ${result.total} 吧：成功 ${result.signed}，'
              '已签跳过 ${result.skipped}，失败 ${result.failed}';
    await okSignNotifier.show(
      title: result.total == 0 ? '一键签到' : '签到完成',
      text: summary,
      accent: accent,
    );
    if (context.mounted) {
      showFrostedToast(context, summary);
      // 签完让首页重拉关注列表，等级徽章才会转成「已签」的灰底对勾。
      context.read<ChromeController>().requestHomeRefresh();
    }
  } on Object catch (e) {
    final message = cleanError(e);
    await okSignNotifier.show(title: '签到失败', text: message, accent: accent);
    if (context.mounted) {
      showFrostedToast(context, message, level: BannerLevel.error);
    }
  } finally {
    _okSignRunning = false;
  }
}
