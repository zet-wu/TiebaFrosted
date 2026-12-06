import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/dock_tabs.dart';
import '../../data/font_scale.dart';
import '../../data/notice_center.dart';
import '../../data/oksign_notifier.dart';
import '../../data/settings.dart';
import '../../data/store.dart';
import '../../data/updater.dart';
import '../routes.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/update_dialog.dart';

/// 设置总入口页（prism 分组列表）。
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<FrostedSettings>();
    final store = context.watch<FrostedStore>();
    final updater = context.watch<FrostedUpdater>();
    final scheme = Theme.of(context).colorScheme;

    final themeSummary = switch (settings.darkMode) {
      1 => '浅色',
      2 => '深色',
      _ => '跟随系统',
    };
    final glassSummary = switch (settings.liquidGlass) {
      LiquidGlassLevel.off => '关闭',
      LiquidGlassLevel.standard => '标准',
      LiquidGlassLevel.ultra => '超高',
    };

    return FrostedPage(
      title: '设置',
      body: ListView(
        padding: EdgeInsets.only(
          top: pageTopInset(context) + 4,
          bottom: MediaQuery.paddingOf(context).bottom + 24,
        ),
        children: [
          const FrostedSectionTitle('界面与外观'),
          FrostedSettingsGroup(
            children: [
              FrostedListRow(
                leading: const GlyphIcon(FrostedGlyphs.palette, size: 19),
                title: const Text('外观与液态玻璃'),
                subtitle: Text('$themeSummary · 玻璃$glassSummary'),
                trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
                onPressed: () => openSettingsTheme(context),
              ),
              FrostedListRow(
                leading: const GlyphIcon(FrostedGlyphs.edit, size: 19),
                title: const Text('自定义显示'),
                subtitle: const Text('动态入口、回帖入口、无图模式、隐藏回复、评论区样式'),
                trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
                onPressed: () => openSettingsCustom(context),
              ),
              FrostedListRow(
                leading: const GlyphIcon(FrostedGlyphs.sort, size: 19),
                title: const Text('字体与字号'),
                subtitle: Text(
                  '标题 ${_percent(settings, FontCategory.title)} · '
                  '正文 ${_percent(settings, FontCategory.body)} · '
                  '回复 ${_percent(settings, FontCategory.reply)} · '
                  '楼中楼 ${_percent(settings, FontCategory.subpost)}',
                ),
                trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
                onPressed: () => openSettingsFont(context),
              ),
              FrostedListRow(
                leading: const GlyphIcon(FrostedGlyphs.layoutGrid, size: 19),
                title: const Text('底栏项目排序'),
                subtitle: Text(
                  settings.hideFeedEntry
                      ? '当前：${settings.visibleDockTabs.map((t) => t.label).join(' · ')}'
                            '（动态已隐藏）'
                      : isDefaultDockTabOrder(settings.dockTabs)
                      ? '默认：首页 · 动态 · 消息 · 我的'
                      : '当前：${settings.dockTabs.map((t) => t.label).join(' · ')}',
                ),
                trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
                onPressed: () => openSettingsDock(context),
              ),
              FrostedListRow(
                leading: const GlyphIcon(FrostedGlyphs.person, size: 19),
                title: const Text('同时显示用户名与昵称'),
                subtitle: const Text('第二行开头显示 @用户名，昵称仍占标题行'),
                trailing: Switch(
                  value: settings.showBothUsernameAndNickname,
                  onChanged: settings.setShowBothUsernameAndNickname,
                ),
                onPressed: () => settings.setShowBothUsernameAndNickname(
                  !settings.showBothUsernameAndNickname,
                ),
              ),
            ],
          ),
          const FrostedSectionTitle('账号与内容'),
          FrostedSettingsGroup(
            children: [
              FrostedListRow(
                leading: const GlyphIcon(FrostedGlyphs.person, size: 19),
                title: const Text('账号管理'),
                subtitle: Text(
                  store.isLoggedIn
                      ? '当前：${store.currentAccount!.displayName}（共 ${store.accounts.length} 个）'
                      : '未登录',
                ),
                trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
                onPressed: () => openSettingsAccount(context),
              ),
              FrostedListRow(
                leading: const GlyphIcon(FrostedGlyphs.calendarCheck, size: 19),
                title: const Text('自动签到与一键全签'),
                subtitle: Text(
                  settings.autoSign
                      ? '每日 ${settings.autoSignHour.toString().padLeft(2, '0')}:${settings.autoSignMinute.toString().padLeft(2, '0')} 自动签到'
                      : '支持 mSign 批量全签',
                ),
                trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
                onPressed: () => openSettingsOkSign(context),
              ),
              FrostedListRow(
                leading: const GlyphIcon(FrostedGlyphs.shield, size: 19),
                title: const Text('屏蔽设置'),
                subtitle: Text('已配置 ${store.blocks.length} 条规则'),
                trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
                onPressed: () => openSettingsBlock(context),
              ),
            ],
          ),
          const FrostedSectionTitle('通知'),
          // 通知：回复 / @提到 都进通知中心，这里只管开关与频率。
          Builder(
            builder: (context) {
              final center = context.watch<NoticeCenter>();
              final unread = center.unreadCount;
              return FrostedSettingsGroup(
                children: [
                  FrostedListRow(
                    leading: const GlyphIcon(FrostedGlyphs.bell, size: 19),
                    title: const Text('通知中心'),
                    subtitle: Text(
                      unread > 0
                          ? '$unread 条未读 · 回复 ${center.unreadOf(NoticeKind.reply)}'
                                ' · @提到 ${center.unreadOf(NoticeKind.at)}'
                          : (store.isLoggedIn
                                ? '回复与 @提到都集中在这里'
                                : '登录后才会收到通知'),
                    ),
                    trailing: unread > 0
                        ? FrostedTag(label: '$unread', color: scheme.error)
                        : const GlyphIcon(Glyphs.chevronForward, size: 16),
                    onPressed: () => openNoticeCenter(context),
                  ),
                  FrostedListRow(
                    leading: const GlyphIcon(FrostedGlyphs.comment, size: 19),
                    title: const Text('回复通知'),
                    subtitle: const Text('有人回复你的帖子时提醒'),
                    trailing: Switch(
                      value: settings.notifyReplies,
                      onChanged: settings.setNotifyReplies,
                    ),
                    onPressed: () =>
                        settings.setNotifyReplies(!settings.notifyReplies),
                  ),
                  FrostedListRow(
                    leading: const GlyphIcon(FrostedGlyphs.at, size: 19),
                    title: const Text('@提到通知'),
                    subtitle: const Text('有人在帖子里 @你时提醒'),
                    trailing: Switch(
                      value: settings.notifyAt,
                      onChanged: settings.setNotifyAt,
                    ),
                    onPressed: () => settings.setNotifyAt(!settings.notifyAt),
                  ),
                  FrostedListRow(
                    leading: const GlyphIcon(FrostedGlyphs.bell, size: 19),
                    title: const Text('系统通知栏提醒'),
                    subtitle: const Text('新回复或 @提到 推送到系统通知栏，后台定时生效，点开直达原帖'),
                    trailing: Switch(
                      value: settings.notifySystem,
                      onChanged: (v) async {
                        await settings.setNotifySystem(v);
                        if (v) await noticeNotifier.requestPermission();
                      },
                    ),
                    onPressed: () async {
                      final next = !settings.notifySystem;
                      await settings.setNotifySystem(next);
                      if (next) await noticeNotifier.requestPermission();
                    },
                  ),
                  FrostedListRow(
                    leading: const GlyphIcon(FrostedGlyphs.info, size: 19),
                    title: const Text('新通知横幅'),
                    subtitle: const Text('应用在前台时从顶上弹一条，点开进通知中心'),
                    trailing: Switch(
                      value: settings.notifyBanner,
                      onChanged: settings.setNotifyBanner,
                    ),
                    onPressed: () =>
                        settings.setNotifyBanner(!settings.notifyBanner),
                  ),
                  FrostedListRow(
                    leading: const GlyphIcon(FrostedGlyphs.clock, size: 19),
                    title: const Text('自动检查'),
                    subtitle: Text(
                      settings.notifySystem &&
                              settings.notifyInterval.minutes > 0 &&
                              settings.notifyInterval.minutes < 15
                          ? '${settings.notifyInterval.label}（后台按系统下限每 15 分钟）'
                          : settings.notifyInterval.label,
                    ),
                    trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
                    onPressed: () => _pickNotifyInterval(context, settings),
                  ),
                ],
              );
            },
          ),
          const FrostedSectionTitle('偏好与系统'),
          FrostedSettingsGroup(
            children: [
              FrostedListRow(
                leading: const GlyphIcon(FrostedGlyphs.sort, size: 19),
                title: const Text('使用习惯'),
                subtitle: const Text('动态默认页、吧内排序、原图策略、交互手势'),
                trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
                onPressed: () => openSettingsHabit(context),
              ),
              FrostedListRow(
                leading: const GlyphIcon(FrostedGlyphs.wrench, size: 19),
                title: const Text('更多设置'),
                subtitle: const Text('缓存清理、历史管理、网络选项'),
                trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
                onPressed: () => openSettingsMore(context),
              ),
              FrostedListRow(
                leading: const GlyphIcon(FrostedGlyphs.download, size: 19),
                title: const Text('检查更新'),
                subtitle: Text(
                  updater.checking
                      ? '正在检查…'
                      : updater.hasUpdate
                      ? '发现新版本 v${updater.latest!.version}'
                      : updater.currentVersion.isEmpty
                      ? '从 GitHub Releases 获取最新版本'
                      : '当前版本 v${updater.currentVersion}',
                ),
                trailing: updater.hasUpdate
                    ? FrostedTag(label: '新', color: scheme.error)
                    : const GlyphIcon(Glyphs.chevronForward, size: 16),
                onPressed: () => _checkForUpdate(context),
              ),
              FrostedListRow(
                leading: const GlyphIcon(FrostedGlyphs.info, size: 19),
                title: const Text('关于 TiebaFrosted'),
                subtitle: const Text('版本信息与 GPL-3.0 开源许可'),
                trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
                onPressed: () => openAbout(context),
              ),
            ],
          ),
          const FrostedSectionTitle('支持'),
          FrostedSettingsGroup(
            children: [
              FrostedListRow(
                leading: const GlyphIcon(FrostedGlyphs.like, size: 19),
                title: const Text('捐赠'),
                subtitle: const Text('赞赏码 · 完全自愿的赠予，感谢支持'),
                trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
                onPressed: () => showFloatingDialog<void>(
                  context: context,
                  child: const _DonationDialog(),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 一级菜单副标题里的分类字号百分比。
String _percent(FrostedSettings settings, FontCategory category) =>
    '${(settings.tuningOf(category).scale * 100).round()}%';

/// 选通知的自动检查频率；关掉后只在打开通知中心 / 下拉时拉取。
Future<void> _pickNotifyInterval(
  BuildContext context,
  FrostedSettings settings,
) async {
  final picked = await showFrostedChoices<NotifyInterval>(
    context,
    title: '自动检查通知',
    choices: [
      for (final interval in NotifyInterval.values)
        FrostedChoice(
          value: interval,
          label: interval.label,
          selected: interval == settings.notifyInterval,
        ),
    ],
  );
  if (picked == null) return;
  await settings.setNotifyInterval(picked);
}

/// 手动检查更新：有新版就弹说明，点「去更新」打开 Release 页（或 APK 直链）。
Future<void> _checkForUpdate(BuildContext context) async {
  final updater = context.read<FrostedUpdater>();
  await updater.check(force: true);
  if (!context.mounted) return;

  final info = updater.latest;
  if (info == null) {
    if (updater.error != null) {
      showFrostedToast(context, updater.error!, level: BannerLevel.error);
    } else {
      final version = updater.currentVersion;
      showFrostedToast(
        context,
        version.isEmpty ? '已经是最新版本' : '已经是最新版本 v$version',
      );
    }
    return;
  }

  final go = await showUpdateDialog(
    context,
    info,
    currentVersion: updater.currentVersion,
  );
  if (go == true && context.mounted) {
    await openWeb(context, info.downloadUrl, title: '下载 v${info.version}');
  }
}

/// 赞赏码弹窗：微信扫一扫即可赞赏，并注明捐赠是自愿赠予。
class _DonationDialog extends StatelessWidget {
  const _DonationDialog();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: '赞赏码',
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 240),
            child: Semantics(
              image: true,
              label: '赞赏码',
              child: ClipRSuperellipse(
                borderRadius: BorderRadius.circular(18),
                child: Image.asset(
                  'assets/donate/donate_qr.png',
                  fit: BoxFit.contain,
                  filterQuality: FilterQuality.medium,
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            '微信扫一扫，感谢支持',
            textAlign: TextAlign.center,
            style: AppTextStyle.caption1
                .of(context)
                .copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 6),
          Text(
            '赞赏完全出于自愿，属于对作者的无偿赠予，不换取任何服务或权益。',
            textAlign: TextAlign.center,
            style: AppTextStyle.caption2
                .of(context)
                .copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
