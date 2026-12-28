import SwiftUI
import UIKit

struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    let completedCount: Int
    let onProfileChanged: () -> Void
    let onSendTestAlert: () async -> Void
    let onClearCompleted: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var isRequestingAlarmAuth = false
    @State private var alarmErrorMessage: String?
    @State private var testAlertFeedback: String?
    @State private var testFeedbackTask: Task<Void, Never>?
    @State private var isClearCompletedConfirmationPresented = false

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
    }

    private var isSoundPickerEnabled: Bool {
        settings.alertStyle == .soundAndVibration
    }

    private var versionSummary: String {
        let info = Bundle.main.infoDictionary
        let short = (info?["CFBundleShortVersionString"] as? String) ?? "1.0"
        let build = (info?["CFBundleVersion"] as? String) ?? "1"
        return "\(short) (\(build))"
    }

    private var ringWhenSilentBinding: Binding<Bool> {
        Binding(
            get: { settings.ringWhenSilent },
            set: { newValue in
                handleRingWhenSilentChange(newValue)
            }
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    appearanceSection
                    weekendSection
                    swipeActionsSection
                    completedSection
                    alertsSection
                    aboutSection
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 28)
            }
            .background(Color.wrCanvas.ignoresSafeArea())
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) {
                        dismiss()
                    }
                    .tint(Color.wrAccent)
                }
            }
        }
        .tint(Color.wrAccent)
        .preferredColorScheme(settings.preferredColorScheme)
        .presentationDetents([.large])
        .presentationBackground(Color.wrCanvas)
        .onDisappear {
            ToneLibrary.stopPreview()
            testFeedbackTask?.cancel()
        }
        .confirmationDialog(
            completedCount == 1
                ? "Clear 1 completed reminder?"
                : "Clear \(completedCount) completed reminders?",
            isPresented: $isClearCompletedConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button("Clear Completed", role: .destructive) {
                onClearCompleted()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently deletes all completed reminders. A backup is saved on this iPhone.")
        }
    }

    // MARK: - Sections

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("APPEARANCE")

            VStack(alignment: .leading, spacing: 12) {
                Picker("Appearance", selection: $settings.appearance) {
                    ForEach(AppAppearance.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Appearance")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .wrCardSurface(colorScheme: colorScheme, shape: cardShape)
        }
    }

    private var weekendSection: some View {
        let orderedDays = WeekendDays.orderedWeekdays()
        let selectedSet = Set(settings.weekendDays)
        let atMaximum = selectedSet.count >= 6

        return VStack(alignment: .leading, spacing: 10) {
            sectionHeader("WEEKEND")

            HStack(spacing: 6) {
                ForEach(orderedDays, id: \.self) { isoDay in
                    let isSelected = selectedSet.contains(isoDay)
                    let isDisabled = atMaximum && !isSelected
                    let symbol = WeekendDays.shortSymbol(for: isoDay)

                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            settings.weekendDays = WeekendDays.toggling(isoDay, in: settings.weekendDays)
                        }
                    } label: {
                        Text(symbol)
                            .font(.footnote.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? Color.wrOnAccent : Color.wrInk)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(isSelected ? Color.wrAccent : Color.wrRaised)
                            )
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .opacity(isDisabled ? 0.35 : 1.0)
                    .disabled(isDisabled)
                    .accessibilityLabel(symbol)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .wrCardSurface(colorScheme: colorScheme, shape: cardShape)

            Text("Weekdays repeats skip these days. Each reminder keeps the weekend it was created with.")
                .font(.footnote)
                .foregroundStyle(Color.wrMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8)
        }
    }

    private var swipeActionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("SWIPE ACTIONS")

            VStack(spacing: 0) {
                Toggle(isOn: $settings.swipeEnabled) {
                    Text("Swipe on reminders")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color.wrInk)
                }
                .tint(Color.wrAccent)
                .padding(.horizontal, 18)
                .padding(.vertical, 14)

                hairlineDivider

                swipeActionPickerRow(
                    title: "Swipe left",
                    selection: $settings.swipeLeftAction
                )
                .opacity(settings.swipeEnabled ? 1.0 : 0.45)
                .disabled(!settings.swipeEnabled)

                hairlineDivider

                swipeActionPickerRow(
                    title: "Swipe right",
                    selection: $settings.swipeRightAction
                )
                .opacity(settings.swipeEnabled ? 1.0 : 0.45)
                .disabled(!settings.swipeEnabled)
            }
            .clipShape(cardShape)
            .wrCardSurface(colorScheme: colorScheme, shape: cardShape)

            Text("Swipe a reminder to act on it. A full swipe runs the action.")
                .font(.footnote)
                .foregroundStyle(Color.wrMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8)
        }
    }

    private func swipeActionPickerRow(
        title: String,
        selection: Binding<SwipeAction>
    ) -> some View {
        let current = selection.wrappedValue
        return Menu {
            Picker(title, selection: selection) {
                ForEach(SwipeAction.allCases) { action in
                    Label(action.label, systemImage: action.systemImage)
                        .tag(action)
                }
            }
        } label: {
            HStack(spacing: 12) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(Color.wrInk)

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    Image(systemName: current.systemImage)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(swipeActionTint(current))

                    Text(current.label)
                        .font(.body)
                        .foregroundStyle(Color.wrMuted)

                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.wrMuted)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(minHeight: 46)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("\(title), \(current.label)")
    }

    private func swipeActionTint(_ action: SwipeAction) -> Color {
        switch action {
        case .markDone: return Color.wrSuccess
        case .delete: return Color.wrOverdue
        case .edit: return Color.wrAccent
        case .none: return Color.wrMuted
        }
    }

    private var alertsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("ALERTS")

            // Alert style rows
            VStack(spacing: 0) {
                ForEach(Array(AlertStyle.allCases.enumerated()), id: \.element.id) { index, style in
                    if index > 0 {
                        hairlineDivider
                    }
                    alertStyleRow(style)
                }
            }
            .clipShape(cardShape)
            .wrCardSurface(colorScheme: colorScheme, shape: cardShape)

            // Sound list card
            VStack(alignment: .leading, spacing: 0) {
                Text("SOUND")
                    .font(.caption.weight(.semibold))
                    .tracking(1.6)
                    .foregroundStyle(Color.wrMuted)
                    .padding(.horizontal, 18)
                    .padding(.top, 14)
                    .padding(.bottom, 8)

                ForEach(Array(AlertSound.allCases.enumerated()), id: \.element.id) { index, sound in
                    if index > 0 {
                        hairlineDivider
                    }
                    soundRow(sound)
                }
            }
            .clipShape(cardShape)
            .wrCardSurface(colorScheme: colorScheme, shape: cardShape)
            .opacity(isSoundPickerEnabled ? 1.0 : 0.45)
            .disabled(!isSoundPickerEnabled)
            .accessibilityElement(children: .contain)

            // Ring even when Silent toggle card
            VStack(alignment: .leading, spacing: 0) {
                Toggle(isOn: ringWhenSilentBinding) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Ring even when Silent")
                            .font(.body.weight(.medium))
                            .foregroundStyle(Color.wrInk)
                        Text("Uses a full-screen alarm to break through Silent and Focus.")
                            .font(.footnote)
                            .foregroundStyle(Color.wrMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(Color.wrAccent)
                .disabled(isRequestingAlarmAuth)
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .wrCardSurface(colorScheme: colorScheme, shape: cardShape)

            // Alerts footer note (+ AlarmKit error if any)
            VStack(alignment: .leading, spacing: 6) {
                if let alarmErrorMessage {
                    Text(alarmErrorMessage)
                        .font(.footnote)
                        .foregroundStyle(Color.wrOverdue)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text("iOS decides whether alerts vibrate (Settings › Sounds & Haptics); apps can't turn vibration off for a notification.")
                    .font(.footnote)
                    .foregroundStyle(Color.wrMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 8)

            // Send Test Alert button card
            Button {
                triggerTestAlert()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: testAlertFeedback == nil ? "bell.badge" : "checkmark.circle.fill")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(testAlertFeedback == nil ? Color.wrAccent : Color.wrSuccess)

                    Text(testAlertFeedback ?? "Send Test Alert")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(testAlertFeedback == nil ? Color.wrAccent : Color.wrInk)

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 18)
                .frame(minHeight: 50)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .wrCardSurface(colorScheme: colorScheme, shape: cardShape)
        }
    }

    private var completedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("COMPLETED")

            VStack(alignment: .leading, spacing: 0) {
                Toggle(isOn: $settings.keepCompleted) {
                    Text("Keep completed reminders")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color.wrInk)
                }
                .tint(Color.wrAccent)
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .wrCardSurface(colorScheme: colorScheme, shape: cardShape)

            Text("Done reminders move to a Completed list instead of being deleted. Synced with your folder.")
                .font(.footnote)
                .foregroundStyle(Color.wrMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8)

            if completedCount > 0 {
                Button {
                    isClearCompletedConfirmationPresented = true
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "trash")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Color.wrOverdue)

                        Text("Clear Completed…")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Color.wrOverdue)

                        Spacer(minLength: 8)

                        Text("\(completedCount)")
                            .font(.footnote.weight(.semibold).monospacedDigit())
                            .foregroundStyle(Color.wrMuted)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.wrRaised))
                    }
                    .padding(.horizontal, 18)
                    .frame(minHeight: 50)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .wrCardSurface(colorScheme: colorScheme, shape: cardShape)
            }
        }
    }

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("ABOUT")

            HStack {
                Text("Version")
                    .font(.body)
                    .foregroundStyle(Color.wrInk)

                Spacer(minLength: 12)

                Text(versionSummary)
                    .font(.body.monospacedDigit())
                    .foregroundStyle(Color.wrMuted)
            }
            .padding(.horizontal, 18)
            .frame(minHeight: 48)
            .wrCardSurface(colorScheme: colorScheme, shape: cardShape)
        }
    }

    // MARK: - Subviews

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .tracking(1.6)
            .foregroundStyle(Color.wrMuted)
            .padding(.horizontal, 8)
    }

    private var hairlineDivider: some View {
        Rectangle()
            .fill(Color.wrHairline)
            .frame(height: 1)
            .padding(.leading, 18)
    }

    private func alertStyleRow(_ style: AlertStyle) -> some View {
        let isSelected = (settings.alertStyle == style)
        return Button {
            guard settings.alertStyle != style else { return }
            settings.alertStyle = style
            if style != .soundAndVibration {
                ToneLibrary.stopPreview()
            }
            onProfileChanged()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: style.systemImage)
                    .font(.body.weight(.medium))
                    .foregroundStyle(isSelected ? Color.wrAccent : Color.wrMuted)
                    .frame(width: 24, alignment: .center)
                    .accessibilityHidden(true)

                Text(style.label)
                    .font(.body)
                    .foregroundStyle(Color.wrInk)

                Spacer(minLength: 8)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.wrAccent)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func soundRow(_ sound: AlertSound) -> some View {
        let isSelected = (settings.alertSound == sound)
        return Button {
            settings.alertSound = sound
            ToneLibrary.preview(sound)
            onProfileChanged()
        } label: {
            HStack(spacing: 12) {
                Text(sound.label)
                    .font(.body)
                    .foregroundStyle(Color.wrInk)

                Spacer(minLength: 8)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.wrAccent)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - Actions

    private func handleRingWhenSilentChange(_ enabled: Bool) {
        if !enabled {
            alarmErrorMessage = nil
            settings.ringWhenSilent = false
            onProfileChanged()
            return
        }

        alarmErrorMessage = nil
        settings.ringWhenSilent = true
        isRequestingAlarmAuth = true

        Task { @MainActor in
            defer { isRequestingAlarmAuth = false }
            do {
                let state = try await AlarmScheduler.shared.requestAuthorization()
                switch state {
                case .authorized:
                    settings.ringWhenSilent = true
                    alarmErrorMessage = nil
                    onProfileChanged()
                case .denied:
                    settings.ringWhenSilent = false
                    alarmErrorMessage = "Alarm permission is denied. Enable Alarms for Reminders in iOS Settings to ring when Silent."
                    onProfileChanged()
                case .notDetermined:
                    settings.ringWhenSilent = false
                    alarmErrorMessage = "Alarm permission was not granted. Using regular notifications instead."
                    onProfileChanged()
                @unknown default:
                    settings.ringWhenSilent = false
                    alarmErrorMessage = "Alarm permission is unavailable on this device. Using regular notifications instead."
                    onProfileChanged()
                }
            } catch {
                settings.ringWhenSilent = false
                alarmErrorMessage = "Could not enable alarms: \(error.localizedDescription)"
                onProfileChanged()
            }
        }
    }

    private func triggerTestAlert() {
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)

        testFeedbackTask?.cancel()
        withAnimation(.easeInOut(duration: 0.15)) {
            testAlertFeedback = "Test alert in 5 s…"
        }

        Task {
            await onSendTestAlert()
        }

        testFeedbackTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                testAlertFeedback = nil
            }
        }
    }
}
