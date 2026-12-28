package me.thefeshin.reminders.ui

import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import me.thefeshin.reminders.alerts.AlertCapabilities
import me.thefeshin.reminders.alerts.AlertSound
import me.thefeshin.reminders.alerts.AlertStyle
import me.thefeshin.reminders.core.CompletedEntry
import me.thefeshin.reminders.core.Reminder
import me.thefeshin.reminders.core.ReminderLine
import me.thefeshin.reminders.core.ReminderMeta
import me.thefeshin.reminders.core.ReminderTSVLine
import me.thefeshin.reminders.core.RepeatRule
import me.thefeshin.reminders.core.Subtask
import me.thefeshin.reminders.core.WeekendDays
import me.thefeshin.reminders.data.AlertScheduler
import me.thefeshin.reminders.data.AppAppearance
import me.thefeshin.reminders.data.AppSettings
import me.thefeshin.reminders.data.CompletedKeepingAction
import me.thefeshin.reminders.data.NoOpAlertScheduler
import me.thefeshin.reminders.data.ReminderRepository
import me.thefeshin.reminders.data.SettingsRepository
import me.thefeshin.reminders.data.StorageDescriptor
import me.thefeshin.reminders.data.SwipeAction
import me.thefeshin.reminders.data.UndoCompleteRestoreAction
import me.thefeshin.reminders.model.DebugLaunchConfig
import me.thefeshin.reminders.model.ReminderFormat
import me.thefeshin.reminders.model.ReminderSection
import me.thefeshin.reminders.model.SwipeDemoSpec
import java.io.File
import java.time.Instant
import java.time.ZoneId
import java.util.UUID

sealed interface ReminderDueInput {
    data class DateTime(val instant: Instant) : ReminderDueInput
    data object Undated : ReminderDueInput
    data class KeepRaw(val raw: String) : ReminderDueInput
}

data class ReminderDraftInput(
    val title: String,
    val notes: String,
    val due: ReminderDueInput,
    val repeatRule: RepeatRule?,
    val subtasks: List<Subtask>
)

sealed interface ComposerMode {
    data object New : ComposerMode
    data class Edit(val reminder: Reminder) : ComposerMode
}

sealed interface UndoActionKind {
    data class ReinsertReminder(val line: String, val index: Int) : UndoActionKind
    data class RestoreReminderLine(val id: String, val line: String) : UndoActionKind
    data class UndoCompleteKeepingRemoved(
        val line: String,
        val index: Int,
        val completedLine: String
    ) : UndoActionKind
    data class UndoCompleteKeepingAdvanced(
        val id: String,
        val oldLine: String,
        val completedLine: String
    ) : UndoActionKind
    data class ReappendCompleted(val line: String) : UndoActionKind
    data class UndoRestoreCompleted(
        val restoredReminderId: String,
        val completedLine: String
    ) : UndoActionKind
    data class UndoClearCompleted(val linesNewestLast: List<String>) : UndoActionKind
}

data class UndoPrompt(
    val id: String = UUID.randomUUID().toString(),
    val message: String,
    val kind: UndoActionKind
)

enum class ActiveScreen {
    LIST,
    COMPLETED,
    SETTINGS
}

data class RemindersUiState(
    val isLoading: Boolean = true,
    val isRefreshing: Boolean = false,
    val reminders: List<Reminder> = emptyList(),
    val completed: List<CompletedEntry> = emptyList(),
    val now: Instant = Instant.now(),
    val expandedIds: Set<String> = emptySet(),
    val completingIds: Set<String> = emptySet(),
    val settings: AppSettings = AppSettings(),
    val effectiveAppearance: AppAppearance = AppAppearance.SYSTEM,
    val effectiveKeepCompleted: Boolean = false,
    val storageDescriptor: StorageDescriptor = StorageDescriptor("Stored on this phone", true),
    val activeScreen: ActiveScreen = ActiveScreen.LIST,
    val composerMode: ComposerMode? = null,
    val composerInitialPreview: Boolean = false,
    val undoPrompt: UndoPrompt? = null,
    val errorMessage: String? = null,
    val swipeDemo: SwipeDemoSpec? = null,
    val focusReminderId: String? = null,
    val alertCapabilities: AlertCapabilities = AlertCapabilities.ALL_GRANTED,
    val showNotificationRationale: Boolean = false
) {
    fun sections(zone: ZoneId = ZoneId.systemDefault()): List<ReminderSection> =
        ReminderSection.group(reminders, now = now, zone = zone)
}

class RemindersViewModel(
    private val repository: ReminderRepository,
    private val settingsRepository: SettingsRepository,
    private val alertScheduler: AlertScheduler = NoOpAlertScheduler,
    private val debugConfig: DebugLaunchConfig = DebugLaunchConfig.EMPTY,
    private val clock: () -> Instant = Instant::now,
    private val zoneProvider: () -> ZoneId = ZoneId::systemDefault,
    private val completionDelayMs: Long = 450L
) : ViewModel() {

    private val _uiState = MutableStateFlow(
        RemindersUiState(
            now = currentNow(),
            storageDescriptor = repository.storageDescriptor,
            effectiveAppearance = debugConfig.appearanceOverride ?: AppAppearance.SYSTEM,
            effectiveKeepCompleted = debugConfig.forceKeepCompleted,
            composerInitialPreview = debugConfig.notesPreview,
            swipeDemo = debugConfig.swipeDemo,
            focusReminderId = debugConfig.focusReminderId
        )
    )
    val uiState: StateFlow<RemindersUiState> = _uiState.asStateFlow()

    private val completingJobs = mutableMapOf<String, Job>()
    private var didApplyInitialDebugActions = false
    private var lastReconciledProfileSignature: String? = null

    init {
        observeSettings()
        loadInitial()
    }

    private fun currentNow(): Instant = debugConfig.nowOverride ?: clock()

    private fun observeSettings() {
        viewModelScope.launch {
            settingsRepository.settings.collect { settings ->
                val newSignature = settings.alertProfile.signature
                val profileChanged = lastReconciledProfileSignature != null &&
                    lastReconciledProfileSignature != newSignature
                lastReconciledProfileSignature = newSignature

                _uiState.update { state ->
                    state.copy(
                        settings = settings,
                        effectiveAppearance = debugConfig.appearanceOverride ?: settings.appearance,
                        effectiveKeepCompleted = debugConfig.forceKeepCompleted || settings.keepCompleted
                    )
                }

                if (profileChanged && !_uiState.value.isLoading) {
                    alertScheduler.reconcile(
                        reminders = _uiState.value.reminders,
                        now = currentNow(),
                        reportMissed = false
                    )
                }
            }
        }
    }

    private fun loadInitial() {
        viewModelScope.launch {
            try {
                if (debugConfig.alertStyleOverride != null) {
                    settingsRepository.setAlertStyle(debugConfig.alertStyleOverride)
                }
                if (debugConfig.alertSoundOverride != null) {
                    settingsRepository.setAlertSound(debugConfig.alertSoundOverride)
                }
                if (debugConfig.ringWhenSilentOverride != null) {
                    settingsRepository.setRingWhenSilent(debugConfig.ringWhenSilentOverride)
                }
                if (debugConfig.seedTsvPath != null || debugConfig.seedCompletedTsvPath != null) {
                    repository.seedFrom(
                        remindersFile = debugConfig.seedTsvPath?.let(::File),
                        completedFile = debugConfig.seedCompletedTsvPath?.let(::File)
                    )
                }
                val loadedReminders = repository.loadReminders()
                val loadedCompleted = repository.loadCompleted()
                val now = currentNow()

                val initialExpanded = computeInitialExpandedIds(loadedReminders, now)

                _uiState.update { state ->
                    val expanded = if (state.focusReminderId != null &&
                        loadedReminders.any { it.id == state.focusReminderId }
                    ) {
                        initialExpanded + state.focusReminderId
                    } else {
                        initialExpanded
                    }
                    state.copy(
                        isLoading = false,
                        reminders = loadedReminders,
                        completed = loadedCompleted,
                        now = now,
                        expandedIds = expanded,
                        errorMessage = null
                    )
                }
                applyDebugLaunchNavigation(loadedReminders)
                alertScheduler.reconcile(
                    reminders = loadedReminders,
                    now = now,
                    reportMissed = debugConfig.nowOverride == null
                )
            } catch (e: Exception) {
                _uiState.update { it.copy(isLoading = false, errorMessage = e.message ?: "Unable to load reminders.") }
            }
        }
    }

    private fun computeInitialExpandedIds(reminders: List<Reminder>, now: Instant): Set<String> {
        val validIds = reminders.mapTo(mutableSetOf()) { it.id }
        return when {
            debugConfig.expandAll -> validIds
            debugConfig.expandId != null && debugConfig.expandId in validIds -> setOf(debugConfig.expandId)
            debugConfig.expandFirst -> {
                val sections = ReminderSection.group(reminders, now = now, zone = zoneProvider())
                val first = sections.asSequence()
                    .flatMap { it.reminders.asSequence() }
                    .firstOrNull { it.hasDetails }
                    ?: sections.firstOrNull()?.reminders?.firstOrNull()
                if (first != null) setOf(first.id) else emptySet()
            }
            else -> emptySet()
        }
    }

    private fun applyDebugLaunchNavigation(reminders: List<Reminder>) {
        if (didApplyInitialDebugActions) return
        didApplyInitialDebugActions = true

        when {
            debugConfig.openSettings -> {
                _uiState.update { it.copy(activeScreen = ActiveScreen.SETTINGS) }
            }
            debugConfig.showCompleted -> {
                _uiState.update { it.copy(activeScreen = ActiveScreen.COMPLETED) }
            }
            debugConfig.composerReminderId != null -> {
                val targetId = debugConfig.composerReminderId
                val mode = if (targetId.equals("new", ignoreCase = true)) {
                    ComposerMode.New
                } else {
                    val match = reminders.firstOrNull { it.id == targetId }
                        ?: reminders.firstOrNull { it.hasDetails }
                        ?: reminders.firstOrNull()
                    if (match != null) ComposerMode.Edit(match) else ComposerMode.New
                }
                _uiState.update {
                    it.copy(
                        composerMode = mode,
                        composerInitialPreview = debugConfig.notesPreview
                    )
                }
            }
        }
    }

    fun refresh(userInitiated: Boolean = true) {
        viewModelScope.launch {
            if (userInitiated) {
                _uiState.update { it.copy(isRefreshing = true) }
            }
            try {
                val loadedReminders = repository.loadReminders()
                val loadedCompleted = repository.loadCompleted()
                val now = currentNow()
                val validIds = loadedReminders.mapTo(mutableSetOf()) { it.id }
                _uiState.update { state ->
                    state.copy(
                        isLoading = false,
                        isRefreshing = false,
                        reminders = loadedReminders,
                        completed = loadedCompleted,
                        now = now,
                        expandedIds = state.expandedIds.intersect(validIds),
                        errorMessage = null
                    )
                }
                alertScheduler.reconcile(loadedReminders, now)
            } catch (e: Exception) {
                _uiState.update {
                    it.copy(
                        isLoading = false,
                        isRefreshing = false,
                        errorMessage = e.message ?: "Unable to refresh reminders."
                    )
                }
            }
        }
    }

    // MARK: - Navigation & UI State

    fun toggleExpanded(id: String) {
        _uiState.update { state ->
            val next = if (id in state.expandedIds) state.expandedIds - id else state.expandedIds + id
            state.copy(expandedIds = next)
        }
    }

    fun openNewComposer() {
        _uiState.update { it.copy(composerMode = ComposerMode.New, composerInitialPreview = false) }
    }

    fun openEditComposer(reminder: Reminder) {
        _uiState.update { it.copy(composerMode = ComposerMode.Edit(reminder), composerInitialPreview = false) }
    }

    fun closeComposer() {
        _uiState.update { it.copy(composerMode = null, composerInitialPreview = false) }
    }

    fun openSettings() {
        _uiState.update { it.copy(activeScreen = ActiveScreen.SETTINGS) }
    }

    fun closeSettings() {
        _uiState.update { it.copy(activeScreen = ActiveScreen.LIST) }
    }

    fun openCompleted() {
        _uiState.update { it.copy(activeScreen = ActiveScreen.COMPLETED) }
    }

    fun closeCompleted() {
        _uiState.update { it.copy(activeScreen = ActiveScreen.LIST) }
    }

    fun clearError() {
        _uiState.update { it.copy(errorMessage = null) }
    }

    fun dismissUndoPrompt() {
        _uiState.update { it.copy(undoPrompt = null) }
    }

    fun focusReminder(id: String?) {
        if (id.isNullOrBlank()) return
        _uiState.update { state ->
            val nextExpanded = if (state.reminders.any { it.id == id }) {
                state.expandedIds + id
            } else {
                state.expandedIds
            }
            state.copy(
                activeScreen = ActiveScreen.LIST,
                composerMode = null,
                focusReminderId = id,
                expandedIds = nextExpanded
            )
        }
    }

    fun consumeFocusReminder() {
        _uiState.update { it.copy(focusReminderId = null) }
    }

    fun updateAlertCapabilities(capabilities: AlertCapabilities) {
        _uiState.update { it.copy(alertCapabilities = capabilities) }
    }

    fun maybeShowNotificationRationale(shouldAsk: Boolean) {
        if (debugConfig.skipNotificationPrompt) return
        if (!shouldAsk) return
        if (_uiState.value.settings.notificationsPrompted) return
        _uiState.update { it.copy(showNotificationRationale = true) }
    }

    fun dismissNotificationRationale(markPrompted: Boolean = true) {
        _uiState.update { it.copy(showNotificationRationale = false) }
        if (markPrompted) {
            viewModelScope.launch { settingsRepository.setNotificationsPrompted(true) }
        }
    }

    // MARK: - Settings Mutations

    fun setAppearance(appearance: AppAppearance) {
        viewModelScope.launch { settingsRepository.setAppearance(appearance) }
    }

    fun toggleWeekendDay(isoDay: Int) {
        val current = _uiState.value.settings.weekendDays
        val updated = WeekendDays.toggling(isoDay, current)
        if (updated != current) {
            viewModelScope.launch { settingsRepository.setWeekendDays(updated) }
        }
    }

    fun setSwipeEnabled(enabled: Boolean) {
        viewModelScope.launch { settingsRepository.setSwipeEnabled(enabled) }
    }

    fun setSwipeLeftAction(action: SwipeAction) {
        viewModelScope.launch { settingsRepository.setSwipeLeftAction(action) }
    }

    fun setSwipeRightAction(action: SwipeAction) {
        viewModelScope.launch { settingsRepository.setSwipeRightAction(action) }
    }

    fun setKeepCompleted(keep: Boolean) {
        viewModelScope.launch { settingsRepository.setKeepCompleted(keep) }
    }

    fun setAlertStyle(style: AlertStyle) {
        viewModelScope.launch { settingsRepository.setAlertStyle(style) }
    }

    fun setAlertSound(sound: AlertSound) {
        viewModelScope.launch { settingsRepository.setAlertSound(sound) }
    }

    fun setRingWhenSilent(enabled: Boolean) {
        viewModelScope.launch { settingsRepository.setRingWhenSilent(enabled) }
    }

    fun sendTestAlert() {
        val profile = _uiState.value.settings.alertProfile
        viewModelScope.launch {
            alertScheduler.scheduleTestAlert(profile)
        }
    }

    // MARK: - CRUD Mutations

    private fun buildMeta(
        draft: ReminderDraftInput,
        preservingUnknown: Map<String, me.thefeshin.reminders.core.MetaJsonValue> = emptyMap()
    ): ReminderMeta {
        val effectiveRepeat = if (draft.due is ReminderDueInput.DateTime) draft.repeatRule else null

        val seenIds = mutableSetOf<String>()
        val cleanSubtasks = mutableListOf<Subtask>()
        for (subtask in draft.subtasks) {
            val cleanTitle = ReminderLine.sanitizeField(subtask.title)
            if (cleanTitle.isEmpty()) continue
            val finalId = if (subtask.id.isNotEmpty() && subtask.id !in seenIds) {
                subtask.id
            } else {
                Subtask.makeID(seenIds)
            }
            seenIds.add(finalId)
            cleanSubtasks.add(Subtask(id = finalId, title = cleanTitle, done = subtask.done))
        }

        return ReminderMeta(
            repeatRule = effectiveRepeat,
            subtasks = cleanSubtasks,
            unknownFields = preservingUnknown
        )
    }

    fun add(draft: ReminderDraftInput) {
        val cleanTitle = ReminderLine.sanitizeField(draft.title)
        if (cleanTitle.isEmpty()) return

        val zone = zoneProvider()
        val existingIds = _uiState.value.reminders.mapTo(mutableSetOf()) { it.id }
        val id = ReminderLine.makeID(title = cleanTitle, existingIDs = existingIds)
        val meta = buildMeta(draft)
        val dueInstant = (draft.due as? ReminderDueInput.DateTime)?.instant
        val line = ReminderLine.make(
            id = id,
            due = dueInstant,
            title = cleanTitle,
            notes = draft.notes,
            meta = meta,
            zone = zone
        )

        viewModelScope.launch {
            try {
                val persisted = repository.addReminder(line)
                val now = currentNow()
                _uiState.update { it.copy(reminders = persisted, now = now, errorMessage = null) }
                alertScheduler.reconcile(persisted, now)
            } catch (e: Exception) {
                _uiState.update { it.copy(errorMessage = e.message ?: "Could not add reminder.") }
            }
        }
    }

    fun update(reminder: Reminder, draft: ReminderDraftInput) {
        val cleanTitle = ReminderLine.sanitizeField(draft.title)
        if (cleanTitle.isEmpty()) return

        val zone = zoneProvider()
        val meta = buildMeta(draft, preservingUnknown = reminder.meta.unknownFields)
        val line = when (val due = draft.due) {
            is ReminderDueInput.DateTime -> ReminderLine.make(
                id = reminder.id,
                due = due.instant,
                title = cleanTitle,
                notes = draft.notes,
                meta = meta,
                extraColumns = reminder.extraColumns,
                zone = zone
            )
            ReminderDueInput.Undated -> ReminderLine.make(
                id = reminder.id,
                due = null,
                title = cleanTitle,
                notes = draft.notes,
                meta = meta,
                extraColumns = reminder.extraColumns,
                zone = zone
            )
            is ReminderDueInput.KeepRaw -> ReminderLine.make(
                id = reminder.id,
                dueRaw = due.raw,
                title = cleanTitle,
                notes = draft.notes,
                meta = meta,
                extraColumns = reminder.extraColumns
            )
        }

        viewModelScope.launch {
            try {
                val persisted = repository.updateReminder(id = reminder.id, line = line)
                val now = currentNow()
                val updatedReminder = persisted.firstOrNull { it.id == reminder.id }
                if (updatedReminder == null || updatedReminder.dueRaw != reminder.dueRaw) {
                    alertScheduler.clearNotifiedForReminder(reminder.id)
                }
                _uiState.update { it.copy(reminders = persisted, now = now, errorMessage = null) }
                alertScheduler.reconcile(persisted, now)
            } catch (e: Exception) {
                _uiState.update { it.copy(errorMessage = e.message ?: "Could not update reminder.") }
            }
        }
    }

    fun setSubtask(reminder: Reminder, subtaskId: String, done: Boolean) {
        val previousReminders = _uiState.value.reminders
        val current = previousReminders.firstOrNull { it.id == reminder.id } ?: reminder
        val idx = current.subtasks.indexOfFirst { it.id == subtaskId }
        if (idx < 0) return

        val updatedSubtasks = current.subtasks.toMutableList()
        updatedSubtasks[idx] = updatedSubtasks[idx].copy(done = done)
        val optimistic = current.copy(meta = current.meta.copy(subtasks = updatedSubtasks))
        _uiState.update { state ->
            state.copy(reminders = state.reminders.map { if (it.id == current.id) optimistic else it })
        }

        viewModelScope.launch {
            try {
                val result = repository.mutateReminder(current.id) { line ->
                    line.settingSubtask(id = subtaskId, done = done)
                }
                if (result != null) {
                    val now = currentNow()
                    _uiState.update { it.copy(reminders = result.reminders, now = now, errorMessage = null) }
                    alertScheduler.reconcile(result.reminders, now)
                } else {
                    refresh(userInitiated = false)
                }
            } catch (e: Exception) {
                _uiState.update {
                    it.copy(
                        reminders = previousReminders,
                        errorMessage = e.message ?: "Could not update subtask."
                    )
                }
            }
        }
    }

    fun complete(reminder: Reminder) {
        if (reminder.id in _uiState.value.completingIds) return
        _uiState.update { it.copy(completingIds = it.completingIds + reminder.id) }

        completingJobs[reminder.id]?.cancel()
        completingJobs[reminder.id] = viewModelScope.launch {
            if (completionDelayMs > 0L) {
                delay(completionDelayMs)
            }
            completingJobs.remove(reminder.id)
            performMarkDone(reminder)
        }
    }

    fun markDoneImmediately(reminder: Reminder) {
        completingJobs.remove(reminder.id)?.cancel()
        viewModelScope.launch {
            performMarkDone(reminder)
        }
    }

    private suspend fun performMarkDone(reminder: Reminder) {
        val current = _uiState.value.reminders.firstOrNull { it.id == reminder.id } ?: reminder
        val keepCompleted = _uiState.value.effectiveKeepCompleted
        val now = currentNow()
        val zone = zoneProvider()

        try {
            if (keepCompleted) {
                val result = repository.completeKeeping(id = current.id, now = now)
                _uiState.update { it.copy(completingIds = it.completingIds - current.id) }
                if (result != null) {
                    val prompt = when (val action = result.action) {
                        is CompletedKeepingAction.Removed -> UndoPrompt(
                            message = "Moved to Completed",
                            kind = UndoActionKind.UndoCompleteKeepingRemoved(
                                line = action.removedLine,
                                index = action.index,
                                completedLine = result.completedLine
                            )
                        )
                        is CompletedKeepingAction.Advanced -> {
                            val parsedNext = ReminderTSVLine.parse(action.newLine)
                                ?.let { ReminderTSVLine.parseDue(it.due, zone = zone) }
                                ?: action.nextDue
                            UndoPrompt(
                                message = "Next: ${ReminderFormat.composerDate(parsedNext, relativeTo = now, zone = zone)}",
                                kind = UndoActionKind.UndoCompleteKeepingAdvanced(
                                    id = current.id,
                                    oldLine = action.oldLine,
                                    completedLine = result.completedLine
                                )
                            )
                        }
                    }
                    _uiState.update { state ->
                        val nextExpanded = if (result.action is CompletedKeepingAction.Removed) {
                            state.expandedIds - current.id
                        } else {
                            state.expandedIds
                        }
                        state.copy(
                            reminders = result.reminders,
                            completed = result.completed,
                            now = now,
                            expandedIds = nextExpanded,
                            undoPrompt = prompt,
                            errorMessage = null
                        )
                    }
                    alertScheduler.clearNotifiedForReminder(current.id)
                    alertScheduler.reconcile(result.reminders, now)
                } else {
                    refresh(userInitiated = false)
                }
            } else if (current.repeatRule != null && current.dueDate != null) {
                val mutated = repository.mutateReminder(current.id) { line ->
                    line.advancedForCompletion(now = now, zone = zone)?.line
                }
                _uiState.update { it.copy(completingIds = it.completingIds - current.id) }
                if (mutated != null) {
                    val nextDue = ReminderTSVLine.parse(mutated.newLine)
                        ?.let { ReminderTSVLine.parseDue(it.due, zone = zone) }
                    val message = if (nextDue != null) {
                        "Next: ${ReminderFormat.composerDate(nextDue, relativeTo = now, zone = zone)}"
                    } else {
                        "Marked done"
                    }
                    _uiState.update { state ->
                        state.copy(
                            reminders = mutated.reminders,
                            now = now,
                            undoPrompt = UndoPrompt(
                                message = message,
                                kind = UndoActionKind.RestoreReminderLine(
                                    id = current.id,
                                    line = mutated.oldLine
                                )
                            ),
                            errorMessage = null
                        )
                    }
                    alertScheduler.clearNotifiedForReminder(current.id)
                    alertScheduler.reconcile(mutated.reminders, now)
                } else {
                    refresh(userInitiated = false)
                }
            } else {
                val removed = repository.deleteReminder(current.id)
                _uiState.update { it.copy(completingIds = it.completingIds - current.id) }
                if (removed != null) {
                    _uiState.update { state ->
                        state.copy(
                            reminders = removed.reminders,
                            now = now,
                            expandedIds = state.expandedIds - current.id,
                            undoPrompt = UndoPrompt(
                                message = "Marked done",
                                kind = UndoActionKind.ReinsertReminder(
                                    line = removed.removedLine,
                                    index = removed.index
                                )
                            ),
                            errorMessage = null
                        )
                    }
                    alertScheduler.clearNotifiedForReminder(current.id)
                    alertScheduler.reconcile(removed.reminders, now)
                } else {
                    refresh(userInitiated = false)
                }
            }
        } catch (e: Exception) {
            _uiState.update {
                it.copy(
                    completingIds = it.completingIds - current.id,
                    errorMessage = e.message ?: "Could not complete reminder."
                )
            }
        }
    }

    fun delete(reminder: Reminder) {
        completingJobs.remove(reminder.id)?.cancel()
        viewModelScope.launch {
            try {
                val removed = repository.deleteReminder(reminder.id)
                val now = currentNow()
                if (removed != null) {
                    _uiState.update { state ->
                        state.copy(
                            reminders = removed.reminders,
                            now = now,
                            completingIds = state.completingIds - reminder.id,
                            expandedIds = state.expandedIds - reminder.id,
                            undoPrompt = UndoPrompt(
                                message = "Deleted",
                                kind = UndoActionKind.ReinsertReminder(
                                    line = removed.removedLine,
                                    index = removed.index
                                )
                            ),
                            errorMessage = null
                        )
                    }
                    alertScheduler.clearNotifiedForReminder(reminder.id)
                    alertScheduler.reconcile(removed.reminders, now)
                } else {
                    refresh(userInitiated = false)
                }
            } catch (e: Exception) {
                _uiState.update { it.copy(errorMessage = e.message ?: "Could not delete reminder.") }
            }
        }
    }

    fun restore(entry: CompletedEntry) {
        val beforeIds = _uiState.value.reminders.mapTo(mutableSetOf()) { it.id }
        viewModelScope.launch {
            try {
                val result = repository.restoreCompleted(entry.line)
                val now = currentNow()
                if (result != null) {
                    val restoredId = result.reminders.firstOrNull { it.id !in beforeIds }?.id
                        ?: entry.tsv.id
                    _uiState.update { state ->
                        state.copy(
                            reminders = result.reminders,
                            completed = result.completed,
                            now = now,
                            undoPrompt = UndoPrompt(
                                message = "Restored",
                                kind = UndoActionKind.UndoRestoreCompleted(
                                    restoredReminderId = restoredId,
                                    completedLine = entry.line
                                )
                            ),
                            errorMessage = null
                        )
                    }
                    alertScheduler.reconcile(result.reminders, now)
                } else {
                    refresh(userInitiated = false)
                }
            } catch (e: Exception) {
                _uiState.update { it.copy(errorMessage = e.message ?: "Could not restore reminder.") }
            }
        }
    }

    fun deletePermanently(entry: CompletedEntry) {
        viewModelScope.launch {
            try {
                val result = repository.deleteCompleted(entry.line)
                _uiState.update { state ->
                    state.copy(
                        completed = result.completed,
                        undoPrompt = if (result.removed) {
                            UndoPrompt(
                                message = "Deleted",
                                kind = UndoActionKind.ReappendCompleted(line = entry.line)
                            )
                        } else {
                            state.undoPrompt
                        },
                        errorMessage = null
                    )
                }
            } catch (e: Exception) {
                _uiState.update { it.copy(errorMessage = e.message ?: "Could not delete completed reminder.") }
            }
        }
    }

    fun clearCompleted() {
        val previous = _uiState.value.completed
        if (previous.isEmpty()) return
        val linesNewestLast = previous.asReversed().map { it.line }

        viewModelScope.launch {
            try {
                val cleared = repository.clearCompleted()
                val label = if (previous.size == 1) {
                    "Cleared 1 completed"
                } else {
                    "Cleared ${previous.size} completed"
                }
                _uiState.update { state ->
                    state.copy(
                        completed = cleared,
                        undoPrompt = UndoPrompt(
                            message = label,
                            kind = UndoActionKind.UndoClearCompleted(linesNewestLast = linesNewestLast)
                        ),
                        errorMessage = null
                    )
                }
            } catch (e: Exception) {
                _uiState.update { it.copy(errorMessage = e.message ?: "Could not clear completed reminders.") }
            }
        }
    }

    fun undoLastAction() {
        val prompt = _uiState.value.undoPrompt ?: return
        _uiState.update { it.copy(undoPrompt = null) }

        viewModelScope.launch {
            try {
                val now = currentNow()
                when (val kind = prompt.kind) {
                    is UndoActionKind.ReinsertReminder -> {
                        val updated = repository.reinsertReminder(line = kind.line, index = kind.index)
                        _uiState.update { it.copy(reminders = updated, now = now, errorMessage = null) }
                        alertScheduler.reconcile(updated, now)
                    }
                    is UndoActionKind.RestoreReminderLine -> {
                        val updated = repository.updateReminder(id = kind.id, line = kind.line)
                        _uiState.update { it.copy(reminders = updated, now = now, errorMessage = null) }
                        alertScheduler.reconcile(updated, now)
                    }
                    is UndoActionKind.UndoCompleteKeepingRemoved -> {
                        val updated = repository.undoCompleteKeeping(
                            completedLine = kind.completedLine,
                            restoreAction = UndoCompleteRestoreAction.Reinsert(kind.line, kind.index)
                        )
                        _uiState.update {
                            it.copy(
                                reminders = updated.reminders,
                                completed = updated.completed,
                                now = now,
                                errorMessage = null
                            )
                        }
                        alertScheduler.reconcile(updated.reminders, now)
                    }
                    is UndoActionKind.UndoCompleteKeepingAdvanced -> {
                        val updated = repository.undoCompleteKeeping(
                            completedLine = kind.completedLine,
                            restoreAction = UndoCompleteRestoreAction.Replace(kind.id, kind.oldLine)
                        )
                        _uiState.update {
                            it.copy(
                                reminders = updated.reminders,
                                completed = updated.completed,
                                now = now,
                                errorMessage = null
                            )
                        }
                        alertScheduler.reconcile(updated.reminders, now)
                    }
                    is UndoActionKind.ReappendCompleted -> {
                        val updated = repository.appendCompleted(kind.line)
                        _uiState.update { it.copy(completed = updated, errorMessage = null) }
                    }
                    is UndoActionKind.UndoRestoreCompleted -> {
                        val updatedCompleted = repository.appendCompleted(kind.completedLine)
                        val removed = repository.deleteReminder(kind.restoredReminderId)
                        val updatedReminders = removed?.reminders ?: repository.loadReminders()
                        _uiState.update {
                            it.copy(
                                reminders = updatedReminders,
                                completed = updatedCompleted,
                                now = now,
                                errorMessage = null
                            )
                        }
                        alertScheduler.reconcile(updatedReminders, now)
                    }
                    is UndoActionKind.UndoClearCompleted -> {
                        var updatedCompleted = _uiState.value.completed
                        for (line in kind.linesNewestLast) {
                            updatedCompleted = repository.appendCompleted(line)
                        }
                        _uiState.update { it.copy(completed = updatedCompleted, errorMessage = null) }
                    }
                }
            } catch (e: Exception) {
                _uiState.update { it.copy(errorMessage = e.message ?: "Could not undo action.") }
            }
        }
    }

    companion object {
        fun factory(
            repository: ReminderRepository,
            settingsRepository: SettingsRepository,
            alertScheduler: AlertScheduler = NoOpAlertScheduler,
            debugConfig: DebugLaunchConfig = DebugLaunchConfig.EMPTY
        ): ViewModelProvider.Factory = object : ViewModelProvider.Factory {
            @Suppress("UNCHECKED_CAST")
            override fun <T : ViewModel> create(modelClass: Class<T>): T {
                return RemindersViewModel(
                    repository = repository,
                    settingsRepository = settingsRepository,
                    alertScheduler = alertScheduler,
                    debugConfig = debugConfig
                ) as T
            }
        }
    }
}
