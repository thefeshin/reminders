import SwiftUI

@main
struct WorkRemindersApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model: RemindersViewModel
    @StateObject private var settings: AppSettings

    init() {
        NotificationManager.shared.configure()
        Task.detached(priority: .utility) {
            ToneLibrary.installIfNeeded()
        }
        _model = StateObject(wrappedValue: RemindersViewModel())
        _settings = StateObject(wrappedValue: AppSettings.shared)
    }

    var body: some Scene {
        WindowGroup {
            ContentView(model: model, settings: settings)
                .preferredColorScheme(settings.preferredColorScheme)
                .onChange(of: scenePhase, initial: true) { _, newPhase in
                    switch newPhase {
                    case .active:
                        model.startPolling()
                        if model.folderSource != nil {
                            Task {
                                await model.refresh(userInitiated: true)
                            }
                        }
                    case .background:
                        model.stopPolling()
                        NotificationManager.shared.scheduleBackgroundRefresh()
                    case .inactive:
                        model.stopPolling()
                    @unknown default:
                        break
                    }
                }
        }
    }
}
