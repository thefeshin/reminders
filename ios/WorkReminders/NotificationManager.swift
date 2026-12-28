import BackgroundTasks
import Foundation
import UserNotifications

final class NotificationManager: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = NotificationManager()
    static let refreshTaskIdentifier = "me.thefeshin.work-reminders.refresh"
    private static let identifierPrefix = "wr-"
    private static let testNotificationIdentifier = "test-wr-alert"
    private static let profileUserInfoKey = "alertProfile"
    private static let maxScheduledCount = 60

    private let lock = NSLock()
    private var isConfigured = false
    private var hasRequestedAuthorization = false

    private override init() {
        super.init()
    }

    func configure() {
        let shouldRegister: Bool = {
            lock.lock()
            defer { lock.unlock() }
            guard !isConfigured else { return false }
            isConfigured = true
            return true
        }()
        guard shouldRegister else { return }

        UNUserNotificationCenter.current().delegate = self

        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: Self.refreshTaskIdentifier,
            using: nil
        ) { [weak self] task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            self?.handleBackgroundRefresh(refreshTask)
        }
    }

    func scheduleBackgroundRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshTaskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    func requestAuthorizationIfNeeded() async {
        guard !DebugLaunchOptions.skipNotificationPrompt else { return }

        let shouldPrompt: Bool = {
            lock.lock()
            defer { lock.unlock() }
            guard !hasRequestedAuthorization else { return false }
            hasRequestedAuthorization = true
            return true
        }()
        guard shouldPrompt else { return }

        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        }
    }

    func reconcile(
        reminders: [Reminder],
        now: Date = Date(),
        profile: AlertProfile? = nil
    ) async {
        let activeProfile = profile ?? AppSettings.currentAlertProfile()
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        let notificationsAllowed = settings.authorizationStatus == .authorized
            || settings.authorizationStatus == .provisional

        let nowRaw = Format.rawMinute(now)
        if notificationsAllowed {
            let dueCount = reminders.filter { $0.isDue(at: now, nowRaw: nowRaw) }.count
            try? await center.setBadgeCount(dueCount)
        }

        // AlarmKit mode: schedule full-screen alarms instead of regular notifications.
        if activeProfile.ringWhenSilent && AlarmScheduler.shared.isAuthorized {
            await removeAllReminderNotifications(center: center)
            await AlarmScheduler.shared.reconcile(reminders: reminders, now: now, profile: activeProfile)
            return
        }

        // Regular notification mode: cancel any previously scheduled alarms.
        AlarmScheduler.shared.cancelAllAlarms(includeTestAlarm: !activeProfile.ringWhenSilent)

        guard notificationsAllowed else {
            return
        }

        if activeProfile.soundFileName != nil {
            ToneLibrary.installIfNeeded()
        }

        let upcoming: [(id: String, reminder: Reminder, date: Date)] = reminders
            .compactMap { reminder -> (String, Reminder, Date)? in
                guard !reminder.isDue(at: now, nowRaw: nowRaw),
                      let dueDate = reminder.dueDate,
                      dueDate > now else {
                    return nil
                }
                let identifier = "\(Self.identifierPrefix)\(reminder.id)-\(reminder.dueRaw)"
                return (identifier, reminder, dueDate)
            }
            .sorted { $0.2 < $1.2 }
            .prefix(Self.maxScheduledCount)
            .map { $0 }

        var desiredByID: [String: (reminder: Reminder, date: Date)] = [:]
        for item in upcoming {
            desiredByID[item.id] = (item.reminder, item.date)
        }

        let pending = await center.pendingNotificationRequests()
        var existingMatchingIDs = Set<String>()
        var identifiersToRemove: [String] = []

        for request in pending where request.identifier.hasPrefix(Self.identifierPrefix) {
            let storedSignature = request.content.userInfo[Self.profileUserInfoKey] as? String
            if let desired = desiredByID[request.identifier],
               request.content.body == desired.reminder.title,
               storedSignature == activeProfile.signature {
                existingMatchingIDs.insert(request.identifier)
            } else {
                identifiersToRemove.append(request.identifier)
            }
        }

        if !identifiersToRemove.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: identifiersToRemove)
        }

        let calendar = Calendar.current
        let sound = notificationSound(for: activeProfile)
        for item in upcoming where !existingMatchingIDs.contains(item.id) {
            let content = UNMutableNotificationContent()
            content.title = "Reminder"
            content.body = item.reminder.title
            content.sound = sound
            content.userInfo = [Self.profileUserInfoKey: activeProfile.signature]

            let components = calendar.dateComponents(
                [.year, .month, .day, .hour, .minute],
                from: item.date
            )
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            let request = UNNotificationRequest(
                identifier: item.id,
                content: content,
                trigger: trigger
            )
            try? await center.add(request)
        }
    }

    func scheduleTestAlert(profile: AlertProfile? = nil) async {
        let activeProfile = profile ?? AppSettings.currentAlertProfile()

        if activeProfile.ringWhenSilent && AlarmScheduler.shared.isAuthorized {
            do {
                try await AlarmScheduler.shared.scheduleTestAlarm(after: 5, profile: activeProfile)
                return
            } catch {
                // Fall back to a regular notification if AlarmKit scheduling fails.
            }
        }

        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        }

        if activeProfile.soundFileName != nil {
            ToneLibrary.installIfNeeded()
        }

        center.removePendingNotificationRequests(withIdentifiers: [Self.testNotificationIdentifier])

        let content = UNMutableNotificationContent()
        content.title = "Test alert"
        content.body = "Alerts are configured with your current settings."
        content.sound = notificationSound(for: activeProfile)
        content.userInfo = [Self.profileUserInfoKey: activeProfile.signature]

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
        let request = UNNotificationRequest(
            identifier: Self.testNotificationIdentifier,
            content: content,
            trigger: trigger
        )
        try? await center.add(request)
    }

    private func removeAllReminderNotifications(center: UNUserNotificationCenter) async {
        let pending = await center.pendingNotificationRequests()
        let ids = pending
            .map(\.identifier)
            .filter { $0.hasPrefix(Self.identifierPrefix) }
        if !ids.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: ids)
        }
    }

    private func notificationSound(for profile: AlertProfile) -> UNNotificationSound? {
        switch profile.notificationSound {
        case .systemDefault:
            return .default
        case .file(let name):
            return UNNotificationSound(named: UNNotificationSoundName(rawValue: name))
        case .none:
            return nil
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(
        _: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let profile = AppSettings.currentAlertProfile()
        if notification.request.content.sound == nil || profile.style == .silent {
            completionHandler([.banner])
        } else {
            completionHandler([.banner, .sound])
        }
    }

    // MARK: - Background Refresh

    private final class CompletionGate: @unchecked Sendable {
        private let lock = NSLock()
        private var didComplete = false

        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !didComplete else { return false }
            didComplete = true
            return true
        }
    }

    private func handleBackgroundRefresh(_ task: BGAppRefreshTask) {
        scheduleBackgroundRefresh()

        let gate = CompletionGate()
        let finish: @Sendable (Bool) -> Void = { success in
            if gate.claim() {
                task.setTaskCompleted(success: success)
            }
        }

        let workTask = Task {
            let store = ReminderFileStore.shared
            switch store.resolveInitialFolder() {
            case .success(let source?):
                do {
                    let load = try await store.loadReminders(from: source, freshnessTimeout: 5)
                    guard !Task.isCancelled else {
                        finish(false)
                        return
                    }
                    await self.reconcile(reminders: load.reminders, now: Date())
                    finish(true)
                } catch {
                    finish(false)
                }
            case .success(nil), .failure:
                finish(true)
            }
        }

        task.expirationHandler = {
            workTask.cancel()
            finish(false)
        }
    }
}
