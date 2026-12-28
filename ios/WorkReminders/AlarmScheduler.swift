import ActivityKit
import AlarmKit
import Foundation
import SwiftUI

struct ReminderAlarmMetadata: AlarmMetadata, Equatable {
    let reminderID: String
    let dueRaw: String
    let profileSignature: String
}

final class AlarmScheduler: @unchecked Sendable {
    static let shared = AlarmScheduler()
    static let maxScheduledCount = 40

    private static let fingerprintsKey = "alarms.scheduledFingerprints"
    private let defaults: UserDefaults
    private let lock = NSLock()

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var authorizationState: AlarmManager.AuthorizationState {
        AlarmManager.shared.authorizationState
    }

    var isAuthorized: Bool {
        authorizationState == .authorized
    }

    func requestAuthorization() async throws -> AlarmManager.AuthorizationState {
        try await AlarmManager.shared.requestAuthorization()
    }

    func reconcile(reminders: [Reminder], now: Date, profile: AlertProfile) async {
        guard profile.ringWhenSilent, isAuthorized else {
            cancelAllAlarms(includeTestAlarm: !profile.ringWhenSilent)
            return
        }

        ToneLibrary.installIfNeeded()

        let nowRaw = Format.rawMinute(now)
        let upcoming: [(uuid: UUID, reminder: Reminder, date: Date)] = reminders
            .compactMap { reminder -> (UUID, Reminder, Date)? in
                guard !reminder.isDue(at: now, nowRaw: nowRaw),
                      let dueDate = reminder.dueDate,
                      dueDate > now else {
                    return nil
                }
                let uuid = AlarmIdentifier.uuid(forReminderID: reminder.id, dueRaw: reminder.dueRaw)
                return (uuid, reminder, dueDate)
            }
            .sorted { $0.2 < $1.2 }
            .prefix(Self.maxScheduledCount)
            .map { $0 }

        let manager = AlarmManager.shared
        let existingAlarms = (try? manager.alarms) ?? []
        var existingByID: [UUID: Alarm] = [:]
        for alarm in existingAlarms {
            existingByID[alarm.id] = alarm
        }

        let desiredIDs = Set(upcoming.map(\.uuid))
        for alarm in existingAlarms {
            if alarm.id == AlarmIdentifier.testAlarmUUID {
                continue
            }
            if !desiredIDs.contains(alarm.id) {
                try? manager.cancel(id: alarm.id)
            }
        }

        let previousFingerprints = loadFingerprints()
        var nextFingerprints: [String: String] = [:]

        for item in upcoming {
            let key = item.uuid.uuidString
            let fingerprint = "\(item.reminder.title)\t\(profile.signature)"
            if let existing = existingByID[item.uuid],
               existing.schedule == .fixed(item.date),
               previousFingerprints[key] == fingerprint {
                nextFingerprints[key] = fingerprint
                continue
            }

            if existingByID[item.uuid] != nil {
                try? manager.cancel(id: item.uuid)
            }

            let config = makeConfiguration(
                title: item.reminder.title,
                date: item.date,
                metadata: ReminderAlarmMetadata(
                    reminderID: item.reminder.id,
                    dueRaw: item.reminder.dueRaw,
                    profileSignature: profile.signature
                ),
                profile: profile
            )
            if (try? await manager.schedule(id: item.uuid, configuration: config)) != nil {
                nextFingerprints[key] = fingerprint
            }
        }

        saveFingerprints(nextFingerprints)
    }

    func cancelAllAlarms(includeTestAlarm: Bool = true) {
        let manager = AlarmManager.shared
        let existing = (try? manager.alarms) ?? []
        for alarm in existing {
            if !includeTestAlarm && alarm.id == AlarmIdentifier.testAlarmUUID {
                continue
            }
            try? manager.cancel(id: alarm.id)
        }
        saveFingerprints([:])
    }

    func scheduleTestAlarm(after seconds: TimeInterval, profile: AlertProfile) async throws {
        ToneLibrary.installIfNeeded()

        let manager = AlarmManager.shared
        let id = AlarmIdentifier.testAlarmUUID
        try? manager.cancel(id: id)

        let fireDate = Date().addingTimeInterval(seconds)
        let config = makeConfiguration(
            title: "Test alert",
            date: fireDate,
            metadata: ReminderAlarmMetadata(
                reminderID: "test-alert",
                dueRaw: Format.rawMinute(fireDate),
                profileSignature: profile.signature
            ),
            profile: profile
        )
        _ = try await manager.schedule(id: id, configuration: config)
    }

    private func makeConfiguration(
        title: String,
        date: Date,
        metadata: ReminderAlarmMetadata,
        profile: AlertProfile
    ) -> AlarmManager.AlarmConfiguration<ReminderAlarmMetadata> {
        let alertPresentation: AlarmPresentation.Alert
        if #available(iOS 26.1, *) {
            alertPresentation = AlarmPresentation.Alert(
                title: LocalizedStringResource(stringLiteral: title)
            )
        } else {
            let stopButton = AlarmButton(
                text: "Stop",
                textColor: Color.wrOnAccent,
                systemImageName: "stop.circle"
            )
            alertPresentation = AlarmPresentation.Alert(
                title: LocalizedStringResource(stringLiteral: title),
                stopButton: stopButton
            )
        }

        let presentation = AlarmPresentation(alert: alertPresentation)
        let attributes = AlarmAttributes<ReminderAlarmMetadata>(
            presentation: presentation,
            metadata: metadata,
            tintColor: Color.wrAccent
        )

        let alarmSound: AlertConfiguration.AlertSound
        if let fileName = profile.alarmSoundFileName {
            alarmSound = .named(fileName)
        } else {
            alarmSound = .default
        }

        return .alarm(
            schedule: .fixed(date),
            attributes: attributes,
            sound: alarmSound
        )
    }

    private func loadFingerprints() -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        return defaults.dictionary(forKey: Self.fingerprintsKey) as? [String: String] ?? [:]
    }

    private func saveFingerprints(_ value: [String: String]) {
        lock.lock()
        defer { lock.unlock() }
        defaults.set(value, forKey: Self.fingerprintsKey)
    }
}
