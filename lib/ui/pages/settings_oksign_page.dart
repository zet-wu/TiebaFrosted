import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/oksign_notifier.dart';
import '../../data/repo.dart';
import '../../data/settings.dart';
import '../chrome.dart';
import '../routes.dart';
import '../widgets/common.dart';

/// 一键全签与自动签到设置页。
class SettingsOkSignPage extends StatefulWidget {
  const SettingsOkSignPage({super.key});

  @override
  State<SettingsOkSignPage> createState() => _SettingsOkSignPageState();
}

class _SettingsOkSignPageState extends State<SettingsOkSignPage> {
  bool _running = false;
  int _current = 0;
  int _total = 0;
  String _currentForum = '';
  String _currentStatus = '';
  final List<String> _logs = [];

  Future<void> _startOkSign() async {
    if (_running) return;
    if (!await ensureLoggedIn(context, reason: '登录后即可使用一键全签')) return;
    if (!mounted) return;

    setState(() {
      _running = true;
      _current = 0;
      _total = 0;
      _currentForum = '';
      _currentStatus = '正在获取关注贴吧列表...';
      _logs.clear();
    });

    try {
      final result = await context.read<TiebaRepo>().okSignAll(
        onProgress: (cur, total, forum, status) {
          if (!mounted) return;
          setState(() {
            _current = cur;
            _total = total;
            _currentForum = forum;
            _currentStatus = status;
            if (status != '签到中...') {
              _logs.insert(0, '$forum：$status');
            }
          });
        },
      );
      if (!mounted) return;
      final summary =
          '签到完成：共 ${result.total} 吧，本次成功 ${result.signed}，已签跳过 ${result.skipped}，失败 ${result.failed}';
      setState(() {
        _running = false;
        _currentStatus = summary;
      });
      showFrostedToast(context, summary);
      // 首页的关注列表要重拉一次，等级徽章才会转成「已签」的灰底对勾。
      context.read<ChromeController>().requestHomeRefresh();
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _running = false;
        _currentStatus = '出错：${cleanError(e)}';
      });
      showFrostedToast(context, cleanError(e), level: BannerLevel.error);
    }
  }

  Future<void> _toggleAutoSign(FrostedSettings settings, bool value) async {
    await settings.setAutoSign(value);
    if (!mounted) return;
    if (value) {
      await noticeNotifier.requestPermission();
      if (!mounted) return;
      final timeLabel = _formatTime(
        settings.autoSignHour,
        settings.autoSignMinute,
      );
      showFrostedToast(context, '已开启每日 $timeLabel 定时自动签到');
    } else {
      showFrostedToast(context, '已关闭每日定时签到');
    }
  }

  Future<void> _pickAutoSignTime(FrostedSettings settings) async {
    final picked = await showFloatingDialog<(int, int)>(
      context: context,
      child: _AutoSignTimeDialog(
        initialHour: settings.autoSignHour,
        initialMinute: settings.autoSignMinute,
      ),
    );
    if (picked == null || !mounted) return;
    await settings.setAutoSignTime(picked.$1, picked.$2);
    if (mounted) {
      showFrostedToast(
        context,
        '定时签到时间已设为 ${_formatTime(picked.$1, picked.$2)}',
      );
    }
  }

  static String _formatTime(int hour, int minute) =>
      '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<FrostedSettings>();
    final scheme = context.colorScheme;
    final progress = _total > 0 ? (_current / _total).clamp(0.0, 1.0) : 0.0;
    final timeLabel = _formatTime(
      settings.autoSignHour,
      settings.autoSignMinute,
    );

    return FrostedPage(
      title: '自动签到',
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          14,
          pageTopInset(context) + 8,
          14,
          MediaQuery.paddingOf(context).bottom + 24,
        ),
        children: [
          FrostedCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '立即一键全签',
                  style: AppTextStyle.headline
                      .of(context)
                      .copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 6),
                Text(
                  _currentStatus.isNotEmpty
                      ? _currentStatus
                      : '优先使用官方 mSign 批量签到，其余未签贴吧低频逐一签到',
                  style: AppTextStyle.footnote
                      .of(context)
                      .copyWith(color: scheme.onSurfaceVariant),
                ),
                if (_running) ...[
                  const SizedBox(height: 10),
                  LinearProgressIndicator(value: progress),
                  if (_currentForum.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      '$_currentForum ($_current/$_total)',
                      style: AppTextStyle.caption1
                          .of(context)
                          .copyWith(color: scheme.primary),
                    ),
                  ],
                ],
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: _running ? null : _startOkSign,
                    child: Text(_running ? '正在签到...' : '开始一键全签'),
                  ),
                ),
              ],
            ),
          ),
          const FrostedSectionTitle('签到选项'),
          FrostedSettingsGroup(
            children: [
              FrostedListRow(
                title: const Text('优先使用官方批量签到 (mSign)'),
                subtitle: const Text('对符合等级条件的贴吧合并一次请求'),
                trailing: Switch(
                  value: settings.okSignUseOfficial,
                  onChanged: settings.setOkSignUseOfficial,
                ),
                onPressed: () =>
                    settings.setOkSignUseOfficial(!settings.okSignUseOfficial),
              ),
              FrostedListRow(
                title: const Text('每日定时自动签到'),
                subtitle: Text(
                  settings.autoSign
                      ? '已开启，每日 $timeLabel 自动执行并推送通知'
                      : '到点通过系统调度后台全签，熄屏重启后依然生效',
                ),
                trailing: Switch(
                  value: settings.autoSign,
                  onChanged: (v) => _toggleAutoSign(settings, v),
                ),
                onPressed: () => _toggleAutoSign(settings, !settings.autoSign),
              ),
              FrostedListRow(
                title: const Text('定时签到时间'),
                subtitle: Text('每日 $timeLabel（点击调整）'),
                trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
                onPressed: () => _pickAutoSignTime(settings),
              ),
            ],
          ),
          if (settings.autoSignLastDate.isNotEmpty) ...[
            const SizedBox(height: 10),
            FrostedCard(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '最近自动签到 (${settings.autoSignLastDate})',
                    style: AppTextStyle.footnote.of(context).copyWith(
                      color: scheme.onSurface,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (settings.autoSignLastSummary.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      settings.autoSignLastSummary,
                      style: AppTextStyle.caption1
                          .of(context)
                          .copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ],
              ),
            ),
          ],
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 10, 6, 0),
            child: Text(
              '定时签到由系统 AlarmManager + JobScheduler 触发，并在打开应用时自动补签漏签；'
              '若系统省电策略限制了后台，建议在系统电池设置中允许本应用后台运行。',
              style: AppTextStyle.caption1
                  .of(context)
                  .copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
          if (_logs.isNotEmpty) ...[
            const FrostedSectionTitle('本次签到记录'),
            FrostedCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final line in _logs.take(30))
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Text(
                        line,
                        style: AppTextStyle.footnote
                            .of(context)
                            .copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _AutoSignTimeDialog extends StatefulWidget {
  const _AutoSignTimeDialog({
    required this.initialHour,
    required this.initialMinute,
  });

  final int initialHour;
  final int initialMinute;

  @override
  State<_AutoSignTimeDialog> createState() => _AutoSignTimeDialogState();
}

class _AutoSignTimeDialogState extends State<_AutoSignTimeDialog> {
  late int _hour = widget.initialHour;
  late int _minute = widget.initialMinute;

  static const _presets = [
    (0, 5, '00:05'),
    (7, 0, '07:00'),
    (9, 0, '09:00'),
    (12, 0, '12:00'),
    (21, 0, '21:00'),
  ];

  void _stepHour(int delta) {
    HapticFeedback.selectionClick();
    setState(() => _hour = (_hour + delta + 24) % 24);
  }

  void _stepMinute(int delta) {
    HapticFeedback.selectionClick();
    setState(() => _minute = (_minute + delta + 60) % 60);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final formatted =
        '${_hour.toString().padLeft(2, '0')}:${_minute.toString().padLeft(2, '0')}';

    return AlertDialog(
      title: '定时签到时间',
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop((_hour, _minute)),
          child: const Text('确定'),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            formatted,
            style: AppTextStyle.title1.of(context).copyWith(
              color: scheme.primary,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _TimeStepper(
                  label: '时',
                  value: _hour.toString().padLeft(2, '0'),
                  onDecrement: () => _stepHour(-1),
                  onIncrement: () => _stepHour(1),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _TimeStepper(
                  label: '分',
                  value: _minute.toString().padLeft(2, '0'),
                  onDecrement: () => _stepMinute(-5),
                  onIncrement: () => _stepMinute(5),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              for (final preset in _presets)
                FrostedTapSurface(
                  onPressed: () {
                    HapticFeedback.selectionClick();
                    setState(() {
                      _hour = preset.$1;
                      _minute = preset.$2;
                    });
                  },
                  pill: true,
                  fill: _hour == preset.$1 && _minute == preset.$2
                      ? scheme.primary.withValues(alpha: 0.16)
                      : SurfaceLevel.card.colorOf(scheme),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    child: Text(
                      preset.$3,
                      style: AppTextStyle.caption1.of(context).copyWith(
                        color: _hour == preset.$1 && _minute == preset.$2
                            ? scheme.primary
                            : scheme.onSurface,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _TimeStepper extends StatelessWidget {
  const _TimeStepper({
    required this.label,
    required this.value,
    required this.onDecrement,
    required this.onIncrement,
  });

  final String label;
  final String value;
  final VoidCallback onDecrement;
  final VoidCallback onIncrement;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return Column(
      children: [
        Text(
          label,
          style: AppTextStyle.caption1
              .of(context)
              .copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 6),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            FrostedTapSurface(
              onPressed: onDecrement,
              pill: true,
              fill: SurfaceLevel.card.colorOf(scheme),
              child: const SizedBox.square(
                dimension: 32,
                child: Center(child: Text('−')),
              ),
            ),
            SizedBox(
              width: 38,
              child: Text(
                value,
                textAlign: TextAlign.center,
                style: AppTextStyle.headline.of(context).copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            FrostedTapSurface(
              onPressed: onIncrement,
              pill: true,
              fill: SurfaceLevel.card.colorOf(scheme),
              child: const SizedBox.square(
                dimension: 32,
                child: Center(child: Text('+')),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
