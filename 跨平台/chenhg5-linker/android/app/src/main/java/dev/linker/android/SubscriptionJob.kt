package dev.linker.android

import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.provider.Settings
import android.util.Log
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import org.json.JSONArray

/** A notification about a subscription (linkerkit Manager.backgroundUpdate); a newer one about the same [subject] takes its place. */
data class SubscriptionNote(val subject: String, val title: String, val body: String) {
    companion object {
        fun parse(json: String): List<SubscriptionNote> = JSONArray(json).objects().map {
            SubscriptionNote(it.optString("subject"), it.optString("title"), it.optString("body"))
        }
    }
}

/**
 * Updates the subscriptions that are due while Linker is not open, about
 * every six hours when there is a network and the battery is not low, and
 * notifies about one that keeps failing, runs low or is about to end. What
 * is due and what is news is decided in Linker
 * (internal/daemon/phonenotes.go).
 */
class SubscriptionJob : JobService() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var work: Job? = null

    override fun onStartJob(params: JobParameters): Boolean {
        work = scope.launch {
            try {
                val manager = (application as LinkerApplication).manager.await()
                val languages = resources.configuration.locales.toLanguageTags()
                val notes = SubscriptionNote.parse(manager.backgroundUpdate(languages, canNotify(this@SubscriptionJob), SECONDS))
                notes.forEach(::show)
                Log.i(TAG, "done, ${notes.size} notification(s)")
            } catch (e: Exception) {
                Log.w(TAG, "failed: ${e.javaClass.simpleName}")
            }
            jobFinished(params, false)
        }
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean {
        // The network went away or the time is up; the next one is soon enough.
        work?.cancel()
        return false
    }

    private fun show(n: SubscriptionNote) {
        val open = PendingIntent.getActivity(
            this, 4,
            Intent(this, MainActivity::class.java).putExtra(MainActivity.EXTRA_SETTINGS, true).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val b = Notification.Builder(this, LinkerApplication.CHANNEL_ALERTS)
            .setSmallIcon(R.drawable.ic_linker)
            .setContentTitle(n.title)
            .setContentText(n.body)
            .setStyle(Notification.BigTextStyle().bigText(n.body))
            .setContentIntent(open)
            .setAutoCancel(true)
        getSystemService(NotificationManager::class.java).notify(n.subject, NOTICE_ID, b.build())
    }

    companion object {
        private const val TAG = "LinkerSubs"
        private const val JOB_ID = 1
        private const val NOTICE_ID = 10
        private const val EVERY_MS = 6 * 60 * 60 * 1000L

        /** Well under the ten minutes a job may take. */
        private const val SECONDS = 5 * 60L

        /** Schedules it, unless it is already: scheduling again would start its wait over. */
        fun schedule(context: Context) {
            val jobs = context.getSystemService(JobScheduler::class.java)
            if (jobs.getPendingJob(JOB_ID) != null) return
            jobs.schedule(
                JobInfo.Builder(JOB_ID, ComponentName(context, SubscriptionJob::class.java))
                    .setPeriodic(EVERY_MS)
                    .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                    .setRequiresBatteryNotLow(true)
                    .setPersisted(true) // also after a restart of the phone
                    .build(),
            )
        }

        /** Whether Android shows Linker's alerts: notifications allowed, and their channel not turned off. */
        fun canNotify(context: Context): Boolean {
            val m = context.getSystemService(NotificationManager::class.java)
            return m.areNotificationsEnabled() &&
                m.getNotificationChannel(LinkerApplication.CHANNEL_ALERTS)?.importance != NotificationManager.IMPORTANCE_NONE
        }

        /** The system's page where notifications are allowed. */
        fun openSettings(context: Context) {
            runCatching {
                context.startActivity(
                    Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName),
                )
            }
        }
    }
}
