package com.tiebafrosted.app

import android.app.AlarmManager
import android.app.PendingIntent
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.util.Calendar

/// 管理每日定时签到（AlarmManager + 一次性 JobScheduler）与后台通知周期检查（周期 JobScheduler）。
///
/// 计划参数同步存在独立的原生 SharedPreferences（`frosted_bg_schedule`），
/// 这样设备重启或系统时间变化时，无需启动 Flutter 引擎即可直接恢复全部计划。
object FrostedScheduleManager {
    private const val PREFS_NAME = "frosted_bg_schedule"
    private const val KEY_AUTO_SIGN_ENABLED = "auto_sign_enabled"
    private const val KEY_AUTO_SIGN_HOUR = "auto_sign_hour"
    private const val KEY_AUTO_SIGN_MINUTE = "auto_sign_minute"
    private const val KEY_NOTICE_INTERVAL_MIN = "notice_interval_minutes"

    private const val ALARM_REQUEST_AUTO_SIGN = 4100
    const val JOB_ID_AUTO_SIGN = 4101
    const val JOB_ID_NOTICES = 4102

    const val EXTRA_TASK = "task"
    const val TASK_AUTO_SIGN = "auto_sign"
    const val TASK_CHECK_NOTICES = "check_notices"

    fun syncAutoSign(context: Context, enabled: Boolean, hour: Int, minute: Int): Boolean {
        val h = hour.coerceIn(0, 23)
        val m = minute.coerceIn(0, 59)
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_AUTO_SIGN_ENABLED, enabled)
            .putInt(KEY_AUTO_SIGN_HOUR, h)
            .putInt(KEY_AUTO_SIGN_MINUTE, m)
            .apply()
        return scheduleAutoSignAlarm(context, enabled, h, m)
    }

    fun syncNoticeCheck(context: Context, intervalMinutes: Int): Boolean {
        val minutes = intervalMinutes.coerceAtLeast(0)
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putInt(KEY_NOTICE_INTERVAL_MIN, minutes)
            .apply()
        return scheduleNoticeJob(context, minutes)
    }

    fun restoreAll(context: Context) {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val enabled = prefs.getBoolean(KEY_AUTO_SIGN_ENABLED, false)
        val hour = prefs.getInt(KEY_AUTO_SIGN_HOUR, 9).coerceIn(0, 23)
        val minute = prefs.getInt(KEY_AUTO_SIGN_MINUTE, 0).coerceIn(0, 59)
        scheduleAutoSignAlarm(context, enabled, hour, minute)

        val interval = prefs.getInt(KEY_NOTICE_INTERVAL_MIN, 0)
        scheduleNoticeJob(context, interval)
    }

    fun rescheduleTomorrowAutoSignIfEnabled(context: Context) {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        if (!prefs.getBoolean(KEY_AUTO_SIGN_ENABLED, false)) return
        val hour = prefs.getInt(KEY_AUTO_SIGN_HOUR, 9).coerceIn(0, 23)
        val minute = prefs.getInt(KEY_AUTO_SIGN_MINUTE, 0).coerceIn(0, 59)
        scheduleAutoSignAlarm(context, true, hour, minute, forceTomorrow = true)
    }

    fun enqueueImmediateAutoSign(context: Context): Boolean {
        val scheduler = context.getSystemService(Context.JOB_SCHEDULER_SERVICE) as? JobScheduler
            ?: return false
        val extras = PersistableBundle().apply {
            putString(EXTRA_TASK, TASK_AUTO_SIGN)
        }
        val info = JobInfo.Builder(
            JOB_ID_AUTO_SIGN,
            ComponentName(context, FrostedBackgroundJobService::class.java),
        )
            .setExtras(extras)
            .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
            .setMinimumLatency(0L)
            .setOverrideDeadline(30_000L)
            .build()
        return scheduler.schedule(info) == JobScheduler.RESULT_SUCCESS
    }

    private fun scheduleAutoSignAlarm(
        context: Context,
        enabled: Boolean,
        hour: Int,
        minute: Int,
        forceTomorrow: Boolean = false,
    ): Boolean {
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager
            ?: return false
        val intent = Intent(context, FrostedAutoSignReceiver::class.java)
        val pending = PendingIntent.getBroadcast(
            context,
            ALARM_REQUEST_AUTO_SIGN,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        if (!enabled) {
            alarmManager.cancel(pending)
            val scheduler = context.getSystemService(Context.JOB_SCHEDULER_SERVICE) as? JobScheduler
            scheduler?.cancel(JOB_ID_AUTO_SIGN)
            return true
        }
        val now = System.currentTimeMillis()
        val cal = Calendar.getInstance().apply {
            set(Calendar.HOUR_OF_DAY, hour)
            set(Calendar.MINUTE, minute)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
            if (forceTomorrow || timeInMillis <= now + 5_000L) {
                add(Calendar.DAY_OF_YEAR, 1)
            }
        }
        return try {
            val canExact = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                alarmManager.canScheduleExactAlarms()
            } else {
                true
            }
            if (canExact) {
                alarmManager.setExactAndAllowWhileIdle(
                    AlarmManager.RTC_WAKEUP,
                    cal.timeInMillis,
                    pending,
                )
            } else {
                alarmManager.setAndAllowWhileIdle(
                    AlarmManager.RTC_WAKEUP,
                    cal.timeInMillis,
                    pending,
                )
            }
            true
        } catch (_: SecurityException) {
            alarmManager.setAndAllowWhileIdle(
                AlarmManager.RTC_WAKEUP,
                cal.timeInMillis,
                pending,
            )
            true
        } catch (_: Throwable) {
            false
        }
    }

    private fun scheduleNoticeJob(context: Context, intervalMinutes: Int): Boolean {
        val scheduler = context.getSystemService(Context.JOB_SCHEDULER_SERVICE) as? JobScheduler
            ?: return false
        if (intervalMinutes <= 0) {
            scheduler.cancel(JOB_ID_NOTICES)
            return true
        }
        // Android JobScheduler 周期任务系统下限为 15 分钟。
        val periodMs = maxOf(intervalMinutes, 15) * 60_000L
        val extras = PersistableBundle().apply {
            putString(EXTRA_TASK, TASK_CHECK_NOTICES)
        }
        val info = JobInfo.Builder(
            JOB_ID_NOTICES,
            ComponentName(context, FrostedBackgroundJobService::class.java),
        )
            .setExtras(extras)
            .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
            .setPeriodic(periodMs)
            .setPersisted(true)
            .build()
        return scheduler.schedule(info) == JobScheduler.RESULT_SUCCESS
    }
}

/// 每日定时签到闹钟到达时触发：立刻排好明天闹钟，再交给 JobScheduler 联网执行签到。
class FrostedAutoSignReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        FrostedScheduleManager.rescheduleTomorrowAutoSignIfEnabled(context)
        FrostedScheduleManager.enqueueImmediateAutoSign(context)
    }
}

/// 设备重启、应用覆盖升级、时间/时区变化后自动恢复定时签到与通知检查计划。
class FrostedBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (
            action == Intent.ACTION_BOOT_COMPLETED ||
            action == Intent.ACTION_MY_PACKAGE_REPLACED ||
            action == Intent.ACTION_TIME_CHANGED ||
            action == Intent.ACTION_TIMEZONE_CHANGED
        ) {
            FrostedScheduleManager.restoreAll(context)
        }
    }
}

/// 无头 Flutter 后台执行服务：顺序运行 `auto_sign` 或 `check_notices`，完成后立即销毁引擎释放内存。
class FrostedBackgroundJobService : JobService() {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val pendingQueue = ArrayDeque<JobParameters>()
    private var activeJob: JobParameters? = null
    private var activeEngine: FlutterEngine? = null
    private var timeoutRunnable: Runnable? = null

    override fun onStartJob(params: JobParameters): Boolean {
        mainHandler.post {
            pendingQueue.addLast(params)
            if (activeJob == null) {
                startNext()
            }
        }
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean {
        mainHandler.post {
            pendingQueue.removeAll { it.jobId == params.jobId }
            if (activeJob?.jobId == params.jobId) {
                cleanupActiveEngine()
                activeJob = null
                startNext()
            }
        }
        return false
    }

    override fun onDestroy() {
        cleanupActiveEngine()
        pendingQueue.clear()
        activeJob = null
        super.onDestroy()
    }

    private fun startNext() {
        if (activeJob != null || pendingQueue.isEmpty()) return
        val job = pendingQueue.removeFirst()
        val task = job.extras.getString(FrostedScheduleManager.EXTRA_TASK)
        if (task.isNullOrBlank()) {
            jobFinished(job, false)
            startNext()
            return
        }
        activeJob = job
        try {
            val loader = FlutterInjector.instance().flutterLoader()
            loader.startInitialization(applicationContext)
            loader.ensureInitializationComplete(applicationContext, null)

            val engine = FlutterEngine(applicationContext)
            activeEngine = engine

            MethodChannel(engine.dartExecutor.binaryMessenger, "frosted/background")
                .setMethodCallHandler { call, result ->
                    when (call.method) {
                        "takeTask" -> result.success(task)
                        "finish" -> {
                            result.success(null)
                            completeActiveJob(job)
                        }
                        else -> result.notImplemented()
                    }
                }

            val timeoutMs = if (task == FrostedScheduleManager.TASK_AUTO_SIGN) {
                180_000L
            } else {
                45_000L
            }
            val guard = Runnable { completeActiveJob(job) }
            timeoutRunnable = guard
            mainHandler.postDelayed(guard, timeoutMs)

            val entrypoint = DartExecutor.DartEntrypoint(
                loader.findAppBundlePath(),
                "package:tieba_frosted/background.dart",
                "frostedBackgroundMain",
            )
            engine.dartExecutor.executeDartEntrypoint(entrypoint)
        } catch (_: Throwable) {
            completeActiveJob(job)
        }
    }

    private fun completeActiveJob(job: JobParameters) {
        if (activeJob?.jobId != job.jobId) return
        cleanupActiveEngine()
        activeJob = null
        jobFinished(job, false)
        startNext()
    }

    private fun cleanupActiveEngine() {
        timeoutRunnable?.let { mainHandler.removeCallbacks(it) }
        timeoutRunnable = null
        try {
            activeEngine?.destroy()
        } catch (_: Throwable) {
        }
        activeEngine = null
    }
}
