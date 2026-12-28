package me.thefeshin.reminders.ui.screens

import android.content.ClipData
import android.content.ClipboardManager
import android.os.Build
import android.view.HapticFeedbackConstants
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.FormatListBulleted
import androidx.compose.material.icons.outlined.CalendarToday
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Schedule
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.ArrowDownward
import androidx.compose.material.icons.rounded.ArrowUpward
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Checklist
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Code
import androidx.compose.material.icons.rounded.DataObject
import androidx.compose.material.icons.rounded.FormatBold
import androidx.compose.material.icons.rounded.FormatItalic
import androidx.compose.material.icons.rounded.FormatListNumbered
import androidx.compose.material.icons.rounded.FormatQuote
import androidx.compose.material.icons.rounded.FormatStrikethrough
import androidx.compose.material.icons.rounded.Link
import androidx.compose.material.icons.rounded.Remove
import androidx.compose.material.icons.rounded.RemoveCircle
import androidx.compose.material.icons.rounded.UnfoldMore
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DatePicker
import androidx.compose.material3.DatePickerDialog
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
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TimePicker
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.rememberDatePickerState
import androidx.compose.material3.rememberTimePickerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import me.thefeshin.reminders.core.MarkdownEditAction
import me.thefeshin.reminders.core.MarkdownEditing
import me.thefeshin.reminders.core.Reminder
import me.thefeshin.reminders.core.ReminderLine
import me.thefeshin.reminders.core.RepeatRule
import me.thefeshin.reminders.core.RepeatUnit
import me.thefeshin.reminders.core.Subtask
import me.thefeshin.reminders.data.skipsCaption
import me.thefeshin.reminders.model.ReminderFormat
import me.thefeshin.reminders.ui.ComposerMode
import me.thefeshin.reminders.ui.ReminderDraftInput
import me.thefeshin.reminders.ui.ReminderDueInput
import me.thefeshin.reminders.ui.markdown.MarkdownNotesView
import me.thefeshin.reminders.ui.theme.WrCard
import me.thefeshin.reminders.ui.theme.WrTheme
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.LocalTime
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.ZonedDateTime

private enum class NotesTab { WRITE, PREVIEW }

private sealed interface WhenOption {
    data object NoDate : WhenOption
    data object LaterToday : WhenOption
    data object Tomorrow : WhenOption
    data object NextWeek : WhenOption
    data object PickTime : WhenOption
    data class KeepRaw(val raw: String) : WhenOption
}

private enum class CustomRepeatUnit(val label: String, val ruleUnit: RepeatUnit) {
    DAY("Day", RepeatUnit.DAY),
    WEEK("Week", RepeatUnit.WEEK),
    MONTH("Month", RepeatUnit.MONTH),
    YEAR("Year", RepeatUnit.YEAR);

    companion object {
        fun from(unit: RepeatUnit): CustomRepeatUnit = when (unit) {
            RepeatUnit.DAY, RepeatUnit.WEEKDAY -> DAY
            RepeatUnit.WEEK -> WEEK
            RepeatUnit.MONTH -> MONTH
            RepeatUnit.YEAR -> YEAR
        }
    }
}

private data class RepeatPreset(val title: String, val rule: RepeatRule)

private val REPEAT_PRESETS = listOf(
    RepeatPreset("Every day", RepeatRule(RepeatUnit.DAY, 1)),
    RepeatPreset("Every weekday", RepeatRule(RepeatUnit.WEEKDAY, 1)),
    RepeatPreset("Every week", RepeatRule(RepeatUnit.WEEK, 1)),
    RepeatPreset("Every 2 weeks", RepeatRule(RepeatUnit.WEEK, 2)),
    RepeatPreset("Every month", RepeatRule(RepeatUnit.MONTH, 1)),
    RepeatPreset("Every year", RepeatRule(RepeatUnit.YEAR, 1))
)

private fun matchesPreset(preset: RepeatPreset, rule: RepeatRule): Boolean {
    return if (preset.rule.unit == RepeatUnit.WEEKDAY) {
        rule.unit == RepeatUnit.WEEKDAY
    } else {
        preset.rule == rule
    }
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun ReminderComposerScreen(
    mode: ComposerMode,
    now: Instant,
    weekendDays: List<Int>,
    onDismiss: () -> Unit,
    onSave: (ReminderDraftInput) -> Unit,
    onDelete: (Reminder) -> Unit,
    modifier: Modifier = Modifier,
    initialPreview: Boolean = false,
    zone: ZoneId = ZoneId.systemDefault()
) {
    val colors = WrTheme.colors
    val context = LocalContext.current
    val view = LocalView.current

    val editingReminder = (mode as? ComposerMode.Edit)?.reminder
    val referenceNow = remember(mode) { now }
    val laterTodayOption = remember(referenceNow, zone) { ReminderFormat.laterTodayDate(referenceNow, zone) }
    val tomorrowOption = remember(referenceNow, zone) { ReminderFormat.tomorrowDate(referenceNow, zone) }
    val nextWeekOption = remember(referenceNow, zone) { ReminderFormat.nextWeekDate(referenceNow, zone) }
    val defaultPickerInstant = laterTodayOption ?: tomorrowOption

    var title by remember(mode) { mutableStateOf(editingReminder?.title ?: "") }
    var notesField by remember(mode) {
        val initialNotes = editingReminder?.notes ?: ""
        mutableStateOf(TextFieldValue(initialNotes, TextRange(initialNotes.length)))
    }
    var notesTab by remember(mode, initialPreview) {
        mutableStateOf(if (initialPreview) NotesTab.PREVIEW else NotesTab.WRITE)
    }

    var whenOption by remember(mode) {
        mutableStateOf<WhenOption>(
            when {
                editingReminder == null -> WhenOption.NoDate
                editingReminder.dueDate != null -> WhenOption.PickTime
                editingReminder.dueRaw == ReminderLine.UNDATED_DUE -> WhenOption.NoDate
                else -> WhenOption.KeepRaw(editingReminder.dueRaw)
            }
        )
    }
    var pickedInstant by remember(mode) {
        mutableStateOf(editingReminder?.dueDate ?: defaultPickerInstant)
    }

    val existingRule = editingReminder?.repeatRule
    var repeatRule by remember(mode) { mutableStateOf(existingRule) }
    var isCustomRepeat by remember(mode) {
        mutableStateOf(
            existingRule != null && REPEAT_PRESETS.none { matchesPreset(it, existingRule) }
        )
    }
    var customEvery by remember(mode) {
        mutableIntStateOf((existingRule?.every ?: 2).coerceIn(1, 99))
    }
    var customUnit by remember(mode) {
        mutableStateOf(existingRule?.let { CustomRepeatUnit.from(it.unit) } ?: CustomRepeatUnit.DAY)
    }

    val subtasks = remember(mode) {
        mutableStateListOf<Subtask>().apply {
            editingReminder?.subtasks?.let { addAll(it) }
        }
    }

    var showRepeatMenu by remember { mutableStateOf(false) }
    var showDatePicker by remember { mutableStateOf(false) }
    var showTimePicker by remember { mutableStateOf(false) }
    var showDeleteConfirm by remember { mutableStateOf(false) }

    val selectedInstant: Instant? = when (whenOption) {
        WhenOption.NoDate, is WhenOption.KeepRaw -> null
        WhenOption.LaterToday -> laterTodayOption ?: tomorrowOption
        WhenOption.Tomorrow -> tomorrowOption
        WhenOption.NextWeek -> nextWeekOption
        WhenOption.PickTime -> pickedInstant
    }
    val isDateSelected = selectedInstant != null
    val isSaveEnabled = ReminderLine.sanitizeField(title).isNotEmpty()

    val repeatMenuLabel = if (!isDateSelected || repeatRule == null) {
        "Never"
    } else if (!isCustomRepeat) {
        REPEAT_PRESETS.firstOrNull { matchesPreset(it, repeatRule!!) }?.title ?: repeatRule!!.shortLabel
    } else {
        repeatRule!!.shortLabel
    }

    val copyToClipboard: (String) -> Unit = { text ->
        val cm = context.getSystemService(ClipboardManager::class.java)
        cm?.setPrimaryClip(ClipData.newPlainText("Reminders", text))
    }

    fun applyMarkdown(action: MarkdownEditAction) {
        val result = MarkdownEditing.apply(
            action = action,
            text = notesField.text,
            selectionStart = notesField.selection.min,
            selectionEnd = notesField.selection.max
        )
        notesField = TextFieldValue(
            text = result.text,
            selection = TextRange(result.selectionStart, result.selectionEnd)
        )
    }

    fun performSave() {
        if (!isSaveEnabled) return
        val hapticCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            HapticFeedbackConstants.CONFIRM
        } else {
            HapticFeedbackConstants.VIRTUAL_KEY
        }
        view.performHapticFeedback(hapticCode)
        val dueInput = when (val w = whenOption) {
            WhenOption.NoDate -> ReminderDueInput.Undated
            WhenOption.LaterToday -> ReminderDueInput.DateTime(laterTodayOption ?: tomorrowOption)
            WhenOption.Tomorrow -> ReminderDueInput.DateTime(tomorrowOption)
            WhenOption.NextWeek -> ReminderDueInput.DateTime(nextWeekOption)
            WhenOption.PickTime -> ReminderDueInput.DateTime(pickedInstant)
            is WhenOption.KeepRaw -> ReminderDueInput.KeepRaw(w.raw)
        }
        val effectiveRepeat = if (dueInput is ReminderDueInput.DateTime) repeatRule else null
        val cleanedSubtasks = subtasks.mapNotNull { sub ->
            val clean = ReminderLine.sanitizeField(sub.title)
            if (clean.isEmpty()) null else sub.copy(title = clean)
        }
        onSave(
            ReminderDraftInput(
                title = title,
                notes = notesField.text,
                due = dueInput,
                repeatRule = effectiveRepeat,
                subtasks = cleanedSubtasks
            )
        )
        onDismiss()
    }

    Scaffold(
        modifier = modifier.fillMaxSize(),
        containerColor = colors.canvas,
        topBar = {
            TopAppBar(
                title = {
                    Text(
                        text = if (editingReminder != null) "Edit Reminder" else "New Reminder",
                        fontSize = 18.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = colors.ink
                    )
                },
                navigationIcon = {
                    IconButton(onClick = onDismiss) {
                        Icon(
                            imageVector = Icons.Rounded.Close,
                            contentDescription = "Close",
                            tint = colors.ink
                        )
                    }
                },
                actions = {
                    IconButton(
                        onClick = ::performSave,
                        enabled = isSaveEnabled
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.Check,
                            contentDescription = "Save",
                            tint = if (isSaveEnabled) colors.accent else colors.muted.copy(alpha = 0.4f)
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
                .imePadding()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            // 1. Title & Notes card
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                WrCard(modifier = Modifier.fillMaxWidth()) {
                    Column(modifier = Modifier.fillMaxWidth()) {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 18.dp, vertical = 16.dp)
                        ) {
                            if (title.isEmpty()) {
                                Text(
                                    text = "What do you need to remember?",
                                    fontSize = 19.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = colors.muted.copy(alpha = 0.65f)
                                )
                            }
                            BasicTextField(
                                value = title,
                                onValueChange = { title = it },
                                textStyle = TextStyle(
                                    fontSize = 19.sp,
                                    lineHeight = 25.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = colors.ink
                                ),
                                maxLines = 4,
                                cursorBrush = SolidColor(colors.accent),
                                modifier = Modifier.fillMaxWidth()
                            )
                        }

                        HorizontalDivider(
                            modifier = Modifier.padding(horizontal = 18.dp),
                            thickness = 1.dp,
                            color = colors.hairline
                        )

                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(start = 18.dp, end = 14.dp, top = 12.dp, bottom = 6.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text(
                                text = "NOTES",
                                fontSize = 11.sp,
                                fontWeight = FontWeight.SemiBold,
                                letterSpacing = 1.6.sp,
                                color = colors.muted
                            )
                            Spacer(modifier = Modifier.weight(1f))
                            SingleChoiceSegmentedButtonRow(
                                modifier = Modifier.width(156.dp)
                            ) {
                                SegmentedButton(
                                    selected = notesTab == NotesTab.WRITE,
                                    onClick = { notesTab = NotesTab.WRITE },
                                    shape = SegmentedButtonDefaults.itemShape(index = 0, count = 2),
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
                                    Text("Write", fontSize = 12.sp, fontWeight = FontWeight.Medium)
                                }
                                SegmentedButton(
                                    selected = notesTab == NotesTab.PREVIEW,
                                    onClick = { notesTab = NotesTab.PREVIEW },
                                    shape = SegmentedButtonDefaults.itemShape(index = 1, count = 2),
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
                                    Text("Preview", fontSize = 12.sp, fontWeight = FontWeight.Medium)
                                }
                            }
                        }

                        if (notesTab == NotesTab.WRITE) {
                            MarkdownToolbarRow(
                                onAction = ::applyMarkdown,
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(horizontal = 14.dp, vertical = 4.dp)
                            )

                            Box(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .heightIn(min = 96.dp)
                                    .padding(horizontal = 18.dp, vertical = 10.dp)
                            ) {
                                if (notesField.text.isEmpty()) {
                                    Text(
                                        text = "Notes",
                                        fontSize = 15.sp,
                                        color = colors.muted.copy(alpha = 0.65f)
                                    )
                                }
                                BasicTextField(
                                    value = notesField,
                                    onValueChange = { notesField = it },
                                    textStyle = TextStyle(
                                        fontSize = 15.sp,
                                        lineHeight = 22.sp,
                                        color = colors.ink
                                    ),
                                    cursorBrush = SolidColor(colors.accent),
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .heightIn(min = 84.dp)
                                )
                            }
                        } else {
                            Box(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .heightIn(min = 96.dp)
                                    .padding(horizontal = 18.dp, vertical = 12.dp)
                            ) {
                                if (notesField.text.isBlank()) {
                                    Text(
                                        text = "Nothing to preview",
                                        fontSize = 14.sp,
                                        color = colors.muted
                                    )
                                } else {
                                    MarkdownNotesView(
                                        notes = notesField.text,
                                        onCopy = copyToClipboard
                                    )
                                }
                            }
                        }
                    }
                }

                Text(
                    text = "Markdown: **bold**, _italic_, lists, - [ ] tasks, `code`, ``` blocks, > quotes, tables, links.",
                    fontSize = 12.sp,
                    lineHeight = 17.sp,
                    color = colors.muted,
                    modifier = Modifier.padding(horizontal = 8.dp)
                )
            }

            // 2. Subtasks card
            WrCard(modifier = Modifier.fillMaxWidth()) {
                Column(modifier = Modifier.fillMaxWidth()) {
                    Text(
                        text = "SUBTASKS",
                        fontSize = 11.sp,
                        fontWeight = FontWeight.SemiBold,
                        letterSpacing = 1.6.sp,
                        color = colors.muted,
                        modifier = Modifier.padding(
                            start = 18.dp,
                            end = 18.dp,
                            top = 16.dp,
                            bottom = if (subtasks.isEmpty()) 4.dp else 8.dp
                        )
                    )

                    subtasks.forEachIndexed { index, subtask ->
                        SubtaskEditorRow(
                            subtask = subtask,
                            canMoveUp = index > 0,
                            canMoveDown = index < subtasks.lastIndex,
                            showReorderControls = subtasks.size > 1,
                            onToggleDone = {
                                subtasks[index] = subtask.copy(done = !subtask.done)
                            },
                            onTitleChange = { newValue ->
                                handleSubtaskTextChange(subtasks, index, newValue)
                            },
                            onMoveUp = {
                                if (index > 0) {
                                    val moved = subtasks.removeAt(index)
                                    subtasks.add(index - 1, moved)
                                }
                            },
                            onMoveDown = {
                                if (index < subtasks.lastIndex) {
                                    val moved = subtasks.removeAt(index)
                                    subtasks.add(index + 1, moved)
                                }
                            },
                            onRemove = {
                                subtasks.removeAt(index)
                            }
                        )
                        HorizontalDivider(
                            modifier = Modifier.padding(horizontal = 18.dp),
                            thickness = 1.dp,
                            color = colors.hairline
                        )
                    }

                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(min = 48.dp)
                            .clickable {
                                val existingIds = subtasks.mapTo(mutableSetOf()) { it.id }
                                subtasks.add(Subtask(id = Subtask.makeID(existingIds), title = "", done = false))
                            }
                            .padding(horizontal = 18.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.Add,
                            contentDescription = null,
                            tint = colors.accent,
                            modifier = Modifier.size(18.dp)
                        )
                        Text(
                            text = "Add subtask",
                            fontSize = 15.sp,
                            fontWeight = FontWeight.Medium,
                            color = colors.accent
                        )
                    }
                }
            }

            // 3. When & Repeat card
            WrCard(modifier = Modifier.fillMaxWidth()) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 18.dp, vertical = 16.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    Text(
                        text = "WHEN",
                        fontSize = 11.sp,
                        fontWeight = FontWeight.SemiBold,
                        letterSpacing = 1.6.sp,
                        color = colors.muted
                    )

                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        WhenChip("No date", whenOption == WhenOption.NoDate) {
                            whenOption = WhenOption.NoDate
                        }
                        if (laterTodayOption != null) {
                            WhenChip("Later today", whenOption == WhenOption.LaterToday) {
                                whenOption = WhenOption.LaterToday
                            }
                        }
                        WhenChip("Tomorrow", whenOption == WhenOption.Tomorrow) {
                            whenOption = WhenOption.Tomorrow
                        }
                        WhenChip("Next week", whenOption == WhenOption.NextWeek) {
                            whenOption = WhenOption.NextWeek
                        }
                        WhenChip("Pick a time…", whenOption == WhenOption.PickTime) {
                            selectedInstant?.let { pickedInstant = it }
                            whenOption = WhenOption.PickTime
                        }
                    }

                    if (selectedInstant != null) {
                        Text(
                            text = ReminderFormat.composerDate(selectedInstant, relativeTo = referenceNow, zone = zone),
                            fontSize = 14.sp,
                            style = TextStyle(fontFeatureSettings = "tnum"),
                            color = colors.muted
                        )
                    } else if (whenOption is WhenOption.KeepRaw) {
                        Text(
                            text = (whenOption as WhenOption.KeepRaw).raw,
                            fontSize = 14.sp,
                            style = TextStyle(fontFeatureSettings = "tnum"),
                            color = colors.muted
                        )
                    }

                    if (whenOption == WhenOption.PickTime) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            DateTimePickerButton(
                                icon = Icons.Outlined.CalendarToday,
                                label = ReminderFormat.pickerDate(pickedInstant, relativeTo = referenceNow, zone = zone),
                                onClick = { showDatePicker = true },
                                modifier = Modifier.weight(1f)
                            )
                            DateTimePickerButton(
                                icon = Icons.Outlined.Schedule,
                                label = ReminderFormat.clock(pickedInstant, zone = zone),
                                onClick = { showTimePicker = true },
                                modifier = Modifier.weight(0.75f)
                            )
                        }
                    }

                    HorizontalDivider(thickness = 1.dp, color = colors.hairline)

                    // Repeat row
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(min = 40.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            text = "Repeat",
                            fontSize = 16.sp,
                            color = if (isDateSelected) colors.ink else colors.muted,
                            modifier = Modifier.weight(1f)
                        )

                        Box {
                            Row(
                                modifier = Modifier
                                    .clip(RoundedCornerShape(10.dp))
                                    .clickable(enabled = isDateSelected) { showRepeatMenu = true }
                                    .padding(horizontal = 8.dp, vertical = 6.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                Text(
                                    text = repeatMenuLabel,
                                    fontSize = 15.sp,
                                    fontWeight = FontWeight.Medium,
                                    color = if (isDateSelected) colors.accent else colors.muted
                                )
                                Icon(
                                    imageVector = Icons.Rounded.UnfoldMore,
                                    contentDescription = null,
                                    tint = if (isDateSelected) colors.accent else colors.muted,
                                    modifier = Modifier.size(16.dp)
                                )
                            }

                            DropdownMenu(
                                expanded = showRepeatMenu,
                                onDismissRequest = { showRepeatMenu = false },
                                containerColor = colors.card
                            ) {
                                DropdownMenuItem(
                                    text = { Text("Never", color = colors.ink) },
                                    trailingIcon = if (repeatRule == null) {
                                        { Icon(Icons.Rounded.Check, null, tint = colors.accent, modifier = Modifier.size(18.dp)) }
                                    } else null,
                                    onClick = {
                                        showRepeatMenu = false
                                        isCustomRepeat = false
                                        repeatRule = null
                                    }
                                )
                                REPEAT_PRESETS.forEach { preset ->
                                    val selected = !isCustomRepeat && repeatRule != null && matchesPreset(preset, repeatRule!!)
                                    DropdownMenuItem(
                                        text = { Text(preset.title, color = colors.ink) },
                                        trailingIcon = if (selected) {
                                            { Icon(Icons.Rounded.Check, null, tint = colors.accent, modifier = Modifier.size(18.dp)) }
                                        } else null,
                                        onClick = {
                                            showRepeatMenu = false
                                            isCustomRepeat = false
                                            repeatRule = if (preset.rule.unit == RepeatUnit.WEEKDAY) {
                                                RepeatRule(RepeatUnit.WEEKDAY, 1, weekendDays)
                                            } else {
                                                preset.rule
                                            }
                                        }
                                    )
                                }
                                HorizontalDivider(color = colors.hairline)
                                DropdownMenuItem(
                                    text = { Text("Custom…", color = colors.ink) },
                                    trailingIcon = if (isCustomRepeat) {
                                        { Icon(Icons.Rounded.Check, null, tint = colors.accent, modifier = Modifier.size(18.dp)) }
                                    } else null,
                                    onClick = {
                                        showRepeatMenu = false
                                        repeatRule?.let { existing ->
                                            customEvery = existing.every.coerceIn(1, 99)
                                            customUnit = CustomRepeatUnit.from(existing.unit)
                                        }
                                        isCustomRepeat = true
                                        repeatRule = RepeatRule(customUnit.ruleUnit, customEvery)
                                    }
                                )
                            }
                        }
                    }

                    if (!isDateSelected) {
                        Text(
                            text = "Pick a date to repeat",
                            fontSize = 12.sp,
                            color = colors.muted
                        )
                    } else if (isCustomRepeat) {
                        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text(
                                    text = "Every $customEvery",
                                    fontSize = 15.sp,
                                    fontWeight = FontWeight.Medium,
                                    style = TextStyle(fontFeatureSettings = "tnum"),
                                    color = colors.ink,
                                    modifier = Modifier.weight(1f)
                                )
                                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                    StepperCircleButton(
                                        icon = Icons.Rounded.Remove,
                                        description = "Decrease interval",
                                        enabled = customEvery > 1,
                                        onClick = {
                                            if (customEvery > 1) {
                                                customEvery -= 1
                                                repeatRule = RepeatRule(customUnit.ruleUnit, customEvery)
                                            }
                                        }
                                    )
                                    StepperCircleButton(
                                        icon = Icons.Rounded.Add,
                                        description = "Increase interval",
                                        enabled = customEvery < 99,
                                        onClick = {
                                            if (customEvery < 99) {
                                                customEvery += 1
                                                repeatRule = RepeatRule(customUnit.ruleUnit, customEvery)
                                            }
                                        }
                                    )
                                }
                            }

                            SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
                                CustomRepeatUnit.entries.forEachIndexed { idx, unit ->
                                    SegmentedButton(
                                        selected = customUnit == unit,
                                        onClick = {
                                            customUnit = unit
                                            repeatRule = RepeatRule(unit.ruleUnit, customEvery)
                                        },
                                        shape = SegmentedButtonDefaults.itemShape(
                                            index = idx,
                                            count = CustomRepeatUnit.entries.size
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
                                        Text(unit.label, fontSize = 12.sp, fontWeight = FontWeight.Medium)
                                    }
                                }
                            }
                        }
                    } else {
                        repeatRule?.skipsCaption()?.let { skips ->
                            Text(
                                text = skips,
                                fontSize = 12.sp,
                                color = colors.muted
                            )
                        }
                    }
                }
            }

            // 4. Delete card (edit mode, two-step confirmation)
            if (editingReminder != null) {
                WrCard(modifier = Modifier.fillMaxWidth()) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable { showDeleteConfirm = true }
                            .padding(vertical = 16.dp),
                        horizontalArrangement = Arrangement.Center,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.Delete,
                            contentDescription = null,
                            tint = colors.overdue,
                            modifier = Modifier.size(19.dp)
                        )
                        Spacer(modifier = Modifier.width(8.dp))
                        Text(
                            text = "Delete Reminder",
                            fontSize = 16.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = colors.overdue
                        )
                    }
                }
            }

            Spacer(modifier = Modifier.height(16.dp))
        }
    }

    // Material 3 Date Picker Dialog
    if (showDatePicker) {
        val currentLocalDate = pickedInstant.atZone(zone).toLocalDate()
        val initialUtcMillis = currentLocalDate.atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli()
        val datePickerState = rememberDatePickerState(initialSelectedDateMillis = initialUtcMillis)

        DatePickerDialog(
            onDismissRequest = { showDatePicker = false },
            confirmButton = {
                TextButton(
                    onClick = {
                        datePickerState.selectedDateMillis?.let { millis ->
                            val pickedDate: LocalDate = Instant.ofEpochMilli(millis)
                                .atZone(ZoneOffset.UTC)
                                .toLocalDate()
                            val currentTime = pickedInstant.atZone(zone).toLocalTime()
                            pickedInstant = ZonedDateTime.of(
                                LocalDateTime.of(pickedDate, currentTime),
                                zone
                            ).toInstant()
                        }
                        showDatePicker = false
                    }
                ) {
                    Text("OK", color = colors.accent)
                }
            },
            dismissButton = {
                TextButton(onClick = { showDatePicker = false }) {
                    Text("Cancel", color = colors.muted)
                }
            }
        ) {
            DatePicker(state = datePickerState)
        }
    }

    // Material 3 Time Picker Dialog
    if (showTimePicker) {
        val currentZdt = pickedInstant.atZone(zone)
        val timePickerState = rememberTimePickerState(
            initialHour = currentZdt.hour,
            initialMinute = currentZdt.minute,
            is24Hour = true
        )

        AlertDialog(
            onDismissRequest = { showTimePicker = false },
            containerColor = colors.card,
            title = {
                Text("Select time", color = colors.ink, fontWeight = FontWeight.SemiBold)
            },
            text = {
                Box(modifier = Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                    TimePicker(state = timePickerState)
                }
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        val updated = LocalDateTime.of(
                            currentZdt.toLocalDate(),
                            LocalTime.of(timePickerState.hour, timePickerState.minute)
                        )
                        pickedInstant = ZonedDateTime.of(updated, zone).toInstant()
                        showTimePicker = false
                    }
                ) {
                    Text("OK", color = colors.accent)
                }
            },
            dismissButton = {
                TextButton(onClick = { showTimePicker = false }) {
                    Text("Cancel", color = colors.muted)
                }
            }
        )
    }

    // Two-step Delete Confirmation Dialog
    if (showDeleteConfirm && editingReminder != null) {
        AlertDialog(
            onDismissRequest = { showDeleteConfirm = false },
            containerColor = colors.card,
            title = {
                Text(
                    text = "Delete reminder?",
                    color = colors.ink,
                    fontWeight = FontWeight.SemiBold
                )
            },
            text = {
                Text(
                    text = "“${editingReminder.title}” will be removed.",
                    color = colors.muted
                )
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        showDeleteConfirm = false
                        onDismiss()
                        onDelete(editingReminder)
                    }
                ) {
                    Text("Delete", color = colors.overdue, fontWeight = FontWeight.SemiBold)
                }
            },
            dismissButton = {
                TextButton(onClick = { showDeleteConfirm = false }) {
                    Text("Cancel", color = colors.muted)
                }
            }
        )
    }
}

@Composable
private fun MarkdownToolbarRow(
    onAction: (MarkdownEditAction) -> Unit,
    modifier: Modifier = Modifier
) {
    val colors = WrTheme.colors
    Row(
        modifier = modifier
            .clip(RoundedCornerShape(12.dp))
            .background(colors.raised)
            .horizontalScroll(rememberScrollState())
            .padding(horizontal = 6.dp, vertical = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(2.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        ToolbarIconBtn(Icons.Rounded.FormatBold, "Bold") { onAction(MarkdownEditAction.BOLD) }
        ToolbarIconBtn(Icons.Rounded.FormatItalic, "Italic") { onAction(MarkdownEditAction.ITALIC) }
        ToolbarIconBtn(Icons.Rounded.FormatStrikethrough, "Strikethrough") { onAction(MarkdownEditAction.STRIKETHROUGH) }
        ToolbarTextBtn("H", "Heading") { onAction(MarkdownEditAction.HEADING) }
        ToolbarIconBtn(Icons.AutoMirrored.Rounded.FormatListBulleted, "Bullet list") { onAction(MarkdownEditAction.BULLET_LIST) }
        ToolbarIconBtn(Icons.Rounded.FormatListNumbered, "Numbered list") { onAction(MarkdownEditAction.NUMBERED_LIST) }
        ToolbarIconBtn(Icons.Rounded.Checklist, "Checkbox") { onAction(MarkdownEditAction.CHECKBOX) }
        ToolbarIconBtn(Icons.Rounded.FormatQuote, "Quote") { onAction(MarkdownEditAction.QUOTE) }
        ToolbarIconBtn(Icons.Rounded.Code, "Inline code") { onAction(MarkdownEditAction.INLINE_CODE) }
        ToolbarIconBtn(Icons.Rounded.DataObject, "Code block") { onAction(MarkdownEditAction.CODE_BLOCK) }
        ToolbarIconBtn(Icons.Rounded.Link, "Link") { onAction(MarkdownEditAction.LINK) }
    }
}

@Composable
private fun ToolbarIconBtn(
    icon: ImageVector,
    label: String,
    onClick: () -> Unit
) {
    val colors = WrTheme.colors
    Box(
        modifier = Modifier
            .size(36.dp)
            .clip(RoundedCornerShape(8.dp))
            .clickable(role = Role.Button, onClick = onClick)
            .semantics { contentDescription = label },
        contentAlignment = Alignment.Center
    ) {
        Icon(
            imageVector = icon,
            contentDescription = label,
            tint = colors.ink,
            modifier = Modifier.size(18.dp)
        )
    }
}

@Composable
private fun ToolbarTextBtn(
    glyph: String,
    label: String,
    onClick: () -> Unit
) {
    val colors = WrTheme.colors
    Box(
        modifier = Modifier
            .size(36.dp)
            .clip(RoundedCornerShape(8.dp))
            .clickable(role = Role.Button, onClick = onClick)
            .semantics { contentDescription = label },
        contentAlignment = Alignment.Center
    ) {
        Text(
            text = glyph,
            fontSize = 15.sp,
            fontWeight = FontWeight.Bold,
            color = colors.ink
        )
    }
}

@Composable
private fun SubtaskEditorRow(
    subtask: Subtask,
    canMoveUp: Boolean,
    canMoveDown: Boolean,
    showReorderControls: Boolean,
    onToggleDone: () -> Unit,
    onTitleChange: (String) -> Unit,
    onMoveUp: () -> Unit,
    onMoveDown: () -> Unit,
    onRemove: () -> Unit
) {
    val colors = WrTheme.colors
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(
            modifier = Modifier
                .size(40.dp)
                .clip(CircleShape)
                .clickable(role = Role.Checkbox, onClick = onToggleDone),
            contentAlignment = Alignment.Center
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
        }

        Box(
            modifier = Modifier
                .weight(1f)
                .padding(vertical = 8.dp, horizontal = 4.dp)
        ) {
            if (subtask.title.isEmpty()) {
                Text(
                    text = "Subtask",
                    fontSize = 15.sp,
                    color = colors.muted.copy(alpha = 0.65f)
                )
            }
            BasicTextField(
                value = subtask.title,
                onValueChange = onTitleChange,
                textStyle = TextStyle(
                    fontSize = 15.sp,
                    lineHeight = 20.sp,
                    color = if (subtask.done) colors.muted else colors.ink,
                    textDecoration = if (subtask.done) TextDecoration.LineThrough else null
                ),
                cursorBrush = SolidColor(colors.accent),
                modifier = Modifier.fillMaxWidth()
            )
        }

        if (showReorderControls) {
            IconButton(
                onClick = onMoveUp,
                enabled = canMoveUp,
                modifier = Modifier.size(32.dp)
            ) {
                Icon(
                    imageVector = Icons.Rounded.ArrowUpward,
                    contentDescription = "Move subtask up",
                    tint = if (canMoveUp) colors.muted else colors.muted.copy(alpha = 0.25f),
                    modifier = Modifier.size(16.dp)
                )
            }
            IconButton(
                onClick = onMoveDown,
                enabled = canMoveDown,
                modifier = Modifier.size(32.dp)
            ) {
                Icon(
                    imageVector = Icons.Rounded.ArrowDownward,
                    contentDescription = "Move subtask down",
                    tint = if (canMoveDown) colors.muted else colors.muted.copy(alpha = 0.25f),
                    modifier = Modifier.size(16.dp)
                )
            }
        }

        IconButton(
            onClick = onRemove,
            modifier = Modifier.size(36.dp)
        ) {
            Icon(
                imageVector = Icons.Rounded.RemoveCircle,
                contentDescription = "Remove subtask",
                tint = colors.muted,
                modifier = Modifier.size(18.dp)
            )
        }
    }
}

private fun handleSubtaskTextChange(
    subtasks: MutableList<Subtask>,
    index: Int,
    newValue: String
) {
    if (!newValue.contains('\n') && !newValue.contains('\r')) {
        subtasks[index] = subtasks[index].copy(title = newValue)
        return
    }
    val normalized = newValue.replace("\r\n", "\n").replace("\r", "\n")
    if (normalized.isBlank()) {
        subtasks.removeAt(index)
        return
    }
    val rawLines = normalized.split('\n')
    if (rawLines.size == 2 && rawLines[0].isNotBlank() && rawLines[1].isBlank()) {
        subtasks[index] = subtasks[index].copy(title = rawLines[0])
        val existingIds = subtasks.mapTo(mutableSetOf()) { it.id }
        subtasks.add(index + 1, Subtask(id = Subtask.makeID(existingIds), title = "", done = false))
        return
    }
    val nonEmpty = rawLines.map { it.trim() }.filter { it.isNotEmpty() }
    if (nonEmpty.isEmpty()) {
        subtasks.removeAt(index)
        return
    }
    subtasks[index] = subtasks[index].copy(title = nonEmpty.first())
    if (nonEmpty.size > 1) {
        val existingIds = subtasks.mapTo(mutableSetOf()) { it.id }
        val additions = nonEmpty.drop(1).map { line ->
            val id = Subtask.makeID(existingIds)
            existingIds.add(id)
            Subtask(id = id, title = line, done = false)
        }
        subtasks.addAll(index + 1, additions)
    }
}

@Composable
private fun WhenChip(
    label: String,
    selected: Boolean,
    onClick: () -> Unit
) {
    val colors = WrTheme.colors
    Box(
        modifier = Modifier
            .clip(CircleShape)
            .background(if (selected) colors.accent else colors.raised)
            .clickable(role = Role.Button, onClick = onClick)
            .padding(horizontal = 14.dp, vertical = 8.dp)
    ) {
        Text(
            text = label,
            fontSize = 14.sp,
            fontWeight = FontWeight.Medium,
            color = if (selected) colors.onAccent else colors.ink
        )
    }
}

@Composable
private fun DateTimePickerButton(
    icon: ImageVector,
    label: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier
) {
    val colors = WrTheme.colors
    Row(
        modifier = modifier
            .clip(RoundedCornerShape(12.dp))
            .background(colors.raised)
            .clickable(role = Role.Button, onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Icon(
            imageVector = icon,
            contentDescription = null,
            tint = colors.accent,
            modifier = Modifier.size(16.dp)
        )
        Text(
            text = label,
            fontSize = 14.sp,
            fontWeight = FontWeight.Medium,
            style = TextStyle(fontFeatureSettings = "tnum"),
            color = colors.ink
        )
    }
}

@Composable
private fun StepperCircleButton(
    icon: ImageVector,
    description: String,
    enabled: Boolean,
    onClick: () -> Unit
) {
    val colors = WrTheme.colors
    Box(
        modifier = Modifier
            .size(34.dp)
            .clip(CircleShape)
            .background(colors.raised)
            .alpha(if (enabled) 1f else 0.4f)
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick),
        contentAlignment = Alignment.Center
    ) {
        Icon(
            imageVector = icon,
            contentDescription = description,
            tint = colors.ink,
            modifier = Modifier.size(18.dp)
        )
    }
}
