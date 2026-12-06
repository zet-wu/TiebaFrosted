import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/device.dart';
import 'data/api.dart';
import 'data/auto_sign_scheduler.dart';
import 'data/cookie_vault.dart';
import 'data/im_center.dart';
import 'data/local_db.dart';
import 'data/media_saver.dart';
import 'data/notice_center.dart';
import 'data/oksign_notifier.dart';
import 'data/repo.dart';
import 'data/settings.dart';
import 'data/store.dart';

class _BgPrefsDeviceKv implements DeviceKvStore {
  _BgPrefsDeviceKv(this._prefs);
  final SharedPreferences _prefs;

  @override
  int? getInt(String key) => _prefs.getInt(key);

  @override
  String? getString(String key) => _prefs.getString(key);

  @override
  Future<void> setInt(String key, int value) => _prefs.setInt(key, value);

  @override
  Future<void> setString(String key, String value) =>
      _prefs.setString(key, value);
}

/// Android 原生 `FrostedBackgroundJobService` 启动无头 FlutterEngine 时调用的后台入口。
///
/// 负责两类后台任务：
/// - `auto_sign`：每日定时自动签到（进度与结果发往系统通知栏并记录当日已签日期）
/// - `check_notices`：后台定时检查新回复 / @提到并推送至系统通知栏
@pragma('vm:entry-point')
Future<void> frostedBackgroundMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('frosted/background');
  try {
    final task = await channel.invokeMethod<String>('takeTask');
    if (task == null || task.isEmpty) return;

    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final settings = FrostedSettings(prefs);
    final device = await TiebaDevice.load(_BgPrefsDeviceKv(prefs));
    final db = await LocalDb.open();
    final cookies = CookieVault();
    final store = FrostedStore(db: db, prefs: prefs, cookies: cookies);
    await store.init();
    if (!store.isLoggedIn) return;

    final api = TiebaApi(
      device: device,
      credentialProvider: () => (
        bduss: store.bduss,
        stoken: store.stoken,
        tbs: store.tbs,
        uid: store.uid,
        zid: store.zid,
        webCookie: store.webCookie,
      ),
    );
    final repo = TiebaRepo(
      api: api,
      store: store,
      settings: settings,
      db: db,
      mediaSaver: MediaSaver(api.rawDio),
    );

    if (task == 'auto_sign') {
      await _runBackgroundAutoSign(repo: repo, settings: settings);
    } else if (task == 'check_notices') {
      await _runBackgroundNoticeCheck(
        repo: repo,
        settings: settings,
        store: store,
        db: db,
        device: device,
      );
    }
  } on Object {
    // 后台任务吞掉未捕获异常，确保总能向原生层回报 finish 释放引擎。
  } finally {
    try {
      await channel.invokeMethod<void>('finish');
    } on Object {
      // 忽略
    }
  }
}

Future<void> _runBackgroundAutoSign({
  required TiebaRepo repo,
  required FrostedSettings settings,
}) async {
  if (!settings.autoSign) return;
  final today = autoSignDateKey(DateTime.now());
  if (settings.autoSignLastDate == today) return;

  await okSignNotifier.show(
    title: '定时自动签到',
    text: '正在后台自动签到…',
    ongoing: true,
    requestPermission: false,
  );
  try {
    final result = await repo.okSignAll(
      onProgress: (current, total, forum, status) {
        unawaited(
          okSignNotifier.show(
            title: total > 0 ? '定时自动签到 $current/$total' : '定时自动签到',
            text: '$forum · $status',
            ongoing: true,
            requestPermission: false,
          ),
        );
      },
    );
    final summary = result.total == 0
        ? '还没有关注任何贴吧'
        : '共 ${result.total} 吧：成功 ${result.signed}，'
              '已签跳过 ${result.skipped}，失败 ${result.failed}';
    await settings.recordAutoSignResult(date: today, summary: summary);
    await okSignNotifier.show(
      title: '定时签到完成',
      text: summary,
      requestPermission: false,
    );
  } on Object catch (e) {
    await okSignNotifier.show(
      title: '定时签到失败',
      text: '$e',
      requestPermission: false,
    );
  }
}

Future<void> _runBackgroundNoticeCheck({
  required TiebaRepo repo,
  required FrostedSettings settings,
  required FrostedStore store,
  required LocalDb db,
  required TiebaDevice device,
}) async {
  if (!settings.notifySystem) return;
  if (settings.notifyReplies || settings.notifyAt) {
    Future<void>? notifyFuture;
    final center = NoticeCenter(
      repo: repo,
      settings: settings,
      store: store,
    )..onSystemNotify = (fresh) {
      notifyFuture = noticeNotifier.showNotices(
        fresh,
        requestPermission: false,
      );
    };
    try {
      await center.refresh(announce: true);
      if (notifyFuture != null) await notifyFuture;
    } finally {
      center.dispose();
    }
  }

  // 前台主引擎正在维持长连接时跳过后台私信补拉，避免同账号二次握手顶掉前台会话。
  final fgMs = store.prefs.getInt('im_fg_heartbeat_ms');
  if (ImCenter.isForegroundHeartbeatFresh(fgMs)) return;

  // 顺带用短连接检查一次私信收件箱，有新私信时落库并推系统通知。
  final freshDm = await ImCenter.checkBackgroundPrivateMessages(
    repo: repo,
    store: store,
    db: db,
    device: device,
  );
  if (freshDm.isNotEmpty) {
    await noticeNotifier.showPrivateMessages(
      freshDm,
      requestPermission: false,
    );
  }
}
