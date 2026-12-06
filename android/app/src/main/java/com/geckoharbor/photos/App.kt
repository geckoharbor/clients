package com.geckoharbor.photos

import android.app.Application
import android.app.NotificationChannel
import android.app.NotificationManager
import com.geckoharbor.photos.work.AlertWorker
import com.geckoharbor.photos.work.Scheduler

class App : Application() {
    override fun onCreate() {
        super.onCreate()
        val ch = NotificationChannel(CHANNEL, getString(R.string.channel_backup), NotificationManager.IMPORTANCE_LOW)
        ch.description = getString(R.string.channel_backup_desc)
        getSystemService(NotificationManager::class.java).createNotificationChannel(ch)
        val alerts = NotificationChannel(ALERTS, getString(R.string.channel_alerts), NotificationManager.IMPORTANCE_HIGH)
        alerts.description = getString(R.string.channel_alerts_desc)
        getSystemService(NotificationManager::class.java).createNotificationChannel(alerts)
        Scheduler.apply(this)
        AlertWorker.apply(this)
    }

    companion object {
        const val CHANNEL = "backup"
        const val ALERTS = "nas-alerts"
    }
}
