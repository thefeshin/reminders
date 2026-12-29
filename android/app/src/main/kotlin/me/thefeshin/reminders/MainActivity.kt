package me.thefeshin.reminders

import android.Manifest
import android.content.Intent
import android.graphics.Color
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SnackbarResult
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import kotlinx.coroutines.flow.MutableStateFlow
import me.thefeshin.reminders.alerts.AlertIntents
import me.thefeshin.reminders.alerts.AlertPermissionChecker
import me.thefeshin.reminders.data.AppAppearance
import me.thefeshin.reminders.model.DebugLaunchConfig
import me.thefeshin.reminders.sync.FolderMergeChoice
import me.thefeshin.reminders.sync.PendingFolderMerge
import me.thefeshin.reminders.ui.ActiveScreen
import me.thefeshin.reminders.ui.ComposerMode
import me.thefeshin.reminders.ui.RemindersViewModel
import me.thefeshin.reminders.ui.screens.CompletedListScreen
import me.thefeshin.reminders.ui.screens.ReminderComposerScreen
import me.thefeshin.reminders.ui.screens.RemindersListScreen
import me.thefeshin.reminders.ui.screens.SettingsScreen
import me.thefeshin.reminders.ui.theme.RemindersTheme
import me.thefeshin.reminders.ui.theme.WrTheme

class MainActivity : ComponentActivity() {

    private val appGraph by lazy { AppGraph.get(applicationContext) }

    private val pendingFocusReminderId = MutableStateFlow<String?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()

        val debugConfig = DebugLaunchConfig.fromIntent(intent)
        pendingFocusReminderId.value = intent?.getStringExtra(AlertIntents.EXTRA_FOCUS_REMINDER_ID)

        setContent {
            val vm: RemindersViewModel = viewModel(
                factory = RemindersViewModel.factory(
                    repository = appGraph.repository,
                    settingsRepository = appGraph.settingsRepository,
                    alertScheduler = appGraph.alertScheduler,
                    debugConfig = debugConfig,
                    syncWorkScheduler = appGraph.syncWorkScheduler,
                    ensureBackendInitialized = appGraph::ensureBackendInitialized,
                    directFolderConnector = if (BuildConfig.DEBUG) appGraph::buildDirectFolderBackend else null
                )
            )
            val focusFromIntent by pendingFocusReminderId.collectAsStateWithLifecycle()
            LaunchedEffect(focusFromIntent) {
                val id = focusFromIntent ?: return@LaunchedEffect
                vm.focusReminder(id)
                pendingFocusReminderId.value = null
            }

            RemindersAppRoot(
                appGraph = appGraph,
                viewModel = vm,
                onUpdateSystemBars = { isDark ->
                    enableEdgeToEdge(
                        statusBarStyle = if (isDark) {
                            SystemBarStyle.dark(Color.TRANSPARENT)
                        } else {
                            SystemBarStyle.light(Color.TRANSPARENT, Color.TRANSPARENT)
                        },
                        navigationBarStyle = if (isDark) {
                            SystemBarStyle.dark(Color.TRANSPARENT)
                        } else {
                            SystemBarStyle.light(Color.TRANSPARENT, Color.TRANSPARENT)
                        }
                    )
                }
            )
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val focusId = intent.getStringExtra(AlertIntents.EXTRA_FOCUS_REMINDER_ID)
        if (!focusId.isNullOrBlank()) {
            pendingFocusReminderId.value = focusId
        }
    }
}

@Composable
private fun RemindersAppRoot(
    appGraph: AppGraph,
    viewModel: RemindersViewModel,
    onUpdateSystemBars: (Boolean) -> Unit
) {
    val state by viewModel.uiState.collectAsStateWithLifecycle()
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val systemDark = isSystemInDarkTheme()
    val isDark = when (state.effectiveAppearance) {
        AppAppearance.SYSTEM -> systemDark
        AppAppearance.LIGHT -> false
        AppAppearance.DARK -> true
    }

    SideEffect {
        onUpdateSystemBars(isDark)
    }

    val notificationPermissionLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestPermission()
    ) { _ ->
        viewModel.updateAlertCapabilities(AlertPermissionChecker.check(context))
    }

    val folderPickerLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocumentTree()
    ) { treeUri ->
        if (treeUri != null) {
            val (backend, config) = appGraph.buildSafBackend(treeUri)
            viewModel.connectFolder(backend, config)
        }
    }

    // Re-check capabilities (notifications, exact alarms, full-screen intent) and refresh data on resume.
    DisposableEffect(lifecycleOwner, context) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) {
                val caps = AlertPermissionChecker.check(context)
                viewModel.updateAlertCapabilities(caps)
                if (!state.isLoading) {
                    viewModel.refresh(userInitiated = false)
                }
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose {
            lifecycleOwner.lifecycle.removeObserver(observer)
        }
    }

    LaunchedEffect(state.isLoading, state.settings.notificationsPrompted) {
        if (state.isLoading) return@LaunchedEffect
        val caps = AlertPermissionChecker.check(context)
        viewModel.updateAlertCapabilities(caps)
        val shouldAsk = Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && !caps.notificationsGranted
        viewModel.maybeShowNotificationRationale(shouldAsk)
    }

    RemindersTheme(appearance = state.effectiveAppearance) {
        val colors = WrTheme.colors
        val snackbarHostState = remember { SnackbarHostState() }

        LaunchedEffect(state.undoPrompt?.id) {
            val prompt = state.undoPrompt ?: return@LaunchedEffect
            val result = snackbarHostState.showSnackbar(
                message = prompt.message,
                actionLabel = "Undo",
                withDismissAction = false,
                duration = SnackbarDuration.Long
            )
            when (result) {
                SnackbarResult.ActionPerformed -> viewModel.undoLastAction()
                SnackbarResult.Dismissed -> viewModel.dismissUndoPrompt()
            }
        }

        LaunchedEffect(state.statusNotice) {
            val notice = state.statusNotice ?: return@LaunchedEffect
            snackbarHostState.showSnackbar(
                message = notice,
                withDismissAction = false,
                duration = SnackbarDuration.Short
            )
            viewModel.consumeStatusNotice()
        }

        val composerMode = state.composerMode
        if (composerMode != null) {
            BackHandler { viewModel.closeComposer() }
            ReminderComposerScreen(
                mode = composerMode,
                now = state.now,
                weekendDays = state.settings.weekendDays,
                initialPreview = state.composerInitialPreview,
                onDismiss = viewModel::closeComposer,
                onSave = { draft ->
                    when (composerMode) {
                        ComposerMode.New -> viewModel.add(draft)
                        is ComposerMode.Edit -> viewModel.update(composerMode.reminder, draft)
                    }
                },
                onDelete = viewModel::delete
            )
        } else {
            when (state.activeScreen) {
                ActiveScreen.LIST -> {
                    RemindersListScreen(
                        state = state,
                        snackbarHostState = snackbarHostState,
                        onRefresh = { viewModel.refresh(userInitiated = true) },
                        onOpenSettings = viewModel::openSettings,
                        onOpenCompleted = viewModel::openCompleted,
                        onOpenNewComposer = viewModel::openNewComposer,
                        onToggleExpand = viewModel::toggleExpanded,
                        onComplete = viewModel::complete,
                        onSwipeComplete = viewModel::markDoneImmediately,
                        onToggleSubtask = viewModel::setSubtask,
                        onEdit = viewModel::openEditComposer,
                        onDelete = viewModel::delete,
                        onConsumeFocusReminder = viewModel::consumeFocusReminder,
                        onMergeConflicts = viewModel::mergeConflictCopies,
                        onDismissConflicts = viewModel::dismissConflictBanner,
                        onKeepLocalOverIncomplete = viewModel::keepLocalOverIncompleteRemote,
                        onUseIncompleteRemote = viewModel::useIncompleteRemote,
                        onRetrySync = { viewModel.refresh(userInitiated = true) }
                    )
                }

                ActiveScreen.COMPLETED -> {
                    BackHandler { viewModel.closeCompleted() }
                    CompletedListScreen(
                        entries = state.completed,
                        now = state.now,
                        isRefreshing = state.isRefreshing,
                        swipeEnabled = state.settings.swipeEnabled,
                        snackbarHostState = snackbarHostState,
                        onBack = viewModel::closeCompleted,
                        onRefresh = { viewModel.refresh(userInitiated = true) },
                        onRestore = viewModel::restore,
                        onDeletePermanently = viewModel::deletePermanently,
                        onClearCompleted = viewModel::clearCompleted
                    )
                }

                ActiveScreen.SETTINGS -> {
                    BackHandler { viewModel.closeSettings() }
                    SettingsScreen(
                        settings = state.settings,
                        alertCapabilities = state.alertCapabilities,
                        completedCount = state.completed.size,
                        syncState = state.syncState,
                        onBack = viewModel::closeSettings,
                        onChooseFolder = { folderPickerLauncher.launch(null) },
                        onSyncNow = { viewModel.refresh(userInitiated = true) },
                        onStopSyncing = viewModel::stopSyncing,
                        onSelectAppearance = viewModel::setAppearance,
                        onToggleWeekendDay = viewModel::toggleWeekendDay,
                        onSetSwipeEnabled = viewModel::setSwipeEnabled,
                        onSetSwipeLeftAction = viewModel::setSwipeLeftAction,
                        onSetSwipeRightAction = viewModel::setSwipeRightAction,
                        onSetKeepCompleted = viewModel::setKeepCompleted,
                        onSetAlertStyle = viewModel::setAlertStyle,
                        onSetAlertSound = viewModel::setAlertSound,
                        onSetRingWhenSilent = viewModel::setRingWhenSilent,
                        onSendTestAlert = {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                                !state.alertCapabilities.notificationsGranted
                            ) {
                                notificationPermissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
                            }
                            viewModel.sendTestAlert()
                        },
                        onOpenNotificationSettings = {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                                !state.settings.notificationsPrompted
                            ) {
                                viewModel.dismissNotificationRationale(markPrompted = true)
                                notificationPermissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
                            } else {
                                context.startActivity(AlertPermissionChecker.appNotificationSettingsIntent(context))
                            }
                        },
                        onOpenFullScreenIntentSettings = {
                            context.startActivity(AlertPermissionChecker.fullScreenIntentSettingsIntent(context))
                        },
                        onOpenExactAlarmSettings = {
                            context.startActivity(AlertPermissionChecker.exactAlarmSettingsIntent(context))
                        },
                        onClearCompleted = viewModel::clearCompleted
                    )
                }
            }
        }

        if (state.showNotificationRationale) {
            AlertDialog(
                onDismissRequest = { viewModel.dismissNotificationRationale(markPrompted = true) },
                containerColor = colors.card,
                title = {
                    Text(
                        text = "Allow reminder alerts",
                        color = colors.ink,
                        fontWeight = FontWeight.SemiBold
                    )
                },
                text = {
                    Text(
                        text = "Reminders needs notification permission to alert you on time when tasks come due. You can customize sound, vibration, or silent alerts anytime in Settings.",
                        color = colors.muted
                    )
                },
                confirmButton = {
                    TextButton(
                        onClick = {
                            viewModel.dismissNotificationRationale(markPrompted = true)
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                                notificationPermissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
                            }
                        }
                    ) {
                        Text("Allow", color = colors.accent, fontWeight = FontWeight.SemiBold)
                    }
                },
                dismissButton = {
                    TextButton(
                        onClick = { viewModel.dismissNotificationRationale(markPrompted = true) }
                    ) {
                        Text("Not Now", color = colors.muted)
                    }
                }
            )
        }

        state.pendingFolderMerge?.let { merge ->
            FolderMergeDialog(
                merge = merge,
                onChoice = viewModel::resolvePendingFolderMerge,
                onCancel = viewModel::cancelPendingFolderMerge
            )
        }

        state.errorMessage?.let { message ->
            AlertDialog(
                onDismissRequest = viewModel::clearError,
                containerColor = colors.card,
                title = { Text("Could Not Update Reminders", color = colors.ink) },
                text = { Text(message, color = colors.muted) },
                confirmButton = {
                    TextButton(onClick = viewModel::clearError) {
                        Text("OK", color = colors.accent)
                    }
                }
            )
        }
    }
}

@Composable
private fun FolderMergeDialog(
    merge: PendingFolderMerge,
    onChoice: (FolderMergeChoice) -> Unit,
    onCancel: () -> Unit
) {
    val colors = WrTheme.colors
    AlertDialog(
        onDismissRequest = onCancel,
        containerColor = colors.card,
        title = {
            Text(
                text = "“${merge.folderName}” already has reminders",
                color = colors.ink,
                fontWeight = FontWeight.SemiBold
            )
        },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(
                    text = "${merge.message} Any replaced file is backed up on this phone first.",
                    color = colors.muted
                )
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(
                        onClick = { onChoice(FolderMergeChoice.MERGE) },
                        modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(14.dp),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = colors.accent,
                            contentColor = colors.onAccent
                        )
                    ) {
                        Text(
                            text = "Merge (keep all ${merge.mergedCount})",
                            fontWeight = FontWeight.SemiBold
                        )
                    }
                    OutlinedButton(
                        onClick = { onChoice(FolderMergeChoice.USE_FOLDER) },
                        modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(14.dp),
                        border = BorderStroke(1.dp, colors.hairline),
                        colors = ButtonDefaults.outlinedButtonColors(
                            containerColor = colors.raised,
                            contentColor = colors.ink
                        )
                    ) {
                        Text(
                            text = "Use the Folder’s (${merge.folderCount})",
                            fontWeight = FontWeight.Medium
                        )
                    }
                    OutlinedButton(
                        onClick = { onChoice(FolderMergeChoice.USE_DEVICE) },
                        modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(14.dp),
                        border = BorderStroke(1.dp, colors.hairline),
                        colors = ButtonDefaults.outlinedButtonColors(
                            containerColor = colors.raised,
                            contentColor = colors.overdue
                        )
                    ) {
                        Text(
                            text = "Use This Phone’s (${merge.deviceCount})",
                            fontWeight = FontWeight.Medium
                        )
                    }
                }
            }
        },
        confirmButton = {},
        dismissButton = {
            TextButton(onClick = onCancel) {
                Text("Cancel", color = colors.muted)
            }
        }
    )
}
