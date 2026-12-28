package me.thefeshin.reminders.ui.components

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
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Notes
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.Terminal
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Checklist
import androidx.compose.material.icons.rounded.Repeat
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import me.thefeshin.reminders.core.Reminder
import me.thefeshin.reminders.core.Subtask
import me.thefeshin.reminders.data.SwipeAction
import me.thefeshin.reminders.data.skipsCaption
import me.thefeshin.reminders.model.ReminderFormat
import me.thefeshin.reminders.model.SwipeDemoSpec
import me.thefeshin.reminders.model.isWithin24Hours
import me.thefeshin.reminders.ui.markdown.MarkdownNotesView
import me.thefeshin.reminders.ui.theme.WrTheme
import java.time.Instant
import java.time.ZoneId

@OptIn(ExperimentalFoundationApi::class, ExperimentalLayoutApi::class)
@Composable
fun ReminderRow(
    reminder: Reminder,
    now: Instant,
    isDue: Boolean,
    isExpanded: Boolean,
    isCompleting: Boolean,
    swipeEnabled: Boolean,
    swipeLeftAction: SwipeAction,
    swipeRightAction: SwipeAction,
    swipeDemo: SwipeDemoSpec?,
    onToggleExpand: () -> Unit,
    onComplete: () -> Unit,
    onSwipeComplete: () -> Unit,
    onToggleSubtask: (String, Boolean) -> Unit,
    onEdit: () -> Unit,
    onDelete: () -> Unit,
    modifier: Modifier = Modifier,
    zone: ZoneId = ZoneId.systemDefault()
) {
    val colors = WrTheme.colors
    val context = LocalContext.current
    val view = LocalView.current
    var showContextMenu by remember { mutableStateOf(false) }

    val copyToClipboard: (String) -> Unit = { text ->
        val cm = context.getSystemService(ClipboardManager::class.java)
        cm?.setPrimaryClip(ClipData.newPlainText("Reminders", text))
    }

    val isWithin24h = remember(reminder, now) { reminder.isWithin24Hours(now) }
    val urgencyColor = when {
        isDue -> colors.overdue
        isWithin24h -> colors.soon
        else -> colors.muted
    }
    val ringStrokeColor = when {
        isCompleting -> colors.success
        isDue -> colors.overdue
        isWithin24h -> colors.soon
        else -> colors.muted.copy(alpha = 0.45f)
    }

    val leftRowAction = SwipeRowAction.forReminder(
        action = swipeLeftAction,
        colors = colors,
        onMarkDone = onSwipeComplete,
        onDelete = onDelete,
        onEdit = onEdit
    )
    val rightRowAction = SwipeRowAction.forReminder(
        action = swipeRightAction,
        colors = colors,
        onMarkDone = onSwipeComplete,
        onDelete = onDelete,
        onEdit = onEdit
    )

    Box(modifier = modifier) {
        SwipeableRow(
            isEnabled = swipeEnabled && !isCompleting,
            isExpanded = isExpanded,
            leftAction = leftRowAction,
            rightAction = rightRowAction,
            resetKey = reminder.dueRaw,
            demoSpec = swipeDemo,
            header = {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.Top,
                    horizontalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    // Completion ring aligned with first line of title (generous 40dp touch box)
                    Box(
                        modifier = Modifier
                            .size(34.dp)
                            .clip(CircleShape)
                            .clickable(
                                enabled = !isCompleting,
                                role = Role.Button,
                                onClickLabel = "Mark Done"
                            ) {
                                val hapticCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                                    HapticFeedbackConstants.CONFIRM
                                } else {
                                    HapticFeedbackConstants.VIRTUAL_KEY
                                }
                                view.performHapticFeedback(hapticCode)
                                onComplete()
                            }
                            .semantics { contentDescription = "Mark Done" },
                        contentAlignment = Alignment.TopCenter
                    ) {
                        Box(
                            modifier = Modifier
                                .padding(top = 1.dp)
                                .size(24.dp)
                                .clip(CircleShape)
                                .background(
                                    when {
                                        isCompleting -> colors.success
                                        isDue -> colors.overdue.copy(alpha = 0.12f)
                                        else -> Color.Transparent
                                    }
                                )
                                .border(1.5.dp, ringStrokeColor, CircleShape),
                            contentAlignment = Alignment.Center
                        ) {
                            if (isCompleting) {
                                Icon(
                                    imageVector = Icons.Rounded.Check,
                                    contentDescription = null,
                                    tint = colors.onAccent,
                                    modifier = Modifier.size(14.dp)
                                )
                            }
                        }
                    }

                    Row(
                        modifier = Modifier
                            .weight(1f)
                            .combinedClickable(
                                onClick = onToggleExpand,
                                onLongClick = { showContextMenu = true }
                            ),
                        verticalAlignment = Alignment.Top,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Column(
                            modifier = Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(4.dp)
                        ) {
                            Text(
                                text = reminder.title,
                                fontSize = 16.sp,
                                lineHeight = 22.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = if (isCompleting) colors.muted else colors.ink,
                                textDecoration = if (isCompleting) TextDecoration.LineThrough else null,
                                maxLines = if (isExpanded) Int.MAX_VALUE else 2,
                                overflow = TextOverflow.Ellipsis
                            )

                            FlowRow(
                                modifier = Modifier.alpha(if (isCompleting) 0.55f else 1f),
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                                verticalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                // Schedule time label
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                                ) {
                                    Box(
                                        modifier = Modifier
                                            .size(6.dp)
                                            .clip(CircleShape)
                                            .background(urgencyColor)
                                    )
                                    Text(
                                        text = ReminderFormat.schedule(reminder, now = now, zone = zone),
                                        fontSize = 14.sp,
                                        lineHeight = 18.sp,
                                        style = TextStyle(fontFeatureSettings = "tnum"),
                                        color = urgencyColor,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                }

                                // Repeat indicator
                                reminder.repeatRule?.let { rule ->
                                    val skips = rule.skipsCaption()
                                    val repeatText = if (skips != null) "${rule.shortLabel} · $skips" else rule.shortLabel
                                    Row(
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(3.dp)
                                    ) {
                                        Icon(
                                            imageVector = Icons.Rounded.Repeat,
                                            contentDescription = null,
                                            tint = colors.muted,
                                            modifier = Modifier.size(13.dp)
                                        )
                                        Text(
                                            text = repeatText,
                                            fontSize = 12.sp,
                                            lineHeight = 16.sp,
                                            color = colors.muted,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis
                                        )
                                    }
                                }

                                // Subtask progress chip
                                if (reminder.subtasks.isNotEmpty()) {
                                    val doneCount = reminder.subtasks.count { it.done }
                                    val totalCount = reminder.subtasks.size
                                    val allDone = doneCount == totalCount
                                    val chipColor = if (allDone) colors.accent else colors.muted
                                    Row(
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(3.dp)
                                    ) {
                                        Icon(
                                            imageVector = Icons.Rounded.Checklist,
                                            contentDescription = null,
                                            tint = chipColor,
                                            modifier = Modifier.size(13.dp)
                                        )
                                        Text(
                                            text = "$doneCount/$totalCount",
                                            fontSize = 12.sp,
                                            lineHeight = 16.sp,
                                            fontWeight = if (allDone) FontWeight.SemiBold else FontWeight.Normal,
                                            style = TextStyle(fontFeatureSettings = "tnum"),
                                            color = chipColor
                                        )
                                    }
                                }
                            }
                        }

                        if (reminder.notes.isNotEmpty()) {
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
                        if (reminder.hasDetails) {
                            HorizontalDivider(
                                modifier = Modifier.padding(vertical = 12.dp),
                                thickness = 1.dp,
                                color = colors.hairline
                            )

                            if (reminder.subtasks.isNotEmpty()) {
                                SubtasksChecklist(
                                    subtasks = reminder.subtasks,
                                    onToggle = { id, done ->
                                        view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
                                        onToggleSubtask(id, done)
                                    }
                                )
                            }

                            if (reminder.subtasks.isNotEmpty() && reminder.notes.isNotEmpty()) {
                                HorizontalDivider(
                                    modifier = Modifier.padding(vertical = 10.dp),
                                    thickness = 1.dp,
                                    color = colors.hairline.copy(alpha = 0.75f)
                                )
                            }

                            if (reminder.notes.isNotEmpty()) {
                                MarkdownNotesView(
                                    notes = reminder.notes,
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
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            ActionPillButton(
                                label = "Edit",
                                icon = Icons.Outlined.Edit,
                                tint = colors.ink,
                                onClick = onEdit
                            )
                            ActionPillButton(
                                label = "Delete",
                                icon = Icons.Outlined.Delete,
                                tint = colors.overdue,
                                onClick = onDelete
                            )
                        }
                    }
                }
            }
        )

        DropdownMenu(
            expanded = showContextMenu,
            onDismissRequest = { showContextMenu = false },
            containerColor = colors.card
        ) {
            DropdownMenuItem(
                text = { Text("Edit…", color = colors.ink) },
                leadingIcon = { Icon(Icons.Outlined.Edit, null, tint = colors.ink) },
                onClick = {
                    showContextMenu = false
                    onEdit()
                }
            )
            DropdownMenuItem(
                text = { Text("Mark Done", color = colors.ink) },
                leadingIcon = { Icon(Icons.Outlined.CheckCircle, null, tint = colors.success) },
                enabled = !isCompleting,
                onClick = {
                    showContextMenu = false
                    onComplete()
                }
            )
            DropdownMenuItem(
                text = { Text("Copy Title", color = colors.ink) },
                leadingIcon = { Icon(Icons.Outlined.ContentCopy, null, tint = colors.muted) },
                onClick = {
                    showContextMenu = false
                    copyToClipboard(reminder.title)
                }
            )
            val commands = remember(reminder.notes) { reminder.codeCommands }
            commands.forEachIndexed { index, cmd ->
                DropdownMenuItem(
                    text = {
                        Text(
                            if (commands.size == 1) "Copy Command" else "Copy Command ${index + 1}",
                            color = colors.ink
                        )
                    },
                    leadingIcon = { Icon(Icons.Outlined.Terminal, null, tint = colors.muted) },
                    onClick = {
                        showContextMenu = false
                        copyToClipboard(cmd)
                    }
                )
            }
            HorizontalDivider(color = colors.hairline)
            DropdownMenuItem(
                text = { Text("Delete", color = colors.overdue) },
                leadingIcon = { Icon(Icons.Outlined.Delete, null, tint = colors.overdue) },
                onClick = {
                    showContextMenu = false
                    onDelete()
                }
            )
        }
    }
}

@Composable
private fun SubtasksChecklist(
    subtasks: List<Subtask>,
    onToggle: (String, Boolean) -> Unit
) {
    val colors = WrTheme.colors
    Column(modifier = Modifier.fillMaxWidth()) {
        subtasks.forEach { subtask ->
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(min = 44.dp)
                    .clickable(role = Role.Checkbox) {
                        onToggle(subtask.id, !subtask.done)
                    }
                    .padding(vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                Box(
                    modifier = Modifier
                        .size(20.dp)
                        .clip(CircleShape)
                        .background(if (subtask.done) colors.accent else Color.Transparent)
                        .border(
                            1.5.dp,
                            if (subtask.done) colors.accent else colors.muted.copy(alpha = 0.55f),
                            CircleShape
                        ),
                    contentAlignment = Alignment.Center
                ) {
                    if (subtask.done) {
                        Icon(
                            imageVector = Icons.Rounded.Check,
                            contentDescription = null,
                            tint = colors.onAccent,
                            modifier = Modifier.size(12.dp)
                        )
                    }
                }
                Text(
                    text = subtask.title,
                    fontSize = 14.sp,
                    lineHeight = 20.sp,
                    color = if (subtask.done) colors.muted else colors.ink,
                    textDecoration = if (subtask.done) TextDecoration.LineThrough else null,
                    modifier = Modifier.weight(1f)
                )
            }
        }
    }
}

@Composable
internal fun ActionPillButton(
    label: String,
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    tint: Color,
    onClick: () -> Unit
) {
    val colors = WrTheme.colors
    Row(
        modifier = Modifier
            .height(34.dp)
            .clip(CircleShape)
            .background(colors.raised)
            .clickable(role = Role.Button, onClick = onClick)
            .padding(horizontal = 13.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        Icon(
            imageVector = icon,
            contentDescription = null,
            tint = tint,
            modifier = Modifier.size(15.dp)
        )
        Text(
            text = label,
            fontSize = 13.sp,
            fontWeight = FontWeight.SemiBold,
            color = tint
        )
    }
}
