package me.thefeshin.reminders.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.outlined.Block
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.NotificationsActive
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.UnfoldMore
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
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
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalLocale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import me.thefeshin.reminders.BuildConfig
import me.thefeshin.reminders.data.AppAppearance
import me.thefeshin.reminders.data.AppSettings
import me.thefeshin.reminders.data.SwipeAction
import me.thefeshin.reminders.data.WeekendLocaleHelper
import me.thefeshin.reminders.ui.theme.WrCard
import me.thefeshin.reminders.ui.theme.WrExtendedColors
import me.thefeshin.reminders.ui.theme.WrTheme

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettingsScreen(
    settings: AppSettings,
    completedCount: Int,
    onBack: () -> Unit,
    onSelectAppearance: (AppAppearance) -> Unit,
    onToggleWeekendDay: (Int) -> Unit,
    onSetSwipeEnabled: (Boolean) -> Unit,
    onSetSwipeLeftAction: (SwipeAction) -> Unit,
    onSetSwipeRightAction: (SwipeAction) -> Unit,
    onSetKeepCompleted: (Boolean) -> Unit,
    onClearCompleted: () -> Unit,
    modifier: Modifier = Modifier
) {
    val colors = WrTheme.colors
    var showClearConfirm by remember { mutableStateOf(false) }

    Scaffold(
        modifier = modifier.fillMaxSize(),
        containerColor = colors.canvas,
        topBar = {
            TopAppBar(
                title = {
                    Text(
                        text = "Settings",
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
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = colors.canvas,
                    scrolledContainerColor = colors.canvas
                )
            )
        }
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(20.dp)
        ) {
            // APPEARANCE
            SettingsSection(title = "APPEARANCE") {
                WrCard(modifier = Modifier.fillMaxWidth()) {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 18.dp, vertical = 16.dp)
                    ) {
                        SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
                            AppAppearance.entries.forEachIndexed { index, option ->
                                SegmentedButton(
                                    selected = settings.appearance == option,
                                    onClick = { onSelectAppearance(option) },
                                    shape = SegmentedButtonDefaults.itemShape(
                                        index = index,
                                        count = AppAppearance.entries.size
                                    ),
                                    colors = SegmentedButtonDefaults.colors(
                                        activeContainerColor = colors.accent,
                                        activeContentColor = colors.onAccent,
                                        inactiveContainerColor = colors.raised,
                                        inactiveContentColor = colors.ink,
                                        activeBorderColor = colors.accent,
                                        inactiveBorderColor = colors.hairline
                                    ),
                                    icon = {}
                                ) {
                                    Text(
                                        text = option.label,
                                        fontSize = 14.sp,
                                        fontWeight = FontWeight.Medium
                                    )
                                }
                            }
                        }
                    }
                }
            }

            // WEEKEND
            SettingsSection(
                title = "WEEKEND",
                footer = "Weekdays repeats skip these days. Each reminder keeps the weekend it was created with."
            ) {
                val locale = LocalLocale.current.platformLocale
                val orderedDays = remember(locale) { WeekendLocaleHelper.orderedWeekdays(locale) }
                val selectedSet = settings.weekendDays.toSet()
                val atMax = selectedSet.size >= 6

                WrCard(modifier = Modifier.fillMaxWidth()) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 12.dp, vertical = 12.dp),
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        orderedDays.forEach { isoDay ->
                            val isSelected = isoDay in selectedSet
                            val isDisabled = atMax && !isSelected
                            val symbol = remember(isoDay, locale) {
                                WeekendLocaleHelper.shortSymbol(isoDay, locale)
                            }
                            Box(
                                modifier = Modifier
                                    .weight(1f)
                                    .heightIn(min = 40.dp)
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(if (isSelected) colors.accent else colors.raised)
                                    .alpha(if (isDisabled) 0.35f else 1f)
                                    .clickable(
                                        enabled = !isDisabled,
                                        role = Role.Checkbox
                                    ) {
                                        onToggleWeekendDay(isoDay)
                                    },
                                contentAlignment = Alignment.Center
                            ) {
                                Text(
                                    text = symbol,
                                    fontSize = 12.sp,
                                    fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Medium,
                                    color = if (isSelected) colors.onAccent else colors.ink,
                                    maxLines = 1,
                                    overflow = TextOverflow.Clip
                                )
                            }
                        }
                    }
                }
            }

            // SWIPE ACTIONS
            SettingsSection(
                title = "SWIPE ACTIONS",
                footer = "Swipe a reminder to act on it. A full swipe runs the action."
            ) {
                WrCard(modifier = Modifier.fillMaxWidth()) {
                    Column(modifier = Modifier.fillMaxWidth()) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 18.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text(
                                text = "Swipe on reminders",
                                fontSize = 16.sp,
                                fontWeight = FontWeight.Medium,
                                color = colors.ink,
                                modifier = Modifier.weight(1f)
                            )
                            Switch(
                                checked = settings.swipeEnabled,
                                onCheckedChange = onSetSwipeEnabled,
                                colors = SwitchDefaults.colors(
                                    checkedThumbColor = colors.onAccent,
                                    checkedTrackColor = colors.accent,
                                    uncheckedThumbColor = colors.muted,
                                    uncheckedTrackColor = colors.raised,
                                    uncheckedBorderColor = colors.hairline
                                )
                            )
                        }

                        HorizontalDivider(
                            modifier = Modifier.padding(start = 18.dp),
                            thickness = 1.dp,
                            color = colors.hairline
                        )

                        SwipeActionPickerRow(
                            title = "Swipe left",
                            selected = settings.swipeLeftAction,
                            enabled = settings.swipeEnabled,
                            onSelect = onSetSwipeLeftAction
                        )

                        HorizontalDivider(
                            modifier = Modifier.padding(start = 18.dp),
                            thickness = 1.dp,
                            color = colors.hairline
                        )

                        SwipeActionPickerRow(
                            title = "Swipe right",
                            selected = settings.swipeRightAction,
                            enabled = settings.swipeEnabled,
                            onSelect = onSetSwipeRightAction
                        )
                    }
                }
            }

            // COMPLETED
            SettingsSection(
                title = "COMPLETED",
                footer = "Done reminders move to a Completed list instead of being deleted."
            ) {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    WrCard(modifier = Modifier.fillMaxWidth()) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 18.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text(
                                text = "Keep completed reminders",
                                fontSize = 16.sp,
                                fontWeight = FontWeight.Medium,
                                color = colors.ink,
                                modifier = Modifier.weight(1f)
                            )
                            Switch(
                                checked = settings.keepCompleted,
                                onCheckedChange = onSetKeepCompleted,
                                colors = SwitchDefaults.colors(
                                    checkedThumbColor = colors.onAccent,
                                    checkedTrackColor = colors.accent,
                                    uncheckedThumbColor = colors.muted,
                                    uncheckedTrackColor = colors.raised,
                                    uncheckedBorderColor = colors.hairline
                                )
                            )
                        }
                    }

                    if (completedCount > 0) {
                        WrCard(modifier = Modifier.fillMaxWidth()) {
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .heightIn(min = 52.dp)
                                    .clickable { showClearConfirm = true }
                                    .padding(horizontal = 18.dp, vertical = 12.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp)
                            ) {
                                Icon(
                                    imageVector = Icons.Outlined.Delete,
                                    contentDescription = null,
                                    tint = colors.overdue,
                                    modifier = Modifier.size(19.dp)
                                )
                                Text(
                                    text = "Clear Completed…",
                                    fontSize = 16.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = colors.overdue,
                                    modifier = Modifier.weight(1f)
                                )
                                Box(
                                    modifier = Modifier
                                        .clip(CircleShape)
                                        .background(colors.raised)
                                        .padding(horizontal = 10.dp, vertical = 4.dp)
                                ) {
                                    Text(
                                        text = "$completedCount",
                                        fontSize = 13.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        style = TextStyle(fontFeatureSettings = "tnum"),
                                        color = colors.muted
                                    )
                                }
                            }
                        }
                    }
                }
            }

            // ALERTS (Phase 1c placeholder)
            SettingsSection(title = "ALERTS") {
                WrCard(modifier = Modifier.fillMaxWidth()) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 18.dp, vertical = 16.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(14.dp)
                    ) {
                        Box(
                            modifier = Modifier
                                .size(38.dp)
                                .clip(CircleShape)
                                .background(colors.raised),
                            contentAlignment = Alignment.Center
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.NotificationsActive,
                                contentDescription = null,
                                tint = colors.accent,
                                modifier = Modifier.size(20.dp)
                            )
                        }
                        Column(
                            modifier = Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(3.dp)
                        ) {
                            Text(
                                text = "Alerts arrive in the next update",
                                fontSize = 15.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = colors.ink
                            )
                            Text(
                                text = "Notification styles, custom tones, and exact alarms are coming soon.",
                                fontSize = 13.sp,
                                lineHeight = 18.sp,
                                color = colors.muted
                            )
                        }
                    }
                }
            }

            // ABOUT
            SettingsSection(title = "ABOUT") {
                WrCard(modifier = Modifier.fillMaxWidth()) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(min = 50.dp)
                            .padding(horizontal = 18.dp, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            text = "Version",
                            fontSize = 16.sp,
                            color = colors.ink,
                            modifier = Modifier.weight(1f)
                        )
                        Text(
                            text = "${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})",
                            fontSize = 15.sp,
                            style = TextStyle(fontFeatureSettings = "tnum"),
                            color = colors.muted
                        )
                    }
                }
            }

            Spacer(modifier = Modifier.height(16.dp))
        }
    }

    if (showClearConfirm) {
        val title = if (completedCount == 1) {
            "Clear 1 completed reminder?"
        } else {
            "Clear $completedCount completed reminders?"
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

@Composable
private fun SettingsSection(
    title: String,
    footer: String? = null,
    content: @Composable () -> Unit
) {
    val colors = WrTheme.colors
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(
            text = title,
            fontSize = 11.sp,
            fontWeight = FontWeight.SemiBold,
            letterSpacing = 1.6.sp,
            color = colors.muted,
            modifier = Modifier.padding(horizontal = 8.dp)
        )
        content()
        if (!footer.isNullOrEmpty()) {
            Text(
                text = footer,
                fontSize = 12.sp,
                lineHeight = 17.sp,
                color = colors.muted,
                modifier = Modifier.padding(horizontal = 8.dp)
            )
        }
    }
}

@Composable
private fun SwipeActionPickerRow(
    title: String,
    selected: SwipeAction,
    enabled: Boolean,
    onSelect: (SwipeAction) -> Unit
) {
    val colors = WrTheme.colors
    var expanded by remember { mutableStateOf(false) }

    Box(modifier = Modifier.fillMaxWidth()) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(min = 50.dp)
                .alpha(if (enabled) 1f else 0.45f)
                .clickable(enabled = enabled) { expanded = true }
                .padding(horizontal = 18.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = title,
                fontSize = 16.sp,
                color = colors.ink,
                modifier = Modifier.weight(1f)
            )

            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                Icon(
                    imageVector = swipeActionIcon(selected),
                    contentDescription = null,
                    tint = swipeActionColor(selected, colors),
                    modifier = Modifier.size(17.dp)
                )
                Text(
                    text = selected.label,
                    fontSize = 15.sp,
                    color = colors.muted
                )
                Icon(
                    imageVector = Icons.Rounded.UnfoldMore,
                    contentDescription = null,
                    tint = colors.muted,
                    modifier = Modifier.size(16.dp)
                )
            }
        }

        DropdownMenu(
            expanded = expanded,
            onDismissRequest = { expanded = false },
            containerColor = colors.card
        ) {
            SwipeAction.entries.forEach { action ->
                DropdownMenuItem(
                    text = { Text(action.label, color = colors.ink) },
                    leadingIcon = {
                        Icon(
                            imageVector = swipeActionIcon(action),
                            contentDescription = null,
                            tint = swipeActionColor(action, colors),
                            modifier = Modifier.size(18.dp)
                        )
                    },
                    trailingIcon = if (action == selected) {
                        {
                            Icon(
                                imageVector = Icons.Rounded.Check,
                                contentDescription = null,
                                tint = colors.accent,
                                modifier = Modifier.size(18.dp)
                            )
                        }
                    } else null,
                    onClick = {
                        expanded = false
                        onSelect(action)
                    }
                )
            }
        }
    }
}

private fun swipeActionIcon(action: SwipeAction): ImageVector = when (action) {
    SwipeAction.MARK_DONE -> Icons.Rounded.Check
    SwipeAction.DELETE -> Icons.Outlined.Delete
    SwipeAction.EDIT -> Icons.Outlined.Edit
    SwipeAction.NONE -> Icons.Outlined.Block
}

private fun swipeActionColor(action: SwipeAction, colors: WrExtendedColors): Color = when (action) {
    SwipeAction.MARK_DONE -> colors.success
    SwipeAction.DELETE -> colors.overdue
    SwipeAction.EDIT -> colors.accent
    SwipeAction.NONE -> colors.muted
}
