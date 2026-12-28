import CryptoKit
import Foundation

enum AppAppearance: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}

enum AlertStyle: String, CaseIterable, Identifiable, Sendable {
    case soundAndVibration
    case vibrateOnly
    case silent

    var id: String { rawValue }

    var label: String {
        switch self {
        case .soundAndVibration: return "Sound & vibration"
        case .vibrateOnly: return "Vibrate only"
        case .silent: return "Silent"
        }
    }

    var systemImage: String {
        switch self {
        case .soundAndVibration: return "speaker.wave.2"
        case .vibrateOnly: return "iphone.radiowaves.left.and.right"
        case .silent: return "bell.slash"
        }
    }
}

enum AlertSound: String, CaseIterable, Identifiable, Sendable {
    case `default`
    case chime
    case bell
    case pulse
    case rise
    case soft
    case alarm

    var id: String { rawValue }

    var label: String {
        switch self {
        case .default: return "iOS Default"
        case .chime: return "Chime"
        case .bell: return "Bell"
        case .pulse: return "Pulse"
        case .rise: return "Rise"
        case .soft: return "Soft"
        case .alarm: return "Alarm"
        }
    }

    var synthTone: Tone? {
        switch self {
        case .default: return nil
        case .chime: return .chime
        case .bell: return .bell
        case .pulse: return .pulse
        case .rise: return .rise
        case .soft: return .soft
        case .alarm: return .alarm
        }
    }

    var fileName: String? {
        synthTone?.fileName
    }
}

enum AlertNotificationSound: Equatable, Sendable {
    case systemDefault
    case file(String)
    case none
}

struct AlertProfile: Equatable, Hashable, Sendable {
    let style: AlertStyle
    let sound: AlertSound
    let ringWhenSilent: Bool

    static let `default` = AlertProfile(
        style: .soundAndVibration,
        sound: .default,
        ringWhenSilent: false
    )

    var signature: String {
        "\(style.rawValue)|\(sound.rawValue)|\(ringWhenSilent ? "ring" : "notify")"
    }

    var notificationSound: AlertNotificationSound {
        switch style {
        case .soundAndVibration:
            if let fileName = sound.fileName {
                return .file(fileName)
            }
            return .systemDefault
        case .vibrateOnly:
            return .file(Tone.silent.fileName)
        case .silent:
            return .none
        }
    }

    /// File name in `Library/Sounds` used for a regular notification, or `nil` when using
    /// the iOS system default or silent (no sound).
    var soundFileName: String? {
        if case .file(let name) = notificationSound {
            return name
        }
        return nil
    }

    /// File name in `Library/Sounds` for an AlarmKit alarm, or `nil` for the default alarm sound.
    var alarmSoundFileName: String? {
        sound.fileName
    }
}

enum AlarmIdentifier {
    static let testAlarmUUID = uuid(forKey: "__wr_test_alarm__")

    static func uuid(forReminderID id: String, dueRaw: String) -> UUID {
        uuid(forKey: "\(id)\t\(dueRaw)")
    }

    static func uuid(forKey key: String) -> UUID {
        let namespaced = "me.thefeshin.work-reminders.alarm\0" + key
        let digest = SHA256.hash(data: Data(namespaced.utf8))
        var bytes = Array(digest.prefix(16))
        // RFC 4122 version 5 / variant 1 bits for a valid canonical UUID.
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}
