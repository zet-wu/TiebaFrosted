import 'dart:async';
import 'dart:ui' show Color;

import 'native_channels.dart';
import 'oksign_notifier.dart';
import 'repo.dart';
import 'settings.dart';
import 'store.dart';

/// 将本地日期格式化为 `YYYY-MM-DD`，供每日自动签到去重使用。
String autoSignDateKey(DateTime dt) {
  String two(int v) => v < 10 ? '0$v' : '$v';
  return '${dt.year}-${two(dt.month)}-${two(dt.day)}';
}

/// 计算下一次触发定时签到的本地时间点（若今天已过则排到明天）。
DateTime nextAutoSignDateTime(DateTime now, int hour, int minute) {
  final today = DateTime(now.year, now.month, now.day, hour, minute);
  if (today.isAfter(now)) return today;
  return today.add(const Duration(days: 1));
}

/// 今天是否已经到达定时签到时间且今日尚未自动签过。
bool isAutoSignDueToday(
  DateTime now, {
  required bool enabled,
  required int hour,
  required int minute,
  required String lastDate,
}) {
  if (!enabled) return false;
  if (lastDate == autoSignDateKey(now)) return false;
  final scheduledToday = DateTime(now.year, now.month, now.day, hour, minute);
  return !now.isBefore(scheduledToday);
}

/// 定时自动签到调度器：
/// - 同步 Android 原生 `AlarmManager` + `JobScheduler` 计划（后台与熄屏自动触发、重启后恢复）；
/// - 维护应用在前台时的内存定时器，并在切回前台时检查当日是否已到点漏签，自动补签；
/// - 通过 `auto_sign_last_date` 保证前后台每日最多执行一次，不会重复签到。
class AutoSignScheduler {
  AutoSignScheduler({
    required this.repo,
    required this.settings,
    required this.store,
    this.onCompleted,
    this.accentProvider,
    this.clock,
    this.signRunner,
    this.nativeSync,
    this.notify = true,
  }) {
    _tuning = (
      settings.autoSign,
      settings.autoSignHour,
      settings.autoSignMinute,
      store.isLoggedIn,
    );
    settings.addListener(_onChanged);
    store.addListener(_onChanged);
  }

  final TiebaRepo repo;
  final FrostedSettings settings;
  final FrostedStore store;
  final void Function(String summary)? onCompleted;
  final Color? Function()? accentProvider;
  final DateTime Function()? clock;
  final Future<({int total, int signed, int skipped, int failed})> Function()?
  signRunner;
  final Future<bool> Function({
    required bool enabled,
    required int hour,
    required int minute,
  })?
  nativeSync;
  final bool notify;

  Timer? _timer;
  bool _booted = false;
  bool _running = false;
  bool _disposed = false;
  (bool, int, int, bool)? _tuning;

  DateTime get _now => (clock ?? DateTime.now)();

  void bootstrap() {
    if (_booted || _disposed) return;
    _booted = true;
    _syncNative();
    _scheduleForegroundTimer();
    unawaited(checkAndRunIfDue(reloadFromDisk: false));
  }

  /// 应用回到前台时先重读磁盘（可能已被后台任务签完），如仍到点未签则补签一次。
  Future<void> onResume() async {
    if (_disposed || !_booted) return;
    _scheduleForegroundTimer();
    await checkAndRunIfDue(reloadFromDisk: true);
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    settings.removeListener(_onChanged);
    store.removeListener(_onChanged);
  }

  void _onChanged() {
    final next = (
      settings.autoSign,
      settings.autoSignHour,
      settings.autoSignMinute,
      store.isLoggedIn,
    );
    if (next == _tuning) return;
    _tuning = next;
    _syncNative();
    _scheduleForegroundTimer();
    if (settings.autoSign && store.isLoggedIn) {
      unawaited(checkAndRunIfDue(reloadFromDisk: false));
    }
  }

  void _syncNative() {
    if (_disposed) return;
    final sync = nativeSync ?? NativeChannels.syncAutoSignSchedule;
    unawaited(
      sync(
        enabled: settings.autoSign && store.isLoggedIn,
        hour: settings.autoSignHour,
        minute: settings.autoSignMinute,
      ),
    );
  }

  void _scheduleForegroundTimer() {
    _timer?.cancel();
    _timer = null;
    if (_disposed || !settings.autoSign || !store.isLoggedIn) return;
    final now = _now;
    final target = nextAutoSignDateTime(
      now,
      settings.autoSignHour,
      settings.autoSignMinute,
    );
    final delay = target.difference(now);
    _timer = Timer(delay, () {
      _timer = null;
      if (_disposed) return;
      unawaited(
        checkAndRunIfDue(reloadFromDisk: true).whenComplete(() {
          if (!_disposed) _scheduleForegroundTimer();
        }),
      );
    });
  }

  /// 检查今天是否已到定时签到点且尚未签过，满足条件则执行全签。
  Future<bool> checkAndRunIfDue({bool reloadFromDisk = false}) async {
    if (_disposed || _running || !store.isLoggedIn) return false;
    if (reloadFromDisk) {
      try {
        await settings.reloadFromDisk();
      } on Object {
        // 测试或无盘环境忽略
      }
    }
    if (_disposed) return false;
    final now = _now;
    if (!isAutoSignDueToday(
      now,
      enabled: settings.autoSign,
      hour: settings.autoSignHour,
      minute: settings.autoSignMinute,
      lastDate: settings.autoSignLastDate,
    )) {
      return false;
    }
    return _runAutoSign(now);
  }

  Future<bool> _runAutoSign(DateTime now) async {
    if (_running || _disposed) return false;
    _running = true;
    final accent = accentProvider?.call();
    if (notify) {
      await okSignNotifier.show(
        title: '定时自动签到',
        text: '正在获取关注贴吧列表…',
        accent: accent,
        ongoing: true,
        requestPermission: false,
      );
    }
    try {
      final result = signRunner != null
          ? await signRunner!()
          : await repo.okSignAll(
              onProgress: notify
                  ? (current, total, forum, status) {
                      unawaited(
                        okSignNotifier.show(
                          title: total > 0
                              ? '定时自动签到 $current/$total'
                              : '定时自动签到',
                          text: '$forum · $status',
                          accent: accent,
                          ongoing: true,
                          requestPermission: false,
                        ),
                      );
                    }
                  : null,
            );
      if (_disposed) return false;
      final summary = result.total == 0
          ? '还没有关注任何贴吧'
          : '共 ${result.total} 吧：成功 ${result.signed}，'
                '已签跳过 ${result.skipped}，失败 ${result.failed}';
      await settings.recordAutoSignResult(
        date: autoSignDateKey(now),
        summary: summary,
      );
      if (notify) {
        await okSignNotifier.show(
          title: '定时签到完成',
          text: summary,
          accent: accent,
          requestPermission: false,
        );
      }
      onCompleted?.call(summary);
      return true;
    } on Object catch (e) {
      if (notify) {
        await okSignNotifier.show(
          title: '定时签到失败',
          text: '$e',
          accent: accent,
          requestPermission: false,
        );
      }
      return false;
    } finally {
      _running = false;
    }
  }
}
