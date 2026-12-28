package me.thefeshin.reminders

import android.graphics.Color
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SnackbarResult
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import me.thefeshin.reminders.data.AppAppearance
import me.thefeshin.reminders.data.DataStoreSettingsRepository
import me.thefeshin.reminders.data.LocalReminderRepository
import me.thefeshin.reminders.data.NoOpAlertScheduler
import me.thefeshin.reminders.model.DebugLaunchConfig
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

    private val repository by lazy { LocalReminderRepository(directory = filesDir) }
    private val settingsRepository by lazy { DataStoreSettingsRepository(applicationContext) }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()

        val debugConfig = DebugLaunchConfig.fromIntent(intent)

        setContent {
            val vm: RemindersViewModel = viewModel(
                factory = RemindersViewModel.factory(
                    repository = repository,
                    settingsRepository = settingsRepository,
                    alertScheduler = NoOpAlertScheduler,
                    debugConfig = debugConfig
                )
            )
            RemindersAppRoot(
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
}

@Composable
private fun RemindersAppRoot(
    viewModel: RemindersViewModel,
    onUpdateSystemBars: (Boolean) -> Unit
) {
    val state by viewModel.uiState.collectAsStateWithLifecycle()
    val systemDark = isSystemInDarkTheme()
    val isDark = when (state.effectiveAppearance) {
        AppAppearance.SYSTEM -> systemDark
        AppAppearance.LIGHT -> false
        AppAppearance.DARK -> true
    }

    SideEffect {
        onUpdateSystemBars(isDark)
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
                        onDelete = viewModel::delete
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
                        completedCount = state.completed.size,
                        onBack = viewModel::closeSettings,
                        onSelectAppearance = viewModel::setAppearance,
                        onToggleWeekendDay = viewModel::toggleWeekendDay,
                        onSetSwipeEnabled = viewModel::setSwipeEnabled,
                        onSetSwipeLeftAction = viewModel::setSwipeLeftAction,
                        onSetSwipeRightAction = viewModel::setSwipeRightAction,
                        onSetKeepCompleted = viewModel::setKeepCompleted,
                        onClearCompleted = viewModel::clearCompleted
                    )
                }
            }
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
