import SwiftUI
import UIKit

struct ReminderRowView: View {
    let reminder: Reminder
    let now: Date
    let isDue: Bool
    let isExpanded: Bool
    let isCompleting: Bool
    let isPendingRemoval: Bool
    let swipeEnabled: Bool
    let swipeLeftAction: SwipeAction
    let swipeRightAction: SwipeAction
    let swipeCoordinator: SwipeRowCoordinator
    let swipeDemo: SwipeDemoSpec?
    let onToggleExpand: () -> Void
    let onComplete: () -> Void
    let onSwipeComplete: () -> Void
    let onToggleSubtask: (String, Bool) -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var nowRaw: String {
        Format.rawMinute(now)
    }

    private var isWithin24Hours: Bool {
        reminder.isWithin24Hours(at: now, nowRaw: nowRaw)
    }

    private var ringStrokeStyle: AnyShapeStyle {
        if isDue { return AnyShapeStyle(Color.wrOverdue) }
        if isWithin24Hours { return AnyShapeStyle(Color.wrSoon) }
        return AnyShapeStyle(Color.wrMuted.opacity(0.45))
    }

    private var urgencyColor: Color {
        if isDue { return Color.wrOverdue }
        if isWithin24Hours { return Color.wrSoon }
        return Color.wrMuted
    }

    private var hasMetadataChips: Bool {
        reminder.repeatRule != nil || !reminder.subtasks.isEmpty
    }

    private var leftSwipeRowAction: SwipeRowAction {
        .forReminder(
            swipeLeftAction,
            onMarkDone: onSwipeComplete,
            onDelete: onDelete,
            onEdit: onEdit
        )
    }

    private var rightSwipeRowAction: SwipeRowAction {
        .forReminder(
            swipeRightAction,
            onMarkDone: onSwipeComplete,
            onDelete: onDelete,
            onEdit: onEdit
        )
    }

    var body: some View {
        SwipeableRow(
            id: reminder.id,
            coordinator: swipeCoordinator,
            isEnabled: swipeEnabled && !isCompleting && !isPendingRemoval,
            isExpanded: isExpanded,
            leftAction: leftSwipeRowAction,
            rightAction: rightSwipeRowAction,
            resetKey: reminder.dueRaw,
            demoSpec: swipeDemo
        ) {
            headerRow
        } expandedContent: {
            expandedContent
                .transition(.opacity)
        } contextMenu: {
            Button(action: onEdit) {
                Label("Edit…", systemImage: "pencil")
            }

            Button(action: onComplete) {
                Label("Mark Done", systemImage: "checkmark.circle")
            }
            .disabled(isCompleting)

            Button {
                UIPasteboard.general.string = reminder.title
            } label: {
                Label("Copy Title", systemImage: "doc.on.doc")
            }

            let commands = reminder.codeCommands
            ForEach(Array(commands.enumerated()), id: \.offset) { index, command in
                Button {
                    UIPasteboard.general.string = command
                } label: {
                    Label(
                        commands.count == 1 ? "Copy Command" : "Copy Command \(index + 1)",
                        systemImage: "terminal"
                    )
                }
            }

            Divider()

            Button(role: .destructive, action: onDelete) {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private var headerRow: some View {
        HStack(alignment: .top, spacing: 14) {
            Button(action: onComplete) {
                completionRing
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(-10)
            .padding(.top, 1)
            .disabled(isCompleting)
            .accessibilityLabel("Mark Done")
            .sensoryFeedback(.success, trigger: isCompleting) { _, newValue in
                newValue
            }

            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(reminder.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(isCompleting ? Color.wrMuted : Color.wrInk)
                        .strikethrough(isCompleting, color: Color.wrMuted)
                        .lineLimit(isExpanded ? nil : 2)
                        .multilineTextAlignment(.leading)

                    scheduleLine
                        .opacity(isCompleting ? 0.55 : 1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if !reminder.notes.isEmpty {
                    Image(systemName: "text.alignleft")
                        .font(.footnote)
                        .foregroundStyle(Color.wrMuted)
                        .padding(.top, 3)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                onToggleExpand()
            }
        }
    }

    @ViewBuilder
    private var scheduleLine: some View {
        if !hasMetadataChips {
            scheduleTimeLabel
        } else if dynamicTypeSize.isAccessibilitySize {
            wrappedScheduleLine
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    scheduleTimeLabel
                        .lineLimit(1)

                    metadataChips(allowTruncate: false)
                }

                wrappedScheduleLine
            }
        }
    }

    private var wrappedScheduleLine: some View {
        VStack(alignment: .leading, spacing: 4) {
            scheduleTimeLabel

            HStack(spacing: 10) {
                metadataChips(allowTruncate: true)
            }
        }
    }

    private var scheduleTimeLabel: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(urgencyColor)
                .frame(width: 6, height: 6)

            Text(Format.schedule(for: reminder, now: now))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(urgencyColor)
                .contentTransition(.numericText())
        }
    }

    @ViewBuilder
    private func metadataChips(allowTruncate: Bool) -> some View {
        if let rule = reminder.repeatRule {
            let skips = rule.skipsCaption()
            let repeatText = skips.map { "\(rule.shortLabel) · \($0)" } ?? rule.shortLabel
            let a11yText = skips.map { "Repeats \(rule.shortLabel), \($0)" } ?? "Repeats \(rule.shortLabel)"

            HStack(spacing: 3) {
                Image(systemName: "repeat")
                Text(repeatText)
                    .lineLimit(1)
            }
            .font(.caption)
            .foregroundStyle(Color.wrMuted)
            .fixedSize(horizontal: !allowTruncate, vertical: false)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(a11yText)
        }

        if !reminder.subtasks.isEmpty {
            let doneCount = reminder.subtasks.filter(\.done).count
            let totalCount = reminder.subtasks.count
            let allDone = doneCount == totalCount

            HStack(spacing: 3) {
                Image(systemName: "checklist")
                Text("\(doneCount)/\(totalCount)")
                    .monospacedDigit()
            }
            .font(.caption.weight(allDone ? .semibold : .regular))
            .foregroundStyle(allDone ? Color.wrAccent : Color.wrMuted)
            .contentTransition(.numericText())
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(doneCount) of \(totalCount) subtasks done")
        }
    }

    private var completionRing: some View {
        ZStack {
            Circle()
                .fill(
                    isCompleting
                        ? Color.wrSuccess
                        : (isDue ? Color.wrOverdue.opacity(0.12) : Color.clear)
                )

            Circle()
                .strokeBorder(
                    isCompleting ? AnyShapeStyle(Color.wrSuccess) : ringStrokeStyle,
                    lineWidth: 1.5
                )

            if isCompleting {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.wrOnAccent)
                    .contentTransition(.symbolEffect(.replace))
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .frame(width: 24, height: 24)
    }

    private var expandedContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if reminder.hasDetails {
                Rectangle()
                    .fill(Color.wrHairline)
                    .frame(height: 1)
                    .padding(.vertical, 12)

                if !reminder.subtasks.isEmpty {
                    subtasksChecklist
                }

                if !reminder.subtasks.isEmpty && !reminder.notes.isEmpty {
                    Rectangle()
                        .fill(Color.wrHairline.opacity(0.75))
                        .frame(height: 1)
                        .padding(.vertical, 10)
                }

                if !reminder.notes.isEmpty {
                    MarkdownNotesView(
                        notes: reminder.notes,
                        style: .phone,
                        onCopy: { text in
                            UIPasteboard.general.string = text
                        }
                    )
                }
            }

            Rectangle()
                .fill(Color.wrHairline)
                .frame(height: 1)
                .padding(.vertical, 12)

            HStack(spacing: 10) {
                Button(action: onEdit) {
                    Label("Edit", systemImage: "pencil")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.wrInk)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(Capsule().fill(Color.wrRaised))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button(action: onDelete) {
                    Label("Delete", systemImage: "trash")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.wrOverdue)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(Capsule().fill(Color.wrRaised))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, 38)
            .padding(.vertical, -7)
        }
    }

    private var subtasksChecklist: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(reminder.subtasks) { subtask in
                Button {
                    onToggleSubtask(subtask.id, !subtask.done)
                } label: {
                    HStack(alignment: .center, spacing: 12) {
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

                        Text(subtask.title)
                            .font(.subheadline)
                            .foregroundStyle(subtask.done ? Color.wrMuted : Color.wrInk)
                            .strikethrough(subtask.done, color: Color.wrMuted)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 10)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.6), trigger: subtask.done)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(subtask.title), \(subtask.done ? "done" : "not done")")
                .accessibilityHint("Double tap to toggle")
            }
        }
    }
}
