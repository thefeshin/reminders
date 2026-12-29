import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var model: RemindersViewModel
    @ObservedObject var settings: AppSettings = .shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var showCompactTitle = false
    @StateObject private var swipeCoordinator = SwipeRowCoordinator()

    // Removal fades out fast and insertion fades in after a short delay, so a row
    // is never visible while its neighbours are still sliding through its space.
    private var rowTransition: AnyTransition {
        let appear: AnyTransition = reduceMotion
            ? .opacity
            : .opacity.combined(with: .scale(scale: 0.98))
        return .asymmetric(
            insertion: appear.animation(.smooth(duration: 0.25).delay(0.12)),
            removal: .opacity.animation(.easeOut(duration: 0.12))
        )
    }

    private var toastTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .move(edge: .bottom).combined(with: .opacity)
    }

    private var scrollAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.22) : .smooth(duration: 0.35)
    }

    var body: some View {
        NavigationStack {
            mainContent
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        Text(Format.compactHeaderDate(model.now))
                            .font(.headline)
                            .foregroundStyle(Color.wrInk)
                            .opacity(showCompactTitle ? 1 : 0)
                            .accessibilityHidden(!showCompactTitle)
                    }
                    .sharedBackgroundVisibility(.hidden)

                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            swipeCoordinator.resetAll()
                            model.isSettingsPresented = true
                        } label: {
                            Image(systemName: "gearshape")
                        }
                        .accessibilityLabel("Settings")
                    }

                    ToolbarItem(placement: .topBarTrailing) {
                        folderMenu
                    }
                }
                .navigationDestination(isPresented: $model.isCompletedPresented) {
                    CompletedListView(model: model, settings: settings)
                }
        }
        .tint(Color.wrAccent)
        .overlay(alignment: .bottom) {
            bottomOverlay
        }
        .onChange(of: model.state) { _, newState in
            if newState != .loaded && showCompactTitle {
                showCompactTitle = false
            }
        }
        .onChange(of: settings.alertProfile) { _, _ in
            model.reconcileNotifications()
        }
        .sheet(isPresented: $model.isSettingsPresented) {
            SettingsView(
                settings: settings,
                completedCount: model.completed.count,
                onProfileChanged: {
                    model.reconcileNotifications()
                },
                onSendTestAlert: {
                    await NotificationManager.shared.scheduleTestAlert(profile: settings.alertProfile)
                },
                onClearCompleted: {
                    model.clearCompleted()
                }
            )
        }
        .sheet(item: $model.composerMode) { mode in
            ReminderComposerView(
                mode: mode,
                now: model.now,
                weekendDays: settings.weekendDays,
                onSave: { draft in
                    switch mode {
                    case .new:
                        model.add(draft)
                    case .edit(let reminder):
                        model.update(reminder, with: draft)
                    }
                },
                onDelete: { reminder in
                    model.delete(reminder)
                }
            )
            .preferredColorScheme(settings.preferredColorScheme)
        }
        .fileImporter(
            isPresented: $model.isFolderPickerPresented,
            allowedContentTypes: [.folder]
        ) { result in
            model.handleFolderSelection(result)
        }
        .confirmationDialog(
            "Stop syncing with “\(model.folderSource?.folderName ?? "folder")”?",
            isPresented: $model.isStopSyncingConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button("Stop Syncing") {
                model.stopSyncing()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your reminders stay on this iPhone. The folder isn't changed.")
        }
        .alert(
            "“\(model.pendingFolderMerge?.folderName ?? "")” already has reminders",
            isPresented: Binding(
                get: { model.pendingFolderMerge != nil },
                set: { if !$0 { model.cancelPendingFolderMerge() } }
            ),
            presenting: model.pendingFolderMerge
        ) { merge in
            Button("Merge (keep all \(merge.mergedCount))") {
                model.resolvePendingFolderMerge(.merge)
            }
            Button("Use the Folder's \(merge.folderCount)") {
                model.resolvePendingFolderMerge(.useFolder)
            }
            Button("Use This iPhone's \(merge.deviceCount)", role: .destructive) {
                model.resolvePendingFolderMerge(.useDevice)
            }
            Button("Cancel", role: .cancel) {
                model.cancelPendingFolderMerge()
            }
        } message: { merge in
            Text(merge.message)
        }
        .alert(
            "Could Not Update Reminders",
            isPresented: Binding(
                get: { model.writeErrorMessage != nil },
                set: { if !$0 { model.writeErrorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                model.writeErrorMessage = nil
            }
        } message: {
            Text(model.writeErrorMessage ?? "")
        }
    }

    @ViewBuilder
    private var bottomOverlay: some View {
        let showAddButton = (model.state == .loaded && !model.isCompletedPresented)
        if showAddButton || model.undoToast != nil {
            HStack(alignment: .center, spacing: 12) {
                if let toast = model.undoToast {
                    UndoToastView(toast: toast) {
                        model.undoLastMarkDone()
                    }
                    .frame(maxWidth: 300, alignment: .leading)
                    .transition(toastTransition)
                }

                Spacer(minLength: 0)

                if showAddButton {
                    Button {
                        swipeCoordinator.resetAll()
                        model.presentNewComposer()
                    } label: {
                        Image(systemName: "plus")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(Color.wrOnAccent)
                            .frame(width: 40, height: 40)
                    }
                    .frame(width: 56, height: 56)
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.circle)
                    .tint(Color.wrAccent)
                    .accessibilityLabel("New Reminder")
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
    }

    private var mainContent: some View {
        ZStack {
            Color.wrCanvas
                .ignoresSafeArea()

            switch model.state {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)

            case .missingFile(let folderName):
                ContentUnavailableView {
                    Label("No reminders.tsv in \(folderName)", systemImage: "doc.questionmark")
                } description: {
                    Text("Create a new reminders.tsv here, choose another folder, or stop syncing to stay on this iPhone.")
                } actions: {
                    VStack(spacing: 10) {
                        Button("Create reminders.tsv") {
                            model.createMissingFile()
                        }
                        .buttonStyle(.glassProminent)
                        .tint(Color.wrAccent)

                        Button("Choose Another Folder") {
                            model.isFolderPickerPresented = true
                        }
                        .buttonStyle(.bordered)
                        .tint(Color.wrAccent)

                        Button("Stop Syncing") {
                            model.isStopSyncingConfirmationPresented = true
                        }
                        .buttonStyle(.plain)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.wrAccent)
                        .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)

            case .error(let message):
                ContentUnavailableView {
                    Label("Unable to Load Reminders", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    VStack(spacing: 10) {
                        Button("Retry") {
                            Task {
                                await model.refresh(userInitiated: true)
                            }
                        }
                        .buttonStyle(.glassProminent)
                        .tint(Color.wrAccent)

                        if !(model.folderSource?.isLocal ?? false) {
                            Button("Stop Syncing") {
                                if model.folderSource != nil {
                                    model.isStopSyncingConfirmationPresented = true
                                } else {
                                    model.stopSyncing()
                                }
                            }
                            .buttonStyle(.bordered)
                            .tint(Color.wrAccent)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)

            case .loaded:
                loadedScrollView
                    .transition(.opacity)
            }
        }
    }

    private var loadedScrollView: some View {
        let sections = model.sections

        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    agendaHeader(sections: sections)

                    if sections.isEmpty {
                        emptyAgendaView
                            .transition(.opacity)
                    } else {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(sections) { section in
                                sectionView(
                                    section,
                                    isFirst: section.id == sections.first?.id
                                )
                                .transition(rowTransition)
                            }
                        }
                        .transition(.opacity)
                    }

                    if settings.keepCompleted || !model.completed.isEmpty {
                        completedListRow
                            .transition(rowTransition)
                    }

                    storageFooter
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 116)
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                (geometry.contentOffset.y + geometry.contentInsets.top) > 76
            } action: { _, shouldShow in
                guard showCompactTitle != shouldShow else { return }
                withAnimation(.easeInOut(duration: 0.2)) {
                    showCompactTitle = shouldShow
                }
            }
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
            .onChange(of: model.scrollToReminderTarget) { _, target in
                guard let target else { return }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(220))
                    withAnimation(scrollAnimation) {
                        proxy.scrollTo(target.reminderID, anchor: .center)
                    }
                }
            }
            .refreshable {
                await model.refresh(userInitiated: true)
            }
        }
    }

    private func agendaHeader(sections: [ReminderSection]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(Format.weekday(model.now).uppercased())
                .font(.caption.weight(.semibold))
                .tracking(1.6)
                .foregroundStyle(Color.wrAccent)

            Text(Format.monthDay(model.now))
                .font(.system(.largeTitle, design: .serif, weight: .semibold))
                .foregroundStyle(Color.wrInk)
                .padding(.top, 4)

            Text(Format.agendaSummary(for: sections))
                .font(.subheadline)
                .foregroundStyle(Color.wrMuted)
                .contentTransition(.numericText())
                .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.top, 10)
    }

    private func sectionView(_ section: ReminderSection, isFirst: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(section.title)
                    .font(.system(.title3, design: .serif, weight: .semibold))
                    .foregroundStyle(section.isDue ? Color.wrOverdue : Color.wrInk)

                Spacer(minLength: 8)

                Text("\(section.reminders.count)")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Color.wrMuted)
                    .contentTransition(.numericText())
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 6)

            VStack(spacing: 4) {
                ForEach(section.reminders) { reminder in
                    let demoSpec: SwipeDemoSpec? = {
                        #if DEBUG
                        if let spec = DebugLaunchOptions.swipeDemo, spec.reminderID == reminder.id {
                            return spec
                        }
                        #endif
                        return nil
                    }()

                    ReminderRowView(
                        reminder: reminder,
                        now: model.now,
                        isDue: section.isDue,
                        isExpanded: model.expandedIDs.contains(reminder.id),
                        isCompleting: model.completingIDs.contains(reminder.id),
                        isPendingRemoval: model.pendingRemovalIDs.contains(reminder.id),
                        swipeEnabled: settings.swipeEnabled,
                        swipeLeftAction: settings.swipeLeftAction,
                        swipeRightAction: settings.swipeRightAction,
                        swipeCoordinator: swipeCoordinator,
                        swipeDemo: demoSpec,
                        onToggleExpand: {
                            swipeCoordinator.resetAll()
                            model.toggleExpanded(reminder.id)
                        },
                        onComplete: {
                            swipeCoordinator.resetAll()
                            model.complete(reminder)
                        },
                        onSwipeComplete: {
                            model.markDoneImmediately(reminder)
                        },
                        onToggleSubtask: { subtaskID, done in
                            model.setSubtask(reminder, subtaskID: subtaskID, done: done)
                        },
                        onEdit: {
                            model.presentEditComposer(for: reminder)
                        },
                        onDelete: {
                            model.delete(reminder)
                        }
                    )
                    .id(reminder.id)
                    .transition(rowTransition)
                }
            }
        }
        .padding(.top, isFirst ? 20 : 28)
    }

    private var emptyAgendaView: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle()
                    .strokeBorder(Color.wrAccent, lineWidth: 1.5)
                    .frame(width: 44, height: 44)

                Image(systemName: "checkmark")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color.wrAccent)
            }
            .padding(.bottom, 16)

            Text("All clear.")
                .font(.system(.title, design: .serif, weight: .semibold))
                .foregroundStyle(Color.wrInk)
                .padding(.bottom, 6)

            Text("Nothing scheduled. Enjoy the quiet.")
                .font(.subheadline)
                .foregroundStyle(Color.wrMuted)
                .multilineTextAlignment(.center)
                .padding(.bottom, 22)

            Button {
                model.presentNewComposer()
            } label: {
                Text("New Reminder")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.wrOnAccent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
            }
            .buttonStyle(.glassProminent)
            .tint(Color.wrAccent)

            if model.folderSource?.isLocal == true {
                Button("Sync with your Mac…") {
                    model.isFolderPickerPresented = true
                }
                .buttonStyle(.plain)
                .font(.footnote)
                .foregroundStyle(Color.wrAccent)
                .padding(.top, 14)
            }
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
        .containerRelativeFrame(.vertical) { length, _ in
            max(280, length - 280)
        }
    }

    private var completedListRow: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return Button {
            swipeCoordinator.resetAll()
            model.isCompletedPresented = true
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(Color.wrSuccess)

                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.wrOnAccent)
                }
                .frame(width: 24, height: 24)

                Text("Completed")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.wrInk)

                Spacer(minLength: 8)

                Text("\(model.completed.count)")
                    .font(.footnote.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Color.wrMuted)
                    .contentTransition(.numericText())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.wrRaised))

                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.wrMuted)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .wrCardSurface(colorScheme: colorScheme, shape: shape)
        .padding(.horizontal, 10)
        .padding(.top, 24)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Completed, \(model.completed.count)")
    }

    @ViewBuilder
    private var storageFooter: some View {
        if let source = model.folderSource {
            let provider = source.syncProvider
            let isICloud = (provider == .iCloud)
            let warningSymbol = isICloud ? "exclamationmark.icloud" : "exclamationmark.triangle"
            let uploadingSymbol = isICloud ? "arrow.up.circle" : "arrow.triangle.2.circlepath"

            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: source.isLocal ? "iphone" : (isICloud ? "icloud" : "folder"))
                    Text(Self.storageHeaderText(for: source))
                }
                .font(.footnote)
                .foregroundStyle(Color.wrMuted)

                if !source.isLocal {
                    switch model.syncFooter {
                    case .updated, nil:
                        if let syncedAt = model.lastSyncedAt {
                            Text(Format.syncedTimestamp(syncedAt, relativeTo: model.now))
                                .font(.caption)
                                .foregroundStyle(Color.wrMuted)
                        }
                    case .uploading:
                        Text("\(Image(systemName: uploadingSymbol)) Uploading to \(provider.cloudStatusName)…")
                            .font(.footnote)
                            .foregroundStyle(Color.wrMuted)
                            .multilineTextAlignment(.center)
                    case .notUploaded:
                        Text("\(Image(systemName: warningSymbol)) Not uploaded to \(provider.cloudStatusName) yet. Your changes are saved on this iPhone.")
                            .font(.footnote)
                            .foregroundStyle(Color.wrSoon)
                            .multilineTextAlignment(.center)
                    case .uploadFailed(let message):
                        Text("\(Image(systemName: warningSymbol)) \(Self.uploadFailedMessage(message, provider: provider))")
                            .font(.footnote)
                            .foregroundStyle(Color.wrOverdue)
                            .multilineTextAlignment(.center)
                    case .downloadTimedOut:
                        Text("\(Image(systemName: warningSymbol)) Couldn't get the latest from \(provider.cloudStatusName). Pull down to try again.")
                            .font(.footnote)
                            .foregroundStyle(Color.wrSoon)
                            .multilineTextAlignment(.center)
                    case .downloadFailed(let message):
                        Text("\(Image(systemName: warningSymbol)) \(provider.cloudStatusPrefix): \(message)")
                            .font(.footnote)
                            .foregroundStyle(Color.wrOverdue)
                            .multilineTextAlignment(.center)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.top, 28)
            .padding(.bottom, 8)
        }
    }

    private static func storageHeaderText(for source: FolderSource) -> String {
        if source.isLocal {
            return "Stored on this iPhone"
        }
        let provider = source.syncProvider
        if provider == .local {
            return "Synced with “\(source.folderName)”"
        }
        return "Synced with “\(source.folderName)” · \(provider.iosDisplayName)"
    }

    private static func uploadFailedMessage(_ message: String, provider: SyncProvider) -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let terminated: String
        if trimmed.hasSuffix(".") || trimmed.hasSuffix("!") || trimmed.hasSuffix("?") {
            terminated = trimmed
        } else {
            terminated = "\(trimmed)."
        }
        return "\(provider.cloudStatusPrefix) upload failed: \(terminated) Your changes are saved on this iPhone."
    }

    private var folderMenu: some View {
        Menu {
            if let source = model.folderSource {
                if source.isLocal {
                    Button {} label: {
                        Label("On This iPhone", systemImage: "iphone")
                    }
                    .disabled(true)

                    Button {
                        model.isFolderPickerPresented = true
                    } label: {
                        Label("Sync with a Folder…", systemImage: "folder.badge.plus")
                    }
                } else {
                    Button {} label: {
                        Label(source.folderName, systemImage: "folder")
                    }
                    .disabled(true)

                    Button {
                        model.isFolderPickerPresented = true
                    } label: {
                        Label("Change Folder…", systemImage: "folder.badge.gearshape")
                    }

                    Button {
                        model.isStopSyncingConfirmationPresented = true
                    } label: {
                        Label("Stop Syncing", systemImage: source.syncProvider == .iCloud ? "icloud.slash" : "externaldrive")
                    }
                }
            } else {
                Button {
                    model.isFolderPickerPresented = true
                } label: {
                    Label("Sync with a Folder…", systemImage: "folder.badge.plus")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .accessibilityLabel("Storage and sync options")
        }
    }
}

private struct UndoToastView: View {
    let toast: UndoToast
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: toast.systemImage)
                    .foregroundStyle(Color.wrAccent)
                Text(toast.message)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.wrInk)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button("Undo", action: onUndo)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.wrAccent)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: .capsule)
    }
}
