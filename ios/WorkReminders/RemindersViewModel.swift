import Combine
import Foundation
import SwiftUI
import UIKit

struct UndoToast: Equatable, Identifiable {
    enum Kind: Equatable {
        case reinsert(line: String, index: Int)
        case restore(id: String, line: String)
        case undoCompleteKeepingRemoved(line: String, index: Int, completedLine: String)
        case undoCompleteKeepingAdvanced(id: String, oldLine: String, completedLine: String)
        case reappendCompleted(line: String)
    }

    let id = UUID()
    let kind: Kind
    let message: String
    let systemImage: String
}

enum ComposerMode: Identifiable, Equatable {
    case new
    case edit(Reminder)

    var id: String {
        switch self {
        case .new:
            return "new"
        case .edit(let reminder):
            return "edit-\(reminder.id)"
        }
    }
}

enum ReminderDueInput: Equatable, Sendable {
    case date(Date)
    case undated
    case keepRaw(String)
}

struct ReminderDraftInput: Equatable, Sendable {
    let title: String
    let notes: String
    let due: ReminderDueInput
    let repeatRule: RepeatRule?
    let subtasks: [Subtask]
}

enum FolderMergeChoice {
    case merge
    case useFolder
    case useDevice
}

struct PendingFolderMerge: Equatable {
    let candidate: FolderSource
    let folderText: String
    let currentText: String
    let folderCount: Int
    let deviceCount: Int
    let mergedText: String
    let mergedCount: Int
    let folderCompletedText: String
    let currentCompletedText: String
    let mergedCompletedText: String
    let isDebugDirect: Bool

    var folderName: String {
        candidate.folderName
    }

    var message: String {
        let folderPart = folderCount == 1 ? "1 reminder" : "\(folderCount) reminders"
        return "The folder has \(folderPart) and this iPhone has \(deviceCount). How should they be combined?"
    }
}

struct ScrollToReminderTarget: Equatable {
    let id = UUID()
    let reminderID: String
}

enum RemindersLoadState: Equatable {
    case loading
    case loaded
    case missingFile(folderName: String)
    case error(String)
}

@MainActor
final class RemindersViewModel: ObservableObject {
    @Published var state: RemindersLoadState = .loading
    @Published var folderSource: FolderSource?
    @Published var reminders: [Reminder] = []
    @Published var completed: [CompletedEntry] = []
    @Published var now: Date = Date()
    @Published var expandedIDs: Set<String> = []
    @Published var completingIDs: Set<String> = []
    @Published private(set) var pendingRemovalIDs: Set<String> = []
    @Published var undoToast: UndoToast?
    @Published var writeErrorMessage: String?
    @Published var isFolderPickerPresented = false
    @Published var isStopSyncingConfirmationPresented = false
    @Published var isSettingsPresented = false
    @Published var isCompletedPresented = false
    @Published var composerMode: ComposerMode?
    @Published var pendingFolderMerge: PendingFolderMerge?
    @Published var scrollToReminderTarget: ScrollToReminderTarget?
    @Published var lastSyncedAt: Date?
    @Published var syncFooter: CloudSyncFooter?

    private let store: ReminderFileStore
    private let notifications: NotificationManager
    private let settings: AppSettings
    private var didApplyInitialExpand = false
    private var hasCompletedFirstLoad = false
    private var isPollingEnabled = false
    private var lastKnownReminders: [Reminder] = []
    private var lastKnownCompleted: [CompletedEntry] = []
    private var lastLocalWriteAt: Date?
    private var lastDownloadFreshness: CloudFreshness = .notCloud
    private var pendingUpserts: [String: Reminder] = [:]
    private var pendingMutationTokens: [String: UUID] = [:]
    private var completingTasks: [String: Task<Void, Never>] = [:]
    private var inFlightRefresh: (id: UUID, task: Task<Void, Never>, userInitiated: Bool)?
    private var uploadFollowUp: (id: UUID, task: Task<Void, Never>)?
    private var undoDismissTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    #if DEBUG
    private var demoTask: Task<Void, Never>?
    #endif

    init(
        store: ReminderFileStore = .shared,
        notifications: NotificationManager = .shared,
        settings: AppSettings? = nil
    ) {
        self.store = store
        self.notifications = notifications
        self.settings = settings ?? .shared

        switch store.resolveInitialFolder() {
        case .success(let source?):
            self.folderSource = source
            self.state = .loading
        case .success(nil):
            self.folderSource = .local(ReminderFileStore.localDirectory())
            self.state = .loading
        case .failure(let error):
            self.folderSource = nil
            self.state = .error(error.localizedDescription)
        }
    }

    private var reduceMotion: Bool {
        UIAccessibility.isReduceMotionEnabled
    }

    private var expandAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.32)
    }

    private var listUpdateAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.22) : .smooth(duration: 0.35)
    }

    private var completeRingAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.18) : .snappy(duration: 0.22, extraBounce: 0)
    }

    var sections: [ReminderSection] {
        ReminderSection.group(reminders, now: now)
    }

    var firstExpandableID: String? {
        for section in sections {
            if let match = section.reminders.first(where: \.hasDetails) {
                return match.id
            }
        }
        return sections.first?.reminders.first?.id
    }

    func toggleExpanded(_ id: String) {
        withAnimation(expandAnimation) {
            if expandedIDs.contains(id) {
                expandedIDs.remove(id)
            } else {
                expandedIDs.insert(id)
            }
        }
    }

    func presentNewComposer() {
        composerMode = .new
    }

    func presentEditComposer(for reminder: Reminder) {
        composerMode = .edit(reminder)
    }

    func reconcileNotifications() {
        let snapshot = reminders
        let currentNow = Date()
        Task {
            await notifications.reconcile(reminders: snapshot, now: currentNow)
        }
    }

    // MARK: - CRUD Mutations

    private static func buildMeta(
        from draft: ReminderDraftInput,
        preserving unknownFields: [String: MetaJSONValue] = [:]
    ) -> ReminderMeta {
        let effectiveRepeat: RepeatRule?
        if case .date = draft.due {
            effectiveRepeat = draft.repeatRule
        } else {
            effectiveRepeat = nil
        }

        var seenIDs = Set<String>()
        var cleanSubtasks: [Subtask] = []
        for subtask in draft.subtasks {
            let cleanTitle = ReminderLine.sanitizeField(subtask.title)
            guard !cleanTitle.isEmpty else { continue }
            let finalID: String
            if !subtask.id.isEmpty && !seenIDs.contains(subtask.id) {
                finalID = subtask.id
            } else {
                finalID = Subtask.makeID(existing: seenIDs)
            }
            seenIDs.insert(finalID)
            cleanSubtasks.append(Subtask(id: finalID, title: cleanTitle, done: subtask.done))
        }

        return ReminderMeta(
            repeatRule: effectiveRepeat,
            subtasks: cleanSubtasks,
            unknownFields: unknownFields
        )
    }

    func add(_ draft: ReminderDraftInput) {
        guard let source = folderSource else { return }
        let cleanTitle = ReminderLine.sanitizeField(draft.title)
        guard !cleanTitle.isEmpty else { return }

        var existingIDs = Set(reminders.map(\.id))
        existingIDs.formUnion(pendingUpserts.keys)
        let id = ReminderLine.makeID(title: cleanTitle, existingIDs: existingIDs)
        let meta = Self.buildMeta(from: draft)
        let dueDate: Date?
        switch draft.due {
        case .date(let date):
            dueDate = date
        case .undated, .keepRaw:
            dueDate = nil
        }
        let line = ReminderLine.make(id: id, due: dueDate, title: cleanTitle, notes: draft.notes, meta: meta)
        guard let optimistic = ReminderParser.parseReminders(from: line + "\n").first else { return }

        let token = UUID()
        pendingMutationTokens[id] = token
        pendingRemovalIDs.remove(id)
        pendingUpserts[id] = optimistic

        let currentNow = Date()
        let minuteChanged = Format.rawMinute(currentNow) != Format.rawMinute(now)
        let updatedList = Self.sortReminders(reminders.filter { $0.id != id } + [optimistic])

        withAnimation(listUpdateAnimation) {
            reminders = updatedList
            if minuteChanged {
                now = currentNow
            }
            if state != .loaded {
                state = .loaded
            }
        }
        lastKnownReminders = updatedList
        scrollToReminderTarget = ScrollToReminderTarget(reminderID: id)

        Task {
            do {
                let persisted = try await store.addReminder(line: line, in: source)
                if pendingMutationTokens[id] == token {
                    pendingUpserts.removeValue(forKey: id)
                    pendingMutationTokens.removeValue(forKey: id)
                }
                guard folderSource == source else { return }

                let merged = applyPendingMutations(to: persisted)
                let finishedNow = Date()
                applyListUpdate(merged, now: finishedNow)
                noteSuccessfulWrite(for: source, at: finishedNow)
                await notifications.reconcile(reminders: merged, now: finishedNow)
            } catch {
                if pendingMutationTokens[id] == token {
                    pendingUpserts.removeValue(forKey: id)
                    pendingMutationTokens.removeValue(forKey: id)
                }
                guard folderSource == source else { return }

                withAnimation(listUpdateAnimation) {
                    reminders.removeAll { $0.id == id }
                    expandedIDs.remove(id)
                }
                lastKnownReminders = reminders
                writeErrorMessage = error.localizedDescription
            }
        }
    }

    func update(_ reminder: Reminder, with draft: ReminderDraftInput) {
        guard let source = folderSource else { return }
        let cleanTitle = ReminderLine.sanitizeField(draft.title)
        guard !cleanTitle.isEmpty else { return }

        let meta = Self.buildMeta(from: draft, preserving: reminder.meta.unknownFields)
        let line: String
        switch draft.due {
        case .date(let date):
            line = ReminderLine.make(
                id: reminder.id,
                due: date,
                title: cleanTitle,
                notes: draft.notes,
                meta: meta,
                extraColumns: reminder.extraColumns
            )
        case .undated:
            line = ReminderLine.make(
                id: reminder.id,
                due: nil,
                title: cleanTitle,
                notes: draft.notes,
                meta: meta,
                extraColumns: reminder.extraColumns
            )
        case .keepRaw(let raw):
            line = ReminderLine.make(
                id: reminder.id,
                dueRaw: raw,
                title: cleanTitle,
                notes: draft.notes,
                meta: meta,
                extraColumns: reminder.extraColumns
            )
        }
        guard let optimistic = ReminderParser.parseReminders(from: line + "\n").first else { return }

        let previousReminder = reminder
        let token = UUID()
        pendingMutationTokens[reminder.id] = token
        pendingRemovalIDs.remove(reminder.id)
        pendingUpserts[reminder.id] = optimistic

        let currentNow = Date()
        let minuteChanged = Format.rawMinute(currentNow) != Format.rawMinute(now)
        let updatedList = Self.sortReminders(reminders.filter { $0.id != reminder.id } + [optimistic])

        withAnimation(listUpdateAnimation) {
            reminders = updatedList
            if minuteChanged {
                now = currentNow
            }
        }
        lastKnownReminders = updatedList

        Task {
            do {
                let persisted = try await store.updateReminder(id: reminder.id, line: line, in: source)
                if pendingMutationTokens[reminder.id] == token {
                    pendingUpserts.removeValue(forKey: reminder.id)
                    pendingMutationTokens.removeValue(forKey: reminder.id)
                }
                guard folderSource == source else { return }

                let merged = applyPendingMutations(to: persisted)
                let finishedNow = Date()
                applyListUpdate(merged, now: finishedNow)
                noteSuccessfulWrite(for: source, at: finishedNow)
                await notifications.reconcile(reminders: merged, now: finishedNow)
            } catch {
                if pendingMutationTokens[reminder.id] == token {
                    pendingUpserts.removeValue(forKey: reminder.id)
                    pendingMutationTokens.removeValue(forKey: reminder.id)
                }
                guard folderSource == source else { return }

                let reverted = Self.sortReminders(
                    reminders.filter { $0.id != previousReminder.id } + [previousReminder]
                )
                withAnimation(listUpdateAnimation) {
                    reminders = reverted
                }
                lastKnownReminders = reverted
                writeErrorMessage = error.localizedDescription
            }
        }
    }

    func setSubtask(_ reminder: Reminder, subtaskID: String, done: Bool) {
        guard let source = folderSource else { return }
        guard !pendingRemovalIDs.contains(reminder.id) else { return }

        let current = reminders.first(where: { $0.id == reminder.id }) ?? reminder
        guard let subIndex = current.subtasks.firstIndex(where: { $0.id == subtaskID }) else {
            return
        }

        var updatedSubtasks = current.subtasks
        updatedSubtasks[subIndex].done = done
        var updatedMeta = current.meta
        updatedMeta.subtasks = updatedSubtasks
        let optimistic = Reminder(
            id: current.id,
            dueRaw: current.dueRaw,
            dueDate: current.dueDate,
            title: current.title,
            details: current.details,
            notes: current.notes,
            meta: updatedMeta,
            extraColumns: current.extraColumns
        )

        let previousReminder = current
        let token = UUID()
        pendingMutationTokens[current.id] = token
        pendingUpserts[current.id] = optimistic

        let updatedList = Self.sortReminders(reminders.filter { $0.id != current.id } + [optimistic])
        withAnimation(.easeInOut(duration: 0.16)) {
            reminders = updatedList
        }
        lastKnownReminders = updatedList

        Task {
            do {
                let result = try await store.mutateReminder(id: current.id, in: source) { line in
                    line.settingSubtask(id: subtaskID, done: done)
                }
                let isLatest = (pendingMutationTokens[current.id] == token)
                if isLatest {
                    pendingUpserts.removeValue(forKey: current.id)
                    pendingMutationTokens.removeValue(forKey: current.id)
                }
                guard folderSource == source else { return }

                if let result {
                    let merged = applyPendingMutations(to: result.reminders)
                    let finishedNow = Date()
                    applyListUpdate(merged, now: finishedNow)
                    noteSuccessfulWrite(for: source, at: finishedNow)
                    await notifications.reconcile(reminders: merged, now: finishedNow)
                } else if isLatest {
                    await refresh(userInitiated: false)
                }
            } catch {
                let isLatest = (pendingMutationTokens[current.id] == token)
                if isLatest {
                    pendingUpserts.removeValue(forKey: current.id)
                    pendingMutationTokens.removeValue(forKey: current.id)
                }
                guard folderSource == source else { return }

                if isLatest {
                    let reverted = Self.sortReminders(
                        reminders.filter { $0.id != previousReminder.id } + [previousReminder]
                    )
                    withAnimation(listUpdateAnimation) {
                        reminders = reverted
                    }
                    lastKnownReminders = reverted
                }
                writeErrorMessage = error.localizedDescription
            }
        }
    }

    func complete(_ reminder: Reminder) {
        guard folderSource != nil,
              !completingIDs.contains(reminder.id),
              !pendingRemovalIDs.contains(reminder.id) else {
            return
        }

        withAnimation(completeRingAnimation) {
            _ = completingIDs.insert(reminder.id)
        }

        completingTasks[reminder.id]?.cancel()
        completingTasks[reminder.id] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, let self else { return }
            self.completingTasks.removeValue(forKey: reminder.id)
            self.markDone(reminder)
        }
    }

    func markDoneImmediately(_ reminder: Reminder) {
        guard folderSource != nil,
              !completingIDs.contains(reminder.id),
              !pendingRemovalIDs.contains(reminder.id) else {
            return
        }
        markDone(reminder)
    }

    func markDone(_ reminder: Reminder) {
        let current = reminders.first(where: { $0.id == reminder.id }) ?? reminder
        if settings.keepCompleted {
            completeKeepingReminder(current)
        } else if current.repeatRule != nil && current.dueDate != nil {
            advanceRepeatingReminder(current)
        } else {
            remove(current, toastMessage: "Marked done", toastSymbol: "checkmark.circle.fill")
        }
    }

    private func completeKeepingReminder(_ reminder: Reminder) {
        guard let source = folderSource else {
            completingIDs.remove(reminder.id)
            return
        }
        guard !pendingRemovalIDs.contains(reminder.id) else { return }

        let completeNow = Date()
        let currentTSV = ReminderTSVLine(
            id: reminder.id,
            due: reminder.dueRaw,
            title: reminder.title,
            notesField: NotesCodec.field(fromNotes: reminder.notes),
            meta: reminder.meta,
            extraColumns: reminder.extraColumns
        )
        let optimisticSnapshot = CompletedLog.entry(for: currentTSV, completedAt: completeNow)
        let optimisticCompletedEntry = CompletedEntry(
            line: optimisticSnapshot.text,
            tsv: optimisticSnapshot,
            completedAt: completeNow
        )

        let isRepeating = reminder.repeatRule != nil && reminder.dueDate != nil
        let previousReminder = reminder
        let wasExpanded = expandedIDs.contains(reminder.id)
        let token = UUID()
        pendingMutationTokens[reminder.id] = token

        if isRepeating {
            guard let advanced = currentTSV.advancedForCompletion(now: completeNow),
                  let optimisticReminder = ReminderParser.parseReminders(from: advanced.line.text + "\n").first else {
                withAnimation(listUpdateAnimation) {
                    _ = completingIDs.remove(reminder.id)
                }
                pendingMutationTokens.removeValue(forKey: reminder.id)
                return
            }

            pendingRemovalIDs.remove(reminder.id)
            pendingUpserts[reminder.id] = optimisticReminder

            let minuteChanged = Format.rawMinute(completeNow) != Format.rawMinute(now)
            let updatedList = Self.sortReminders(reminders.filter { $0.id != reminder.id } + [optimisticReminder])

            withAnimation(listUpdateAnimation) {
                completingIDs.remove(reminder.id)
                reminders = updatedList
                completed.insert(optimisticCompletedEntry, at: 0)
                if minuteChanged {
                    now = completeNow
                }
            }
            lastKnownReminders = updatedList
            lastKnownCompleted = completed
        } else {
            pendingUpserts.removeValue(forKey: reminder.id)
            pendingRemovalIDs.insert(reminder.id)

            withAnimation(listUpdateAnimation) {
                completingIDs.remove(reminder.id)
                reminders.removeAll { $0.id == reminder.id }
                expandedIDs.remove(reminder.id)
                completed.insert(optimisticCompletedEntry, at: 0)
            }
            lastKnownReminders = reminders
            lastKnownCompleted = completed
        }

        Task {
            do {
                let result = try await store.completeKeeping(id: reminder.id, in: source, now: completeNow)
                let isLatest = (pendingMutationTokens[reminder.id] == token)
                if isLatest {
                    pendingUpserts.removeValue(forKey: reminder.id)
                    pendingRemovalIDs.remove(reminder.id)
                    pendingMutationTokens.removeValue(forKey: reminder.id)
                }
                guard folderSource == source else { return }

                if let result {
                    let merged = applyPendingMutations(to: result.reminders)
                    let finishedNow = Date()
                    applyListUpdate(merged, now: finishedNow)
                    applyCompletedUpdate(result.completed)
                    noteSuccessfulWrite(for: source, at: finishedNow)

                    switch result.action {
                    case .removed(let removedLine, let index):
                        showUndoToast(
                            UndoToast(
                                kind: .undoCompleteKeepingRemoved(
                                    line: removedLine,
                                    index: index,
                                    completedLine: result.completedLine
                                ),
                                message: "Moved to Completed",
                                systemImage: "checkmark.circle.fill"
                            )
                        )
                    case .advanced(let oldLine, let newLine, let nextDue):
                        let parsedNext = ReminderTSVLine(line: newLine)
                            .flatMap { ReminderTSVLine.parseDue($0.due) } ?? nextDue
                        showUndoToast(
                            UndoToast(
                                kind: .undoCompleteKeepingAdvanced(
                                    id: reminder.id,
                                    oldLine: oldLine,
                                    completedLine: result.completedLine
                                ),
                                message: "Next: \(Format.composerDate(parsedNext, relativeTo: finishedNow))",
                                systemImage: "repeat"
                            )
                        )
                    }
                    await notifications.reconcile(reminders: merged, now: finishedNow)
                } else if isLatest {
                    await refresh(userInitiated: false)
                }
            } catch {
                let isLatest = (pendingMutationTokens[reminder.id] == token)
                if isLatest {
                    pendingUpserts.removeValue(forKey: reminder.id)
                    pendingRemovalIDs.remove(reminder.id)
                    pendingMutationTokens.removeValue(forKey: reminder.id)
                }
                guard folderSource == source else { return }

                if isLatest {
                    withAnimation(listUpdateAnimation) {
                        let reverted = Self.sortReminders(
                            reminders.filter { $0.id != previousReminder.id } + [previousReminder]
                        )
                        reminders = reverted
                        if wasExpanded {
                            expandedIDs.insert(previousReminder.id)
                        }
                        if let idx = completed.firstIndex(where: { $0.line == optimisticCompletedEntry.line }) {
                            completed.remove(at: idx)
                        }
                    }
                    lastKnownReminders = reminders
                    lastKnownCompleted = completed
                }
                writeErrorMessage = error.localizedDescription
            }
        }
    }

    func restore(_ entry: CompletedEntry) {
        guard let source = folderSource else { return }
        let previousCompleted = completed

        withAnimation(listUpdateAnimation) {
            if let idx = completed.firstIndex(where: { $0.line == entry.line }) {
                completed.remove(at: idx)
            }
        }
        lastKnownCompleted = completed

        Task {
            do {
                let result = try await store.restoreCompleted(exactLine: entry.line, in: source)
                guard folderSource == source else { return }

                if let result {
                    let merged = applyPendingMutations(to: result.reminders)
                    let currentNow = Date()
                    applyListUpdate(merged, now: currentNow)
                    applyCompletedUpdate(result.completed)
                    noteSuccessfulWrite(for: source, at: currentNow)
                    await notifications.reconcile(reminders: merged, now: currentNow)
                } else {
                    await refresh(userInitiated: false)
                }
            } catch {
                guard folderSource == source else { return }
                withAnimation(listUpdateAnimation) {
                    completed = previousCompleted
                }
                lastKnownCompleted = completed
                writeErrorMessage = error.localizedDescription
            }
        }
    }

    func deletePermanently(_ entry: CompletedEntry) {
        guard let source = folderSource else { return }
        let previousCompleted = completed

        withAnimation(listUpdateAnimation) {
            if let idx = completed.firstIndex(where: { $0.line == entry.line }) {
                completed.remove(at: idx)
            }
        }
        lastKnownCompleted = completed

        Task {
            do {
                let result = try await store.deleteCompleted(exactLine: entry.line, in: source)
                guard folderSource == source else { return }

                let currentNow = Date()
                applyCompletedUpdate(result.completed)
                noteSuccessfulWrite(for: source, at: currentNow)

                if result.removed {
                    showUndoToast(
                        UndoToast(
                            kind: .reappendCompleted(line: entry.line),
                            message: "Deleted",
                            systemImage: "trash"
                        )
                    )
                }
            } catch {
                guard folderSource == source else { return }
                withAnimation(listUpdateAnimation) {
                    completed = previousCompleted
                }
                lastKnownCompleted = completed
                writeErrorMessage = error.localizedDescription
            }
        }
    }

    func clearCompleted() {
        guard let source = folderSource else { return }
        let previousCompleted = completed
        guard !previousCompleted.isEmpty else { return }

        withAnimation(listUpdateAnimation) {
            completed = []
        }
        lastKnownCompleted = []

        Task {
            do {
                let cleared = try await store.clearCompleted(in: source)
                guard folderSource == source else { return }

                applyCompletedUpdate(cleared)
                noteSuccessfulWrite(for: source, at: Date())
            } catch {
                guard folderSource == source else { return }
                withAnimation(listUpdateAnimation) {
                    completed = previousCompleted
                }
                lastKnownCompleted = completed
                writeErrorMessage = error.localizedDescription
            }
        }
    }

    private func advanceRepeatingReminder(_ reminder: Reminder) {
        guard let source = folderSource else {
            completingIDs.remove(reminder.id)
            return
        }
        let advanceNow = Date()
        let currentTSV = ReminderTSVLine(
            id: reminder.id,
            due: reminder.dueRaw,
            title: reminder.title,
            notesField: NotesCodec.field(fromNotes: reminder.notes),
            meta: reminder.meta,
            extraColumns: reminder.extraColumns
        )
        guard let advanced = currentTSV.advancedForCompletion(now: advanceNow),
              let optimistic = ReminderParser.parseReminders(from: advanced.line.text + "\n").first else {
            withAnimation(listUpdateAnimation) {
                _ = completingIDs.remove(reminder.id)
            }
            return
        }

        let previousReminder = reminder
        let token = UUID()
        pendingMutationTokens[reminder.id] = token
        pendingRemovalIDs.remove(reminder.id)
        pendingUpserts[reminder.id] = optimistic

        let minuteChanged = Format.rawMinute(advanceNow) != Format.rawMinute(now)
        let updatedList = Self.sortReminders(reminders.filter { $0.id != reminder.id } + [optimistic])

        withAnimation(listUpdateAnimation) {
            completingIDs.remove(reminder.id)
            reminders = updatedList
            if minuteChanged {
                now = advanceNow
            }
        }
        lastKnownReminders = updatedList

        Task {
            do {
                let result = try await store.mutateReminder(id: reminder.id, in: source) { line in
                    line.advancedForCompletion(now: advanceNow)?.line
                }
                let isLatest = (pendingMutationTokens[reminder.id] == token)
                if isLatest {
                    pendingUpserts.removeValue(forKey: reminder.id)
                    pendingMutationTokens.removeValue(forKey: reminder.id)
                }
                guard folderSource == source else { return }

                if let result {
                    let merged = applyPendingMutations(to: result.reminders)
                    let finishedNow = Date()
                    applyListUpdate(merged, now: finishedNow)
                    noteSuccessfulWrite(for: source, at: finishedNow)

                    let nextDue = ReminderTSVLine(line: result.newLine)
                        .flatMap { ReminderTSVLine.parseDue($0.due) } ?? advanced.nextDue
                    showUndoToast(
                        UndoToast(
                            kind: .restore(id: reminder.id, line: result.oldLine),
                            message: "Next: \(Format.composerDate(nextDue, relativeTo: finishedNow))",
                            systemImage: "repeat"
                        )
                    )
                    await notifications.reconcile(reminders: merged, now: finishedNow)
                } else if isLatest {
                    await refresh(userInitiated: false)
                }
            } catch {
                let isLatest = (pendingMutationTokens[reminder.id] == token)
                if isLatest {
                    pendingUpserts.removeValue(forKey: reminder.id)
                    pendingMutationTokens.removeValue(forKey: reminder.id)
                }
                guard folderSource == source else { return }

                if isLatest {
                    let reverted = Self.sortReminders(
                        reminders.filter { $0.id != previousReminder.id } + [previousReminder]
                    )
                    withAnimation(listUpdateAnimation) {
                        reminders = reverted
                    }
                    lastKnownReminders = reverted
                }
                writeErrorMessage = error.localizedDescription
            }
        }
    }

    func delete(_ reminder: Reminder) {
        completingTasks[reminder.id]?.cancel()
        completingTasks.removeValue(forKey: reminder.id)
        remove(reminder, toastMessage: "Deleted", toastSymbol: "trash")
    }

    private func remove(_ reminder: Reminder, toastMessage: String, toastSymbol: String) {
        guard let source = folderSource else { return }
        guard !pendingRemovalIDs.contains(reminder.id) else { return }

        let wasExpanded = expandedIDs.contains(reminder.id)
        let token = UUID()
        pendingMutationTokens[reminder.id] = token
        pendingUpserts.removeValue(forKey: reminder.id)
        pendingRemovalIDs.insert(reminder.id)

        withAnimation(listUpdateAnimation) {
            completingIDs.remove(reminder.id)
            reminders.removeAll { $0.id == reminder.id }
            expandedIDs.remove(reminder.id)
        }
        lastKnownReminders = reminders

        Task {
            do {
                let result = try await store.deleteReminder(id: reminder.id, in: source)
                if pendingMutationTokens[reminder.id] == token {
                    pendingRemovalIDs.remove(reminder.id)
                    pendingMutationTokens.removeValue(forKey: reminder.id)
                }
                guard folderSource == source else { return }

                if let result {
                    let merged = applyPendingMutations(to: result.reminders)
                    let currentNow = Date()
                    applyListUpdate(merged, now: currentNow)
                    noteSuccessfulWrite(for: source, at: currentNow)

                    showUndoToast(
                        UndoToast(
                            kind: .reinsert(line: result.removedLine, index: result.index),
                            message: toastMessage,
                            systemImage: toastSymbol
                        )
                    )
                    await notifications.reconcile(reminders: merged, now: currentNow)
                } else {
                    await refresh()
                }
            } catch {
                if pendingMutationTokens[reminder.id] == token {
                    pendingRemovalIDs.remove(reminder.id)
                    pendingMutationTokens.removeValue(forKey: reminder.id)
                }
                guard folderSource == source else { return }

                withAnimation(listUpdateAnimation) {
                    if !reminders.contains(where: { $0.id == reminder.id }) {
                        reminders = Self.sortReminders(reminders + [reminder])
                    }
                    if wasExpanded {
                        expandedIDs.insert(reminder.id)
                    }
                }
                lastKnownReminders = reminders
                writeErrorMessage = error.localizedDescription
            }
        }
    }

    func undoLastMarkDone() {
        guard let toast = undoToast, let source = folderSource else { return }
        dismissUndoToast()

        Task {
            do {
                switch toast.kind {
                case .reinsert(let line, let index):
                    let updated = try await store.undoMarkDone(
                        line: line,
                        at: index,
                        in: source
                    )
                    guard folderSource == source else { return }
                    let merged = applyPendingMutations(to: updated)
                    let currentNow = Date()
                    applyListUpdate(merged, now: currentNow)
                    noteSuccessfulWrite(for: source, at: currentNow)
                    await notifications.reconcile(reminders: merged, now: currentNow)

                case .restore(let id, let line):
                    let updated = try await store.updateReminder(
                        id: id,
                        line: line,
                        in: source
                    )
                    guard folderSource == source else { return }
                    let merged = applyPendingMutations(to: updated)
                    let currentNow = Date()
                    applyListUpdate(merged, now: currentNow)
                    noteSuccessfulWrite(for: source, at: currentNow)
                    await notifications.reconcile(reminders: merged, now: currentNow)

                case .undoCompleteKeepingRemoved(let line, let index, let completedLine):
                    let updated = try await store.undoCompleteKeeping(
                        completedLine: completedLine,
                        restoreAction: .reinsert(line: line, index: index),
                        in: source
                    )
                    guard folderSource == source else { return }
                    let merged = applyPendingMutations(to: updated.reminders)
                    let currentNow = Date()
                    applyListUpdate(merged, now: currentNow)
                    applyCompletedUpdate(updated.completed)
                    noteSuccessfulWrite(for: source, at: currentNow)
                    await notifications.reconcile(reminders: merged, now: currentNow)

                case .undoCompleteKeepingAdvanced(let id, let oldLine, let completedLine):
                    let updated = try await store.undoCompleteKeeping(
                        completedLine: completedLine,
                        restoreAction: .replace(id: id, line: oldLine),
                        in: source
                    )
                    guard folderSource == source else { return }
                    let merged = applyPendingMutations(to: updated.reminders)
                    let currentNow = Date()
                    applyListUpdate(merged, now: currentNow)
                    applyCompletedUpdate(updated.completed)
                    noteSuccessfulWrite(for: source, at: currentNow)
                    await notifications.reconcile(reminders: merged, now: currentNow)

                case .reappendCompleted(let line):
                    let updatedCompleted = try await store.appendCompleted(
                        exactLine: line,
                        in: source
                    )
                    guard folderSource == source else { return }
                    applyCompletedUpdate(updatedCompleted)
                    noteSuccessfulWrite(for: source, at: Date())
                }
            } catch {
                writeErrorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Folder Sync & Storage

    func handleFolderSelection(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            Task {
                await connect(folderURL: url)
            }
        case .failure(let error):
            let nsError = error as NSError
            if nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError {
                return
            }
            writeErrorMessage = error.localizedDescription
        }
    }

    func connect(folderURL: URL, isDebugDirect: Bool = false) async {
        let candidate: FolderSource = isDebugDirect ? .debugDirect(folderURL) : .bookmarked(folderURL)
        do {
            let folderText = try await store.readText(from: candidate)
            let currentText: String
            if let currentSource = folderSource {
                if let text = try? await store.readText(from: currentSource) {
                    currentText = text
                } else {
                    currentText = serializeReminders(lastKnownReminders)
                }
            } else {
                currentText = serializeReminders(lastKnownReminders)
            }

            let folderCompletedText = (try await store.readCompletedText(from: candidate)) ?? ""
            let currentCompletedText: String
            if let currentSource = folderSource {
                if let text = try? await store.readCompletedText(from: currentSource) {
                    currentCompletedText = text
                } else {
                    currentCompletedText = serializeCompleted(lastKnownCompleted)
                }
            } else {
                currentCompletedText = serializeCompleted(lastKnownCompleted)
            }

            let folderCount = ReminderParser.parseReminders(from: folderText ?? "").count
            let currentCount = ReminderParser.parseReminders(from: currentText).count

            if folderText == nil || folderCount == 0 {
                try await store.writeText(currentText, to: candidate)
                if !currentCompletedText.isEmpty {
                    let mergedCompleted = CompletedLog.merging(folder: folderCompletedText, device: currentCompletedText)
                    if mergedCompleted != folderCompletedText {
                        if !folderCompletedText.isEmpty {
                            _ = try store.backup(text: folderCompletedText, label: "folder", prefix: "completed")
                        }
                        try await store.writeCompletedText(mergedCompleted, to: candidate)
                    }
                }
                try await finishConnecting(to: candidate, isDebugDirect: isDebugDirect, didWrite: true)
            } else if currentCount == 0 || sameReminders(folderText ?? "", currentText) {
                var didWriteCompleted = false
                if !currentCompletedText.isEmpty {
                    let mergedCompleted = CompletedLog.merging(folder: folderCompletedText, device: currentCompletedText)
                    if mergedCompleted != folderCompletedText {
                        if !folderCompletedText.isEmpty {
                            _ = try store.backup(text: folderCompletedText, label: "folder", prefix: "completed")
                        }
                        try await store.writeCompletedText(mergedCompleted, to: candidate)
                        didWriteCompleted = true
                    }
                }
                try await finishConnecting(to: candidate, isDebugDirect: isDebugDirect, didWrite: didWriteCompleted)
            } else {
                let existingFolderText = folderText ?? ""
                let merged = mergeReminderTexts(folder: existingFolderText, device: currentText)
                let mergedCount = ReminderParser.parseReminders(from: merged.text).count
                let mergedCompleted = CompletedLog.merging(folder: folderCompletedText, device: currentCompletedText)
                pendingFolderMerge = PendingFolderMerge(
                    candidate: candidate,
                    folderText: existingFolderText,
                    currentText: currentText,
                    folderCount: folderCount,
                    deviceCount: currentCount,
                    mergedText: merged.text,
                    mergedCount: mergedCount,
                    folderCompletedText: folderCompletedText,
                    currentCompletedText: currentCompletedText,
                    mergedCompletedText: mergedCompleted,
                    isDebugDirect: isDebugDirect
                )
            }
        } catch {
            writeErrorMessage = error.localizedDescription
        }
    }

    func cancelPendingFolderMerge() {
        pendingFolderMerge = nil
    }

    func resolvePendingFolderMerge(_ choice: FolderMergeChoice) {
        guard let merge = pendingFolderMerge else { return }
        pendingFolderMerge = nil

        Task {
            do {
                let didWrite: Bool
                switch choice {
                case .merge:
                    _ = try store.backup(text: merge.folderText, label: "folder")
                    try await store.writeText(merge.mergedText, to: merge.candidate)
                    if !merge.mergedCompletedText.isEmpty && merge.mergedCompletedText != merge.folderCompletedText {
                        if !merge.folderCompletedText.isEmpty {
                            _ = try store.backup(text: merge.folderCompletedText, label: "folder", prefix: "completed")
                        }
                        try await store.writeCompletedText(merge.mergedCompletedText, to: merge.candidate)
                    }
                    didWrite = true
                case .useFolder:
                    _ = try store.backup(text: merge.currentText, label: "device")
                    if !merge.currentCompletedText.isEmpty {
                        _ = try store.backup(text: merge.currentCompletedText, label: "device", prefix: "completed")
                    }
                    didWrite = false
                case .useDevice:
                    _ = try store.backup(text: merge.folderText, label: "folder")
                    try await store.writeText(merge.currentText, to: merge.candidate)
                    if merge.currentCompletedText != merge.folderCompletedText,
                       (!merge.currentCompletedText.isEmpty || !merge.folderCompletedText.isEmpty) {
                        if !merge.folderCompletedText.isEmpty {
                            _ = try store.backup(text: merge.folderCompletedText, label: "folder", prefix: "completed")
                        }
                        try await store.writeCompletedText(merge.currentCompletedText, to: merge.candidate)
                    }
                    didWrite = true
                }
                try await finishConnecting(
                    to: merge.candidate,
                    isDebugDirect: merge.isDebugDirect,
                    didWrite: didWrite
                )
            } catch {
                writeErrorMessage = error.localizedDescription
            }
        }
    }

    private func finishConnecting(to candidate: FolderSource, isDebugDirect: Bool, didWrite: Bool) async throws {
        let finalSource: FolderSource
        if isDebugDirect {
            finalSource = candidate
        } else {
            finalSource = try store.saveBookmark(for: candidate.folderURL)
        }

        resetTransientStateForSourceChange()
        folderSource = finalSource
        if didWrite && !finalSource.isLocal {
            lastLocalWriteAt = Date()
        }
        syncPollingTask()
        await refresh(userInitiated: true)
        if didWrite && !finalSource.isLocal, folderSource == finalSource {
            startUploadFollowUp(for: finalSource)
        }
    }

    func stopSyncing() {
        Task {
            let localSource = FolderSource.local(ReminderFileStore.localDirectory())
            do {
                if let currentSource = folderSource, !currentSource.isLocal {
                    if let folderText = try? await store.readText(from: currentSource) {
                        try await store.writeText(folderText, to: localSource)
                    } else if !lastKnownReminders.isEmpty {
                        try await store.writeText(serializeReminders(lastKnownReminders), to: localSource)
                    }

                    if let folderCompleted = try? await store.readCompletedText(from: currentSource) {
                        if !folderCompleted.isEmpty {
                            try await store.writeCompletedText(folderCompleted, to: localSource)
                        } else if let localCompleted = try? await store.readCompletedText(from: localSource),
                                  !localCompleted.isEmpty {
                            try await store.writeCompletedText("", to: localSource)
                        }
                    } else if !lastKnownCompleted.isEmpty {
                        try await store.writeCompletedText(serializeCompleted(lastKnownCompleted), to: localSource)
                    }
                }
                store.clearBookmark()
                resetTransientStateForSourceChange()
                folderSource = localSource
                syncPollingTask()
                await refresh(userInitiated: true)
            } catch {
                writeErrorMessage = error.localizedDescription
            }
        }
    }

    func createMissingFile() {
        guard let source = folderSource else { return }
        Task {
            do {
                let text = serializeReminders(lastKnownReminders)
                try await store.writeText(text, to: source)
                guard folderSource == source else { return }
                if !source.isLocal {
                    lastLocalWriteAt = Date()
                }
                await refresh(userInitiated: true)
                if !source.isLocal, folderSource == source {
                    startUploadFollowUp(for: source)
                }
            } catch {
                writeErrorMessage = error.localizedDescription
            }
        }
    }

    private func resetTransientStateForSourceChange() {
        inFlightRefresh?.task.cancel()
        inFlightRefresh = nil
        cancelUploadFollowUp()
        for task in completingTasks.values {
            task.cancel()
        }
        completingTasks.removeAll()
        completingIDs.removeAll()
        pendingRemovalIDs.removeAll()
        pendingUpserts.removeAll()
        pendingMutationTokens.removeAll()
        lastKnownReminders = []
        lastKnownCompleted = []
        completed = []
        lastLocalWriteAt = nil
        lastDownloadFreshness = .notCloud
        didApplyInitialExpand = false
        dismissUndoToast()
        expandedIDs.removeAll()
        if lastSyncedAt != nil {
            lastSyncedAt = nil
        }
        if syncFooter != nil {
            syncFooter = nil
        }
    }

    private func serializeReminders(_ items: [Reminder]) -> String {
        guard !items.isEmpty else { return "" }
        let lines = items.map { reminder in
            ReminderLine.make(
                id: reminder.id,
                dueRaw: reminder.dueRaw,
                title: reminder.title,
                notes: reminder.notes,
                meta: reminder.meta
            )
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func serializeCompleted(_ items: [CompletedEntry]) -> String {
        guard !items.isEmpty else { return "" }
        // `completed` is sorted newest-first; the file stores newest-last.
        let lines = items.reversed().map(\.line)
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Refresh & Polling

    func refresh(userInitiated: Bool = true) async {
        while let existing = inFlightRefresh {
            await existing.task.value
            if !userInitiated || existing.userInitiated {
                return
            }
        }

        let id = UUID()
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.inFlightRefresh?.id == id {
                    self.inFlightRefresh = nil
                }
            }
            await self.performRefresh(userInitiated: userInitiated)
        }
        inFlightRefresh = (id: id, task: task, userInitiated: userInitiated)
        await task.value
    }

    private func performRefresh(userInitiated: Bool) async {
        if folderSource == nil {
            switch store.resolveInitialFolder() {
            case .success(let source?):
                folderSource = source
                syncPollingTask()
            case .success(nil):
                folderSource = .local(ReminderFileStore.localDirectory())
                syncPollingTask()
            case .failure(let error):
                withAnimation(.easeInOut(duration: 0.25)) {
                    state = .error(error.localizedDescription)
                }
                return
            }
        }

        guard let source = folderSource else { return }
        let freshnessTimeout: TimeInterval = userInitiated ? 10 : 3

        do {
            let load = try await store.loadReminders(from: source, freshnessTimeout: freshnessTimeout)
            guard !Task.isCancelled, folderSource == source else { return }

            let loadedCompleted = (try? await store.loadCompleted(from: source, freshnessTimeout: freshnessTimeout)) ?? completed
            guard !Task.isCancelled, folderSource == source else { return }

            let merged = applyPendingMutations(to: load.reminders)
            let currentNow = Date()
            let minuteChanged = Format.rawMinute(currentNow) != Format.rawMinute(now)
            let remindersChanged = merged != reminders
            let completedChanged = loadedCompleted != completed
            let validIDs = Set(merged.map(\.id))

            var nextExpanded = expandedIDs.intersection(validIDs)
            if !didApplyInitialExpand {
                didApplyInitialExpand = true
                if DebugLaunchOptions.expandAll {
                    nextExpanded = validIDs
                } else if DebugLaunchOptions.expandFirst {
                    let previewSections = ReminderSection.group(merged, now: minuteChanged ? currentNow : now)
                    if let firstID = previewSections.lazy.flatMap(\.reminders).first(where: \.hasDetails)?.id
                        ?? previewSections.first?.reminders.first?.id {
                        nextExpanded.insert(firstID)
                    }
                }
            }
            let expandedChanged = nextExpanded != expandedIDs
            let wasLoaded = (state == .loaded)

            let applyChanges = {
                if remindersChanged {
                    self.reminders = merged
                }
                if completedChanged {
                    self.completed = loadedCompleted
                }
                if minuteChanged {
                    self.now = currentNow
                }
                if expandedChanged {
                    self.expandedIDs = nextExpanded
                }
                if !wasLoaded {
                    self.state = .loaded
                }
            }

            if wasLoaded {
                if remindersChanged || completedChanged || minuteChanged || expandedChanged {
                    withAnimation(listUpdateAnimation) {
                        applyChanges()
                    }
                }
            } else {
                withAnimation(.easeInOut(duration: 0.25)) {
                    applyChanges()
                }
            }

            applySyncState(download: load.freshness, upload: load.upload, for: source, at: currentNow)
            if load.upload == .uploaded {
                lastLocalWriteAt = nil
                cancelUploadFollowUp()
            }
            lastKnownReminders = merged
            lastKnownCompleted = loadedCompleted

            if !hasCompletedFirstLoad {
                hasCompletedFirstLoad = true
                #if DEBUG
                applyDebugLaunchActions()
                #endif
                await notifications.requestAuthorizationIfNeeded()
            }
            await notifications.reconcile(reminders: merged, now: currentNow)
        } catch let fileError as ReminderFileError {
            guard !Task.isCancelled, folderSource == source else { return }
            // A transient read failure (e.g. iCloud didn't deliver the file in time) must not
            // replace a list that is already on screen; keep it and report in the footer.
            if case .readFailed(let message) = fileError, state == .loaded, !source.isLocal {
                let upload = await store.uploadState(for: source)
                guard !Task.isCancelled, folderSource == source else { return }
                applySyncState(download: .failed(message), upload: upload, for: source, at: Date())
                return
            }
            withAnimation(.easeInOut(duration: 0.25)) {
                switch fileError {
                case .fileMissing(let folderName):
                    if !reminders.isEmpty {
                        lastKnownReminders = reminders
                        reminders = []
                    }
                    let targetState = RemindersLoadState.missingFile(folderName: folderName)
                    if state != targetState {
                        state = targetState
                    }
                default:
                    let targetState = RemindersLoadState.error(fileError.localizedDescription)
                    if state != targetState {
                        state = targetState
                    }
                }
            }
        } catch {
            guard !Task.isCancelled, folderSource == source else { return }
            let targetState = RemindersLoadState.error(error.localizedDescription)
            if state != targetState {
                withAnimation(.easeInOut(duration: 0.25)) {
                    state = targetState
                }
            }
        }
    }

    func startPolling() {
        isPollingEnabled = true
        syncPollingTask()
    }

    func stopPolling() {
        isPollingEnabled = false
        pollTask?.cancel()
        pollTask = nil
        cancelUploadFollowUp()
    }

    private func syncPollingTask() {
        pollTask?.cancel()
        pollTask = nil
        guard isPollingEnabled, let source = folderSource, !source.isLocal else {
            return
        }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self else { break }
                if let current = self.folderSource, !current.isLocal {
                    await self.refresh(userInitiated: false)
                }
            }
        }
    }

    private func noteSuccessfulWrite(for source: FolderSource, at date: Date) {
        guard !source.isLocal else { return }
        lastLocalWriteAt = date
        startUploadFollowUp(for: source)
    }

    private func cancelUploadFollowUp() {
        uploadFollowUp?.task.cancel()
        uploadFollowUp = nil
    }

    private func startUploadFollowUp(for source: FolderSource) {
        cancelUploadFollowUp()
        guard !source.isLocal else { return }

        let id = UUID()
        let startedAt = lastLocalWriteAt ?? Date()
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.uploadFollowUp?.id == id {
                    self.uploadFollowUp = nil
                }
            }

            let initialUpload = await self.store.uploadState(for: source)
            guard !Task.isCancelled, self.folderSource == source else { return }
            self.applySyncState(
                download: self.lastDownloadFreshness,
                upload: initialUpload,
                for: source,
                at: Date()
            )
            if initialUpload == .notUbiquitous {
                return
            }

            while !Task.isCancelled {
                if Date().timeIntervalSince(startedAt) >= 60 {
                    break
                }
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, self.folderSource == source else { return }

                let upload = await self.store.uploadState(for: source)
                guard !Task.isCancelled, self.folderSource == source else { return }

                self.applySyncState(
                    download: self.lastDownloadFreshness,
                    upload: upload,
                    for: source,
                    at: Date()
                )
                if upload == .uploaded {
                    self.lastLocalWriteAt = nil
                    break
                }
                if upload == .notUbiquitous {
                    break
                }
            }
        }
        uploadFollowUp = (id: id, task: task)
    }

    private func applySyncState(
        download: CloudFreshness,
        upload: CloudUploadProbe,
        for source: FolderSource,
        at date: Date
    ) {
        if source.isLocal {
            lastDownloadFreshness = .notCloud
            if syncFooter != nil {
                syncFooter = nil
            }
            if lastSyncedAt != nil {
                lastSyncedAt = nil
            }
            return
        }

        lastDownloadFreshness = download

        #if DEBUG
        if DebugLaunchOptions.simulateUpload?.lowercased() == "uploading", lastLocalWriteAt == nil {
            lastLocalWriteAt = date
        }
        #endif

        let secondsSinceWrite = lastLocalWriteAt.map { date.timeIntervalSince($0) }
        let nextFooter = cloudSyncFooter(
            download: download,
            upload: upload,
            secondsSinceLastLocalWrite: secondsSinceWrite
        )

        if syncFooter != nextFooter {
            syncFooter = nextFooter
        }

        if nextFooter == .updated || nextFooter == nil {
            if lastSyncedAt.map(Format.rawMinute) != Format.rawMinute(date) {
                lastSyncedAt = date
            }
        }
    }

    // MARK: - Helpers

    private func applyPendingMutations(to loaded: [Reminder]) -> [Reminder] {
        var byID: [String: Reminder] = [:]
        for reminder in loaded where !pendingRemovalIDs.contains(reminder.id) {
            byID[reminder.id] = reminder
        }
        for (id, pending) in pendingUpserts where !pendingRemovalIDs.contains(id) {
            byID[id] = pending
        }
        return Self.sortReminders(Array(byID.values))
    }

    private func applyListUpdate(_ updated: [Reminder], now currentNow: Date) {
        let minuteChanged = Format.rawMinute(currentNow) != Format.rawMinute(now)
        let remindersChanged = updated != reminders
        let validIDs = Set(updated.map(\.id))
        let nextExpanded = expandedIDs.intersection(validIDs)
        let expandedChanged = nextExpanded != expandedIDs

        if remindersChanged || minuteChanged || expandedChanged {
            withAnimation(listUpdateAnimation) {
                if remindersChanged {
                    reminders = updated
                }
                if minuteChanged {
                    now = currentNow
                }
                if expandedChanged {
                    expandedIDs = nextExpanded
                }
            }
        }
        lastKnownReminders = updated
    }

    private func applyCompletedUpdate(_ updated: [CompletedEntry]) {
        if updated != completed {
            withAnimation(listUpdateAnimation) {
                completed = updated
            }
        }
        lastKnownCompleted = updated
    }

    private static func sortReminders(_ items: [Reminder]) -> [Reminder] {
        items.sorted { lhs, rhs in
            switch (lhs.dueDate, rhs.dueDate) {
            case let (l?, r?): return l < r
            default: return lhs.dueRaw < rhs.dueRaw
            }
        }
    }

    private func showUndoToast(_ toast: UndoToast) {
        undoDismissTask?.cancel()
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.32)) {
            undoToast = toast
        }
        undoDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self else { return }
            if self.undoToast?.id == toast.id {
                self.dismissUndoToast()
            }
        }
    }

    private func dismissUndoToast() {
        undoDismissTask?.cancel()
        undoDismissTask = nil
        guard undoToast != nil else { return }
        withAnimation(.easeOut(duration: 0.22)) {
            undoToast = nil
        }
    }

    #if DEBUG
    private func applyDebugLaunchActions() {
        startDemoIfNeeded()

        if let targetID = DebugLaunchOptions.composerReminderID {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard let self else { return }
                if let match = self.reminders.first(where: { $0.id == targetID }) {
                    self.presentEditComposer(for: match)
                }
            }
        } else if let mode = DebugLaunchOptions.composerMode?.lowercased() {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard let self else { return }
                switch mode {
                case "new":
                    self.presentNewComposer()
                case "edit":
                    if let match = self.sections.lazy.flatMap(\.reminders).first(where: \.hasDetails)
                        ?? self.reminders.first {
                        self.presentEditComposer(for: match)
                    }
                default:
                    break
                }
            }
        }

        if let connectPath = DebugLaunchOptions.connectFolderPath {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard let self else { return }
                let url = URL(fileURLWithPath: connectPath, isDirectory: true)
                await self.connect(folderURL: url, isDebugDirect: true)
            }
        }

        if DebugLaunchOptions.openSettings {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                self?.isSettingsPresented = true
            }
        }

        if DebugLaunchOptions.showCompleted {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                self?.isCompletedPresented = true
            }
        }
    }

    private func startDemoIfNeeded() {
        guard DebugLaunchOptions.runDemo, demoTask == nil else { return }
        demoTask = Task { @MainActor [weak self] in
            let clock = ContinuousClock()
            let start = clock.now
            let expandID = self?.firstExpandableID

            try? await clock.sleep(until: start + .milliseconds(1000))
            guard !Task.isCancelled, let self else { return }
            if let expandID {
                self.toggleExpanded(expandID)
            }

            try? await clock.sleep(until: start + .milliseconds(2600))
            guard !Task.isCancelled else { return }
            if let expandID, self.expandedIDs.contains(expandID) {
                self.toggleExpanded(expandID)
            }

            try? await clock.sleep(until: start + .milliseconds(3600))
            guard !Task.isCancelled else { return }
            if let expandID, !self.expandedIDs.contains(expandID) {
                self.toggleExpanded(expandID)
            }

            try? await clock.sleep(until: start + .milliseconds(5000))
            guard !Task.isCancelled else { return }
            if let target = self.sections.first(where: { !$0.isDue })?.reminders.first {
                self.complete(target)
            }

            try? await clock.sleep(until: start + .milliseconds(7500))
            guard !Task.isCancelled else { return }
            self.undoLastMarkDone()

            try? await clock.sleep(until: start + .milliseconds(9000))
            guard !Task.isCancelled else { return }
            if let expandID, self.expandedIDs.contains(expandID) {
                self.toggleExpanded(expandID)
            }
        }
    }
    #endif
}
