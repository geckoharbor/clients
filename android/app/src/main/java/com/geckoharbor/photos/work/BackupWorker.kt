package com.geckoharbor.photos.work

import android.app.NotificationManager
import android.content.Context
import android.content.pm.ServiceInfo
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.work.CoroutineWorker
import androidx.work.ForegroundInfo
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import com.geckoharbor.photos.App
import com.geckoharbor.photos.R
import com.geckoharbor.photos.data.BackupDb
import com.geckoharbor.photos.media.LocationAccessDenied
import com.geckoharbor.photos.media.MediaScanner
import com.geckoharbor.photos.net.NasApi
import com.geckoharbor.photos.net.NasError
import com.geckoharbor.photos.store.Settings
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.IOException
import javax.net.ssl.SSLException

/**
 * One backup run (automatic or "Back up now"): looks for new photos in the chosen albums, then uploads what is
 * waiting, with a notification while it runs (Android lets long transfers continue that way). WorkManager runs it
 * only when the network (Wi-Fi only, or mobile data too) and charging settings allow, and again when it is retried.
 */
class BackupWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {

    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        val s = Settings(applicationContext)
        val token = s.token
        if (!s.paired || token == null) return@withContext Result.success()
        val db = BackupDb(applicationContext)
        val scanner = MediaScanner(applicationContext)
        val api = NasApi(s.url!!, s.fingerprint!!, token)
        try {
            try {
                if (s.autoBackup && s.albums.isNotEmpty()) scanner.scan(db, s.albums, s.includeVideos)
            } catch (e: SecurityException) {
                s.lastError = "GeckoHarbor may not read your photos any more: allow it in the app."
                return@withContext Result.failure()
            }
            val st = api.status()                                   // reachable, paired, its folder
            s.nasName = st.optString("nas_name", s.nasName ?: "")
            s.share = st.optString("share", s.share ?: "")
            AlertWorker.remember(applicationContext, st.optJSONObject("alerts"))
            var done = 0
            var failed = 0
            var waiting = db.next()
            if (waiting.isEmpty()) {
                s.lastError = null
                return@withContext Result.success()
            }
            setForeground(foreground("Backing up to ${s.nasName}", 0, 0))
            if (!scanner.hasLocationAccess() && !s.allowWithoutLocation) {
                // before anything is uploaded without its location: tell the person, and wait for their choice
                s.lastError = LocationAccessDenied().message
                notifyLocation()
                return@withContext Result.failure()
            }
            val up = Uploader(scanner, db, api, s.allowWithoutLocation) { name, sent, size ->
                setProgressAsync(workDataOf("name" to name, "sent" to sent, "size" to size, "done" to done))
                notify("Backing up $name", sent, size)
            }
            val seen = HashSet<Long>()
            while (waiting.isNotEmpty() && !isStopped) {
                for (item in waiting) {
                    if (isStopped || !seen.add(item.id)) continue
                    try {
                        up.upload(item)
                        done++
                        s.lastSuccess = System.currentTimeMillis()
                    } catch (e: LocationAccessDenied) {
                        db.mark(item.id, "pending", error = "Waiting for access to photo locations")
                        s.lastError = e.message
                        notifyLocation()
                        return@withContext Result.failure()
                    } catch (e: Uploader.Stop) {
                        s.lastError = e.message
                        if (e.unpaired) s.token = null
                        return@withContext Result.failure()
                    } catch (e: SSLException) {
                        s.lastError = "The NAS's certificate isn't the one this phone paired with. Pair again if you renewed it."
                        return@withContext Result.retry()
                    } catch (e: NasError) {
                        failed++
                        db.mark(item.id, "failed", error = e.message)
                    } catch (e: SecurityException) {
                        failed++
                        db.mark(item.id, "failed", error = "Can't read this file any more")
                    } catch (e: IOException) {
                        if (e.message == "waiting for its photo") continue
                        if (!networkOk()) {                    // the connection went away: try again later, from where it stopped
                            db.mark(item.id, "pending", error = "The connection to the NAS was lost; continues later")
                            return@withContext Result.retry()
                        }
                        failed++
                        db.mark(item.id, "failed", error = e.message ?: "Upload failed")
                    }
                }
                waiting = db.next().filter { it.id !in seen }
            }
            s.lastError = if (failed > 0) "$failed file${if (failed == 1) "" else "s"} couldn't be backed up; they are tried again later." else null
            Result.success()
        } catch (e: NasError) {
            s.lastError = if (e.status == 401) "This phone isn't paired with the NAS any more. Pair it again." else e.message
            if (e.status == 401) s.token = null
            if (e.status == 401) Result.failure() else Result.retry()
        } catch (e: SSLException) {
            s.lastError = "The NAS's certificate isn't the one this phone paired with. Pair again if you renewed it."
            Result.retry()
        } catch (e: IOException) {
            s.lastError = "Can't reach ${s.nasName ?: "the NAS"} (${e.message ?: "no connection"}). Is the phone on the same network?"
            Result.retry()
        }
    }

    /** The backup waits for access to photo locations: a notification that opens the app. */
    private fun notifyLocation() {
        val open = android.app.PendingIntent.getActivity(applicationContext, 0,
            applicationContext.packageManager.getLaunchIntentForPackage(applicationContext.packageName),
            android.app.PendingIntent.FLAG_IMMUTABLE)
        val n = NotificationCompat.Builder(applicationContext, App.CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_backup)
            .setContentTitle("Photo backup paused")
            .setContentText("Allow GeckoHarbor to read photo locations, so the backups keep them.")
            .setStyle(NotificationCompat.BigTextStyle().bigText("Android hides where your photos were taken from GeckoHarbor. " +
                "Nothing was uploaded without its location. Open GeckoHarbor to allow access, or to back up without location."))
            .setContentIntent(open)
            .setAutoCancel(true)
            .build()
        try {
            applicationContext.getSystemService(NotificationManager::class.java).notify(LOCATION_ID, n)
        } catch (e: SecurityException) { /* notifications not allowed: the app shows it */ }
    }

    private fun networkOk(): Boolean {
        val cm = applicationContext.getSystemService(android.net.ConnectivityManager::class.java)
        return cm.activeNetwork != null
    }

    private fun foreground(text: String, sent: Long, size: Long): ForegroundInfo {
        val n = notification(text, sent, size)
        return ForegroundInfo(NOTIFY_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
    }

    private fun notify(text: String, sent: Long, size: Long) {
        applicationContext.getSystemService(NotificationManager::class.java).notify(NOTIFY_ID, notification(text, sent, size))
    }

    private fun notification(text: String, sent: Long, size: Long) =
        NotificationCompat.Builder(applicationContext, App.CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_backup)
            .setContentTitle("GeckoHarbor photo backup")
            .setContentText(text)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setProgress(if (size > 0) 1000 else 0, if (size > 0) (sent * 1000 / size).toInt() else 0, size <= 0)
            .build()

    companion object {
        const val NOTIFY_ID = 7
        const val LOCATION_ID = 8
    }
}
