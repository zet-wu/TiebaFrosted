import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../data/native_channels.dart';
import '../data/settings.dart';
import 'widgets/common.dart';

/// 用户在当前 App 里回帖 / 发帖的选择。
enum WriteWarningChoice {
  /// 放弃这次编辑。
  cancel,

  /// 仍然用本 App 提交。
  stay,

  /// 改用官方客户端。
  official,
}

/// 官方客户端的回帖 deep link（与 TiebaLite `ReplyPage.getDispatchUri` 一致）。
///
/// [postId] 是「回复某一层」时被回复的楼层 pid；楼中楼与主贴回复各有一条
/// 不同的 scheme，官方客户端据此直接停在输入框上。
String officialReplyUri({required int threadId, int? postId}) {
  if (threadId <= 0) return '';
  if (postId != null && postId > 0) {
    return 'com.baidu.tieba://unidispatch/pb?obj_locate=comment_lzl_cut_guide'
        '&obj_source=wise&obj_name=index&obj_param2=chrome&has_token=0'
        '&qd=scheme&refer=tieba.baidu.com&wise_sample_id=3000232_2'
        '&hightlight_anchor_pid=$postId&is_anchor_to_comment=1'
        '&comment_sort_type=0&fr=bpush&tid=$threadId';
  }
  return 'com.baidu.tieba://unidispatch/pb?obj_locate=pb_reply'
      '&obj_source=wise&obj_name=index&obj_param2=chrome&has_token=0'
      '&qd=scheme&refer=tieba.baidu.com&wise_sample_id=3000232_2-99999_9'
      '&fr=bpush&tid=$threadId';
}

/// 打开官方客户端：有回帖链接就跳到该帖的回帖框，没有就只把 App 拉起来。
/// 返回 false 表示没装官方版。
Future<bool> openOfficialReply({required int threadId, int? postId}) async {
  final uri = officialReplyUri(threadId: threadId, postId: postId);
  return NativeChannels.openOfficialTieba(uri);
}

/// 写操作前的风险提示（TiebaLite 的「建议使用官方途径回贴」）。
///
/// 关掉设置里的开关后直接返回 [WriteWarningChoice.stay]，不做任何提示。
Future<WriteWarningChoice> showWriteWarning(
  BuildContext context, {
  required bool newThread,
  required int threadId,
  int? postId,
  required String forumName,
}) async {
  if (!context.read<FrostedSettings>().postOrReplyWarning) {
    return WriteWarningChoice.stay;
  }
  final action = newThread ? '发贴' : '回贴';
  final picked = await showFloatingDialog<WriteWarningChoice>(
    context: context,
    child: AlertDialog(
      title: '建议使用官方途径$action',
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(WriteWarningChoice.cancel),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(WriteWarningChoice.stay),
          child: Text('继续$action'),
        ),
        TextButton(
          onPressed: () =>
              Navigator.of(context).pop(WriteWarningChoice.official),
          child: const Text('用官方客户端'),
        ),
      ],
      child: Text(
        '使用本 App $action可能会遇到$action失败、需验证码等问题，'
        '发出去的内容也可能被贴吧删除，甚至导致账号被限制。\n'
        '建议你通过官方途径$action。',
        style: AppTextStyle.subheadline.of(context).copyWith(
          color: context.colorScheme.onSurfaceVariant,
        ),
      ),
    ),
  );
  if (picked != WriteWarningChoice.official || !context.mounted) {
    return picked ?? WriteWarningChoice.cancel;
  }
  final opened = await openOfficialReply(threadId: threadId, postId: postId);
  if (!opened && context.mounted) {
    showFrostedToast(context, '未安装官方版客户端', level: BannerLevel.info);
  }
  return WriteWarningChoice.official;
}

/// 发私信前的风险提示（与 [showWriteWarning] 同款，关掉设置里的开关后直接放行）。
Future<WriteWarningChoice> showPrivateMessageWarning(
  BuildContext context, {
  int peerUid = 0,
}) async {
  if (!context.read<FrostedSettings>().privateMessageWarning) {
    return WriteWarningChoice.stay;
  }
  final picked = await showFloatingDialog<WriteWarningChoice>(
    context: context,
    child: AlertDialog(
      title: '建议使用官方途径发私信',
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(WriteWarningChoice.cancel),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(WriteWarningChoice.stay),
          child: const Text('继续发私信'),
        ),
        TextButton(
          onPressed: () =>
              Navigator.of(context).pop(WriteWarningChoice.official),
          child: const Text('用官方客户端'),
        ),
      ],
      child: Text(
        '使用本 App 发私信可能会遇到发送失败、消息丢失、触发限制等问题，'
        '甚至导致私信功能或账号被限制。\n'
        '建议你通过官方途径发私信。',
        style: AppTextStyle.subheadline.of(context).copyWith(
          color: context.colorScheme.onSurfaceVariant,
        ),
      ),
    ),
  );
  if (picked != WriteWarningChoice.official || !context.mounted) {
    return picked ?? WriteWarningChoice.cancel;
  }
  final opened = await NativeChannels.openOfficialTieba('');
  if (!opened && context.mounted) {
    showFrostedToast(context, '未安装官方版客户端', level: BannerLevel.info);
  }
  return WriteWarningChoice.official;
}
