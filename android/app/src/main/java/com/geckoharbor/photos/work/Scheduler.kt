package com.geckoharbor.photos.work

import android.content.Context
import android.provider.MediaStore
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.OutOfQuotaPolicy
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import com.geckoharbor.photos.store.Settings
import java.util.concurrent.TimeUnit

/**
 * When backups run, within Android's limits for background work:
 * - automatically every 15 minutes at most (Android's shortest interval), and soon after new photos appear
 *   (a MediaStore trigger), both only when the network and charging settings allow;
 * - "Back up now": right away (expedited when Android allows), with the same network setting, also when not charging.
 * Failed runs are retried with an increasing delay.
 */
object Scheduler {
    private const val PERIODIC = "backup-periodic"
    private const val TRIGGER = "backup-new-photos"
    private const val NOW = "backup-now"

    private fun network(s: Settings) = if (s.useCellular) NetworkType.CONNECTED else NetworkType.UNMETERED

    fun constraints(s: Settings, manual: Boolean = false): Constraints = Constraints.Builder()
        .setRequiredNetworkType(network(s))
        .setRequiresCharging(s.chargingOnly && !manual)
        .setRequiresBatteryNotLow(!manual)
        .build()

    /** Applies the settings: automatic backups on or off, with the current network and charging choices. */
    fun apply(context: Context) {
        val s = Settings(context)
        val wm = WorkManager.getInstance(context)
        if (!s.paired || !s.autoBackup) {
            wm.cancelUniqueWork(PERIODIC)
            wm.cancelUniqueWork(TRIGGER)
            return
        }
        val periodic = PeriodicWorkRequestBuilder<BackupWorker>(15, TimeUnit.MINUTES)
            .setConstraints(constraints(s))
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 1, TimeUnit.MINUTES)
            .build()
        wm.enqueueUniquePeriodicWork(PERIODIC, ExistingPeriodicWorkPolicy.UPDATE, periodic)
        watchNewPhotos(context)
    }

    /** Runs a backup soon after photos are added (Android tells the app about MediaStore changes). */
    fun watchNewPhotos(context: Context) {
        val s = Settings(context)
        if (!s.paired || !s.autoBackup) return
        val c = Constraints.Builder()
            .setRequiredNetworkType(network(s))
            .setRequiresCharging(s.chargingOnly)
            .addContentUriTrigger(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, true)
            .addContentUriTrigger(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, true)
            .setTriggerContentUpdateDelay(30, TimeUnit.SECONDS)
            .setTriggerContentMaxDelay(5, TimeUnit.MINUTES)
            .build()
        val req = OneTimeWorkRequestBuilder<TriggerWorker>().setConstraints(c).build()
        WorkManager.getInstance(context).enqueueUniqueWork(TRIGGER, ExistingWorkPolicy.KEEP, req)
    }

    fun backupNow(context: Context) {
        val s = Settings(context)
        val req = OneTimeWorkRequestBuilder<BackupWorker>()
            .setConstraints(constraints(s, manual = true))
            .setExpedited(OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST)
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
            .build()
        WorkManager.getInstance(context).enqueueUniqueWork(NOW, ExistingWorkPolicy.REPLACE, req)
    }

    fun names() = listOf(NOW, PERIODIC, TRIGGER)
}

/** New photos appeared: back them up, then watch again (a content trigger fires once). */
class TriggerWorker(context: Context, params: androidx.work.WorkerParameters) : androidx.work.CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        Scheduler.backupNow(applicationContext)
        Scheduler.watchNewPhotos(applicationContext)
        return Result.success()
    }
}
