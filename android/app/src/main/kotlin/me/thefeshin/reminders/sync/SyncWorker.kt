package me.thefeshin.reminders.sync

import android.content.Context
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequest
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import me.thefeshin.reminders.AppGraph
import java.time.Instant
import java.util.concurrent.TimeUnit

/**
 * Periodic WorkManager job (15 min) that syncs the active folder backend (flushing any offline
 * outbox and refreshing the local cache) and reschedules local alerts from the cached reminders.
 */
class SyncWorker(
    appContext: Context,
    workerParams: WorkerParameters
) : CoroutineWorker(appContext, workerParams) {

    override suspend fun doWork(): Result {
        val graph = AppGraph.get(applicationContext)
        graph.ensureBackendInitialized()

        val repository = graph.repository
        if (repository.currentBackend.providerKind == SyncProviderKind.LOCAL) {
            return Result.success()
        }

        val synced = repository.sync()
        graph.alertScheduler.reconcile(
            reminders = synced.reminders,
            now = Instant.now(),
            reportMissed = false
        )

        return when (repository.syncState.value.status) {
            is SyncStatus.PendingOffline -> Result.retry()
            else -> Result.success()
        }
    }
}

/**
 * Schedules or cancels the 15-minute periodic [SyncWorker].
 *
 * Applies `NetworkType.CONNECTED` ONLY for remote cloud providers ([SyncProviderKind.requiresNetwork]),
 * leaving device/SAF folders unconstrained so local folder sync works offline too.
 */
fun interface SyncWorkScheduler {
    fun updateSchedule(providerKind: SyncProviderKind)
}

object NoOpSyncWorkScheduler : SyncWorkScheduler {
    override fun updateSchedule(providerKind: SyncProviderKind) = Unit
}

class AndroidSyncWorkScheduler(
    private val context: Context
) : SyncWorkScheduler {

    companion object {
        const val PERIODIC_WORK_NAME = "reminders_periodic_sync"
        // Legacy unique work name from v0.1.0; cancelled on schedule updates so upgraded
        // installs do not keep a duplicate periodic worker alongside the new one.
        internal const val LEGACY_PERIODIC_WORK_NAME = "work_reminders_periodic_sync"
        const val PERIODIC_INTERVAL_MINUTES = 15L

        internal fun buildPeriodicRequest(providerKind: SyncProviderKind): PeriodicWorkRequest {
            val constraintsBuilder = Constraints.Builder()
            if (providerKind.requiresNetwork) {
                constraintsBuilder.setRequiredNetworkType(NetworkType.CONNECTED)
            }
            return PeriodicWorkRequestBuilder<SyncWorker>(
                PERIODIC_INTERVAL_MINUTES,
                TimeUnit.MINUTES
            )
                .setConstraints(constraintsBuilder.build())
                .build()
        }
    }

    override fun updateSchedule(providerKind: SyncProviderKind) {
        val workManager = WorkManager.getInstance(context.applicationContext)
        workManager.cancelUniqueWork(LEGACY_PERIODIC_WORK_NAME)
        if (providerKind == SyncProviderKind.LOCAL) {
            workManager.cancelUniqueWork(PERIODIC_WORK_NAME)
            return
        }
        val request = buildPeriodicRequest(providerKind)
        workManager.enqueueUniquePeriodicWork(
            PERIODIC_WORK_NAME,
            ExistingPeriodicWorkPolicy.UPDATE,
            request
        )
    }
}
