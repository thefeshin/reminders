package me.thefeshin.reminders.ui.screens

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.outlined.Cloud
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.outlined.Smartphone
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.WarningAmber
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FloatingActionButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import me.thefeshin.reminders.core.Reminder
import me.thefeshin.reminders.model.ReminderFormat
import me.thefeshin.reminders.model.ReminderSection
import me.thefeshin.reminders.sync.ConflictCopy
import me.thefeshin.reminders.sync.IncompleteRemoteCopy
import me.thefeshin.reminders.sync.SyncProviderKind
import me.thefeshin.reminders.sync.SyncState
import me.thefeshin.reminders.sync.SyncStatus
import me.thefeshin.reminders.ui.RemindersUiState
import me.thefeshin.reminders.ui.components.ReminderRow
import me.thefeshin.reminders.ui.theme.WrCard
import me.thefeshin.reminders.ui.theme.WrTheme
import java.time.ZoneId

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RemindersListScreen(
    state: RemindersUiState,
    snackbarHostState: SnackbarHostState,
    onRefresh: () -> Unit,
    onOpenSettings: () -> Unit,
    onOpenCompleted: () -> Unit,
    onOpenNewComposer: () -> Unit,
    onToggleExpand: (String) -> Unit,
    onComplete: (Reminder) -> Unit,
    onSwipeComplete: (Reminder) -> Unit,
    onToggleSubtask: (Reminder, String, Boolean) -> Unit,
    onEdit: (Reminder) -> Unit,
    onDelete: (Reminder) -> Unit,
    modifier: Modifier = Modifier,
    onConsumeFocusReminder: () -> Unit = {},
    onMergeConflicts: () -> Unit = {},
    onDismissConflicts: () -> Unit = {},
    onKeepLocalOverIncomplete: () -> Unit = {},
    onUseIncompleteRemote: () -> Unit = {},
    onRetrySync: () -> Unit = onRefresh,
    zone: ZoneId = ZoneId.systemDefault()
) {
    val colors = WrTheme.colors
    val listState = rememberLazyListState()
    val showCompactTitle by remember {
        derivedStateOf {
            listState.firstVisibleItemIndex > 0 || listState.firstVisibleItemScrollOffset > 140
        }
    }
    val sections = remember(state.reminders, state.now, zone) {
        state.sections(zone)
    }

    LaunchedEffect(state.focusReminderId, sections, state.isLoading) {
        val targetId = state.focusReminderId ?: return@LaunchedEffect
        if (state.isLoading) return@LaunchedEffect
        // Compute item index inside LazyColumn: 0 = agenda-header, then for each section
        // 1 header item + section.reminders.size items.
        var index = 1
        var foundIndex: Int? = null
        for (section in sections) {
            index += 1 // section header
            val local = section.reminders.indexOfFirst { it.id == targetId }
            if (local >= 0) {
                foundIndex = index + local
                break
            }
            index += section.reminders.size
        }
        if (foundIndex != null) {
            listState.animateScrollToItem(foundIndex)
        }
        onConsumeFocusReminder()
    }

    Scaffold(
        modifier = modifier.fillMaxSize(),
        containerColor = colors.canvas,
        topBar = {
            TopAppBar(
                title = {
                    AnimatedVisibility(
                        visible = showCompactTitle && !state.isLoading,
                        enter = fadeIn(),
                        exit = fadeOut()
                    ) {
                        Text(
                            text = ReminderFormat.compactHeaderDate(state.now, zone),
                            fontSize = 17.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = colors.ink
                        )
                    }
                },
                actions = {
                    IconButton(onClick = onOpenSettings) {
                        Icon(
                            imageVector = Icons.Outlined.Settings,
                            contentDescription = "Settings",
                            tint = colors.ink
                        )
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = colors.canvas,
                    scrolledContainerColor = colors.canvas
                )
            )
        },
        floatingActionButton = {
            if (!state.isLoading) {
                FloatingActionButton(
                    onClick = onOpenNewComposer,
                    shape = CircleShape,
                    containerColor = colors.accent,
                    contentColor = colors.onAccent
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Add,
                        contentDescription = "New Reminder",
                        modifier = Modifier.size(26.dp)
                    )
                }
            }
        },
        snackbarHost = {
            SnackbarHost(hostState = snackbarHostState)
        }
    ) { innerPadding ->
        if (state.isLoading) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(innerPadding),
                contentAlignment = Alignment.Center
            ) {
                CircularProgressIndicator(color = colors.accent)
            }
        } else {
            // Reserve FAB height (56dp) + FAB bottom margin (16dp) + navigation bar inset + air (36dp)
            // so the last row, Completed card, and storage footer all scroll cleanly clear of the FAB.
            val bottomClearance = innerPadding.calculateBottomPadding() + 108.dp
            PullToRefreshBox(
                isRefreshing = state.isRefreshing,
                onRefresh = onRefresh,
                modifier = Modifier
                    .fillMaxSize()
                    .padding(top = innerPadding.calculateTopPadding())
            ) {
                LazyColumn(
                    state = listState,
                    modifier = Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(bottom = bottomClearance)
                ) {
                    // Editorial agenda header
                    item(key = "agenda-header") {
                        AgendaHeader(
                            now = state.now,
                            sections = sections,
                            zone = zone
                        )
                    }

                    state.syncState.incompleteRemoteCopy?.let { incomplete ->
                        item(key = "incomplete-remote-banner") {
                            IncompleteRemoteBanner(
                                incomplete = incomplete,
                                isBusy = state.isMergingConflicts,
                                onKeepLocal = onKeepLocalOverIncomplete,
                                onUseFolder = onUseIncompleteRemote
                            )
                        }
                    }

                    val visibleConflicts = state.visibleConflictCopies
                    if (visibleConflicts.isNotEmpty()) {
                        item(key = "conflict-banner") {
                            ConflictCopyBanner(
                                copies = visibleConflicts,
                                isMerging = state.isMergingConflicts,
                                onMerge = onMergeConflicts,
                                onDismiss = onDismissConflicts
                            )
                        }
                    }

                    if (sections.isEmpty()) {
                        item(key = "empty-agenda") {
                            EmptyAgendaState(onNewReminder = onOpenNewComposer)
                        }
                    } else {
                        sections.forEachIndexed { sectionIndex, section ->
                            item(key = "section-${section.id}") {
                                SectionHeaderRow(
                                    title = section.title,
                                    count = section.reminders.size,
                                    isDue = section.isDue,
                                    isFirst = sectionIndex == 0
                                )
                            }

                            items(
                                items = section.reminders,
                                key = { it.id }
                            ) { reminder ->
                                val demoSpec = state.swipeDemo?.takeIf { it.reminderId == reminder.id }
                                ReminderRow(
                                    reminder = reminder,
                                    now = state.now,
                                    isDue = section.isDue,
                                    isExpanded = reminder.id in state.expandedIds,
                                    isCompleting = reminder.id in state.completingIds,
                                    swipeEnabled = state.settings.swipeEnabled,
                                    swipeLeftAction = state.settings.swipeLeftAction,
                                    swipeRightAction = state.settings.swipeRightAction,
                                    swipeDemo = demoSpec,
                                    onToggleExpand = { onToggleExpand(reminder.id) },
                                    onComplete = { onComplete(reminder) },
                                    onSwipeComplete = { onSwipeComplete(reminder) },
                                    onToggleSubtask = { subtaskId, done ->
                                        onToggleSubtask(reminder, subtaskId, done)
                                    },
                                    onEdit = { onEdit(reminder) },
                                    onDelete = { onDelete(reminder) },
                                    modifier = Modifier.padding(vertical = 2.dp),
                                    zone = zone
                                )
                            }
                        }
                    }

                    if (state.effectiveKeepCompleted || state.completed.isNotEmpty()) {
                        item(key = "completed-row") {
                            CompletedEntryCard(
                                count = state.completed.count(),
                                onClick = onOpenCompleted
                            )
                        }
                    }

                    item(key = "storage-footer") {
                        StorageFooter(
                            syncState = state.syncState,
                            zone = zone,
                            onRetrySync = onRetrySync,
                            onOpenSettings = onOpenSettings
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun AgendaHeader(
    now: java.time.Instant,
    sections: List<ReminderSection>,
    zone: ZoneId
) {
    val colors = WrTheme.colors
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(start = 24.dp, end = 24.dp, top = 4.dp, bottom = 4.dp)
    ) {
        Text(
            text = ReminderFormat.weekday(now, zone).uppercase(),
            fontSize = 12.sp,
            fontWeight = FontWeight.SemiBold,
            letterSpacing = 1.6.sp,
            color = colors.accent
        )
        Text(
            text = ReminderFormat.monthDay(now, zone),
            style = MaterialTheme.typography.displaySmall,
            color = colors.ink,
            modifier = Modifier.padding(top = 4.dp)
        )
        Text(
            text = ReminderFormat.agendaSummary(sections),
            fontSize = 15.sp,
            color = colors.muted,
            modifier = Modifier.padding(top = 5.dp)
        )
    }
}

@Composable
private fun SectionHeaderRow(
    title: String,
    count: Int,
    isDue: Boolean,
    isFirst: Boolean
) {
    val colors = WrTheme.colors
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(
                start = 24.dp,
                end = 24.dp,
                top = if (isFirst) 20.dp else 26.dp,
                bottom = 6.dp
            ),
        verticalAlignment = Alignment.Bottom
    ) {
        Text(
            text = title,
            fontFamily = FontFamily.Serif,
            fontWeight = FontWeight.SemiBold,
            fontSize = 20.sp,
            color = if (isDue) colors.overdue else colors.ink,
            modifier = Modifier.weight(1f)
        )
        Text(
            text = "$count",
            fontSize = 13.sp,
            style = TextStyle(fontFeatureSettings = "tnum"),
            color = colors.muted
        )
    }
}

@Composable
private fun EmptyAgendaState(onNewReminder: () -> Unit) {
    val colors = WrTheme.colors
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 24.dp, vertical = 72.dp),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Box(
            modifier = Modifier
                .size(46.dp)
                .clip(CircleShape)
                .border(1.5.dp, colors.accent, CircleShape),
            contentAlignment = Alignment.Center
        ) {
            Icon(
                imageVector = Icons.Rounded.Check,
                contentDescription = null,
                tint = colors.accent,
                modifier = Modifier.size(22.dp)
            )
        }
        Spacer(modifier = Modifier.height(16.dp))
        Text(
            text = "All clear.",
            fontFamily = FontFamily.Serif,
            fontWeight = FontWeight.SemiBold,
            fontSize = 26.sp,
            color = colors.ink
        )
        Spacer(modifier = Modifier.height(6.dp))
        Text(
            text = "Nothing scheduled. Enjoy the quiet.",
            fontSize = 15.sp,
            color = colors.muted,
            textAlign = TextAlign.Center
        )
        Spacer(modifier = Modifier.height(22.dp))
        Button(
            onClick = onNewReminder,
            shape = CircleShape,
            colors = ButtonDefaults.buttonColors(
                containerColor = colors.accent,
                contentColor = colors.onAccent
            )
        ) {
            Text(
                text = "New Reminder",
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp)
            )
        }
    }
}

@Composable
private fun CompletedEntryCard(
    count: Int,
    onClick: () -> Unit
) {
    val colors = WrTheme.colors
    WrCard(
        modifier = Modifier
            .fillMaxWidth()
            .padding(start = 10.dp, end = 10.dp, top = 24.dp),
        shape = RoundedCornerShape(20.dp)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(min = 56.dp)
                .clickable(onClick = onClick)
                .padding(horizontal = 16.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            Box(
                modifier = Modifier
                    .size(24.dp)
                    .clip(CircleShape)
                    .background(colors.success),
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    imageVector = Icons.Rounded.Check,
                    contentDescription = null,
                    tint = colors.onAccent,
                    modifier = Modifier.size(14.dp)
                )
            }
            Text(
                text = "Completed",
                fontSize = 16.sp,
                fontWeight = FontWeight.SemiBold,
                color = colors.ink,
                modifier = Modifier.weight(1f)
            )
            Box(
                modifier = Modifier
                    .clip(CircleShape)
                    .background(colors.raised)
                    .padding(horizontal = 10.dp, vertical = 4.dp)
            ) {
                Text(
                    text = "$count",
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    style = TextStyle(fontFeatureSettings = "tnum"),
                    color = colors.muted
                )
            }
            Icon(
                imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                contentDescription = null,
                tint = colors.muted,
                modifier = Modifier.size(20.dp)
            )
        }
    }
}

@Composable
private fun IncompleteRemoteBanner(
    incomplete: IncompleteRemoteCopy,
    isBusy: Boolean,
    onKeepLocal: () -> Unit,
    onUseFolder: () -> Unit
) {
    val colors = WrTheme.colors
    WrCard(
        modifier = Modifier
            .fillMaxWidth()
            .padding(start = 10.dp, end = 10.dp, top = 16.dp),
        shape = RoundedCornerShape(20.dp)
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 14.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Icon(
                    imageVector = Icons.Rounded.WarningAmber,
                    contentDescription = null,
                    tint = colors.overdue,
                    modifier = Modifier.size(20.dp)
                )
                Text(
                    text = "The folder’s copy looks incomplete",
                    fontSize = 15.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = colors.ink
                )
            }
            Text(
                text = "${incomplete.reason} Your reminders are safe on this phone.",
                fontSize = 13.sp,
                lineHeight = 18.sp,
                color = colors.muted
            )
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.End,
                verticalAlignment = Alignment.CenterVertically
            ) {
                TextButton(
                    onClick = onUseFolder,
                    enabled = !isBusy
                ) {
                    Text("Use the folder’s", color = colors.muted)
                }
                Button(
                    onClick = onKeepLocal,
                    enabled = !isBusy,
                    shape = CircleShape,
                    colors = ButtonDefaults.buttonColors(
                        containerColor = colors.accent,
                        contentColor = colors.onAccent
                    )
                ) {
                    if (isBusy) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(16.dp),
                            strokeWidth = 2.dp,
                            color = colors.onAccent
                        )
                    } else {
                        Text(
                            text = "Keep this phone’s",
                            fontWeight = FontWeight.SemiBold
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun ConflictCopyBanner(
    copies: List<ConflictCopy>,
    isMerging: Boolean,
    onMerge: () -> Unit,
    onDismiss: () -> Unit
) {
    val colors = WrTheme.colors
    val namesPreview = when (copies.size) {
        1 -> copies.first().fileName
        else -> "${copies.first().fileName} (+${copies.size - 1} more)"
    }
    WrCard(
        modifier = Modifier
            .fillMaxWidth()
            .padding(start = 10.dp, end = 10.dp, top = 16.dp),
        shape = RoundedCornerShape(20.dp)
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 14.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Icon(
                    imageVector = Icons.Rounded.WarningAmber,
                    contentDescription = null,
                    tint = colors.soon,
                    modifier = Modifier.size(20.dp)
                )
                Text(
                    text = "Another copy of your reminders was found",
                    fontSize = 15.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = colors.ink
                )
            }
            Text(
                text = "$namesPreview · Merge keeps extra reminders and moves the copy to Conflicts/.",
                fontSize = 13.sp,
                lineHeight = 18.sp,
                color = colors.muted
            )
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.End,
                verticalAlignment = Alignment.CenterVertically
            ) {
                TextButton(
                    onClick = onDismiss,
                    enabled = !isMerging
                ) {
                    Text("Later", color = colors.muted)
                }
                Button(
                    onClick = onMerge,
                    enabled = !isMerging,
                    shape = CircleShape,
                    colors = ButtonDefaults.buttonColors(
                        containerColor = colors.accent,
                        contentColor = colors.onAccent
                    )
                ) {
                    if (isMerging) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(16.dp),
                            strokeWidth = 2.dp,
                            color = colors.onAccent
                        )
                    } else {
                        Text(
                            text = "Merge",
                            fontWeight = FontWeight.SemiBold
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun StorageFooter(
    syncState: SyncState,
    zone: ZoneId,
    onRetrySync: () -> Unit,
    onOpenSettings: () -> Unit
) {
    val colors = WrTheme.colors
    val icon = when (syncState.providerKind) {
        SyncProviderKind.LOCAL -> Icons.Outlined.Smartphone
        SyncProviderKind.DEVICE_FOLDER -> Icons.Outlined.Folder
        SyncProviderKind.ONEDRIVE, SyncProviderKind.GOOGLE_DRIVE -> Icons.Outlined.Cloud
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 24.dp)
            .padding(top = 28.dp, bottom = 12.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        if (syncState.isLocal) {
            Row(
                horizontalArrangement = Arrangement.Center,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(
                    imageVector = icon,
                    contentDescription = null,
                    tint = colors.muted,
                    modifier = Modifier
                        .padding(end = 6.dp)
                        .size(15.dp)
                )
                Text(
                    text = "Stored on this phone",
                    fontSize = 13.sp,
                    color = colors.muted
                )
            }
        } else {
            val folderName = syncState.folderName ?: "Folder"
            when (val status = syncState.status) {
                is SyncStatus.Synced -> {
                    val timeText = ReminderFormat.clock(status.lastSyncedAt, zone)
                    Row(
                        horizontalArrangement = Arrangement.Center,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Icon(
                            imageVector = icon,
                            contentDescription = null,
                            tint = colors.muted,
                            modifier = Modifier
                                .padding(end = 6.dp)
                                .size(15.dp)
                        )
                        Text(
                            text = "Synced with “$folderName” · $timeText",
                            fontSize = 13.sp,
                            color = colors.muted
                        )
                    }
                }

                is SyncStatus.Syncing -> {
                    Row(
                        horizontalArrangement = Arrangement.Center,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Icon(
                            imageVector = icon,
                            contentDescription = null,
                            tint = colors.muted,
                            modifier = Modifier
                                .padding(end = 6.dp)
                                .size(15.dp)
                        )
                        Text(
                            text = "Syncing with “$folderName”…",
                            fontSize = 13.sp,
                            color = colors.muted
                        )
                    }
                }

                is SyncStatus.PendingOffline -> {
                    Row(
                        horizontalArrangement = Arrangement.Center,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Icon(
                            imageVector = icon,
                            contentDescription = null,
                            tint = colors.muted,
                            modifier = Modifier
                                .padding(end = 6.dp)
                                .size(15.dp)
                        )
                        Text(
                            text = "Synced with “$folderName”",
                            fontSize = 13.sp,
                            color = colors.muted
                        )
                    }
                    Row(
                        horizontalArrangement = Arrangement.Center,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.WarningAmber,
                            contentDescription = null,
                            tint = colors.soon,
                            modifier = Modifier
                                .padding(end = 5.dp)
                                .size(14.dp)
                        )
                        Text(
                            text = "Changes saved on this phone, waiting to sync",
                            fontSize = 12.sp,
                            color = colors.soon,
                            textAlign = TextAlign.Center
                        )
                    }
                    Text(
                        text = "Retry",
                        fontSize = 13.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = colors.accent,
                        modifier = Modifier
                            .clip(RoundedCornerShape(8.dp))
                            .clickable(onClick = onRetrySync)
                            .padding(horizontal = 10.dp, vertical = 4.dp)
                    )
                }

                is SyncStatus.Offline -> {
                    Row(
                        horizontalArrangement = Arrangement.Center,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Icon(
                            imageVector = icon,
                            contentDescription = null,
                            tint = colors.muted,
                            modifier = Modifier
                                .padding(end = 6.dp)
                                .size(15.dp)
                        )
                        Text(
                            text = "Synced with “$folderName”",
                            fontSize = 13.sp,
                            color = colors.muted
                        )
                    }
                    Row(
                        horizontalArrangement = Arrangement.Center,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.WarningAmber,
                            contentDescription = null,
                            tint = colors.soon,
                            modifier = Modifier
                                .padding(end = 5.dp)
                                .size(14.dp)
                        )
                        Text(
                            text = "Folder unavailable. Showing saved copy.",
                            fontSize = 12.sp,
                            color = colors.soon,
                            textAlign = TextAlign.Center
                        )
                    }
                    Text(
                        text = "Retry",
                        fontSize = 13.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = colors.accent,
                        modifier = Modifier
                            .clip(RoundedCornerShape(8.dp))
                            .clickable(onClick = onRetrySync)
                            .padding(horizontal = 10.dp, vertical = 4.dp)
                    )
                }

                is SyncStatus.Error -> {
                    Row(
                        horizontalArrangement = Arrangement.Center,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Icon(
                            imageVector = icon,
                            contentDescription = null,
                            tint = colors.muted,
                            modifier = Modifier
                                .padding(end = 6.dp)
                                .size(15.dp)
                        )
                        Text(
                            text = "Synced with “$folderName”",
                            fontSize = 13.sp,
                            color = colors.muted
                        )
                    }
                    Row(
                        horizontalArrangement = Arrangement.Center,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.WarningAmber,
                            contentDescription = null,
                            tint = colors.overdue,
                            modifier = Modifier
                                .padding(end = 5.dp)
                                .size(14.dp)
                        )
                        Text(
                            text = status.message,
                            fontSize = 12.sp,
                            color = colors.overdue,
                            textAlign = TextAlign.Center
                        )
                    }
                    Text(
                        text = if (status.isPermissionRevoked) "Reconnect" else "Retry",
                        fontSize = 13.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = colors.accent,
                        modifier = Modifier
                            .clip(RoundedCornerShape(8.dp))
                            .clickable(onClick = if (status.isPermissionRevoked) onOpenSettings else onRetrySync)
                            .padding(horizontal = 10.dp, vertical = 4.dp)
                    )
                }

                SyncStatus.LocalOnly -> {
                    Text(
                        text = "Stored on this phone",
                        fontSize = 13.sp,
                        color = colors.muted
                    )
                }
            }
        }
    }
}
