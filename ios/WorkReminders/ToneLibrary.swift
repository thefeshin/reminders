import AudioToolbox
import AVFoundation
import Foundation

final class ToneLibrary: @unchecked Sendable {
    static let shared = ToneLibrary()

    private let lock = NSLock()
    private var activePlayer: AVAudioPlayer?

    private init() {}

    static var soundsDirectoryURL: URL {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library", isDirectory: true)
        return library.appendingPathComponent("Sounds", isDirectory: true)
    }

    static func fileURL(for tone: Tone) -> URL {
        soundsDirectoryURL.appendingPathComponent(tone.fileName, isDirectory: false)
    }

    static func installIfNeeded() {
        let fm = FileManager.default
        let dir = soundsDirectoryURL
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return
        }

        for tone in Tone.allCases {
            let data = ToneSynth.wavData(for: tone)
            let url = dir.appendingPathComponent(tone.fileName, isDirectory: false)
            if let attrs = try? fm.attributesOfItem(atPath: url.path),
               let size = attrs[.size] as? NSNumber,
               size.intValue == data.count {
                continue
            }
            try? data.write(to: url, options: .atomic)
        }
    }

    static func preview(_ sound: AlertSound) {
        if let tone = sound.synthTone {
            preview(tone)
        } else {
            stopPreview()
            AudioServicesPlaySystemSound(1007)
        }
    }

    static func preview(_ tone: Tone) {
        shared.playPreview(tone: tone)
    }

    static func stopPreview() {
        shared.stopActivePlayer()
    }

    private func playPreview(tone: Tone) {
        stopActivePlayer()

        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, options: [.mixWithOthers])
        try? session.setActive(true)

        let data: Data
        let url = Self.fileURL(for: tone)
        if let existing = try? Data(contentsOf: url), !existing.isEmpty {
            data = existing
        } else {
            data = ToneSynth.wavData(for: tone)
        }

        guard let player = try? AVAudioPlayer(data: data) else {
            return
        }
        player.prepareToPlay()
        player.play()

        lock.lock()
        activePlayer = player
        lock.unlock()
    }

    private func stopActivePlayer() {
        lock.lock()
        let current = activePlayer
        activePlayer = nil
        lock.unlock()
        current?.stop()
    }
}
