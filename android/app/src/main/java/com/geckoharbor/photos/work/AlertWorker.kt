package com.geckoharbor.photos.work

import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.geckoharbor.photos.App
import com.geckoharbor.photos.R
import com.geckoharbor.photos.net.AlertKey
import com.geckoharbor.photos.net.AlertRelay
import com.geckoharbor.photos.net.NasError
import com.geckoharbor.photos.store.Settings
import com.geckoharbor.photos.ui.MainActivity
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.util.concurrent.TimeUnit

/** Fetches NAS alerts from the portal every 15 minutes (Android's shortest interval), on any network, and shows them. */
class AlertWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        val s = Settings(applicationContext)
        val key = s.alertKey ?: return@withContext Result.success()
        if (!s.alertsOn) return@withContext Result.success()
        val relay = s.alertRelay ?: "https://geckoharbor.com"
        try {
            val list = AlertRelay.fetch(relay, AlertKey(key), s.lastAlertId)
            val nm = applicationContext.getSystemService(NotificationManager::class.java)
            for (a in list) {
                if (a.level != "skip") nm.notify((a.id % 100000).toInt() + 1000, notification(a.title, a.detail, a.nas, a.level))
            }
            list.maxOfOrNull { it.id }?.let { s.lastAlertId = it }
            if (list.isNotEmpty()) AlertRelay.fetch(relay, AlertKey(key), s.lastAlertId)   // tell the portal: shown, delete them
            Result.success()
        } catch (e: NasError) {
            Result.success()                       // 404: no mailbox yet (the NAS sends its first alert later)
        } catch (e: Exception) {
            Result.retry()
        }
    }

    private fun notification(title: String, detail: String, nas: String, level: String) =
        NotificationCompat.Builder(applicationContext, App.ALERTS)
            .setSmallIcon(android.R.drawable.stat_sys_warning.takeIf { level == "bad" || level == "warn" } ?: android.R.drawable.stat_notify_sync_noanim)
            .setContentTitle(title)
            .setContentText(if (detail.isNotBlank()) detail else nas)
            .setSubText(nas.ifBlank { null })
            .setStyle(NotificationCompat.BigTextStyle().bigText(detail.ifBlank { title }))
            .setPriority(if (level == "bad") NotificationCompat.PRIORITY_HIGH else NotificationCompat.PRIORITY_DEFAULT)
            .setContentIntent(PendingIntent.getActivity(applicationContext, 0,
                Intent(applicationContext, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE))
            .setAutoCancel(true)
            .build()

    companion object {
        private const val PERIODIC = "alerts-periodic"
        private const val NOW = "alerts-now"
        private val net = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()

        /** Checks for alerts while this phone has a key and alerts are on. */
        fun apply(context: Context) {
            val s = Settings(context)
            val wm = WorkManager.getInstance(context)
            if (!s.paired || s.alertKey == null || !s.alertsOn) { wm.cancelUniqueWork(PERIODIC); return }
            wm.enqueueUniquePeriodicWork(PERIODIC, ExistingPeriodicWorkPolicy.KEEP,
                PeriodicWorkRequestBuilder<AlertWorker>(15, TimeUnit.MINUTES).setConstraints(net).build())
        }

        fun checkNow(context: Context) {
            WorkManager.getInstance(context).enqueueUniqueWork(NOW, ExistingWorkPolicy.REPLACE,
                OneTimeWorkRequestBuilder<AlertWorker>().setConstraints(net).build())
        }

        /** The NAS's answer (pairing or status) carries the phone's alert key and the relay: keep them. */
        fun remember(context: Context, alerts: org.json.JSONObject?) {
            val key = alerts?.optString("key")?.takeIf { it.length in 40..48 } ?: return
            val relay = alerts.optString("relay").takeIf { Regex("^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?$").matches(it) }
            val s = Settings(context)
            val isNew = s.alertKey != key
            if (isNew) { s.alertKey = key; s.lastAlertId = 0 }
            if (relay != null && relay != s.alertRelay) s.alertRelay = relay
            if (isNew) apply(context)
        }
    }
}
