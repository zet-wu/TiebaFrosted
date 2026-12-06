import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/settings.dart';
import '../widgets/common.dart';
import '../widgets/segmented_capsule.dart';

/// 使用习惯设置页。
class SettingsHabitPage extends StatelessWidget {
  const SettingsHabitPage({super.key});

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<FrostedSettings>();

    return FrostedPage(
      title: '使用习惯',
      body: ListView(
        padding: EdgeInsets.only(
          top: pageTopInset(context) + 4,
          bottom: MediaQuery.paddingOf(context).bottom + 24,
        ),
        children: [
          // 「动态」入口被收起后就没有默认分栏可停，整块不显示。
          if (settings.hasFeedEntry) ...[
            const FrostedSectionTitle('动态默认页'),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: FrostedCard(
                child: FrostedSegmentedControl<int>(
                  value: settings.defaultFeedTab,
                  onChanged: settings.setDefaultFeedTab,
                  segments: const [(0, '推荐'), (1, '关注'), (2, '热榜')],
                ),
              ),
            ),
          ],
          const FrostedSectionTitle('吧内默认排序'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: FrostedCard(
              child: FrostedSegmentedControl<int>(
                value: settings.defaultSortType,
                onChanged: settings.setDefaultSortType,
                segments: const [(0, '最新回复'), (1, '最新发布')],
              ),
            ),
          ),
          const FrostedSectionTitle('浏览与交互'),
          FrostedSettingsGroup(
            children: [
              FrostedListRow(
                title: const Text('默认加载原图'),
                subtitle: const Text('上传与看图时优先使用原图'),
                trailing: Switch(
                  value: settings.loadOriginImage,
                  onChanged: settings.setLoadOriginImage,
                ),
                onPressed: () =>
                    settings.setLoadOriginImage(!settings.loadOriginImage),
              ),
              FrostedListRow(
                title: const Text('卡片显示正文摘要'),
                trailing: Switch(
                  value: settings.showThreadAbstract,
                  onChanged: settings.setShowThreadAbstract,
                ),
                onPressed: () => settings.setShowThreadAbstract(
                  !settings.showThreadAbstract,
                ),
              ),
              FrostedListRow(
                title: const Text('单行显示帖子标题'),
                trailing: Switch(
                  value: settings.showSingleLineTitle,
                  onChanged: settings.setShowSingleLineTitle,
                ),
                onPressed: () => settings.setShowSingleLineTitle(
                  !settings.showSingleLineTitle,
                ),
              ),
              FrostedListRow(
                title: const Text('点赞前二次确认'),
                subtitle: const Text('防止滑动信息流误触点赞'),
                trailing: Switch(
                  value: settings.confirmBeforeLike,
                  onChanged: settings.setConfirmBeforeLike,
                ),
                onPressed: () =>
                    settings.setConfirmBeforeLike(!settings.confirmBeforeLike),
              ),
              FrostedListRow(
                title: const Text('首页显示「经过贴吧」'),
                subtitle: const Text('顶部横滑展示最近进过的吧'),
                trailing: Switch(
                  value: settings.homeShowHistoryForum,
                  onChanged: settings.setHomeShowHistoryForum,
                ),
                onPressed: () => settings.setHomeShowHistoryForum(
                  !settings.homeShowHistoryForum,
                ),
              ),
              if (settings.hasFeedEntry)
                FrostedListRow(
                  title: const Text('推荐页自动刷新'),
                  subtitle: Text(
                    settings.feedAutoRefresh == FeedAutoRefresh.off
                        ? '关闭（沿用本地快照，仅手动刷新）'
                        : settings.feedAutoRefresh == FeedAutoRefresh.always
                        ? '每次打开或切回前台时自动刷新'
                        : '${settings.feedAutoRefresh.label}后重新打开时自动刷新',
                  ),
                  trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
                  onPressed: () => _pickFeedAutoRefresh(context, settings),
                ),
              if (settings.hasFeedEntry)
                FrostedListRow(
                  title: const Text('左右滑动切换动态页'),
                  subtitle: const Text('在推荐、关注、热榜之间横滑切换'),
                  trailing: Switch(
                    value: settings.swipeSwitchFeed,
                    onChanged: settings.setSwipeSwitchFeed,
                  ),
                  onPressed: () =>
                      settings.setSwipeSwitchFeed(!settings.swipeSwitchFeed),
                ),
              FrostedListRow(
                title: const Text('长按底栏「我的」快速切号'),
                trailing: Switch(
                  value: settings.quickSwitchAccount,
                  onChanged: settings.setQuickSwitchAccount,
                ),
                onPressed: () => settings.setQuickSwitchAccount(
                  !settings.quickSwitchAccount,
                ),
              ),
              FrostedListRow(
                title: const Text('发贴回贴风险提示'),
                subtitle: const Text('提交前提示第三方客户端的风险，可一键改用官方客户端'),
                trailing: Switch(
                  value: settings.postOrReplyWarning,
                  onChanged: settings.setPostOrReplyWarning,
                ),
                onPressed: () => settings.setPostOrReplyWarning(
                  !settings.postOrReplyWarning,
                ),
              ),
              FrostedListRow(
                title: const Text('发私信风险提示'),
                subtitle: const Text('发送前提示第三方客户端的风险，可一键改用官方客户端'),
                trailing: Switch(
                  value: settings.privateMessageWarning,
                  onChanged: settings.setPrivateMessageWarning,
                ),
                onPressed: () => settings.setPrivateMessageWarning(
                  !settings.privateMessageWarning,
                ),
              ),
              FrostedListRow(
                title: const Text('滚动时自动隐藏顶栏'),
                subtitle: const Text('向下浏览时收起顶栏，回滑或到顶时重新出现'),
                trailing: Switch(
                  value: settings.autoHideBars,
                  onChanged: settings.setAutoHideBars,
                ),
                onPressed: () =>
                    settings.setAutoHideBars(!settings.autoHideBars),
              ),
              FrostedListRow(
                title: const Text('顶栏不隐藏'),
                subtitle: const Text('开启后无论怎么滚动，顶栏都常驻（优先于上一项）'),
                trailing: Switch(
                  value: settings.keepTopBar,
                  onChanged: settings.setKeepTopBar,
                ),
                onPressed: () => settings.setKeepTopBar(!settings.keepTopBar),
              ),
              FrostedListRow(
                title: const Text('预测性返回手势'),
                subtitle: const Text('从左边缘滑动时先预览上一页，松手才返回（Android 13+）'),
                trailing: Switch(
                  value: settings.predictiveBack,
                  onChanged: settings.setPredictiveBack,
                ),
                onPressed: () =>
                    settings.setPredictiveBack(!settings.predictiveBack),
              ),
              FrostedListRow(
                title: const Text('底栏「我的」显示头像'),
                trailing: Switch(
                  value: settings.profileTabAvatar,
                  onChanged: settings.setProfileTabAvatar,
                ),
                onPressed: () =>
                    settings.setProfileTabAvatar(!settings.profileTabAvatar),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

Future<void> _pickFeedAutoRefresh(
  BuildContext context,
  FrostedSettings settings,
) async {
  final picked = await showFrostedChoices<FeedAutoRefresh>(
    context,
    title: '推荐页自动刷新',
    choices: [
      for (final option in FeedAutoRefresh.values)
        FrostedChoice(
          value: option,
          label: option.label,
          selected: option == settings.feedAutoRefresh,
        ),
    ],
  );
  if (picked == null) return;
  await settings.setFeedAutoRefresh(picked);
}
