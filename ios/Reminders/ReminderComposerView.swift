import SwiftUI
import UIKit

struct ReminderComposerView: View {
    let mode: ComposerMode
    let weekendDays: [Int]
    let onSave: (ReminderDraftInput) -> Void
    let onDelete: ((Reminder) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var title: String
    @State private var notes: String
    @State private var notesSelection: TextSelection?
    @State private var notesTab: NotesTab
    @State private var whenOption: WhenOption
    @State private var pickedDate: Date
    @State private var referenceNow: Date
    @State private var repeatRule: RepeatRule?
    @State private var isCustomRepeat: Bool
    @State private var customEvery: Int
    @State private var customUnit: CustomRepeatUnit
    @State private var subtasks: [Subtask]

    @FocusState private var focusedField: ComposerField?
    @FocusState private var focusedSubtask: String?

    private enum ComposerField: Hashable {
        case title
        case notes
    }

    private enum NotesTab: String, CaseIterable {
        case write
        case preview
    }

    private enum WhenOption: Equatable {
        case noDate
        case laterToday
        case tomorrow
        case nextWeek
        case pickTime
        case keepRaw(String)
    }

    private enum CustomRepeatUnit: String, CaseIterable, Identifiable {
        case day
        case week
        case month
        case year

        var id: String { rawValue }

        var title: String {
            switch self {
            case .day: return "Day"
            case .week: return "Week"
            case .month: return "Month"
            case .year: return "Year"
            }
        }

        var ruleUnit: RepeatRule.Unit {
            switch self {
            case .day: return .day
            case .week: return .week
            case .month: return .month
            case .year: return .year
            }
        }

        init(ruleUnit: RepeatRule.Unit) {
            switch ruleUnit {
            case .day, .weekday: self = .day
            case .week: self = .week
            case .month: self = .month
            case .year: self = .year
            }
        }
    }

    private struct RepeatPreset: Equatable {
        let title: String
        let rule: RepeatRule
    }

    private static let repeatPresets: [RepeatPreset] = [
        RepeatPreset(title: "Every day", rule: RepeatRule(unit: .day, every: 1)),
        RepeatPreset(title: "Every weekday", rule: RepeatRule(unit: .weekday, every: 1)),
        RepeatPreset(title: "Every week", rule: RepeatRule(unit: .week, every: 1)),
        RepeatPreset(title: "Every 2 weeks", rule: RepeatRule(unit: .week, every: 2)),
        RepeatPreset(title: "Every month", rule: RepeatRule(unit: .month, every: 1)),
        RepeatPreset(title: "Every year", rule: RepeatRule(unit: .year, every: 1)),
    ]

    private static func matchesPreset(_ preset: RepeatPreset, rule: RepeatRule) -> Bool {
        if preset.rule.unit == .weekday {
            return rule.unit == .weekday
        }
        return preset.rule == rule
    }

    init(
        mode: ComposerMode,
        now: Date = Date(),
        weekendDays: [Int] = WeekendDays.systemDefault(),
        onSave: @escaping (ReminderDraftInput) -> Void,
        onDelete: ((Reminder) -> Void)? = nil
    ) {
        self.mode = mode
        self.weekendDays = weekendDays
        self.onSave = onSave
        self.onDelete = onDelete

        let initialNow = now
        let defaultPicker = Self.laterTodayDate(from: initialNow) ?? Self.tomorrowDate(from: initialNow)
        _referenceNow = State(initialValue: initialNow)
        _notesTab = State(initialValue: DebugLaunchOptions.notesPreview ? .preview : .write)

        switch mode {
        case .new:
            _title = State(initialValue: "")
            _notes = State(initialValue: "")
            _whenOption = State(initialValue: .noDate)
            _pickedDate = State(initialValue: defaultPicker)
            _repeatRule = State(initialValue: nil)
            _isCustomRepeat = State(initialValue: false)
            _customEvery = State(initialValue: 2)
            _customUnit = State(initialValue: .day)
            _subtasks = State(initialValue: [])

        case .edit(let reminder):
            _title = State(initialValue: reminder.title)
            _notes = State(initialValue: reminder.notes)
            if let date = reminder.dueDate {
                _whenOption = State(initialValue: .pickTime)
                _pickedDate = State(initialValue: date)
            } else if reminder.dueRaw == ReminderLine.undatedDue {
                _whenOption = State(initialValue: .noDate)
                _pickedDate = State(initialValue: defaultPicker)
            } else {
                _whenOption = State(initialValue: .keepRaw(reminder.dueRaw))
                _pickedDate = State(initialValue: defaultPicker)
            }

            let existingRule = reminder.repeatRule
            _repeatRule = State(initialValue: existingRule)
            if let existingRule {
                let matchesPreset = Self.repeatPresets.contains(where: { Self.matchesPreset($0, rule: existingRule) })
                _isCustomRepeat = State(initialValue: !matchesPreset)
                _customEvery = State(initialValue: min(99, max(1, existingRule.every)))
                _customUnit = State(initialValue: CustomRepeatUnit(ruleUnit: existingRule.unit))
            } else {
                _isCustomRepeat = State(initialValue: false)
                _customEvery = State(initialValue: 2)
                _customUnit = State(initialValue: .day)
            }
            _subtasks = State(initialValue: reminder.subtasks)
        }
    }

    private var isEditing: Bool {
        if case .edit = mode { return true }
        return false
    }

    private var editingReminder: Reminder? {
        if case .edit(let reminder) = mode { return reminder }
        return nil
    }

    private var navigationTitleText: String {
        isEditing ? "Edit Reminder" : "New Reminder"
    }

    private var isSaveDisabled: Bool {
        ReminderLine.sanitizeField(title).isEmpty
    }

    private var laterTodayOptionDate: Date? {
        Self.laterTodayDate(from: referenceNow)
    }

    private var tomorrowOptionDate: Date {
        Self.tomorrowDate(from: referenceNow)
    }

    private var nextWeekOptionDate: Date {
        Self.nextWeekDate(from: referenceNow)
    }

    private var selectedDate: Date? {
        switch whenOption {
        case .noDate, .keepRaw:
            return nil
        case .laterToday:
            return laterTodayOptionDate ?? tomorrowOptionDate
        case .tomorrow:
            return tomorrowOptionDate
        case .nextWeek:
            return nextWeekOptionDate
        case .pickTime:
            return pickedDate
        }
    }

    private var isDateSelected: Bool {
        selectedDate != nil
    }

    private var currentDueInput: ReminderDueInput {
        switch whenOption {
        case .noDate:
            return .undated
        case .laterToday:
            return .date(laterTodayOptionDate ?? tomorrowOptionDate)
        case .tomorrow:
            return .date(tomorrowOptionDate)
        case .nextWeek:
            return .date(nextWeekOptionDate)
        case .pickTime:
            return .date(pickedDate)
        case .keepRaw(let raw):
            return .keepRaw(raw)
        }
    }

    private var repeatMenuLabel: String {
        guard isDateSelected, let rule = repeatRule else {
            return "Never"
        }
        if !isCustomRepeat, let preset = Self.repeatPresets.first(where: { Self.matchesPreset($0, rule: rule) }) {
            return preset.title
        }
        return rule.shortLabel
    }

    private var pickerAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.32)
    }

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        titleAndNotesCard

                        Text(verbatim: "Markdown: **bold**, _italic_, lists, - [ ] tasks, `code`, ``` blocks, > quotes, tables, links.")
                            .font(.footnote)
                            .foregroundStyle(Color.wrMuted)
                            .padding(.horizontal, 8)
                    }

                    subtasksCard

                    whenCard

                    if let reminder = editingReminder {
                        deleteCard(for: reminder)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.wrCanvas.ignoresSafeArea())
            .navigationTitle(navigationTitleText)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) {
                        dismiss()
                    }
                    .tint(Color.wrInk)
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) {
                        save()
                    }
                    .tint(Color.wrAccent)
                    .disabled(isSaveDisabled)
                }

                if focusedField == .notes && notesTab == .write {
                    ToolbarItemGroup(placement: .keyboard) {
                        markdownFormattingBar
                    }
                }
            }
        }
        .tint(Color.wrAccent)
        .presentationDetents([.large])
        .presentationBackground(Color.wrCanvas)
        .onChange(of: notesTab) { _, newTab in
            if newTab == .preview && focusedField == .notes {
                focusedField = nil
            }
        }
        .onChange(of: customEvery) { _, newEvery in
            if isCustomRepeat {
                repeatRule = RepeatRule(unit: customUnit.ruleUnit, every: newEvery)
            }
        }
        .onChange(of: customUnit) { _, newUnit in
            if isCustomRepeat {
                repeatRule = RepeatRule(unit: newUnit.ruleUnit, every: customEvery)
            }
        }
        .onAppear {
            if case .new = mode, !DebugLaunchOptions.notesPreview {
                focusedField = .title
            }
        }
    }

    // MARK: - Title & Notes Card

    private var titleAndNotesCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("What do you need to remember?", text: $title, axis: .vertical)
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color.wrInk)
                .lineLimit(1...4)
                .focused($focusedField, equals: .title)
                .padding(.horizontal, 18)
                .padding(.vertical, 16)

            Rectangle()
                .fill(Color.wrHairline)
                .frame(height: 1)
                .padding(.horizontal, 18)

            HStack(alignment: .center, spacing: 10) {
                Text("NOTES")
                    .font(.caption.weight(.semibold))
                    .tracking(1.6)
                    .foregroundStyle(Color.wrMuted)

                Spacer(minLength: 8)

                Picker("Notes mode", selection: $notesTab) {
                    Text("Write").tag(NotesTab.write)
                    Text("Preview").tag(NotesTab.preview)
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .frame(width: 150)
                .labelsHidden()
                .accessibilityLabel("Notes mode")
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 6)

            if notesTab == .write {
                TextField("Notes", text: $notes, selection: $notesSelection, axis: .vertical)
                    .font(.body)
                    .foregroundStyle(Color.wrInk)
                    .lineLimit(3...12)
                    .focused($focusedField, equals: .notes)
                    .padding(.horizontal, 18)
                    .padding(.top, 4)
                    .padding(.bottom, 16)
            } else {
                Group {
                    if notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("Nothing to preview")
                            .font(.subheadline)
                            .foregroundStyle(Color.wrMuted)
                    } else {
                        MarkdownNotesView(
                            notes: notes,
                            style: .phone,
                            onCopy: { text in
                                UIPasteboard.general.string = text
                            }
                        )
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 72, alignment: .topLeading)
                .padding(.horizontal, 18)
                .padding(.top, 6)
                .padding(.bottom, 16)
            }
        }
        .wrCardSurface(colorScheme: colorScheme, shape: cardShape)
    }

    // MARK: - Keyboard Formatting Bar

    private var markdownFormattingBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                formatButton(action: .bold, systemImage: "bold", label: "Bold")
                formatButton(action: .italic, systemImage: "italic", label: "Italic")
                formatButton(action: .strikethrough, systemImage: "strikethrough", label: "Strikethrough")
                formatTextButton(action: .heading, glyph: "H", label: "Heading")
                formatButton(action: .bulletList, systemImage: "list.bullet", label: "Bullet list")
                formatButton(action: .numberedList, systemImage: "list.number", label: "Numbered list")
                formatButton(action: .checkbox, systemImage: "checklist", label: "Checkbox")
                formatButton(action: .quote, systemImage: "text.quote", label: "Quote")
                formatButton(action: .inlineCode, systemImage: "chevron.left.forwardslash.chevron.right", label: "Inline code")
                formatButton(action: .codeBlock, systemImage: "curlybraces", label: "Code block")
                formatButton(action: .link, systemImage: "link", label: "Link")
            }
            .padding(.horizontal, 4)
        }
    }

    private func formatButton(
        action: MarkdownEditAction,
        systemImage: String,
        label: String
    ) -> some View {
        Button {
            applyMarkdown(action)
        } label: {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.wrInk)
                .frame(minWidth: 36, minHeight: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func formatTextButton(
        action: MarkdownEditAction,
        glyph: String,
        label: String
    ) -> some View {
        Button {
            applyMarkdown(action)
        } label: {
            Text(glyph)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Color.wrInk)
                .frame(minWidth: 36, minHeight: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func applyMarkdown(_ action: MarkdownEditAction) {
        let range = currentNotesSelectionRange()
        let result = MarkdownEditing.apply(action, to: notes, selection: range)
        notes = result.text
        if result.selection.isEmpty {
            notesSelection = TextSelection(insertionPoint: result.selection.lowerBound)
        } else {
            notesSelection = TextSelection(range: result.selection)
        }
    }

    private func currentNotesSelectionRange() -> Range<String.Index> {
        guard let notesSelection else {
            return notes.endIndex..<notes.endIndex
        }
        switch notesSelection.indices {
        case .selection(let range):
            return clamp(range, to: notes)
        case .multiSelection(let rangeSet):
            if let first = rangeSet.ranges.first {
                return clamp(first, to: notes)
            }
            return notes.endIndex..<notes.endIndex
        @unknown default:
            return notes.endIndex..<notes.endIndex
        }
    }

    private func clamp(_ range: Range<String.Index>, to text: String) -> Range<String.Index> {
        let lower = min(max(range.lowerBound, text.startIndex), text.endIndex)
        let upper = min(max(range.upperBound, lower), text.endIndex)
        return lower..<upper
    }

    // MARK: - Subtasks Card

    private var subtasksCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("SUBTASKS")
                .font(.caption.weight(.semibold))
                .tracking(1.6)
                .foregroundStyle(Color.wrMuted)
                .padding(.horizontal, 18)
                .padding(.top, 16)
                .padding(.bottom, subtasks.isEmpty ? 6 : 8)

            ForEach($subtasks) { $subtask in
                let subtaskID = subtask.id

                VStack(spacing: 0) {
                    HStack(alignment: .center, spacing: 8) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                subtask.done.toggle()
                            }
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(subtask.done ? Color.wrAccent : Color.clear)

                                Circle()
                                    .strokeBorder(
                                        subtask.done ? Color.wrAccent : Color.wrMuted.opacity(0.55),
                                        lineWidth: 1.5
                                    )

                                if subtask.done {
                                    Image(systemName: "checkmark")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(Color.wrOnAccent)
                                }
                            }
                            .frame(width: 20, height: 20)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.leading, -12)
                        .accessibilityLabel(
                            "\(subtask.title.isEmpty ? "Subtask" : subtask.title), \(subtask.done ? "done" : "not done")"
                        )

                        TextField("Subtask", text: $subtask.title, axis: .vertical)
                            .font(.body)
                            .foregroundStyle(subtask.done ? Color.wrMuted : Color.wrInk)
                            .strikethrough(subtask.done, color: Color.wrMuted)
                            .focused($focusedSubtask, equals: subtaskID)
                            .padding(.vertical, 8)
                            .onChange(of: subtask.title) { _, newValue in
                                handleSubtaskTextChange(id: subtaskID, newValue: newValue)
                            }

                        Button {
                            removeSubtask(id: subtaskID)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .font(.body)
                                .foregroundStyle(Color.wrMuted)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, -12)
                        .accessibilityLabel("Remove subtask")
                    }
                    .padding(.horizontal, 18)

                    Rectangle()
                        .fill(Color.wrHairline)
                        .frame(height: 1)
                        .padding(.horizontal, 18)
                }
            }

            Button {
                appendSubtask()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus")
                        .font(.subheadline.weight(.semibold))
                    Text("Add subtask")
                        .font(.subheadline.weight(.medium))
                }
                .foregroundStyle(Color.wrAccent)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.horizontal, 18)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.bottom, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipShape(cardShape)
        .wrCardSurface(colorScheme: colorScheme, shape: cardShape)
    }

    private func appendSubtask() {
        let existing = Set(subtasks.map(\.id))
        let newSubtask = Subtask(id: Subtask.makeID(existing: existing), title: "", done: false)
        withAnimation(pickerAnimation) {
            subtasks.append(newSubtask)
        }
        focusSubtaskSoon(newSubtask.id)
    }

    private func removeSubtask(id: String) {
        guard let index = subtasks.firstIndex(where: { $0.id == id }) else { return }
        if focusedSubtask == id {
            let nextFocus = index > 0 ? subtasks[index - 1].id : nil
            focusedSubtask = nextFocus
        }
        withAnimation(pickerAnimation) {
            _ = subtasks.remove(at: index)
        }
    }

    private func handleSubtaskTextChange(id: String, newValue: String) {
        guard newValue.contains("\n") || newValue.contains("\r") else { return }
        guard let index = subtasks.firstIndex(where: { $0.id == id }) else { return }

        let normalized = newValue
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        // Return on an empty subtask removes that row and ends list entry.
        if normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            focusedSubtask = nil
            withAnimation(pickerAnimation) {
                if let currentIndex = subtasks.firstIndex(where: { $0.id == id }) {
                    subtasks.remove(at: currentIndex)
                }
            }
            return
        }

        let rawLines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        // Single Return at end of a non-empty subtask: keep current line, insert new empty subtask below.
        if rawLines.count == 2,
           !rawLines[0].trimmingCharacters(in: .whitespaces).isEmpty,
           rawLines[1].trimmingCharacters(in: .whitespaces).isEmpty {
            subtasks[index].title = rawLines[0]
            let existing = Set(subtasks.map(\.id))
            let inserted = Subtask(id: Subtask.makeID(existing: existing), title: "", done: false)
            withAnimation(pickerAnimation) {
                subtasks.insert(inserted, at: index + 1)
            }
            focusSubtaskSoon(inserted.id)
            return
        }

        // Multi-line paste (or Return splitting text): one subtask per non-empty line.
        let nonEmpty = rawLines
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard let first = nonEmpty.first else {
            focusedSubtask = nil
            withAnimation(pickerAnimation) {
                if let currentIndex = subtasks.firstIndex(where: { $0.id == id }) {
                    subtasks.remove(at: currentIndex)
                }
            }
            return
        }

        subtasks[index].title = first
        if nonEmpty.count > 1 {
            var existing = Set(subtasks.map(\.id))
            var added: [Subtask] = []
            for line in nonEmpty.dropFirst() {
                let newID = Subtask.makeID(existing: existing)
                existing.insert(newID)
                added.append(Subtask(id: newID, title: line, done: false))
            }
            withAnimation(pickerAnimation) {
                subtasks.insert(contentsOf: added, at: index + 1)
            }
            if let lastID = added.last?.id {
                focusSubtaskSoon(lastID)
            }
        }
    }

    private func focusSubtaskSoon(_ id: String) {
        focusedField = nil
        focusedSubtask = id
        Task { @MainActor in
            await Task.yield()
            if subtasks.contains(where: { $0.id == id }) {
                focusedSubtask = id
            }
        }
    }

    // MARK: - When & Repeat Card

    private var whenCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("WHEN")
                .font(.caption.weight(.semibold))
                .tracking(1.6)
                .foregroundStyle(Color.wrMuted)

            ChipFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                whenChip("No date", option: .noDate)

                if laterTodayOptionDate != nil {
                    whenChip("Later today", option: .laterToday)
                }

                whenChip("Tomorrow", option: .tomorrow)
                whenChip("Next week", option: .nextWeek)
                whenChip("Pick a time…", option: .pickTime)
            }

            if let date = selectedDate {
                Text(Format.composerDate(date, relativeTo: referenceNow))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(Color.wrMuted)
                    .contentTransition(.numericText())
                    .padding(.top, 2)
            } else if case .keepRaw(let raw) = whenOption {
                Text(raw)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(Color.wrMuted)
                    .padding(.top, 2)
            }

            repeatSection

            if whenOption == .pickTime {
                VStack(spacing: 0) {
                    Rectangle()
                        .fill(Color.wrHairline)
                        .frame(height: 1)
                        .padding(.bottom, 6)

                    DatePicker(
                        "Due date",
                        selection: $pickedDate,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                    .tint(Color.wrAccent)
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipShape(cardShape)
        .wrCardSurface(colorScheme: colorScheme, shape: cardShape)
    }

    private var repeatSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Rectangle()
                .fill(Color.wrHairline)
                .frame(height: 1)

            HStack(spacing: 12) {
                Text("Repeat")
                    .font(.body)
                    .foregroundStyle(isDateSelected ? Color.wrInk : Color.wrMuted)

                Spacer(minLength: 8)

                Menu {
                    Button {
                        selectRepeatPreset(nil)
                    } label: {
                        if repeatRule == nil {
                            Label("Never", systemImage: "checkmark")
                        } else {
                            Text("Never")
                        }
                    }

                    ForEach(Self.repeatPresets, id: \.title) { preset in
                        Button {
                            selectRepeatPreset(preset.rule)
                        } label: {
                            if !isCustomRepeat, let current = repeatRule, Self.matchesPreset(preset, rule: current) {
                                Label(preset.title, systemImage: "checkmark")
                            } else {
                                Text(preset.title)
                            }
                        }
                    }

                    Divider()

                    Button {
                        selectCustomRepeat()
                    } label: {
                        if isCustomRepeat {
                            Label("Custom…", systemImage: "checkmark")
                        } else {
                            Text("Custom…")
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(repeatMenuLabel)
                            .font(.subheadline.weight(.medium))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(isDateSelected ? Color.wrAccent : Color.wrMuted)
                    .frame(minHeight: 44, alignment: .trailing)
                    .contentShape(Rectangle())
                }
                .disabled(!isDateSelected)
            }
            .padding(.vertical, -6)

            if !isDateSelected {
                Text("Pick a date to repeat")
                    .font(.caption)
                    .foregroundStyle(Color.wrMuted)
            } else if isCustomRepeat {
                VStack(alignment: .leading, spacing: 10) {
                    Stepper(value: $customEvery, in: 1...99) {
                        Text("Every \(customEvery)")
                            .font(.subheadline.weight(.medium).monospacedDigit())
                            .foregroundStyle(Color.wrInk)
                    }

                    Picker("Repeat unit", selection: $customUnit) {
                        ForEach(CustomRepeatUnit.allCases) { unit in
                            Text(unit.title).tag(unit)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityLabel("Repeat unit")
                }
                .padding(.top, 4)
                .transition(.opacity)
            } else if let skips = repeatRule?.skipsCaption() {
                Text(skips)
                    .font(.caption)
                    .foregroundStyle(Color.wrMuted)
            }
        }
    }

    private func selectRepeatPreset(_ rule: RepeatRule?) {
        let resolved: RepeatRule?
        if let rule, rule.unit == .weekday {
            resolved = RepeatRule(unit: .weekday, every: 1, weekend: weekendDays)
        } else {
            resolved = rule
        }
        withAnimation(pickerAnimation) {
            isCustomRepeat = false
            repeatRule = resolved
        }
    }

    private func selectCustomRepeat() {
        if let existing = repeatRule {
            customEvery = min(99, max(1, existing.every))
            customUnit = CustomRepeatUnit(ruleUnit: existing.unit)
        }
        withAnimation(pickerAnimation) {
            isCustomRepeat = true
            repeatRule = RepeatRule(unit: customUnit.ruleUnit, every: customEvery)
        }
    }

    private func whenChip(_ label: String, option: WhenOption) -> some View {
        let isSelected = (whenOption == option)
        return Button {
            selectWhenOption(option)
        } label: {
            Text(label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(isSelected ? Color.wrOnAccent : Color.wrInk)
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .background(
                    Capsule().fill(isSelected ? Color.wrAccent : Color.wrRaised)
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func selectWhenOption(_ option: WhenOption) {
        if option == .pickTime {
            focusedField = nil
            focusedSubtask = nil
            if let existing = selectedDate {
                pickedDate = existing
            }
        }
        withAnimation(pickerAnimation) {
            whenOption = option
        }
    }

    private func deleteCard(for reminder: Reminder) -> some View {
        Button(role: .destructive) {
            dismiss()
            onDelete?(reminder)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "trash")
                Text("Delete Reminder")
            }
            .font(.body.weight(.semibold))
            .foregroundStyle(Color.wrOverdue)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .wrCardSurface(colorScheme: colorScheme, shape: cardShape)
    }

    private func save() {
        guard !isSaveDisabled else { return }
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)

        let savedDue = currentDueInput
        let savedRepeat: RepeatRule?
        if case .date = savedDue {
            savedRepeat = repeatRule
        } else {
            savedRepeat = nil
        }

        let cleanedSubtasks = subtasks.compactMap { subtask -> Subtask? in
            let cleanTitle = ReminderLine.sanitizeField(subtask.title)
            guard !cleanTitle.isEmpty else { return nil }
            return Subtask(id: subtask.id, title: cleanTitle, done: subtask.done)
        }

        let draft = ReminderDraftInput(
            title: title,
            notes: notes,
            due: savedDue,
            repeatRule: savedRepeat,
            subtasks: cleanedSubtasks
        )
        dismiss()
        onSave(draft)
    }

    // MARK: - Date Presets

    private static func laterTodayDate(from now: Date) -> Date? {
        let cal = Calendar.current
        let target = now.addingTimeInterval(3600)
        guard cal.isDate(target, inSameDayAs: now) else { return nil }

        let comps = cal.dateComponents([.hour, .minute, .second], from: target)
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0
        let second = comps.second ?? 0
        let totalMinutes = hour * 60 + minute + (second > 0 ? 1 : 0)
        let roundedMinutes = ((totalMinutes + 14) / 15) * 15
        guard roundedMinutes <= 23 * 60 + 45 else { return nil }

        let startOfToday = cal.startOfDay(for: now)
        return cal.date(
            bySettingHour: roundedMinutes / 60,
            minute: roundedMinutes % 60,
            second: 0,
            of: startOfToday
        )
    }

    private static func tomorrowDate(from now: Date) -> Date {
        let cal = Calendar.current
        let startOfToday = cal.startOfDay(for: now)
        let tomorrow = cal.date(byAdding: .day, value: 1, to: startOfToday) ?? now
        return cal.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) ?? tomorrow
    }

    private static func nextWeekDate(from now: Date) -> Date {
        let cal = Calendar.current
        let startOfToday = cal.startOfDay(for: now)
        let weekday = cal.component(.weekday, from: now)
        let daysUntilMonday = (9 - weekday) % 7
        let delta = daysUntilMonday == 0 ? 7 : daysUntilMonday
        let nextMonday = cal.date(byAdding: .day, value: delta, to: startOfToday) ?? now
        return cal.date(bySettingHour: 9, minute: 0, second: 0, of: nextMonday) ?? nextMonday
    }
}

private struct ChipFlowLayout: Layout {
    let horizontalSpacing: CGFloat
    let verticalSpacing: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache _: inout ()
    ) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            totalWidth = max(totalWidth, currentX + size.width)
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }

        return CGSize(
            width: proposal.width ?? totalWidth,
            height: currentY + rowHeight
        )
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal _: ProposedViewSize,
        subviews: Subviews,
        cache _: inout ()
    ) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                anchor: .topLeading,
                proposal: ProposedViewSize(size)
            )
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
