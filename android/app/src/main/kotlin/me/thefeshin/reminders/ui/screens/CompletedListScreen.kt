package me.thefeshin.reminders.ui.screens

import android.content.ClipData
import android.content.ClipboardManager
import android.os.Build
import android.view.HapticFeedbackConstants
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.Notes
import androidx.compose.material.icons.automirrored.rounded.Undo
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Checklist
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import me.thefeshin.reminders.core.CompletedEntry
import me.thefeshin.reminders.model.CompletedDayGroup
import me.thefeshin.reminders.model.ReminderFormat
import me.thefeshin.reminders.ui.components.ActionPillButton
import me.thefeshin.reminders.ui.components.SwipeRowAction
import me.thefeshin.reminders.ui.components.SwipeableRow
import me.thefeshin.reminders.ui.markdown.MarkdownNotesView
import me.thefeshin.reminders.ui.theme.WrTheme
import java.time.Instant
import java.time.ZoneId

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CompletedListScreen(
    entries: List<CompletedEntry>,
    now: Instant,
    isRefreshing: Boolean,
    swipeEnabled: Boolean,
    snackbarHostState: SnackbarHostState,
    onBack: () -> Unit,
    onRefresh: () -> Unit,
    onRestore: (CompletedEntry) -> Unit,
    onDeletePermanently: (CompletedEntry) -> Unit,
    onClearCompleted: () -> Unit,
    modifier: Modifier = Modifier,
    zone: ZoneId = ZoneId.systemDefault()
) {
    val colors = WrTheme.colors
    var expandedLines by remember { mutableStateOf<Set<String>>(emptySet()) }
    var showClearConfirm by remember { mutableStateOf(false) }

    val groups = remember(entries, now, zone) {
        CompletedDayGroup.group(entries, now = now, zone = zone)
    }

    Scaffold(
        modifier = modifier.fillMaxSize(),
        containerColor = colors.canvas,
        topBar = {
            TopAppBar(
                title = {
                    Text(
                        text = "Completed",
                        fontSize = 18.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = colors.ink
                    )
                },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(
                            imageVector = Icons.AutoMirrored.Rounded.ArrowBack,
                            contentDescription = "Back",
                            tint = colors.ink
                        )
                    }
                },
                actions = {
                    if (entries.isNotEmpty()) {
                        TextButton(onClick = { showClearConfirm = true }) {
                            Text(
                                text = "Clear",
                                color = colors.overdue,
                                fontWeight = FontWeight.SemiBold
                            )
                        }
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = colors.canvas,
                    scrolledContainerColor = colors.canvas
                )
            )
        },
        snackbarHost = {
            SnackbarHost(hostState = snackbarHostState)
        }
    ) { innerPadding ->
        if (entries.isEmpty()) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(innerPadding)
                    .padding(horizontal = 32.dp),
                contentAlignment = Alignment.Center
            ) {
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    Icon(
                        imageVector = Icons.Outlined.CheckCircle,
                        contentDescription = null,
                        tint = colors.muted,
                        modifier = Modifier.size(44.dp)
                    )
                    Spacer(modifier = Modifier.height(14.dp))
                    Text(
                        text = "No completed reminders",
                        fontSize = 18.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = colors.ink
                    )
                    Spacer(modifier = Modifier.height(6.dp))
                    Text(
                        text = "Reminders you mark done will appear here.",
                        fontSize = 14.sp,
                        color = colors.muted,
                        textAlign = TextAlign.Center
                    )
                }
            }
        } else {
            PullToRefreshBox(
                isRefreshing = isRefreshing,
                onRefresh = onRefresh,
                modifier = Modifier
                    .fillMaxSize()
                    .padding(top = innerPadding.calculateTopPadding())
            ) {
                LazyColumn(
                    modifier = Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(bottom = innerPadding.calculateBottomPadding() + 48.dp)
                ) {
                    groups.forEachIndexed { groupIdx, group ->
                        item(key = "group-${group.id}") {
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(
                                        start = 24.dp,
                                        end = 24.dp,
                                        top = if (groupIdx == 0) 14.dp else 24.dp,
                                        bottom = 6.dp
                                    ),
                                verticalAlignment = Alignment.Bottom
                            ) {
                                Text(
                                    text = group.title,
                                    fontFamily = FontFamily.Serif,
                                    fontWeight = FontWeight.SemiBold,
                                    fontSize = 20.sp,
                                    color = colors.ink,
                                    modifier = Modifier.weight(1f)
                                )
                                Text(
                                    text = "${group.entries.size}",
                                    fontSize = 13.sp,
                                    style = TextStyle(fontFeatureSettings = "tnum"),
                                    color = colors.muted
                                )
                            }
                        }

                        items(
                            items = group.entries,
                            key = { it.line }
                        ) { entry ->
                            CompletedEntryRow(
                                entry = entry,
                                now = now,
                                isExpanded = entry.line in expandedLines,
                                swipeEnabled = swipeEnabled,
                                onToggleExpand = {
                                    expandedLines = if (entry.line in expandedLines) {
                                        expandedLines - entry.line
                                    } else {
                                        expandedLines + entry.line
                                    }
                                },
                                onRestore = {
                                    expandedLines = expandedLines - entry.line
                                    onRestore(entry)
                                },
                                onDeletePermanently = {
                                    expandedLines = expandedLines - entry.line
                                    onDeletePermanently(entry)
                                },
                                modifier = Modifier.padding(vertical = 2.dp),
                                zone = zone
                            )
                        }
                    }
                }
            }
        }
    }

    if (showClearConfirm) {
        val count = entries.size
        val title = if (count == 1) {
            "Clear 1 completed reminder?"
        } else {
            "Clear $count completed reminders?"
        }
        AlertDialog(
            onDismissRequest = { showClearConfirm = false },
            containerColor = colors.card,
            title = { Text(title, color = colors.ink, fontWeight = FontWeight.SemiBold) },
            text = {
                Text(
                    text = "This permanently deletes all completed reminders. A backup is saved on this phone.",
                    color = colors.muted
                )
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        showClearConfirm = false
                        onClearCompleted()
                    }
                ) {
                    Text("Clear Completed", color = colors.overdue, fontWeight = FontWeight.SemiBold)
                }
            },
            dismissButton = {
                TextButton(onClick = { showClearConfirm = false }) {
                    Text("Cancel", color = colors.muted)
                }
            }
        )
    }
}

@OptIn(ExperimentalFoundationApi::class, ExperimentalLayoutApi::class)
@Composable
private fun CompletedEntryRow(
    entry: CompletedEntry,
    now: Instant,
    isExpanded: Boolean,
    swipeEnabled: Boolean,
    onToggleExpand: () -> Unit,
    onRestore: () -> Unit,
    onDeletePermanently: () -> Unit,
    modifier: Modifier = Modifier,
    zone: ZoneId = ZoneId.systemDefault()
) {
    val colors = WrTheme.colors
    val context = LocalContext.current
    val view = LocalView.current
    var showMenu by remember { mutableStateOf(false) }

    val copyToClipboard: (String) -> Unit = { text ->
        val cm = context.getSystemService(ClipboardManager::class.java)
        cm?.setPrimaryClip(ClipData.newPlainText("Reminders", text))
    }

    val triggerRestore = {
        val hapticCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            HapticFeedbackConstants.CONFIRM
        } else {
            HapticFeedbackConstants.VIRTUAL_KEY
        }
        view.performHapticFeedback(hapticCode)
        onRestore()
    }

    val hasSubtasks = entry.subtasks.isNotEmpty()
    val hasDetails = entry.notes.isNotEmpty() || hasSubtasks

    Box(modifier = modifier) {
        SwipeableRow(
            isEnabled = swipeEnabled,
            isExpanded = isExpanded,
            leftAction = SwipeRowAction.deletePermanently(colors, onDeletePermanently),
            rightAction = SwipeRowAction.restore(colors, triggerRestore),
            resetKey = entry.line,
            header = {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.Top,
                    horizontalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    Box(
                        modifier = Modifier
                            .size(34.dp)
                            .clip(CircleShape)
                            .clickable(role = Role.Button, onClick = triggerRestore)
                            .semantics { contentDescription = "Restore ${entry.title}" },
                        contentAlignment = Alignment.TopCenter
                    ) {
                        Box(
                            modifier = Modifier
                                .padding(top = 1.dp)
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
                    }

                    Row(
                        modifier = Modifier
                            .weight(1f)
                            .combinedClickable(
                                onClick = onToggleExpand,
                                onLongClick = { showMenu = true }
                            ),
                        verticalAlignment = Alignment.Top,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Column(
                            modifier = Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(4.dp)
                        ) {
                            Text(
                                text = entry.title,
                                fontSize = 16.sp,
                                lineHeight = 22.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = colors.muted,
                                textDecoration = TextDecoration.LineThrough,
                                maxLines = if (isExpanded) Int.MAX_VALUE else 2,
                                overflow = TextOverflow.Ellipsis
                            )

                            FlowRow(
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                                verticalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                Text(
                                    text = ReminderFormat.completedCaption(entry, relativeTo = now, zone = zone),
                                    fontSize = 13.sp,
                                    lineHeight = 17.sp,
                                    style = TextStyle(fontFeatureSettings = "tnum"),
                                    color = colors.muted
                                )

                                if (hasSubtasks) {
                                    val doneCount = entry.subtasks.count { it.done }
                                    Row(
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(3.dp)
                                    ) {
                                        Icon(
                                            imageVector = Icons.Rounded.Checklist,
                                            contentDescription = null,
                                            tint = colors.muted,
                                            modifier = Modifier.size(13.dp)
                                        )
                                        Text(
                                            text = "$doneCount/${entry.subtasks.size}",
                                            fontSize = 12.sp,
                                            style = TextStyle(fontFeatureSettings = "tnum"),
                                            color = colors.muted
                                        )
                                    }
                                }
                            }
                        }

                        if (entry.notes.isNotEmpty()) {
                            Icon(
                                imageVector = Icons.AutoMirrored.Rounded.Notes,
                                contentDescription = null,
                                tint = colors.muted,
                                modifier = Modifier
                                    .padding(top = 3.dp)
                                    .size(16.dp)
                            )
                        }
                    }
                }
            },
            expandedContent = {
                AnimatedVisibility(
                    visible = isExpanded,
                    enter = fadeIn() + expandVertically(),
                    exit = fadeOut() + shrinkVertically()
                ) {
                    Column(modifier = Modifier.fillMaxWidth()) {
                        if (hasDetails) {
                            HorizontalDivider(
                                modifier = Modifier.padding(vertical = 12.dp),
                                thickness = 1.dp,
                                color = colors.hairline
                            )

                            if (hasSubtasks) {
                                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                    entry.subtasks.forEach { subtask ->
                                        Row(
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(10.dp)
                                        ) {
                                            Box(
                                                modifier = Modifier
                                                    .size(18.dp)
                                                    .clip(CircleShape)
                                                    .background(
                                                        if (subtask.done) colors.success.copy(alpha = 0.75f)
                                                        else Color.Transparent
                                                    )
                                                    .border(
                                                        1.5.dp,
                                                        if (subtask.done) colors.success.copy(alpha = 0.75f)
                                                        else colors.muted.copy(alpha = 0.45f),
                                                        CircleShape
                                                    ),
                                                contentAlignment = Alignment.Center
                                            ) {
                                                if (subtask.done) {
                                                    Icon(
                                                        imageVector = Icons.Rounded.Check,
                                                        contentDescription = null,
                                                        tint = colors.onAccent,
                                                        modifier = Modifier.size(11.dp)
                                                    )
                                                }
                                            }
                                            Text(
                                                text = subtask.title,
                                                fontSize = 14.sp,
                                                color = colors.muted,
                                                textDecoration = if (subtask.done) TextDecoration.LineThrough else null
                                            )
                                        }
                                    }
                                }
                            }

                            if (hasSubtasks && entry.notes.isNotEmpty()) {
                                HorizontalDivider(
                                    modifier = Modifier.padding(vertical = 10.dp),
                                    thickness = 1.dp,
                                    color = colors.hairline.copy(alpha = 0.75f)
                                )
                            }

                            if (entry.notes.isNotEmpty()) {
                                MarkdownNotesView(
                                    notes = entry.notes,
                                    onCopy = copyToClipboard
                                )
                            }
                        }

                        HorizontalDivider(
                            modifier = Modifier.padding(top = 12.dp, bottom = 10.dp),
                            thickness = 1.dp,
                            color = colors.hairline
                        )

                        Row(
                            horizontalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            ActionPillButton(
                                label = "Restore",
                                icon = Icons.AutoMirrored.Rounded.Undo,
                                tint = colors.ink,
                                onClick = triggerRestore
                            )
                            ActionPillButton(
                                label = "Delete",
                                icon = Icons.Outlined.Delete,
                                tint = colors.overdue,
                                onClick = onDeletePermanently
                            )
                        }
                    }
                }
            }
        )

        DropdownMenu(
            expanded = showMenu,
            onDismissRequest = { showMenu = false },
            containerColor = colors.card
        ) {
            DropdownMenuItem(
                text = { Text("Restore", color = colors.ink) },
                leadingIcon = { Icon(Icons.AutoMirrored.Rounded.Undo, null, tint = colors.accent) },
                onClick = {
                    showMenu = false
                    triggerRestore()
                }
            )
            DropdownMenuItem(
                text = { Text("Copy Title", color = colors.ink) },
                leadingIcon = { Icon(Icons.Outlined.ContentCopy, null, tint = colors.muted) },
                onClick = {
                    showMenu = false
                    copyToClipboard(entry.title)
                }
            )
            HorizontalDivider(color = colors.hairline)
            DropdownMenuItem(
                text = { Text("Delete Permanently", color = colors.overdue) },
                leadingIcon = { Icon(Icons.Outlined.Delete, null, tint = colors.overdue) },
                onClick = {
                    showMenu = false
                    onDeletePermanently()
                }
            )
        }
    }
}
