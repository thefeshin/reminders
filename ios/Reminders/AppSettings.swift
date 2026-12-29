import Combine
import Foundation
import SwiftUI

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    enum Keys {
        static let appearance = "settings.appearance"
        static let alertStyle = "settings.alertStyle"
        static let alertSound = "settings.alertSound"
        static let ringWhenSilent = "settings.ringWhenSilent"
        static let keepCompleted = "settings.keepCompleted"
        static let swipeEnabled = "settings.swipeEnabled"
        static let swipeLeftAction = "settings.swipeLeftAction"
        static let swipeRightAction = "settings.swipeRightAction"
        static let weekendDays = "settings.weekendDays"
    }

    private let defaults: UserDefaults

    @Published var appearance: AppAppearance {
        didSet {
            defaults.set(appearance.rawValue, forKey: Keys.appearance)
        }
    }

    @Published var alertStyle: AlertStyle {
        didSet {
            defaults.set(alertStyle.rawValue, forKey: Keys.alertStyle)
        }
    }

    @Published var alertSound: AlertSound {
        didSet {
            defaults.set(alertSound.rawValue, forKey: Keys.alertSound)
        }
    }

    @Published var ringWhenSilent: Bool {
        didSet {
            defaults.set(ringWhenSilent, forKey: Keys.ringWhenSilent)
        }
    }

    @Published var keepCompleted: Bool {
        didSet {
            defaults.set(keepCompleted, forKey: Keys.keepCompleted)
        }
    }

    @Published var swipeEnabled: Bool {
        didSet {
            defaults.set(swipeEnabled, forKey: Keys.swipeEnabled)
        }
    }

    @Published var swipeLeftAction: SwipeAction {
        didSet {
            defaults.set(swipeLeftAction.rawValue, forKey: Keys.swipeLeftAction)
        }
    }

    @Published var swipeRightAction: SwipeAction {
        didSet {
            defaults.set(swipeRightAction.rawValue, forKey: Keys.swipeRightAction)
        }
    }

    @Published var weekendDays: [Int] {
        didSet {
            defaults.set(weekendDays, forKey: Keys.weekendDays)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.appearance = defaults.string(forKey: Keys.appearance)
            .flatMap(AppAppearance.init(rawValue:)) ?? .system
        self.alertStyle = defaults.string(forKey: Keys.alertStyle)
            .flatMap(AlertStyle.init(rawValue:)) ?? .soundAndVibration
        self.alertSound = defaults.string(forKey: Keys.alertSound)
            .flatMap(AlertSound.init(rawValue:)) ?? .default
        self.ringWhenSilent = defaults.bool(forKey: Keys.ringWhenSilent)
        #if DEBUG
        let forceKeepCompleted = (defaults === UserDefaults.standard) && DebugLaunchOptions.keepCompleted
        self.keepCompleted = forceKeepCompleted ? true : defaults.bool(forKey: Keys.keepCompleted)
        #else
        self.keepCompleted = defaults.bool(forKey: Keys.keepCompleted)
        #endif
        if defaults.object(forKey: Keys.swipeEnabled) != nil {
            self.swipeEnabled = defaults.bool(forKey: Keys.swipeEnabled)
        } else {
            self.swipeEnabled = true
        }
        self.swipeLeftAction = defaults.string(forKey: Keys.swipeLeftAction)
            .flatMap(SwipeAction.init(rawValue:)) ?? .delete
        self.swipeRightAction = defaults.string(forKey: Keys.swipeRightAction)
            .flatMap(SwipeAction.init(rawValue:)) ?? .markDone
        self.weekendDays = WeekendDays.loadOrInitialize(from: defaults, key: Keys.weekendDays)
    }

    var alertProfile: AlertProfile {
        AlertProfile(
            style: alertStyle,
            sound: alertSound,
            ringWhenSilent: ringWhenSilent
        )
    }

    var effectiveAppearance: AppAppearance {
        #if DEBUG
        if let override = DebugLaunchOptions.appearanceOverride?.lowercased(),
           let parsed = AppAppearance(rawValue: override) {
            return parsed
        }
        #endif
        return appearance
    }

    var preferredColorScheme: ColorScheme? {
        switch effectiveAppearance {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    nonisolated static func currentAlertProfile(defaults: UserDefaults = .standard) -> AlertProfile {
        let style = defaults.string(forKey: Keys.alertStyle)
            .flatMap(AlertStyle.init(rawValue:)) ?? .soundAndVibration
        let sound = defaults.string(forKey: Keys.alertSound)
            .flatMap(AlertSound.init(rawValue:)) ?? .default
        let ringWhenSilent = defaults.bool(forKey: Keys.ringWhenSilent)
        return AlertProfile(
            style: style,
            sound: sound,
            ringWhenSilent: ringWhenSilent
        )
    }
}
