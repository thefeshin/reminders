import SwiftUI
import UIKit

private struct CompletedDayGroup: Identifiable, Equatable {
    let id: String
    let title: String
    var entries: [CompletedEntry]

    static func group(_ entries: [CompletedEntry], now: Date) -> [CompletedDayGroup] {
        var result: [CompletedDayGroup] = []
        for entry in entries {
            let id: String
            if let date = entry.completedAt {
                id = "day-\(Format.isoDay(date))"
            } else {
                id = "earlier"
            }
            let title = Format.completedDayTitle(entry.completedAt, relativeTo: now)
            if result.last?.id == id {
                result[result.count - 1].entries.append(entry)
            } else {
                result.append(CompletedDayGroup(id: id, title: title, entries: [entry]))
            }
        }
        return result
    }
}

struct CompletedListView: View {
    @ObservedObject var model: RemindersViewModel
    @ObservedObject var settings: AppSettings = .shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expandedLines: Set<String> = []
    @State private var isClearConfirmationPresented = false
    @StateObject private var swipeCoordinator = SwipeRowCoordinator()

    private var groups: [CompletedDayGroup] {
        CompletedDayGroup.group(model.completed, now: model.now)
    }

    private var expandAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.32)
    }

    private var rowTransition: AnyTransition {
        let appear: AnyTransition = reduceMotion
            ? .opacity
            : .opacity.combined(with: .scale(scale: 0.98))
        return .asymmetric(
            insertion: appear.animation(.smooth(duration: 0.25).delay(0.1)),
            removal: .opacity.animation(.easeOut(duration: 0.14))
        )
    }

    private var clearDialogTitle: String {
        let count = model.completed.count
        return count == 1
            ? "Clear 1 completed reminder?"
            : "Clear \(count) completed reminders?"
    }

    var body: some View {
        ZStack {
            Color.wrCanvas
                .ignoresSafeArea()

            if model.completed.isEmpty {
                ContentUnavailableView {
                    Label("No completed reminders", systemImage: "checkmark.circle")
                        .foregroundStyle(Color.wrInk)
                } description: {
                    Text("Reminders you mark done will appear here.")
                        .foregroundStyle(Color.wrMuted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(groups) { group in
                            groupSection(
                                group,
                                isFirst: group.id == groups.first?.id
                            )
                            .transition(rowTransition)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentMargins(.bottom, 96, for: .scrollContent)
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    geometry.contentOffset.y
                } action: { oldY, newY in
                    if abs(newY - oldY) > 2 {
                        swipeCoordinator.resetAll()
                    }
                }
                .simultaneousGesture(
                    TapGesture().onEnded {
                        swipeCoordinator.resetAll()
                    }
                )
                .refreshable {
                    await model.refresh(userInitiated: true)
                }
                .transition(.opacity)
            }
        }
        .navigationTitle("Completed")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !model.completed.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Clear") {
                        isClearConfirmationPresented = true
                    }
                    .foregroundStyle(Color.wrOverdue)
                }
            }
        }
        .confirmationDialog(
            clearDialogTitle,
            isPresented: $isClearConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button("Clear Completed", role: .destructive) {
                model.clearCompleted()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently deletes all completed reminders. A backup is saved on this iPhone.")
        }
        .onChange(of: model.completed) { _, newEntries in
            let validLines = Set(newEntries.map(\.line))
            let pruned = expandedLines.intersection(validLines)
            if pruned != expandedLines {
                expandedLines = pruned
            }
        }
        #if DEBUG
        .task {
            if DebugLaunchOptions.expandFirst, let first = model.completed.first {
                expandedLines.insert(first.line)
            }
        }
        #endif
    }

    private func groupSection(_ group: CompletedDayGroup, isFirst: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(group.title)
                    .font(.system(.title3, design: .serif, weight: .semibold))
                    .foregroundStyle(Color.wrInk)

                Spacer(minLength: 8)

                Text("\(group.entries.count)")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Color.wrMuted)
                    .contentTransition(.numericText())
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 6)

            VStack(spacing: 4) {
                ForEach(group.entries) { entry in
                    CompletedRowView(
                        entry: entry,
                        now: model.now,
                        isExpanded: expandedLines.contains(entry.line),
                        swipeEnabled: settings.swipeEnabled,
                        swipeCoordinator: swipeCoordinator,
                        onToggleExpand: {
                            swipeCoordinator.resetAll()
                            withAnimation(expandAnimation) {
                                if expandedLines.contains(entry.line) {
                                    expandedLines.remove(entry.line)
                                } else {
                                    expandedLines.insert(entry.line)
                                }
                            }
                        },
                        onRestore: {
                            expandedLines.remove(entry.line)
                            model.restore(entry)
                        },
                        onDeletePermanently: {
                            expandedLines.remove(entry.line)
                            model.deletePermanently(entry)
                        }
                    )
                    .transition(rowTransition)
                }
            }
        }
        .padding(.top, isFirst ? 16 : 26)
    }
}

private struct CompletedRowView: View {
    let entry: CompletedEntry
    let now: Date
    let isExpanded: Bool
    let swipeEnabled: Bool
    let swipeCoordinator: SwipeRowCoordinator
    let onToggleExpand: () -> Void
    let onRestore: () -> Void
    let onDeletePermanently: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var hasSubtasks: Bool {
        !entry.subtasks.isEmpty
    }

    private var hasDetails: Bool {
        !entry.notes.isEmpty || hasSubtasks
    }

    var body: some View {
        SwipeableRow(
            id: entry.line,
            coordinator: swipeCoordinator,
            isEnabled: swipeEnabled,
            isExpanded: isExpanded,
            leftAction: .deletePermanently(perform: onDeletePermanently),
            rightAction: .restore(perform: onRestore),
            resetKey: entry.line,
            demoSpec: nil
        ) {
            headerRow
        } expandedContent: {
            expandedContent
                .transition(.opacity)
        } contextMenu: {
            Button(action: triggerRestore) {
                Label("Restore", systemImage: "arrow.uturn.backward")
            }

            Button {
                UIPasteboard.general.string = entry.title
            } label: {
                Label("Copy Title", systemImage: "doc.on.doc")
            }

            Divider()

            Button(role: .destructive, action: onDeletePermanently) {
                Label("Delete Permanently", systemImage: "trash")
            }
        }
    }

    private var headerRow: some View {
        HStack(alignment: .top, spacing: 14) {
            Button(action: triggerRestore) {
                ZStack {
                    Circle()
                        .fill(Color.wrSuccess)

                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.wrOnAccent)
                }
                .frame(width: 24, height: 24)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(-10)
            .padding(.top, 1)
            .accessibilityLabel("Restore \(entry.title)")
            .accessibilityHint("Double tap to move back to reminders")

            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.wrMuted)
                        .strikethrough(true, color: Color.wrMuted)
                        .lineLimit(isExpanded ? nil : 2)
                        .multilineTextAlignment(.leading)

                    captionLine
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if !entry.notes.isEmpty {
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
    private var captionLine: some View {
        if !hasSubtasks {
            captionText
        } else if dynamicTypeSize.isAccessibilitySize {
            wrappedCaptionLine
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    captionText
                        .lineLimit(1)

                    subtaskChip
                }

                wrappedCaptionLine
            }
        }
    }

    private var wrappedCaptionLine: some View {
        VStack(alignment: .leading, spacing: 4) {
            captionText
            subtaskChip
        }
    }

    private var captionText: some View {
        Text(Format.completedCaption(for: entry, relativeTo: now))
            .font(.footnote.monospacedDigit())
            .foregroundStyle(Color.wrMuted)
    }

    private var subtaskChip: some View {
        let doneCount = entry.subtasks.filter(\.done).count
        let totalCount = entry.subtasks.count
        return HStack(spacing: 3) {
            Image(systemName: "checklist")
            Text("\(doneCount)/\(totalCount)")
                .monospacedDigit()
        }
        .font(.caption)
        .foregroundStyle(Color.wrMuted)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(doneCount) of \(totalCount) subtasks done")
    }

    private var expandedContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if hasDetails {
                Rectangle()
                    .fill(Color.wrHairline)
                    .frame(height: 1)
                    .padding(.vertical, 12)

                if hasSubtasks {
                    subtasksList
                }

                if hasSubtasks && !entry.notes.isEmpty {
                    Rectangle()
                        .fill(Color.wrHairline.opacity(0.75))
                        .frame(height: 1)
                        .padding(.vertical, 10)
                }

                if !entry.notes.isEmpty {
                    MarkdownNotesView(
                        notes: entry.notes,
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
                Button(action: triggerRestore) {
                    Label("Restore", systemImage: "arrow.uturn.backward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.wrInk)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(Capsule().fill(Color.wrRaised))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button(action: onDeletePermanently) {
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

    private var subtasksList: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(entry.subtasks) { subtask in
                HStack(alignment: .center, spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(subtask.done ? Color.wrSuccess.opacity(0.75) : Color.clear)

                        Circle()
                            .strokeBorder(
                                subtask.done ? Color.wrSuccess.opacity(0.75) : Color.wrMuted.opacity(0.45),
                                lineWidth: 1.5
                            )

                        if subtask.done {
                            Image(systemName: "checkmark")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Color.wrOnAccent)
                        }
                    }
                    .frame(width: 18, height: 18)

                    Text(subtask.title)
                        .font(.subheadline)
                        .foregroundStyle(Color.wrMuted)
                        .strikethrough(subtask.done, color: Color.wrMuted)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func triggerRestore() {
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)
        onRestore()
    }
}
