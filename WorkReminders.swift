// Work Reminders: work follow-ups in the menu bar.
//
// Reads tab-separated reminders from $WORK_REMINDERS_DIR (default
// ~/.config/work-reminders), posts a notification once when each comes due, and
// shows due and upcoming items in a Liquid Glass menu bar panel with inline
// expandable reminder cards, click-to-copy commands, and live updates.
//
// Build and install with install.sh next to this file.

import AppKit
#if !SNAPSHOT
import CoreServices
import Network
import os
#endif
import SwiftUI
import UserNotifications

private let bundleID = "dev.ai-sub.work-reminders"
private let pollEvery: TimeInterval = 30
private let panelWidth: CGFloat = 360
private let panelCornerRadius: CGFloat = 18
private let cardCornerRadius: CGFloat = 10
private let codeCornerRadius: CGFloat = 6
private let panelTopGap: CGFloat = 6
private let panelScreenMargin: CGFloat = 8
private let panelFadeDuration: TimeInterval = 0.15

// MARK: - Palette

private extension NSColor {
    static func wrHex(_ rgb: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: alpha
        )
    }

    static func wrDynamic(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.aqua, .darkAqua])
            return wrHex(match == .darkAqua ? dark : light)
        }
    }

    static let wrOverdueNS = wrDynamic(light: 0xD93A45, dark: 0xFF6B73)
    static let wrAccentNS = wrDynamic(light: 0x4C55D9, dark: 0x8D96FF)
}

private extension Color {
    static let wrCanvas = Color(nsColor: .wrDynamic(light: 0xF4F6FA, dark: 0x0E1220))
    static let wrCard = Color(nsColor: .wrDynamic(light: 0xFFFFFF, dark: 0x171C2C))
    static let wrRaised = Color(nsColor: .wrDynamic(light: 0xEBEEF5, dark: 0x222839))
    static let wrInk = Color(nsColor: .wrDynamic(light: 0x161B2E, dark: 0xE7EAF4))
    static let wrMuted = Color(nsColor: .wrDynamic(light: 0x5E6781, dark: 0x98A1B9))
    static let wrHairline = Color(nsColor: .wrDynamic(light: 0xDCE1EB, dark: 0x2A3044))
    static let wrAccent = Color(nsColor: .wrDynamic(light: 0x4C55D9, dark: 0x8D96FF))
    static let wrOnAccent = Color(nsColor: .wrDynamic(light: 0xFFFFFF, dark: 0x0E1220))
    static let wrOverdue = Color(nsColor: .wrDynamic(light: 0xD93A45, dark: 0xFF6B73))
    static let wrSoon = Color(nsColor: .wrDynamic(light: 0x087A70, dark: 0x3CCFBE))
    static let wrSuccess = Color(nsColor: .wrDynamic(light: 0x22975A, dark: 0x4CC38A))
}

// MARK: - Settings

enum MacSettingsKeys {
    static let appearance = "settings.appearance"
    static let alertSound = "settings.alertSound"
    static let soundInFocus = "settings.soundInFocus"
    static let keepCompleted = "settings.keepCompleted"
    static let syncFolderPath = "settings.syncFolderPath"
    static let weekendDays = "settings.weekendDays"
}

enum SyncFolderSource: Equatable {
    case explicit
    case environment
    case savedSetting
    case defaultPath
}

struct ResolvedSyncFolder: Equatable {
    let url: URL
    let source: SyncFolderSource
}

enum SyncFolderResolver {
    static func defaultDirectoryURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".config/work-reminders", isDirectory: true)
    }

    static func resolve(
        explicitURL: URL?,
        environmentPath: String?,
        savedPath: String?,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> ResolvedSyncFolder {
        if let explicitURL {
            return ResolvedSyncFolder(url: explicitURL, source: .explicit)
        }
        if let env = environmentPath?.trimmingCharacters(in: .whitespacesAndNewlines), !env.isEmpty {
            return ResolvedSyncFolder(
                url: URL(fileURLWithPath: expandTilde(env, home: home.path), isDirectory: true),
                source: .environment
            )
        }
        if let saved = savedPath?.trimmingCharacters(in: .whitespacesAndNewlines), !saved.isEmpty {
            return ResolvedSyncFolder(
                url: URL(fileURLWithPath: expandTilde(saved, home: home.path), isDirectory: true),
                source: .savedSetting
            )
        }
        return ResolvedSyncFolder(url: defaultDirectoryURL(home: home), source: .defaultPath)
    }

    static func expandTilde(_ path: String, home: String) -> String {
        let normalizedHome = home.hasSuffix("/") && home.count > 1 ? String(home.dropLast()) : home
        if path == "~" {
            return normalizedHome
        }
        if path.hasPrefix("~/") {
            return normalizedHome + "/" + path.dropFirst(2)
        }
        return path
    }
}

struct SyncFolderNotice: Equatable {
    let text: String
    let isError: Bool
}

enum SyncFolderSwitchPlan: Equatable {
    case sameFolder
    case unwritable(String)
    case useExistingTarget(reminderCount: Int)
    case askCopyCurrent(currentReminderCount: Int)
    case switchDirectly
}

enum SyncFolderSwitchError: LocalizedError, Equatable {
    case unwritable(String)
    case targetNotEmpty
    case copyFailed(String)

    var errorDescription: String? {
        switch self {
        case .unwritable(let msg):
            return msg
        case .targetNotEmpty:
            return "The new folder now has its own reminders, so nothing was copied."
        case .copyFailed(let msg):
            return msg
        }
    }
}

enum SyncFolderSwitcher {
    private enum CoordinatedDataRead {
        case missing
        case data(Data)
        case failed(String)
    }

    static func sameResolvedDirectory(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.resolvingSymlinksInPath().standardizedFileURL.path
            == rhs.resolvingSymlinksInPath().standardizedFileURL.path
    }

    static func isEmptyOrWhitespaceOnly(_ data: Data) -> Bool {
        if data.isEmpty { return true }
        guard let text = String(data: data, encoding: .utf8) else { return false }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func checkWritable(directoryURL: URL) -> Result<Void, SyncFolderSwitchError> {
        let fm = FileManager.default
        let resolved = directoryURL.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: resolved.path, isDirectory: &isDir) {
            guard isDir.boolValue else {
                return .failure(.unwritable("The selected path is not a folder."))
            }
        } else {
            do {
                try fm.createDirectory(at: resolved, withIntermediateDirectories: true)
            } catch {
                return .failure(.unwritable("Could not create folder: \(error.localizedDescription)"))
            }
        }

        let probeURL = resolved.appendingPathComponent(".wr-write-probe-\(UUID().uuidString).tmp")
        do {
            try Data().write(to: probeURL, options: .withoutOverwriting)
            try? fm.removeItem(at: probeURL)
            return .success(())
        } catch {
            try? fm.removeItem(at: probeURL)
            return .failure(.unwritable("Can't write to this folder: \(error.localizedDescription)"))
        }
    }

    static func planSwitch(from currentStore: ReminderStore, to targetDirectoryURL: URL) -> SyncFolderSwitchPlan {
        if sameResolvedDirectory(currentStore.directoryURL, targetDirectoryURL) {
            return .sameFolder
        }
        if case .failure(let error) = checkWritable(directoryURL: targetDirectoryURL) {
            return .unwritable(error.localizedDescription)
        }

        let targetRemindersURL = targetDirectoryURL.appendingPathComponent("reminders.tsv")
        switch coordinatedReadData(at: targetRemindersURL) {
        case .failed(let message):
            return .unwritable("Can't read reminders.tsv in this folder: \(message)")
        case .data(let data) where !isEmptyOrWhitespaceOnly(data):
            let parsedCount: Int
            if let text = String(data: data, encoding: .utf8) {
                parsedCount = ReminderStore.parseReminders(from: text).count
            } else {
                parsedCount = 0
            }
            return .useExistingTarget(reminderCount: parsedCount)
        case .missing, .data:
            break
        }

        if case .data(let sourceData) = coordinatedReadData(at: currentStore.remindersURL),
           let currentText = String(data: sourceData, encoding: .utf8) {
            let currentCount = ReminderStore.parseReminders(from: currentText).count
            if currentCount > 0 {
                return .askCopyCurrent(currentReminderCount: currentCount)
            }
        }
        return .switchDirectly
    }

    static func existingReminderCount(in directoryURL: URL) -> Int {
        let targetRemindersURL = directoryURL.appendingPathComponent("reminders.tsv")
        guard case .data(let data) = coordinatedReadData(at: targetRemindersURL),
              let text = String(data: data, encoding: .utf8) else {
            return 0
        }
        return ReminderStore.parseReminders(from: text).count
    }

    /// Copies `reminders.tsv` (only if the target is still absent or whitespace-only right before writing),
    /// merges or copies `completed.tsv` (never overwriting existing target history), and copies `notified`
    /// (only if absent in target) using file coordination. Never modifies or deletes originals.
    static func copyData(
        from currentStore: ReminderStore,
        to targetDirectoryURL: URL
    ) -> Result<Void, SyncFolderSwitchError> {
        if sameResolvedDirectory(currentStore.directoryURL, targetDirectoryURL) {
            return .success(())
        }
        if case .failure(let error) = checkWritable(directoryURL: targetDirectoryURL) {
            return .failure(error)
        }

        let fm = FileManager.default
        let targetResolvedDir = targetDirectoryURL.resolvingSymlinksInPath()

        let sourceReminders = currentStore.remindersURL.resolvingSymlinksInPath()
        let targetReminders = targetResolvedDir.appendingPathComponent("reminders.tsv")
        if case .failure(let error) = coordinatedCopyRemindersIfTargetEmpty(
            from: sourceReminders,
            to: targetReminders
        ) {
            return .failure(error)
        }

        let sourceCompleted = currentStore.completedURL.resolvingSymlinksInPath()
        let targetCompleted = targetResolvedDir.appendingPathComponent("completed.tsv")
        if fm.fileExists(atPath: sourceCompleted.path) {
            if case .failure(let error) = coordinatedCopyOrMergeCompleted(
                from: sourceCompleted,
                to: targetCompleted
            ) {
                return .failure(error)
            }
        }

        let sourceNotified = currentStore.notifiedURL.resolvingSymlinksInPath()
        let targetNotified = targetResolvedDir.appendingPathComponent("notified")
        if fm.fileExists(atPath: sourceNotified.path), !fm.fileExists(atPath: targetNotified.path) {
            if case .failure(let error) = coordinatedCopyIfAbsent(
                from: sourceNotified,
                to: targetNotified
            ) {
                return .failure(error)
            }
        }

        return .success(())
    }

    static func usingExistingMessage(count: Int) -> String {
        let noun = count == 1 ? "reminder" : "reminders"
        return "Using the \(count) \(noun) in this folder. Your old folder is unchanged."
    }

    private static func isFileNotFound(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain,
           nsError.code == NSFileReadNoSuchFileError || nsError.code == NSFileNoSuchFileError {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain, nsError.code == Int(ENOENT) {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isFileNotFound(underlying)
        }
        return false
    }

    private static func writeAtomically(_ data: Data, to destination: URL) throws {
        let tmp = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
        try data.write(to: tmp, options: .withoutOverwriting)
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: tmp)
            } else {
                try FileManager.default.moveItem(at: tmp, to: destination)
            }
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
    }

    private static func coordinatedReadData(at url: URL) -> CoordinatedDataRead {
        let resolved = url.resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: resolved.path) else {
            return .missing
        }
        var coordError: NSError?
        var readData: Data?
        var readFailure: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: resolved, options: [], error: &coordError) { readURL in
            do {
                guard FileManager.default.fileExists(atPath: readURL.path) else {
                    return
                }
                readData = try Data(contentsOf: readURL)
            } catch {
                readFailure = error
            }
        }
        if let coordError {
            return isFileNotFound(coordError) ? .missing : .failed(coordError.localizedDescription)
        }
        if let readFailure {
            return isFileNotFound(readFailure) ? .missing : .failed(readFailure.localizedDescription)
        }
        guard let data = readData else {
            return .missing
        }
        return .data(data)
    }

    private static func coordinatedCopyRemindersIfTargetEmpty(
        from sourceURL: URL,
        to destinationURL: URL
    ) -> Result<Void, SyncFolderSwitchError> {
        let sourceData: Data?
        switch coordinatedReadData(at: sourceURL) {
        case .missing:
            sourceData = nil
        case .data(let data):
            sourceData = data
        case .failed(let message):
            return .failure(.copyFailed("Could not read \(sourceURL.lastPathComponent): \(message)"))
        }

        let checkAndWrite: (URL?, URL) -> Result<Void, SyncFolderSwitchError> = { readURL, writeURL in
            let inspectURL = readURL ?? writeURL
            if FileManager.default.fileExists(atPath: inspectURL.path) {
                do {
                    let existingData = try Data(contentsOf: inspectURL)
                    if !isEmptyOrWhitespaceOnly(existingData) {
                        return .failure(.targetNotEmpty)
                    }
                } catch {
                    if !isFileNotFound(error) {
                        return .failure(.copyFailed("Could not read \(destinationURL.lastPathComponent): \(error.localizedDescription)"))
                    }
                }
            }
            guard let sourceData else {
                return .success(())
            }
            do {
                try writeAtomically(sourceData, to: writeURL)
                return .success(())
            } catch {
                return .failure(.copyFailed("Could not write \(destinationURL.lastPathComponent): \(error.localizedDescription)"))
            }
        }

        let coordinator = NSFileCoordinator()
        var coordError: NSError?
        var opResult: Result<Void, SyncFolderSwitchError>?
        coordinator.coordinate(
            readingItemAt: destinationURL,
            options: [],
            writingItemAt: destinationURL,
            options: .forReplacing,
            error: &coordError
        ) { readURL, writeURL in
            opResult = checkAndWrite(readURL, writeURL)
        }

        if let coordError {
            if isFileNotFound(coordError) {
                var writeCoordError: NSError?
                var writeResult: Result<Void, SyncFolderSwitchError>?
                coordinator.coordinate(
                    writingItemAt: destinationURL,
                    options: .forReplacing,
                    error: &writeCoordError
                ) { writeURL in
                    writeResult = checkAndWrite(nil, writeURL)
                }
                if let writeCoordError {
                    return .failure(.copyFailed("Could not write \(destinationURL.lastPathComponent): \(writeCoordError.localizedDescription)"))
                }
                return writeResult ?? .failure(.copyFailed("Could not write \(destinationURL.lastPathComponent)."))
            }
            return .failure(.copyFailed("Could not access \(destinationURL.lastPathComponent): \(coordError.localizedDescription)"))
        }

        return opResult ?? .failure(.copyFailed("Could not write \(destinationURL.lastPathComponent)."))
    }

    private static func coordinatedCopyOrMergeCompleted(
        from sourceURL: URL,
        to destinationURL: URL
    ) -> Result<Void, SyncFolderSwitchError> {
        let sourceData: Data
        switch coordinatedReadData(at: sourceURL) {
        case .missing:
            return .success(())
        case .data(let data):
            guard !isEmptyOrWhitespaceOnly(data) else {
                return .success(())
            }
            sourceData = data
        case .failed(let message):
            return .failure(.copyFailed("Could not read \(sourceURL.lastPathComponent): \(message)"))
        }

        let mergeAndWrite: (URL?, URL) -> Result<Void, SyncFolderSwitchError> = { readURL, writeURL in
            let inspectURL = readURL ?? writeURL
            var targetExistingData: Data?
            if FileManager.default.fileExists(atPath: inspectURL.path) {
                do {
                    targetExistingData = try Data(contentsOf: inspectURL)
                } catch {
                    if !isFileNotFound(error) {
                        return .failure(.copyFailed("Could not read \(destinationURL.lastPathComponent): \(error.localizedDescription)"))
                    }
                }
            }

            let dataToWrite: Data
            if let existingData = targetExistingData, !isEmptyOrWhitespaceOnly(existingData) {
                guard let targetText = String(data: existingData, encoding: .utf8) else {
                    return .failure(.copyFailed("Could not merge \(destinationURL.lastPathComponent): target file is not valid UTF-8."))
                }
                guard let sourceText = String(data: sourceData, encoding: .utf8) else {
                    return .failure(.copyFailed("Could not merge \(sourceURL.lastPathComponent): source file is not valid UTF-8."))
                }
                let merged = CompletedLog.merging(folder: targetText, device: sourceText)
                dataToWrite = Data(merged.utf8)
            } else {
                dataToWrite = sourceData
            }

            do {
                try writeAtomically(dataToWrite, to: writeURL)
                return .success(())
            } catch {
                return .failure(.copyFailed("Could not write \(destinationURL.lastPathComponent): \(error.localizedDescription)"))
            }
        }

        let coordinator = NSFileCoordinator()
        var coordError: NSError?
        var opResult: Result<Void, SyncFolderSwitchError>?
        coordinator.coordinate(
            readingItemAt: destinationURL,
            options: [],
            writingItemAt: destinationURL,
            options: .forReplacing,
            error: &coordError
        ) { readURL, writeURL in
            opResult = mergeAndWrite(readURL, writeURL)
        }

        if let coordError {
            if isFileNotFound(coordError) {
                var writeCoordError: NSError?
                var writeResult: Result<Void, SyncFolderSwitchError>?
                coordinator.coordinate(
                    writingItemAt: destinationURL,
                    options: .forReplacing,
                    error: &writeCoordError
                ) { writeURL in
                    writeResult = mergeAndWrite(nil, writeURL)
                }
                if let writeCoordError {
                    return .failure(.copyFailed("Could not write \(destinationURL.lastPathComponent): \(writeCoordError.localizedDescription)"))
                }
                return writeResult ?? .failure(.copyFailed("Could not write \(destinationURL.lastPathComponent)."))
            }
            return .failure(.copyFailed("Could not access \(destinationURL.lastPathComponent): \(coordError.localizedDescription)"))
        }

        return opResult ?? .failure(.copyFailed("Could not write \(destinationURL.lastPathComponent)."))
    }

    private static func coordinatedCopyIfAbsent(
        from sourceURL: URL,
        to destinationURL: URL
    ) -> Result<Void, SyncFolderSwitchError> {
        let sourceData: Data
        switch coordinatedReadData(at: sourceURL) {
        case .missing:
            return .success(())
        case .data(let data):
            sourceData = data
        case .failed(let message):
            return .failure(.copyFailed("Could not read \(sourceURL.lastPathComponent): \(message)"))
        }

        var writeCoordError: NSError?
        var writeFailure: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(writingItemAt: destinationURL, options: .forReplacing, error: &writeCoordError) { writeURL in
            if FileManager.default.fileExists(atPath: writeURL.path) {
                return
            }
            do {
                try writeAtomically(sourceData, to: writeURL)
            } catch {
                writeFailure = error
            }
        }
        if let writeCoordError {
            return .failure(.copyFailed("Could not write \(destinationURL.lastPathComponent): \(writeCoordError.localizedDescription)"))
        }
        if let writeFailure {
            return .failure(.copyFailed("Could not write \(destinationURL.lastPathComponent): \(writeFailure.localizedDescription)"))
        }
        return .success(())
    }
}

struct MacAlertSoundDecision: Equatable {
    let notificationSoundName: String?
    let playDirectly: String?
}

enum MacAlertSoundPolicy {
    static func resolve(selectedSound: String, soundInFocus: Bool) -> MacAlertSoundDecision {
        let trimmed = selectedSound.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != MacAlertSounds.noneName else {
            return MacAlertSoundDecision(notificationSoundName: nil, playDirectly: nil)
        }
        if soundInFocus {
            return MacAlertSoundDecision(notificationSoundName: nil, playDirectly: trimmed)
        }
        return MacAlertSoundDecision(notificationSoundName: trimmed, playDirectly: nil)
    }
}

enum MacAlertSounds {
    static let noneName = "None"
    static let defaultSoundName = "Glass"
    static let systemSoundsDirectory = URL(fileURLWithPath: "/System/Library/Sounds", isDirectory: true)

    private static var activePreviewSound: NSSound?

    static func availableSystemSounds(in directory: URL = systemSoundsDirectory) -> [String] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        let names = urls.compactMap { url -> String? in
            guard url.pathExtension.lowercased() == "aiff" else { return nil }
            let base = url.deletingPathExtension().lastPathComponent
            return base.isEmpty ? nil : base
        }
        return Array(Set(names)).sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
    }

    static func pickerOptions(in directory: URL = systemSoundsDirectory) -> [String] {
        [noneName] + availableSystemSounds(in: directory)
    }

    static func preview(soundName: String) {
        #if !SNAPSHOT
            activePreviewSound?.stop()
            activePreviewSound = nil
            guard soundName != noneName, !soundName.isEmpty else { return }
            if let sound = NSSound(named: NSSound.Name(soundName)) {
                activePreviewSound = sound
                sound.play()
            }
        #endif
    }

    static func stopPreview() {
        #if !SNAPSHOT
            activePreviewSound?.stop()
            activePreviewSound = nil
        #endif
    }

    static func playDirectly(soundName: String) {
        #if !SNAPSHOT
            guard soundName != noneName, !soundName.isEmpty else { return }
            DispatchQueue.main.async {
                NSSound(named: NSSound.Name(soundName))?.play()
            }
        #endif
    }
}

struct MarkdownFormatRequest: Equatable {
    let id = UUID()
    let action: MarkdownEditAction
}

// MARK: - Data

enum DetailPart: Equatable {
    case text(String)
    case code(String)
}

enum DetailRun: Equatable {
    case text([String])
    case code(String)
}

struct Reminder: Identifiable, Equatable {
    let id: String
    let dueRaw: String
    let dueDate: Date?
    let title: String
    let details: [DetailPart]
    let notes: String
    let meta: ReminderMeta
    let extraColumns: [String]

    init(
        id: String,
        dueRaw: String,
        dueDate: Date?,
        title: String,
        details: [DetailPart],
        notes: String? = nil,
        meta: ReminderMeta = .empty,
        extraColumns: [String] = []
    ) {
        self.id = id
        self.dueRaw = dueRaw
        self.dueDate = dueDate
        self.title = title
        self.details = details
        self.notes = notes ?? ReminderLine.notesText(from: details)
        self.meta = meta
        self.extraColumns = extraColumns
    }

    var repeatRule: RepeatRule? {
        meta.repeatRule
    }

    var subtasks: [Subtask] {
        meta.subtasks
    }

    var hasDetails: Bool {
        !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !subtasks.isEmpty
    }

    var codeCommands: [String] {
        MDParser.codeCommands(in: MDParser.parse(notes))
    }

    func isDue(at now: Date, nowRaw: String) -> Bool {
        guard let dueDate else { return false }
        // Due timestamps carry minute precision (seconds == 0), so
        // dueDate <= now is true iff the due minute is at or before now.
        return dueDate <= now
    }

    // Group consecutive text paragraphs so they render in a single stack with
    // consistent paragraph spacing between code blocks.
    var detailRuns: [DetailRun] {
        var runs: [DetailRun] = []
        for part in details {
            switch part {
            case .text(let paragraph):
                if case .text(var existing) = runs.last {
                    existing.append(paragraph)
                    runs[runs.count - 1] = .text(existing)
                } else {
                    runs.append(.text([paragraph]))
                }
            case .code(let command):
                runs.append(.code(command))
            }
        }
        return runs
    }
}

enum ReminderLine {
    static let undatedDue = "someday"

    private static let idAlphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")

    static func defaultRandomSuffix() -> String {
        var rng = SystemRandomNumberGenerator()
        return String((0..<6).map { _ in idAlphabet.randomElement(using: &rng)! })
    }

    static func sanitizeField(_ s: String) -> String {
        s.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    static func makeID(
        title: String,
        existingIDs: Set<String>,
        randomSuffix: () -> String = defaultRandomSuffix
    ) -> String {
        var slug = ""
        var lastWasHyphen = false
        for ch in title.lowercased() {
            if let ascii = ch.asciiValue,
               (ascii >= 97 && ascii <= 122) || (ascii >= 48 && ascii <= 57) {
                slug.append(ch)
                lastWasHyphen = false
            } else if !lastWasHyphen {
                slug.append("-")
                lastWasHyphen = true
            }
        }
        while slug.first == "-" { slug.removeFirst() }
        while slug.last == "-" { slug.removeLast() }
        if slug.count > 32 {
            slug = String(slug.prefix(32))
            while slug.last == "-" { slug.removeLast() }
        }
        if slug.isEmpty {
            slug = "reminder"
        }

        while true {
            let candidate = "\(slug)-\(randomSuffix())"
            if !existingIDs.contains(candidate) {
                return candidate
            }
        }
    }

    static func dueField(for date: Date?) -> String {
        if let date {
            return Format.rawMinute(date)
        }
        return undatedDue
    }

    static func detailsField(fromNotes notes: String) -> String {
        NotesCodec.field(fromNotes: notes)
    }

    static func notesText(from details: [DetailPart]) -> String {
        details.map { part in
            switch part {
            case .text(let s):
                return s
            case .code(let c):
                return "`\(c)`"
            }
        }.joined(separator: "\n")
    }

    static func make(
        id: String,
        dueRaw: String,
        title: String,
        notes: String,
        meta: ReminderMeta,
        extraColumns: [String] = []
    ) -> String {
        let cleanID = sanitizeField(id)
        let cleanDue = sanitizeField(dueRaw)
        let dueStr = cleanDue.isEmpty ? undatedDue : cleanDue
        let cleanTitle = sanitizeField(title)
        let detailsStr = detailsField(fromNotes: notes)
        var activeMeta = meta
        activeMeta.completedAt = nil
        return ReminderTSVLine(
            id: cleanID,
            due: dueStr,
            title: cleanTitle,
            notesField: detailsStr,
            meta: activeMeta,
            extraColumns: extraColumns
        ).text
    }

    static func make(
        id: String,
        due: Date?,
        title: String,
        notes: String,
        meta: ReminderMeta,
        extraColumns: [String] = []
    ) -> String {
        make(id: id, dueRaw: dueField(for: due), title: title, notes: notes, meta: meta, extraColumns: extraColumns)
    }
}

enum ReminderPresets {
    static func laterTodayDate(from now: Date) -> Date? {
        let cal = Calendar.current
        let target = now.addingTimeInterval(3600)
        guard cal.isDate(target, inSameDayAs: now) else { return nil }

        let comps = cal.dateComponents([.hour, .minute, .second], from: target)
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0
        let second = comps.second ?? 0
        let totalMinutes = hour * 60 + minute + (second > 0 ? 1 : 0)
        let roundedMinutes = ((totalMinutes + 14) / 15) * 15
        guard roundedMinutes <= 23 * 60 + 45 else { return nil }

        let startOfToday = cal.startOfDay(for: now)
        return cal.date(
            bySettingHour: roundedMinutes / 60,
            minute: roundedMinutes % 60,
            second: 0,
            of: startOfToday
        )
    }

    static func tomorrowDate(from now: Date) -> Date {
        let cal = Calendar.current
        let startOfToday = cal.startOfDay(for: now)
        let tomorrow = cal.date(byAdding: .day, value: 1, to: startOfToday) ?? now
        return cal.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) ?? tomorrow
    }

    static func nextWeekDate(from now: Date) -> Date {
        let cal = Calendar.current
        let startOfToday = cal.startOfDay(for: now)
        let weekday = cal.component(.weekday, from: now)
        let daysUntilMonday = (9 - weekday) % 7
        let delta = daysUntilMonday == 0 ? 7 : daysUntilMonday
        let nextMonday = cal.date(byAdding: .day, value: delta, to: startOfToday) ?? now
        return cal.date(bySettingHour: 9, minute: 0, second: 0, of: nextMonday) ?? nextMonday
    }
}

enum NotifiedEntries {
    static func key(id: String, dueRaw: String) -> String {
        "\(id)\t\(dueRaw)"
    }

    static func matches(id: String, dueRaw: String, in entries: Set<String>) -> Bool {
        entries.contains(key(id: id, dueRaw: dueRaw)) || entries.contains(id)
    }

    static func belongsTo(id: String, line: String) -> Bool {
        if line == id { return true }
        let first = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).first
        return first.map(String.init) == id
    }
}

enum CompleteKeepingOutcome: Equatable {
    case removed(completedLine: String)
    case advanced(completedLine: String, nextDue: Date)
}

final class ReminderStore {
    let directoryURL: URL
    let remindersURL: URL
    let completedURL: URL
    let notifiedURL: URL
    let source: SyncFolderSource
    #if SELFTEST
        var failNextRemindersWrite = false
    #endif

    init(
        directoryURL: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        let resolved = SyncFolderResolver.resolve(
            explicitURL: directoryURL,
            environmentPath: environment["WORK_REMINDERS_DIR"],
            savedPath: defaults.string(forKey: MacSettingsKeys.syncFolderPath),
            home: homeDirectory
        )
        self.directoryURL = resolved.url
        self.source = resolved.source
        remindersURL = self.directoryURL.appendingPathComponent("reminders.tsv")
        completedURL = self.directoryURL.appendingPathComponent("completed.tsv")
        notifiedURL = self.directoryURL.appendingPathComponent("notified")
    }

    var resolvedDirectoryPath: String {
        directoryURL.resolvingSymlinksInPath().path
    }

    var displayDirectoryPath: String {
        Self.abbreviateHome(in: resolvedDirectoryPath)
    }

    var displayRemindersPath: String {
        Self.abbreviateHome(
            in: directoryURL.resolvingSymlinksInPath().appendingPathComponent("reminders.tsv").path
        )
    }

    var syncProvider: SyncProvider {
        SyncProvider.detect(path: resolvedDirectoryPath)
    }

    static func abbreviateHome(
        in path: String,
        home: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> String {
        let normalizedHome = home.hasSuffix("/") && home.count > 1 ? String(home.dropLast()) : home
        if path == normalizedHome { return "~" }
        if path.hasPrefix(normalizedHome + "/") {
            return "~/" + path.dropFirst(normalizedHome.count + 1)
        }
        return path
    }

    func ensureFilesExist() {
        let fm = FileManager.default
        try? fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        for url in [remindersURL, notifiedURL] where !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: Data())
        }
    }

    #if !SNAPSHOT
        func requestLatestFromCloud(for url: URL) {
            var resolved = url.resolvingSymlinksInPath()
            resolved.removeAllCachedResourceValues()
            guard let values = try? resolved.resourceValues(forKeys: [.isUbiquitousItemKey]),
                  values.isUbiquitousItem == true else {
                return
            }
            try? FileManager.default.startDownloadingUbiquitousItem(at: resolved)
        }

        func requestLatestFromCloud() {
            requestLatestFromCloud(for: remindersURL)
            requestLatestFromCloud(for: completedURL)
        }
    #endif

    func cloudStatus(networkSatisfied: Bool) -> (status: CloudSyncStatus, lastChange: Date?) {
        var resolved = remindersURL.resolvingSymlinksInPath()
        resolved.removeAllCachedResourceValues()
        let keys: Set<URLResourceKey> = [
            .isUbiquitousItemKey,
            .ubiquitousItemIsUploadedKey,
            .ubiquitousItemIsUploadingKey,
            .ubiquitousItemUploadingErrorKey,
            .ubiquitousItemDownloadingStatusKey,
            .ubiquitousItemIsDownloadingKey,
            .ubiquitousItemDownloadingErrorKey,
            .ubiquitousItemHasUnresolvedConflictsKey,
            .contentModificationDateKey,
        ]
        guard let values = try? resolved.resourceValues(forKeys: keys) else {
            return (.local, nil)
        }
        let status = CloudSyncStatus.from(
            isUbiquitous: values.isUbiquitousItem ?? false,
            isUploaded: values.ubiquitousItemIsUploaded ?? false,
            isUploading: values.ubiquitousItemIsUploading ?? false,
            uploadError: values.ubiquitousItemUploadingError,
            downloadingStatus: values.ubiquitousItemDownloadingStatus,
            isDownloading: values.ubiquitousItemIsDownloading ?? false,
            downloadError: values.ubiquitousItemDownloadingError,
            hasConflicts: values.ubiquitousItemHasUnresolvedConflicts ?? false,
            networkSatisfied: networkSatisfied
        )
        return (status, values.contentModificationDate)
    }

    func load() -> (reminders: [Reminder], notified: Set<String>) {
        ensureFilesExist()
        let reminders = Self.parseReminders(from: (try? String(contentsOf: remindersURL, encoding: .utf8)) ?? "")
        let notified = Self.parseNotified(from: (try? String(contentsOf: notifiedURL, encoding: .utf8)) ?? "")
        return (reminders, notified)
    }

    func appendNotified(id: String, dueRaw: String) {
        ensureFilesExist()
        let resolvedNotified = notifiedURL.resolvingSymlinksInPath()
        let existing = (try? String(contentsOf: resolvedNotified, encoding: .utf8)) ?? ""
        let prefix = (!existing.isEmpty && !existing.hasSuffix("\n")) ? "\n" : ""
        let entry = NotifiedEntries.key(id: id, dueRaw: dueRaw)
        guard let data = "\(prefix)\(entry)\n".data(using: .utf8),
              let handle = try? FileHandle(forWritingTo: resolvedNotified) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }

    func clearNotified(id: String) {
        ensureFilesExist()
        let resolvedNotified = notifiedURL.resolvingSymlinksInPath()
        guard let content = try? String(contentsOf: resolvedNotified, encoding: .utf8) else { return }
        let lines = Self.splitLines(content)
        let kept = lines.filter { !NotifiedEntries.belongsTo(id: id, line: $0) }
        guard kept.count != lines.count else { return }
        let output = kept.isEmpty ? "" : kept.joined(separator: "\n") + "\n"
        try? writeAtomically(output, to: resolvedNotified)
    }

    @discardableResult
    private func modifyRemindersFile(_ transform: (String) -> String) -> Bool {
        modifyRemindersFileIfChanged { currentText in
            transform(currentText)
        }
    }

    @discardableResult
    private func modifyRemindersFileIfChanged(_ transform: (String) -> String?) -> Bool {
        ensureFilesExist()
        #if !SNAPSHOT
            requestLatestFromCloud(for: remindersURL)
        #endif
        let resolvedURL = remindersURL.resolvingSymlinksInPath()
        var coordError: NSError?
        var succeeded = false
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(
            readingItemAt: resolvedURL,
            options: [],
            writingItemAt: resolvedURL,
            options: .forReplacing,
            error: &coordError
        ) { readURL, writeURL in
            // Always re-read inside the coordinated block; never write if read fails.
            guard let currentText = try? String(contentsOf: readURL, encoding: .utf8) else {
                return
            }
            guard let updatedText = transform(currentText) else {
                return
            }
            #if SELFTEST
                if failNextRemindersWrite {
                    failNextRemindersWrite = false
                    succeeded = false
                    return
                }
            #endif
            do {
                try writeAtomically(updatedText, to: writeURL)
                succeeded = true
            } catch {
                succeeded = false
            }
        }
        return coordError == nil && succeeded
    }

    private func readRemindersText() -> String? {
        ensureFilesExist()
        #if !SNAPSHOT
            requestLatestFromCloud(for: remindersURL)
        #endif
        let resolvedURL = remindersURL.resolvingSymlinksInPath()
        var coordError: NSError?
        var text: String?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: resolvedURL, options: [], error: &coordError) { readURL in
            text = try? String(contentsOf: readURL, encoding: .utf8)
        }
        guard coordError == nil else { return nil }
        return text
    }

    private func readCompletedText() -> String? {
        #if !SNAPSHOT
            requestLatestFromCloud(for: completedURL)
        #endif
        let resolvedURL = completedURL.resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: resolvedURL.path) else {
            return ""
        }
        var coordError: NSError?
        var text: String?
        var missing = false
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: resolvedURL, options: [], error: &coordError) { readURL in
            do {
                guard FileManager.default.fileExists(atPath: readURL.path) else {
                    missing = true
                    return
                }
                text = try String(contentsOf: readURL, encoding: .utf8)
            } catch {
                if Self.isFileNotFound(error) {
                    missing = true
                }
            }
        }
        if let coordError {
            return Self.isFileNotFound(coordError) ? "" : nil
        }
        if missing { return "" }
        return text
    }

    @discardableResult
    private func modifyCompletedFile(_ transform: (String) -> String) -> Bool {
        modifyCompletedFileIfChanged { currentText in
            transform(currentText)
        }
    }

    @discardableResult
    private func modifyCompletedFileIfChanged(_ transform: (String) -> String?) -> Bool {
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        #if !SNAPSHOT
            requestLatestFromCloud(for: completedURL)
        #endif
        let resolvedURL = completedURL.resolvingSymlinksInPath()
        var coordError: NSError?
        var succeeded = false
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(
            readingItemAt: resolvedURL,
            options: [],
            writingItemAt: resolvedURL,
            options: .forReplacing,
            error: &coordError
        ) { readURL, writeURL in
            let currentText: String
            do {
                if FileManager.default.fileExists(atPath: readURL.path) {
                    currentText = try String(contentsOf: readURL, encoding: .utf8)
                } else {
                    currentText = ""
                }
            } catch {
                if Self.isFileNotFound(error) {
                    currentText = ""
                } else {
                    return
                }
            }
            guard let updatedText = transform(currentText) else {
                return
            }
            do {
                try writeAtomically(updatedText, to: writeURL)
                succeeded = true
            } catch {
                succeeded = false
            }
        }
        if let coordError, Self.isFileNotFound(coordError) {
            // File does not exist yet (e.g. first write in iCloud Drive).
            guard let updatedText = transform("") else {
                return false
            }
            var writeCoordError: NSError?
            var writeSucceeded = false
            coordinator.coordinate(
                writingItemAt: resolvedURL,
                options: .forReplacing,
                error: &writeCoordError
            ) { writeURL in
                do {
                    try writeAtomically(updatedText, to: writeURL)
                    writeSucceeded = true
                } catch {
                    writeSucceeded = false
                }
            }
            return writeCoordError == nil && writeSucceeded
        }
        return coordError == nil && succeeded
    }

    private static func isFileNotFound(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain,
           nsError.code == NSFileReadNoSuchFileError || nsError.code == NSFileNoSuchFileError {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain, nsError.code == Int(ENOENT) {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isFileNotFound(underlying)
        }
        return false
    }

    @discardableResult
    func mutate(
        id: String,
        _ transform: (ReminderTSVLine) -> ReminderTSVLine?
    ) -> (old: String, new: String)? {
        var result: (old: String, new: String)? = nil
        var dueChanged = false
        let ok = modifyRemindersFileIfChanged { currentText in
            var lines = Self.splitLines(currentText)
            guard let index = lines.firstIndex(where: { Self.firstField(of: $0) == id }),
                  let parsed = ReminderTSVLine(line: lines[index]),
                  let updated = transform(parsed) else {
                return nil
            }
            let oldLine = lines[index]
            let newLine = updated.text
            result = (old: oldLine, new: newLine)
            dueChanged = (parsed.due != updated.due)
            lines[index] = newLine
            return lines.joined(separator: "\n") + "\n"
        }
        guard ok, let mutation = result else {
            return nil
        }
        if dueChanged {
            clearNotified(id: id)
        }
        return mutation
    }

    @discardableResult
    func add(line: String) -> Bool {
        modifyRemindersFile { currentText in
            var lines = Self.splitLines(currentText)
            lines.append(line)
            return lines.joined(separator: "\n") + "\n"
        }
    }

    @discardableResult
    func update(id: String, line: String) -> Bool {
        var dueChanged = false
        let newDueRaw = Self.secondField(of: line)
        let ok = modifyRemindersFile { currentText in
            var lines = Self.splitLines(currentText)
            if let index = lines.firstIndex(where: { Self.firstField(of: $0) == id }) {
                let oldDueRaw = Self.secondField(of: lines[index])
                dueChanged = (oldDueRaw != newDueRaw)
                lines[index] = line
            } else {
                dueChanged = true
                lines.append(line)
            }
            return lines.joined(separator: "\n") + "\n"
        }
        if ok && dueChanged {
            clearNotified(id: id)
        }
        return ok
    }

    @discardableResult
    func delete(id: String) -> Bool {
        let ok = modifyRemindersFile { currentText in
            let kept = Self.splitLines(currentText).filter { Self.firstField(of: $0) != id }
            return kept.isEmpty ? "" : kept.joined(separator: "\n") + "\n"
        }
        if ok {
            clearNotified(id: id)
        }
        return ok
    }

    @discardableResult
    func markDone(id: String) -> Bool {
        delete(id: id)
    }

    func loadCompleted() -> [CompletedEntry] {
        guard let text = readCompletedText() else { return [] }
        return CompletedLog.entries(in: text)
    }

    @discardableResult
    func completeKeeping(id: String, now: Date = Date()) -> CompleteKeepingOutcome? {
        guard let activeText = readRemindersText() else {
            return nil
        }
        let lines = Self.splitLines(activeText)
        guard let targetLine = lines.first(where: { Self.firstField(of: $0) == id }),
              let targetTSV = ReminderTSVLine(line: targetLine) else {
            return nil
        }

        let entryLine = CompletedLog.entry(for: targetTSV, completedAt: now).text

        // Step 1: Append snapshot to completed.tsv first.
        let appended = modifyCompletedFile { currentCompleted in
            CompletedLog.appending(entryLine, to: currentCompleted)
        }
        guard appended else { return nil }

        // Step 2: Advance (repeating) or remove (non-repeating) in reminders.tsv.
        var outcome: CompleteKeepingOutcome?
        let updatedActive = modifyRemindersFileIfChanged { currentActive in
            var freshLines = Self.splitLines(currentActive)
            guard let index = freshLines.firstIndex(where: { Self.firstField(of: $0) == id }),
                  let freshTSV = ReminderTSVLine(line: freshLines[index]) else {
                outcome = nil
                return nil
            }
            if let advanced = freshTSV.advancedForCompletion(now: now) {
                freshLines[index] = advanced.line.text
                outcome = .advanced(completedLine: entryLine, nextDue: advanced.nextDue)
                return freshLines.joined(separator: "\n") + "\n"
            }
            freshLines.remove(at: index)
            outcome = .removed(completedLine: entryLine)
            return freshLines.isEmpty ? "" : freshLines.joined(separator: "\n") + "\n"
        }

        guard updatedActive, let finalOutcome = outcome else {
            // Second write failed or reminder disappeared; remove the appended entry.
            _ = deleteCompleted(exactLine: entryLine)
            return nil
        }

        clearNotified(id: id)
        return finalOutcome
    }

    @discardableResult
    func restoreCompleted(exactLine: String) -> String? {
        guard let entryTSV = ReminderTSVLine(line: exactLine) else {
            return nil
        }

        // Step 1: Append restored line to reminders.tsv first so the reminder is never lost.
        var restoredID: String?
        let appended = modifyRemindersFile { currentActive in
            var lines = Self.splitLines(currentActive)
            let existingIDs = Set(lines.map { Self.firstField(of: $0) }.filter { !$0.isEmpty })
            let restored = CompletedLog.restoredLine(from: entryTSV, existingIDs: existingIDs)
            restoredID = Self.firstField(of: restored)
            lines.append(restored)
            return lines.joined(separator: "\n") + "\n"
        }
        guard appended, let finalID = restoredID else {
            return nil
        }

        // Step 2: Remove the restored entry from completed.tsv.
        _ = deleteCompleted(exactLine: exactLine)
        return finalID
    }

    @discardableResult
    func deleteCompleted(exactLine: String) -> Bool {
        modifyCompletedFileIfChanged { currentText in
            let result = CompletedLog.removing(exactLine: exactLine, from: currentText)
            return result.removed ? result.text : nil
        }
    }

    @discardableResult
    func clearCompleted() -> Bool {
        let resolved = completedURL.resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: resolved.path) else {
            return true
        }
        return modifyCompletedFile { _ in "" }
    }

    static func sortReminders(_ reminders: [Reminder]) -> [Reminder] {
        reminders.sorted { lhs, rhs in
            switch (lhs.dueDate, rhs.dueDate) {
            case let (l?, r?): return l < r
            default: return lhs.dueRaw < rhs.dueRaw
            }
        }
    }

    static func parseReminders(from text: String) -> [Reminder] {
        var result: [Reminder] = []
        for line in splitLines(text) {
            guard let tsv = ReminderTSVLine(line: line) else { continue }
            let parts = parseDetails(tsv.notesField)
            result.append(Reminder(
                id: tsv.id,
                dueRaw: tsv.due,
                dueDate: Format.parseDue(tsv.due),
                title: tsv.title,
                details: parts,
                notes: tsv.notes,
                meta: tsv.meta,
                extraColumns: tsv.extraColumns
            ))
        }
        return sortReminders(result)
    }

    // Legacy: not part of the shared format
    static func parseDetails(_ raw: String) -> [DetailPart] {
        guard !raw.isEmpty else { return [] }
        return raw.components(separatedBy: " ;; ").compactMap { chunk in
            guard !chunk.isEmpty else { return nil }
            if chunk.count >= 2, chunk.hasPrefix("`"), chunk.hasSuffix("`") {
                return .code(String(chunk.dropFirst().dropLast()))
            }
            return .text(chunk)
        }
    }

    static func parseNotified(from text: String) -> Set<String> {
        Set(splitLines(text).filter { !$0.isEmpty })
    }

    static func splitLines(_ text: String) -> [String] {
        ReminderTSVLine.splitLines(text)
    }

    static func firstField(of line: String) -> String {
        line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            .first
            .map(String.init) ?? ""
    }

    static func secondField(of line: String) -> String {
        let parts = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
        return parts.count >= 2 ? String(parts[1]) : ""
    }

    private func writeAtomically(_ text: String, to destination: URL) throws {
        let tmp = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
        let data = Data(text.utf8)
        try data.write(to: tmp, options: .withoutOverwriting)
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: tmp)
            } else {
                try FileManager.default.moveItem(at: tmp, to: destination)
            }
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
    }
}

#if !SNAPSHOT
// MARK: - File Watcher

private let syncLog = Logger(subsystem: bundleID, category: "sync")

final class ReminderFileWatcher {
    private static let streamLatency: CFTimeInterval = 0.3
    private static let debounceDelay: TimeInterval = 0.3
    private static let targetFilenames: Set<String> = ["reminders.tsv", "completed.tsv"]
    private static let rescanFlags = FSEventStreamEventFlags(
        kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged
    )

    let watchedPath: String
    private let onChange: () -> Void
    private var stream: FSEventStreamRef?
    private var debounceWorkItem: DispatchWorkItem?

    init(directoryURL: URL, onChange: @escaping () -> Void) {
        self.watchedPath = directoryURL.resolvingSymlinksInPath().path
        self.onChange = onChange
    }

    deinit {
        stop()
    }

    @discardableResult
    func start() -> Bool {
        stop()

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
                | kFSEventStreamCreateFlagUseCFTypes
        )

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            Self.eventCallback,
            &context,
            [watchedPath] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            Self.streamLatency,
            flags
        ) else {
            syncLog.notice("failed to create file watcher for \(self.watchedPath, privacy: .public)")
            return false
        }

        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            syncLog.notice("failed to start file watcher for \(self.watchedPath, privacy: .public)")
            return false
        }

        self.stream = stream
        syncLog.notice("started file watcher for \(self.watchedPath, privacy: .public)")
        return true
    }

    func stop() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
    }

    private static let eventCallback: FSEventStreamCallback = { _, info, numEvents, eventPaths, eventFlags, _ in
        guard let info else { return }
        let watcher = Unmanaged<ReminderFileWatcher>.fromOpaque(info).takeUnretainedValue()
        watcher.handleEvents(numEvents: numEvents, eventPaths: eventPaths, eventFlags: eventFlags)
    }

    private func handleEvents(
        numEvents: Int,
        eventPaths: UnsafeMutableRawPointer,
        eventFlags: UnsafePointer<FSEventStreamEventFlags>
    ) {
        guard numEvents > 0 else { return }
        let paths = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as? [String] ?? []

        for index in 0..<numEvents {
            if (eventFlags[index] & Self.rescanFlags) != 0 {
                scheduleDebounce()
                return
            }
            if index < paths.count,
               Self.targetFilenames.contains((paths[index] as NSString).lastPathComponent) {
                scheduleDebounce()
                return
            }
        }
    }

    private func scheduleDebounce() {
        debounceWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.debounceWorkItem = nil
            self.onChange()
        }
        debounceWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.debounceDelay, execute: item)
    }
}
#endif

// MARK: - Formatting

enum Format {
    private static func formatter(_ pattern: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .current
        f.dateFormat = pattern
        return f
    }

    private static let dueParser = formatter("yyyy-MM-dd HH:mm")
    private static let clock24 = formatter("HH:mm")
    private static let headerDay = formatter("EEEE, MMMM d")
    private static let shortWeekdayClock = formatter("EEE HH:mm")
    private static let shortMonthDayClock = formatter("MMM d, HH:mm")
    private static let shortMonthDayWithYearClock = formatter("MMM d, yyyy HH:mm")
    private static let sectionDaySameYear = formatter("EEEE, MMM d")
    private static let sectionDayWithYear = formatter("EEEE, MMM d, yyyy")
    private static let previewDaySameYear = formatter("EEE, MMM d")
    private static let previewDayWithYear = formatter("EEE, MMM d, yyyy")
    private static let isoDayFormatter = formatter("yyyy-MM-dd")

    static func parseDue(_ raw: String) -> Date? {
        ReminderTSVLine.parseDue(raw)
    }

    static func rawMinute(_ date: Date) -> String {
        ReminderTSVLine.formatDue(date)
    }

    static func clock(_ date: Date) -> String {
        clock24.string(from: date)
    }

    static func relativeDayAndTime(_ date: Date, relativeTo now: Date) -> String {
        let time = clock(date)
        let days = calendarDayDiff(from: now, to: date)
        if days == 0 {
            return "Today at \(time)"
        }
        if days == -1 {
            return "Yesterday at \(time)"
        }
        if days == 1 {
            return "Tomorrow at \(time)"
        }
        return "\(previewDay(date, relativeTo: now)) at \(time)"
    }

    static func headerDate(_ date: Date) -> String {
        headerDay.string(from: date)
    }

    static func isoDay(_ date: Date) -> String {
        isoDayFormatter.string(from: date)
    }

    static func sectionDay(_ date: Date, relativeTo now: Date) -> String {
        let cal = Calendar.current
        if cal.component(.year, from: date) == cal.component(.year, from: now) {
            return sectionDaySameYear.string(from: date)
        }
        return sectionDayWithYear.string(from: date)
    }

    static func previewDay(_ date: Date, relativeTo now: Date) -> String {
        let cal = Calendar.current
        if cal.component(.year, from: date) == cal.component(.year, from: now) {
            return previewDaySameYear.string(from: date)
        }
        return previewDayWithYear.string(from: date)
    }

    static func composerPreview(for date: Date, now: Date) -> String {
        let day = previewDay(date, relativeTo: now)
        let time = clock24.string(from: date)
        let relative = relativeSummary(for: date, now: now, capitalized: false)
        return "\(day) at \(time) · \(relative)"
    }

    static func schedule(for reminder: Reminder, now: Date) -> String {
        guard let date = reminder.dueDate else {
            return reminder.dueRaw == ReminderLine.undatedDue ? "No date" : reminder.dueRaw
        }
        if date <= now {
            return overdueText(elapsed: now.timeIntervalSince(date), capitalized: true)
        }
        let time = clock24.string(from: date)
        let relative = relativeSummary(for: date, now: now, capitalized: true)
        return "\(time) · \(relative)"
    }

    private static func relativeSummary(for date: Date, now: Date, capitalized: Bool) -> String {
        if date <= now {
            return overdueText(elapsed: now.timeIntervalSince(date), capitalized: capitalized)
        }
        let remaining = date.timeIntervalSince(now)
        let mins = max(1, Int(ceil(remaining / 60)))
        let prefix = capitalized ? "In" : "in"
        if mins < 60 {
            return "\(prefix) \(mins)m"
        } else if remaining < 24 * 3600 {
            let hours = max(1, Int(remaining / 3600))
            return "\(prefix) \(hours)h"
        } else {
            let days = max(1, calendarDayDiff(from: now, to: date))
            return days == 1 ? "\(prefix) 1 day" : "\(prefix) \(days) days"
        }
    }

    private static func overdueText(elapsed: TimeInterval, capitalized: Bool) -> String {
        let mins = max(0, Int(elapsed / 60))
        if mins < 1 { return capitalized ? "Due now" : "due now" }
        let prefix = capitalized ? "Overdue by" : "overdue by"
        if mins < 60 { return "\(prefix) \(mins)m" }
        if mins < 24 * 60 { return "\(prefix) \(mins / 60)h" }
        return "\(prefix) \(mins / (24 * 60))d"
    }

    static func calendarDayDiff(from start: Date, to end: Date) -> Int {
        let cal = Calendar.current
        let a = cal.startOfDay(for: start)
        let b = cal.startOfDay(for: end)
        return cal.dateComponents([.day], from: a, to: b).day ?? 0
    }

    static func completedDayTitle(_ date: Date?, relativeTo now: Date) -> String {
        guard let date else { return "Earlier" }
        let diff = calendarDayDiff(from: now, to: date)
        if diff == 0 { return "Today" }
        if diff == -1 { return "Yesterday" }
        return sectionDay(date, relativeTo: now)
    }

    static func completedCaption(for entry: CompletedEntry, relativeTo now: Date) -> String {
        let completedPart: String
        if let completedAt = entry.completedAt {
            let time = clock24.string(from: completedAt)
            completedPart = "Completed \(time)"
        } else {
            completedPart = "Completed"
        }

        let dueRaw = entry.tsv.due
        guard !dueRaw.isEmpty, dueRaw != ReminderLine.undatedDue else {
            return completedPart
        }

        let duePart: String
        if let dueDate = entry.dueDate {
            let reference = entry.completedAt ?? now
            let dayDiff = abs(calendarDayDiff(from: reference, to: dueDate))
            let cal = Calendar.current
            if dayDiff <= 6 {
                duePart = "was due \(shortWeekdayClock.string(from: dueDate))"
            } else if cal.component(.year, from: dueDate) == cal.component(.year, from: now) {
                duePart = "was due \(shortMonthDayClock.string(from: dueDate))"
            } else {
                duePart = "was due \(shortMonthDayWithYearClock.string(from: dueDate))"
            }
        } else {
            duePart = "was due \(dueRaw)"
        }

        return "\(completedPart) · \(duePart)"
    }
}

// MARK: - Cloud Sync Status

enum CloudSyncStatus: Equatable {
    case synced
    case uploading
    case downloading
    case uploadFailed(String)
    case downloadFailed(String)
    case conflict
    case offline
    case local

    var symbolName: String {
        symbolName(for: .iCloud)
    }

    func symbolName(for provider: SyncProvider) -> String {
        if provider == .iCloud {
            switch self {
            case .synced:
                return "checkmark.icloud"
            case .uploading:
                return "icloud.and.arrow.up"
            case .downloading:
                return "icloud.and.arrow.down"
            case .uploadFailed, .downloadFailed, .conflict:
                return "exclamationmark.icloud"
            case .offline:
                return "icloud.slash"
            case .local:
                return "internaldrive"
            }
        }
        switch self {
        case .synced:
            return "arrow.triangle.2.circlepath"
        case .uploading:
            return "arrow.up.circle"
        case .downloading:
            return "arrow.down.circle"
        case .uploadFailed, .downloadFailed, .conflict:
            return "exclamationmark.triangle"
        case .offline:
            return "wifi.slash"
        case .local:
            return "internaldrive"
        }
    }

    var shouldPulse: Bool {
        switch self {
        case .uploading, .downloading:
            return true
        case .synced, .uploadFailed, .downloadFailed, .conflict, .offline, .local:
            return false
        }
    }

    var shortLabel: String {
        shortLabel(for: .iCloud)
    }

    func shortLabel(for provider: SyncProvider) -> String {
        let name = provider.cloudStatusName
        let prefix = provider.cloudStatusPrefix
        switch self {
        case .synced:
            return "Synced with \(name)"
        case .uploading:
            return "Uploading to \(name)…"
        case .downloading:
            return "Downloading from \(name)…"
        case .uploadFailed:
            return "\(prefix) upload failed"
        case .downloadFailed:
            return "\(prefix) download failed"
        case .conflict:
            return "\(prefix) conflict"
        case .offline:
            return "Offline"
        case .local:
            return "Stored on this Mac"
        }
    }

    func tooltipLines(
        lastChange: Date?,
        checkedAt: Date,
        now: Date,
        localPath: String? = nil,
        provider: SyncProvider = .iCloud
    ) -> [String] {
        let name = provider.cloudStatusName
        let prefix = provider.cloudStatusPrefix
        let subject = provider.cloudStatusSubject
        switch self {
        case .synced:
            var lines = ["Synced with \(name)"]
            if let lastChange {
                lines.append("Last change: \(Format.relativeDayAndTime(lastChange, relativeTo: now))")
            }
            lines.append("Checked: \(Format.clock(checkedAt))")
            return lines
        case .uploading:
            return [
                "Uploading changes to \(name)…",
                "Checked: \(Format.clock(checkedAt))",
            ]
        case .downloading:
            return [
                "Downloading the latest from \(name)…",
                "Checked: \(Format.clock(checkedAt))",
            ]
        case .uploadFailed(let msg):
            return [
                "\(prefix) upload failed: \(msg)",
                "Your changes are saved on this Mac.",
            ]
        case .downloadFailed(let msg):
            return [
                "Couldn't download from \(name): \(msg)",
                "Checked: \(Format.clock(checkedAt))",
            ]
        case .conflict:
            return [
                "\(subject) has conflicting versions of reminders.tsv",
                "Checked: \(Format.clock(checkedAt))",
            ]
        case .offline:
            var lines = ["Offline — changes will sync when you're back online"]
            if let lastChange {
                lines.append("Last change: \(Format.relativeDayAndTime(lastChange, relativeTo: now))")
            }
            return lines
        case .local:
            var lines = ["Stored on this Mac"]
            if let localPath, !localPath.isEmpty {
                lines.append(localPath)
            }
            return lines
        }
    }

    static func from(
        isUbiquitous: Bool,
        isUploaded: Bool,
        isUploading: Bool,
        uploadError: Error?,
        downloadingStatus: URLUbiquitousItemDownloadingStatus?,
        isDownloading: Bool,
        downloadError: Error?,
        hasConflicts: Bool,
        networkSatisfied: Bool
    ) -> CloudSyncStatus {
        if !isUbiquitous {
            return .local
        }
        if hasConflicts {
            return .conflict
        }
        if let uploadError {
            return .uploadFailed(errorMessage(uploadError))
        }
        if let downloadError {
            return .downloadFailed(errorMessage(downloadError))
        }
        if !networkSatisfied {
            return .offline
        }
        if !isUploaded || isUploading {
            return .uploading
        }
        if isDownloading || (downloadingStatus != nil && downloadingStatus != .current) {
            return .downloading
        }
        return .synced
    }

    private static func errorMessage(_ error: Error) -> String {
        let trimmed = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Unknown error" : trimmed
    }
}

// MARK: - Model

struct ReminderSection: Identifiable {
    let id: String
    let title: String
    let isDue: Bool
    var reminders: [Reminder]
}

enum ComposerWhenOption: Equatable {
    case noDate
    case laterToday
    case tomorrow
    case nextWeek
    case custom
    case keepRaw(String)
}

struct ComposerDraft: Equatable {
    let editingReminderID: String?
    var title: String
    var notes: String
    var whenOption: ComposerWhenOption
    var customDate: Date
    var referenceNow: Date
    var repeatRule: RepeatRule?
    var subtasks: [Subtask]
    var preservedUnknownMeta: [String: MetaJSONValue] = [:]
    var preservedExtraColumns: [String] = []

    var meta: ReminderMeta {
        let effectiveRepeat = (selectedDate != nil) ? repeatRule : nil
        let cleanedSubtasks = subtasks.compactMap { subtask -> Subtask? in
            let cleanTitle = ReminderLine.sanitizeField(subtask.title)
            guard !cleanTitle.isEmpty else { return nil }
            return Subtask(id: subtask.id, title: cleanTitle, done: subtask.done)
        }
        return ReminderMeta(
            repeatRule: effectiveRepeat,
            subtasks: cleanedSubtasks,
            unknownFields: preservedUnknownMeta
        )
    }

    var isEditing: Bool {
        editingReminderID != nil
    }

    var isSaveDisabled: Bool {
        ReminderLine.sanitizeField(title).isEmpty
    }

    func makeLine(id: String) -> String {
        ReminderLine.make(
            id: id,
            dueRaw: resolvedDueRaw,
            title: ReminderLine.sanitizeField(title),
            notes: notes,
            meta: meta,
            extraColumns: preservedExtraColumns
        )
    }

    var selectedDate: Date? {
        switch whenOption {
        case .noDate, .keepRaw:
            return nil
        case .laterToday:
            return ReminderPresets.laterTodayDate(from: referenceNow)
                ?? ReminderPresets.tomorrowDate(from: referenceNow)
        case .tomorrow:
            return ReminderPresets.tomorrowDate(from: referenceNow)
        case .nextWeek:
            return ReminderPresets.nextWeekDate(from: referenceNow)
        case .custom:
            return customDate
        }
    }

    var resolvedDueRaw: String {
        switch whenOption {
        case .noDate:
            return ReminderLine.undatedDue
        case .keepRaw(let raw):
            return raw
        case .laterToday, .tomorrow, .nextWeek, .custom:
            return ReminderLine.dueField(for: selectedDate)
        }
    }

    var previewText: String {
        switch whenOption {
        case .noDate:
            return "No date"
        case .keepRaw(let raw):
            return raw
        case .laterToday, .tomorrow, .nextWeek, .custom:
            guard let date = selectedDate else { return "No date" }
            return Format.composerPreview(for: date, now: referenceNow)
        }
    }

    static func new(now: Date) -> ComposerDraft {
        ComposerDraft(
            editingReminderID: nil,
            title: "",
            notes: "",
            whenOption: .tomorrow,
            customDate: ReminderPresets.tomorrowDate(from: now),
            referenceNow: now,
            repeatRule: nil,
            subtasks: []
        )
    }

    static func edit(_ reminder: Reminder, now: Date) -> ComposerDraft {
        let defaultCustom = ReminderPresets.tomorrowDate(from: now)
        let option: ComposerWhenOption
        let customDate: Date

        if let date = reminder.dueDate {
            customDate = date
            let raw = Format.rawMinute(date)
            if let laterToday = ReminderPresets.laterTodayDate(from: now),
               Format.rawMinute(laterToday) == raw {
                option = .laterToday
            } else if Format.rawMinute(ReminderPresets.tomorrowDate(from: now)) == raw {
                option = .tomorrow
            } else if Format.rawMinute(ReminderPresets.nextWeekDate(from: now)) == raw {
                option = .nextWeek
            } else {
                option = .custom
            }
        } else if reminder.dueRaw == ReminderLine.undatedDue {
            option = .noDate
            customDate = defaultCustom
        } else {
            option = .keepRaw(reminder.dueRaw)
            customDate = defaultCustom
        }

        return ComposerDraft(
            editingReminderID: reminder.id,
            title: reminder.title,
            notes: reminder.notes,
            whenOption: option,
            customDate: customDate,
            referenceNow: now,
            repeatRule: reminder.repeatRule,
            subtasks: reminder.subtasks,
            preservedUnknownMeta: reminder.meta.unknownFields,
            preservedExtraColumns: reminder.extraColumns
        )
    }
}

final class RemindersModel: ObservableObject {
    @Published var reminders: [Reminder] = []
    @Published var completed: [CompletedEntry] = []
    @Published var now: Date = Date()
    @Published var expandedIDs: Set<String> = []
    @Published var expandedCompletedLines: Set<String> = []
    @Published var openAtLogin: Bool = false
    @Published var maxPanelHeight: CGFloat = 560
    @Published var composer: ComposerDraft? = nil
    @Published var composerNotesPreview: Bool = false
    @Published var isShowingSettings: Bool = false
    @Published var isShowingCompleted: Bool = false
    @Published var highlightedReminderID: String? = nil
    @Published var scrollTargetReminderID: String? = nil
    @Published var cloudStatus: CloudSyncStatus = .local
    @Published var cloudLastChange: Date? = nil
    @Published var cloudCheckedAt: Date = Date()
    @Published var syncProvider: SyncProvider = .local
    @Published var syncFolderFullPath: String = ""
    @Published var syncFolderDisplayPath: String = ""
    @Published var hasCustomSyncFolder: Bool = false
    @Published var syncFolderNotice: SyncFolderNotice? = nil
    @Published var appearance: AppAppearance {
        didSet {
            #if !SNAPSHOT
                defaults.set(appearance.rawValue, forKey: MacSettingsKeys.appearance)
            #endif
            onAppearanceChange?(appearance)
        }
    }
    @Published var alertSound: String {
        didSet {
            #if !SNAPSHOT
                defaults.set(alertSound, forKey: MacSettingsKeys.alertSound)
            #endif
        }
    }
    @Published var soundInFocus: Bool {
        didSet {
            #if !SNAPSHOT
                defaults.set(soundInFocus, forKey: MacSettingsKeys.soundInFocus)
            #endif
        }
    }
    @Published var keepCompleted: Bool {
        didSet {
            #if !SNAPSHOT
                defaults.set(keepCompleted, forKey: MacSettingsKeys.keepCompleted)
            #endif
        }
    }
    @Published var weekendDays: [Int] {
        didSet {
            #if !SNAPSHOT
                defaults.set(weekendDays, forKey: MacSettingsKeys.weekendDays)
            #endif
        }
    }
    @Published var markdownFormatRequest: MarkdownFormatRequest? = nil
    var isNotesFieldFocused: Bool = false
    var remindersDisplayPath: String = ""
    #if SNAPSHOT
        @Published var simulatedHoverID: String? = nil
        @Published var simulatedCompletedHoverLine: String? = nil
        var measuredHeaderHeight: CGFloat = 0
        var measuredListHeight: CGFloat = 0
        var measuredFooterHeight: CGFloat = 0
        var measuredComposerHeight: CGFloat = 0
        var measuredSettingsHeight: CGFloat = 0
        var measuredCompletedHeight: CGFloat = 0
    #endif

    private let defaults: UserDefaults
    private var highlightResetWorkItem: DispatchWorkItem?

    var onMarkDone: ((String) -> Void)?
    var onToggleSubtask: ((String, String, Bool) -> Void)?
    var onCopyText: ((String) -> Void)?
    var onSaveComposer: ((ComposerDraft) -> Void)?
    var onDeleteReminder: ((String) -> Void)?
    var onRestoreCompleted: ((String) -> Void)?
    var onDeleteCompleted: ((String) -> Void)?
    var onClearCompleted: (() -> Void)?
    var onToggleOpenAtLogin: (() -> Void)?
    var onQuit: (() -> Void)?
    var onDesiredHeightChange: ((CGFloat) -> Void)?
    var onAppearanceChange: ((AppAppearance) -> Void)?
    var onSendTestAlert: (() -> Void)?
    var onChooseSyncFolder: (() -> Void)?
    var onShowSyncFolderInFinder: (() -> Void)?
    var onUseDefaultSyncFolder: (() -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        #if SNAPSHOT
            self.appearance = .system
            self.alertSound = MacAlertSounds.defaultSoundName
            self.soundInFocus = false
            self.keepCompleted = false
            self.weekendDays = WeekendDays.systemDefault()
        #else
            let rawAppearance = defaults.string(forKey: MacSettingsKeys.appearance) ?? ""
            self.appearance = AppAppearance(rawValue: rawAppearance) ?? .system
            let savedSound = defaults.string(forKey: MacSettingsKeys.alertSound)
            self.alertSound = (savedSound?.isEmpty == false) ? savedSound! : MacAlertSounds.defaultSoundName
            self.soundInFocus = defaults.bool(forKey: MacSettingsKeys.soundInFocus)
            self.keepCompleted = defaults.bool(forKey: MacSettingsKeys.keepCompleted)
            self.weekendDays = WeekendDays.loadOrInitialize(from: defaults, key: MacSettingsKeys.weekendDays)
        #endif
    }

    var isComposing: Bool {
        composer != nil
    }

    var nowRaw: String {
        Format.rawMinute(now)
    }

    var sections: [ReminderSection] {
        let raw = nowRaw
        var due: [Reminder] = []
        var dated: [(Reminder, Date)] = []
        var unparsable: [Reminder] = []

        for reminder in reminders {
            if reminder.isDue(at: now, nowRaw: raw) {
                due.append(reminder)
            } else if let date = reminder.dueDate {
                dated.append((reminder, date))
            } else {
                unparsable.append(reminder)
            }
        }

        var result: [ReminderSection] = []
        if !due.isEmpty {
            result.append(ReminderSection(id: "due", title: "Due", isDue: true, reminders: due))
        }

        dated.sort { $0.1 < $1.1 }
        for (reminder, date) in dated {
            let days = Format.calendarDayDiff(from: now, to: date)
            let id: String
            let title: String
            if days == 0 {
                id = "today"
                title = "Today"
            } else if days == 1 {
                id = "tomorrow"
                title = "Tomorrow"
            } else {
                id = "day-\(Format.isoDay(date))"
                title = Format.sectionDay(date, relativeTo: now)
            }
            if result.last?.id == id {
                result[result.count - 1].reminders.append(reminder)
            } else {
                result.append(ReminderSection(id: id, title: title, isDue: false, reminders: [reminder]))
            }
        }

        if !unparsable.isEmpty {
            result.append(ReminderSection(id: "later", title: "Later", isDue: false, reminders: unparsable))
        }
        return result
    }

    var firstExpandableID: String? {
        for section in sections {
            if let match = section.reminders.first(where: { $0.hasDetails }) {
                return match.id
            }
        }
        return nil
    }

    func toggleExpanded(_ id: String) {
        if expandedIDs.contains(id) {
            expandedIDs.remove(id)
        } else {
            expandedIDs.insert(id)
        }
    }

    func toggleCompletedExpanded(_ line: String) {
        if expandedCompletedLines.contains(line) {
            expandedCompletedLines.remove(line)
        } else {
            expandedCompletedLines.insert(line)
        }
    }

    func openNewComposer() {
        isShowingSettings = false
        isShowingCompleted = false
        composerNotesPreview = false
        composer = ComposerDraft.new(now: now)
    }

    func openEditComposer(for reminder: Reminder) {
        isShowingSettings = false
        isShowingCompleted = false
        composerNotesPreview = false
        composer = ComposerDraft.edit(reminder, now: now)
    }

    func cancelComposer() {
        composer = nil
        composerNotesPreview = false
    }

    func openSettings() {
        composer = nil
        composerNotesPreview = false
        isShowingCompleted = false
        isShowingSettings = true
    }

    func closeSettings() {
        MacAlertSounds.stopPreview()
        syncFolderNotice = nil
        isShowingSettings = false
    }

    func openCompleted() {
        composer = nil
        composerNotesPreview = false
        isShowingSettings = false
        isShowingCompleted = true
    }

    func closeCompleted() {
        isShowingCompleted = false
    }

    func requestMarkdownFormat(_ action: MarkdownEditAction) {
        markdownFormatRequest = MarkdownFormatRequest(action: action)
    }

    func submitComposer() {
        guard let draft = composer, !draft.isSaveDisabled else { return }
        onSaveComposer?(draft)
    }

    func deleteReminder(id: String) {
        if composer?.editingReminderID == id {
            composer = nil
        }
        onDeleteReminder?(id)
    }

    func updateCloudStatus(status: CloudSyncStatus, lastChange: Date?, checkedAt: Date) {
        if cloudStatus != status {
            cloudStatus = status
        }
        if cloudLastChange != lastChange {
            cloudLastChange = lastChange
        }
        if Format.rawMinute(cloudCheckedAt) != Format.rawMinute(checkedAt) {
            cloudCheckedAt = checkedAt
        }
    }

    func flashHighlight(id: String) {
        highlightResetWorkItem?.cancel()
        scrollTargetReminderID = id
        highlightedReminderID = id
        let item = DispatchWorkItem { [weak self] in
            withAnimation(.easeOut(duration: 0.35)) {
                if self?.highlightedReminderID == id {
                    self?.highlightedReminderID = nil
                }
            }
        }
        highlightResetWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: item)
    }
}

// MARK: - Panel Window

private final class PanelHostContainerView: NSView {
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    override func layout() {
        super.layout()
        for subview in subviews where subview.frame != bounds {
            subview.frame = bounds
        }
    }
}

final class ReminderPanel: NSPanel {
    var onEscape: (() -> Void)?
    var onQuitShortcut: (() -> Void)?
    var onNewShortcut: (() -> Void)?
    var onSettingsShortcut: (() -> Void)?
    var onSaveShortcut: (() -> Void)?
    var onMarkdownShortcut: ((MarkdownEditAction) -> Void)?
    var canHandleMarkdownShortcut: () -> Bool = { false }
    var isComposing: () -> Bool = { false }
    var isShowingSettings: () -> Bool = { false }
    var isShowingCompleted: () -> Bool = { false }
    var anchorTopY: CGFloat?
    var anchorX: CGFloat?
    var maxPanelHeight: CGFloat = 560

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isMovable = false
        isMovableByWindowBackground = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    private func anchoredFrame(for frameRect: NSRect) -> NSRect {
        guard let topY = anchorTopY else { return frameRect }
        let clampedHeight = max(120, min(maxPanelHeight, frameRect.height))
        let x = anchorX ?? frameRect.origin.x
        return NSRect(x: x, y: topY - clampedHeight, width: panelWidth, height: clampedHeight)
    }

    func syncContentViewFrame() {
        guard let contentView else { return }
        let target = NSRect(origin: .zero, size: contentRect(forFrameRect: frame).size)
        if contentView.frame != target {
            contentView.frame = target
        }
    }

    @objc dynamic override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        if anchorTopY != nil {
            return anchoredFrame(for: frameRect)
        }
        return super.constrainFrameRect(frameRect, to: screen)
    }

    @objc dynamic override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        let target = anchoredFrame(for: frameRect)
        super.setFrame(target, display: flag)
        syncContentViewFrame()
    }

    @objc dynamic override func setFrame(_ frameRect: NSRect, display displayFlag: Bool, animate animateFlag: Bool) {
        let target = anchoredFrame(for: frameRect)
        super.setFrame(target, display: displayFlag, animate: animateFlag)
        syncContentViewFrame()
    }

    @objc dynamic override func setContentSize(_ size: NSSize) {
        if anchorTopY != nil {
            setFrame(anchoredFrame(for: NSRect(origin: frame.origin, size: size)), display: true)
        } else {
            super.setContentSize(size)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            onEscape?()
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 53, flags.isEmpty { // Escape
            onEscape?()
            return true
        }
        if flags == .command {
            let key = event.charactersIgnoringModifiers?.lowercased()
            if key == "q" {
                onQuitShortcut?()
                return true
            }
            if key == "," {
                if !isShowingSettings() {
                    onSettingsShortcut?()
                }
                return true
            }
            if key == "n", !isComposing(), !isShowingSettings(), !isShowingCompleted() {
                onNewShortcut?()
                return true
            }
            if event.keyCode == 36 || event.keyCode == 76, isComposing() { // ⌘↩
                onSaveShortcut?()
                return true
            }
            if isComposing(), canHandleMarkdownShortcut() {
                switch key {
                case "b":
                    onMarkdownShortcut?(.bold)
                    return true
                case "i":
                    onMarkdownShortcut?(.italic)
                    return true
                case "k":
                    onMarkdownShortcut?(.link)
                    return true
                default:
                    break
                }
            }
            // Standard text editing shortcuts for LSUIElement panel without a main menu.
            if firstResponder is NSText {
                switch key {
                case "a":
                    NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self)
                    return true
                case "c":
                    NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
                    return true
                case "v":
                    NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self)
                    return true
                case "x":
                    NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self)
                    return true
                case "z":
                    NSApp.sendAction(Selector(("undo:")), to: nil, from: self)
                    return true
                default:
                    break
                }
            }
        } else if flags == [.command, .shift],
                  event.charactersIgnoringModifiers?.lowercased() == "z",
                  firstResponder is NSText {
            NSApp.sendAction(Selector(("redo:")), to: nil, from: self)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - Views

private struct HeaderHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct ListHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct FooterHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct ComposerHeaderHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct ComposerBodyHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct SettingsHeaderHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct SettingsBodyHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct CompletedHeaderHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct CompletedBodyHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct SlideOffsetModifier: ViewModifier {
    let offsetY: CGFloat
    func body(content: Content) -> some View {
        content.offset(y: offsetY)
    }
}

private extension AnyTransition {
    static func slightSlide(y: CGFloat) -> AnyTransition {
        .modifier(
            active: SlideOffsetModifier(offsetY: y),
            identity: SlideOffsetModifier(offsetY: 0)
        )
    }
}

private struct ChipFlowLayout: Layout {
    let horizontalSpacing: CGFloat
    let verticalSpacing: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache _: inout ()
    ) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            totalWidth = max(totalWidth, currentX + size.width)
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }

        return CGSize(
            width: proposal.width ?? totalWidth,
            height: currentY + rowHeight
        )
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal _: ProposedViewSize,
        subviews: Subviews,
        cache _: inout ()
    ) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                anchor: .topLeading,
                proposal: ProposedViewSize(size)
            )
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

private struct PointingHandModifier: ViewModifier {
    let enabled: Bool
    @State private var pushed = false

    func body(content: Content) -> some View {
        content
            .onHover { hovering in
                guard enabled else { return }
                if hovering && !pushed {
                    NSCursor.pointingHand.push()
                    pushed = true
                } else if !hovering && pushed {
                    NSCursor.pop()
                    pushed = false
                }
            }
            .onDisappear {
                if pushed {
                    NSCursor.pop()
                    pushed = false
                }
            }
    }
}

private extension View {
    func pointingHandCursor(_ enabled: Bool = true) -> some View {
        modifier(PointingHandModifier(enabled: enabled))
    }

    func measureHeight<K: PreferenceKey>(_ key: K.Type) -> some View where K.Value == CGFloat {
        background(
            GeometryReader { proxy in
                Color.clear.preference(key: key, value: proxy.size.height)
            }
        )
    }
}

private struct PanelHeaderView: View {
    let now: Date
    let cloudStatus: CloudSyncStatus
    let syncProvider: SyncProvider
    let cloudLastChange: Date?
    let cloudCheckedAt: Date
    let localPath: String
    let onSettings: () -> Void
    let onNew: () -> Void
    var useOpaqueButtonFallback: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settingsHovered = false
    @State private var addHovered = false

    private var cloudStatusColor: Color {
        switch cloudStatus {
        case .synced, .local:
            return .secondary
        case .uploading, .downloading:
            return .wrAccent
        case .uploadFailed, .downloadFailed, .conflict, .offline:
            return .wrOverdue
        }
    }

    private var cloudTooltipText: String {
        cloudStatus
            .tooltipLines(
                lastChange: cloudLastChange,
                checkedAt: cloudCheckedAt,
                now: now,
                localPath: localPath,
                provider: syncProvider
            )
            .joined(separator: "\n")
    }

    @ViewBuilder
    private var cloudStatusGlyph: some View {
        let icon = Image(systemName: cloudStatus.symbolName(for: syncProvider))
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(cloudStatusColor)

        Group {
            if #available(macOS 14.0, *) {
                icon.symbolEffect(
                    .pulse,
                    isActive: cloudStatus.shouldPulse && !reduceMotion && !useOpaqueButtonFallback
                )
            } else {
                icon
            }
        }
        .frame(width: 22, height: 22)
        .contentShape(Rectangle())
        .help(cloudTooltipText)
        .accessibilityLabel(cloudStatus.shortLabel(for: syncProvider))
    }

    @ViewBuilder
    private func headerCircleButton(
        systemImage: String,
        helpText: String,
        accessibilityText: String,
        isHovered: Binding<Bool>,
        action: @escaping () -> Void
    ) -> some View {
        if #available(macOS 26.0, *), !useOpaqueButtonFallback {
            Button(action: action) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.small)
            .frame(width: 26, height: 26)
            .help(helpText)
            .accessibilityLabel(accessibilityText)
            .pointingHandCursor(true)
        } else {
            Button(action: action) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isHovered.wrappedValue ? Color.primary : Color.secondary)
                    .frame(width: 26, height: 26)
                    .background(
                        Circle()
                            .fill(Color.primary.opacity(isHovered.wrappedValue ? 0.14 : 0.08))
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(Color.primary.opacity(isHovered.wrappedValue ? 0.14 : 0.08), lineWidth: 0.5)
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(helpText)
            .accessibilityLabel(accessibilityText)
            .onHover { isHovered.wrappedValue = $0 }
            .pointingHandCursor(true)
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(Format.headerDate(now))
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

            cloudStatusGlyph

            headerCircleButton(
                systemImage: "gearshape",
                helpText: "Settings ⌘,",
                accessibilityText: "Settings",
                isHovered: $settingsHovered,
                action: onSettings
            )

            headerCircleButton(
                systemImage: "plus",
                helpText: "New Reminder ⌘N",
                accessibilityText: "New Reminder",
                isHovered: $addHovered,
                action: onNew
            )
        }
        .padding(.horizontal, 14)
        .padding(.top, 11)
        .padding(.bottom, 9)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)
        }
    }
}

private struct CodeBoxView: View {
    let command: String
    let onCopy: (String) -> Void

    @State private var isHovered = false
    @State private var copied = false
    @State private var resetWorkItem: DispatchWorkItem?

    private func triggerCopy() {
        onCopy(command)
        resetWorkItem?.cancel()
        withAnimation(.easeInOut(duration: 0.15)) {
            copied = true
        }
        let item = DispatchWorkItem {
            withAnimation(.easeInOut(duration: 0.2)) {
                copied = false
            }
        }
        resetWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: item)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(command)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)

            Button(action: triggerCopy) {
                HStack(spacing: 3) {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10.5, weight: copied ? .semibold : .regular))
                    if copied {
                        Text("Copied")
                            .font(.system(size: 10, weight: .medium))
                    }
                }
                .foregroundStyle(copied ? Color.wrSuccess : (isHovered ? Color.primary : Color.secondary))
                .padding(.horizontal, 5)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(copied ? Color.wrSuccess.opacity(0.14) : Color.primary.opacity(isHovered ? 0.08 : 0))
                )
            }
            .buttonStyle(.plain)
            .help("Copy command")
            .accessibilityLabel("Copy command")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: codeCornerRadius, style: .continuous)
                .fill(Color.primary.opacity(isHovered ? 0.09 : 0.055))
        )
        .overlay(
            RoundedRectangle(cornerRadius: codeCornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(isHovered ? 0.12 : 0.07), lineWidth: 0.5)
        )
        .contentShape(RoundedRectangle(cornerRadius: codeCornerRadius, style: .continuous))
        .onTapGesture {
            triggerCopy()
        }
        .onHover { hovering in
            isHovered = hovering
        }
        .pointingHandCursor(true)
        .onDisappear {
            resetWorkItem?.cancel()
        }
    }
}

private struct CardSubtaskRow: View {
    let subtask: Subtask
    let onToggle: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onToggle) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                ZStack {
                    Circle()
                        .fill(subtask.done ? Color.wrAccent : Color.clear)
                    Circle()
                        .strokeBorder(
                            subtask.done ? Color.wrAccent : Color.secondary.opacity(0.55),
                            lineWidth: 1.25
                        )
                    if subtask.done {
                        Image(systemName: "checkmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(Color.wrOnAccent)
                    }
                }
                .frame(width: 15, height: 15)
                .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + 3.5 }

                Text(subtask.title)
                    .font(.system(size: 12))
                    .foregroundStyle(subtask.done ? Color.secondary : Color.primary.opacity(0.9))
                    .strikethrough(subtask.done, color: .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(isHovered ? 0.065 : 0))
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointingHandCursor(true)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(subtask.title), \(subtask.done ? "done" : "not done")")
    }
}

private struct ReminderCardView: View {
    let reminder: Reminder
    let now: Date
    let isDue: Bool
    let isExpanded: Bool
    let isHighlighted: Bool
    let isSimulatedHover: Bool
    let onToggleExpand: () -> Void
    let onEdit: () -> Void
    let onMarkDone: () -> Void
    let onToggleSubtask: (String, Bool) -> Void
    let onDelete: () -> Void
    let onCopyText: (String) -> Void

    @State private var isCardHovered = false
    @State private var isEditHovered = false
    @State private var isDoneHovered = false

    private var effectiveHovered: Bool {
        isCardHovered || isSimulatedHover
    }

    private var hasNotes: Bool {
        !reminder.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasSubtasks: Bool {
        !reminder.subtasks.isEmpty
    }

    private var hasDetails: Bool {
        reminder.hasDetails
    }

    private var hasMetadataChips: Bool {
        reminder.repeatRule != nil || hasSubtasks
    }

    private var isWithin24Hours: Bool {
        guard !isDue, let dueDate = reminder.dueDate else { return false }
        return dueDate.timeIntervalSince(now) < 24 * 3600
    }

    private var badgeSymbol: String {
        if isDue { return "exclamationmark.circle.fill" }
        if isWithin24Hours { return "clock.fill" }
        return "calendar"
    }

    private var badgeIconColor: Color {
        if isDue { return .wrOverdue }
        if isWithin24Hours { return .wrSoon }
        return .secondary
    }

    private var badgeFillColor: Color {
        if isDue { return Color.wrOverdue.opacity(0.15) }
        if isWithin24Hours { return Color.wrSoon.opacity(0.15) }
        return Color.primary.opacity(0.08)
    }

    private var scheduleColor: Color {
        if isDue { return .wrOverdue }
        if isWithin24Hours { return .wrSoon }
        return .secondary
    }

    private var cardFill: Color {
        if isHighlighted {
            return Color.wrAccent.opacity(0.16)
        }
        if isDue {
            return Color.wrOverdue.opacity(effectiveHovered ? 0.13 : 0.08)
        }
        return Color.primary.opacity(effectiveHovered ? 0.09 : 0.05)
    }

    private var cardStroke: Color {
        if isHighlighted {
            return Color.wrAccent.opacity(0.55)
        }
        if isDue {
            return Color.wrOverdue.opacity(effectiveHovered ? 0.28 : 0.18)
        }
        return Color.primary.opacity(effectiveHovered ? 0.10 : 0.06)
    }

    private var scheduleTextLabel: some View {
        Text(Format.schedule(for: reminder, now: now))
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(scheduleColor)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func metadataChips(allowTruncate: Bool) -> some View {
        if let rule = reminder.repeatRule {
            let skips = rule.skipsCaption()
            let repeatText = skips.map { "\(rule.shortLabel) · \($0)" } ?? rule.shortLabel
            let a11yText = skips.map { "Repeats \(rule.shortLabel), \($0)" } ?? "Repeats \(rule.shortLabel)"

            HStack(spacing: 2.5) {
                Image(systemName: "repeat")
                Text(repeatText)
                    .lineLimit(1)
            }
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize(horizontal: !allowTruncate, vertical: false)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(a11yText)
        }

        if hasSubtasks {
            let doneCount = reminder.subtasks.filter(\.done).count
            let totalCount = reminder.subtasks.count
            let allDone = doneCount == totalCount

            HStack(spacing: 2.5) {
                Image(systemName: "checklist")
                Text("\(doneCount)/\(totalCount)")
                    .monospacedDigit()
            }
            .font(.system(size: 10.5, weight: allDone ? .semibold : .regular))
            .foregroundStyle(allDone ? Color.wrAccent : Color.secondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(doneCount) of \(totalCount) subtasks done")
        }
    }

    @ViewBuilder
    private var scheduleRow: some View {
        if !hasMetadataChips {
            Text(Format.schedule(for: reminder, now: now))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(scheduleColor)
                .lineLimit(1)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 7) {
                    scheduleTextLabel
                    metadataChips(allowTruncate: false)
                }
                VStack(alignment: .leading, spacing: 2) {
                    scheduleTextLabel
                    HStack(spacing: 7) {
                        metadataChips(allowTruncate: true)
                    }
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(badgeFillColor)
                        .frame(width: 32, height: 32)
                    Image(systemName: badgeSymbol)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(badgeIconColor)
                }
                .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    Text(reminder.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(isExpanded ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(reminder.title)

                    scheduleRow
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 4) {
                    if hasDetails {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .frame(width: 14, height: 14)
                    }

                    if effectiveHovered {
                        Button(action: onEdit) {
                            Image(systemName: isEditHovered ? "pencil.circle.fill" : "pencil")
                                .font(.system(size: isEditHovered ? 16 : 12.5, weight: isEditHovered ? .regular : .medium))
                                .foregroundStyle(isEditHovered ? Color.wrAccent : Color.secondary.opacity(0.75))
                                .frame(width: 22, height: 22)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Edit Reminder")
                        .accessibilityLabel("Edit Reminder")
                        .onHover { hovering in
                            isEditHovered = hovering
                        }
                        .pointingHandCursor(true)
                        .transition(.opacity)
                    }

                    Button(action: onMarkDone) {
                        Image(systemName: isDoneHovered ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 16, weight: .regular))
                            .foregroundStyle(isDoneHovered ? Color.wrSuccess : Color.secondary.opacity(0.75))
                            .frame(width: 22, height: 22)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Mark Done")
                    .accessibilityLabel("Mark Done")
                    .onHover { hovering in
                        isDoneHovered = hovering
                    }
                    .pointingHandCursor(true)
                }
                .frame(height: 34)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                onEdit()
            }
            .onTapGesture(count: 1) {
                guard hasDetails else { return }
                onToggleExpand()
            }
            .pointingHandCursor(hasDetails)

            if isExpanded && hasDetails {
                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.5)
                    .padding(.horizontal, 10)

                VStack(alignment: .leading, spacing: 8) {
                    if hasSubtasks {
                        VStack(alignment: .leading, spacing: 1) {
                            ForEach(reminder.subtasks) { subtask in
                                CardSubtaskRow(subtask: subtask) {
                                    onToggleSubtask(subtask.id, !subtask.done)
                                }
                            }
                        }
                        .padding(.horizontal, -5)
                    }

                    if hasSubtasks && hasNotes {
                        Rectangle()
                            .fill(Color.primary.opacity(0.08))
                            .frame(height: 0.5)
                    }

                    if hasNotes {
                        MarkdownNotesView(
                            notes: reminder.notes,
                            style: .mac,
                            onCopy: onCopyText
                        )
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 10)
                .transition(.opacity)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
                .fill(cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
                .strokeBorder(cardStroke, lineWidth: isHighlighted ? 1.25 : 0.75)
        )
        .shadow(
            color: isHighlighted ? Color.wrAccent.opacity(0.28) : .clear,
            radius: isHighlighted ? 6 : 0
        )
        .animation(.easeInOut(duration: 0.2), value: isHighlighted)
        .onHover { hovering in
            isCardHovered = hovering
            if !hovering {
                isEditHovered = false
            }
        }
        .contextMenu {
            Button("Edit…") {
                onEdit()
            }
            Button("Mark Done") {
                onMarkDone()
            }
            Divider()
            Button("Copy Title") {
                onCopyText(reminder.title)
            }
            if reminder.codeCommands.count == 1, let cmd = reminder.codeCommands.first {
                Button("Copy Command") {
                    onCopyText(cmd)
                }
            } else if reminder.codeCommands.count > 1 {
                Menu("Copy Commands") {
                    ForEach(Array(reminder.codeCommands.enumerated()), id: \.offset) { _, cmd in
                        Button(cmd.count > 48 ? String(cmd.prefix(47)) + "…" : cmd) {
                            onCopyText(cmd)
                        }
                    }
                    Divider()
                    Button("Copy All Commands") {
                        onCopyText(reminder.codeCommands.joined(separator: "\n"))
                    }
                }
            }
            Divider()
            Button("Delete", role: .destructive) {
                onDelete()
            }
        }
    }
}

private struct EmptyStateView: View {
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 30))
                .foregroundStyle(Color.wrSuccess)
                .padding(.bottom, 2)
            Text("All caught up")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
            Text("Nothing scheduled")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .padding(.horizontal, 16)
    }
}

private struct PanelFooterView: View {
    @Binding var openAtLogin: Bool
    let showCompleted: Bool
    let completedCount: Int
    let onOpenCompleted: () -> Void
    let onQuit: () -> Void

    @State private var completedHovered = false
    @State private var quitHovered = false

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 5) {
                Text("Open at Login")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Toggle("Open at Login", isOn: $openAtLogin)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .accessibilityLabel("Open at Login")
            }

            Spacer(minLength: 4)

            if showCompleted {
                Button(action: onOpenCompleted) {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(completedCount > 0 ? Color.wrSuccess : (completedHovered ? .primary : .secondary))
                        Text("Completed")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(completedHovered ? .primary : .secondary)
                        Text("\(completedCount)")
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(completedHovered ? .primary : .secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                Capsule()
                                    .fill(Color.primary.opacity(completedHovered ? 0.12 : 0.08))
                            )
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(completedHovered ? 0.09 : 0))
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("Completed Reminders (\(completedCount))")
                .accessibilityLabel("Completed Reminders, \(completedCount)")
                .onHover { completedHovered = $0 }
                .pointingHandCursor(true)
            }

            Button(action: onQuit) {
                Image(systemName: "power")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(quitHovered ? .primary : .secondary)
                    .frame(width: 24, height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(quitHovered ? 0.09 : 0))
                    )
            }
            .buttonStyle(.plain)
            .help("Quit Work Reminders")
            .accessibilityLabel("Quit Work Reminders")
            .keyboardShortcut("q")
            .onHover { quitHovered = $0 }
            .pointingHandCursor(true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.primary.opacity(0.10))
                .frame(height: 0.5)
        }
    }
}

private struct SegmentedPillPicker<Option: Hashable & Identifiable>: View {
    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String
    var fontSize: CGFloat = 11.5
    var verticalPadding: CGFloat = 4
    var fullWidth: Bool = true

    @State private var hovered: Option? = nil

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = (selection == option)
                let isHovered = (hovered == option)
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        selection = option
                    }
                } label: {
                    Text(label(option))
                        .font(.system(size: fontSize, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Color.wrOnAccent : (isHovered ? Color.primary : Color.secondary))
                        .lineLimit(1)
                        .padding(.horizontal, fullWidth ? 6 : 9)
                        .padding(.vertical, verticalPadding)
                        .frame(maxWidth: fullWidth ? .infinity : nil)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(
                                    isSelected
                                        ? Color.wrAccent
                                        : Color.primary.opacity(isHovered ? 0.08 : 0)
                                )
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { isOver in
                    if isOver {
                        hovered = option
                    } else if hovered == option {
                        hovered = nil
                    }
                }
                .pointingHandCursor(true)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }
}

private struct SettingsSoundRow: View {
    let name: String
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 8) {
                Text(name)
                    .font(.system(size: 12.5, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.wrAccent)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4.5)
            .background(Color.primary.opacity(isHovered ? 0.06 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointingHandCursor(true)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct SettingsActionPillButton: View {
    let title: String
    let isProminent: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: isProminent ? .semibold : .medium))
                .foregroundStyle(isProminent ? Color.wrAccent : Color.primary)
                .lineLimit(1)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(
                            isProminent
                                ? Color.wrAccent.opacity(isHovered ? 0.16 : 0.10)
                                : Color.primary.opacity(isHovered ? 0.10 : 0.06)
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(
                            isProminent
                                ? Color.wrAccent.opacity(isHovered ? 0.35 : 0.22)
                                : Color.primary.opacity(0.10),
                            lineWidth: 0.75
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointingHandCursor(true)
    }
}

private struct SettingsPanelView: View {
    @Binding var appearance: AppAppearance
    @Binding var weekendDays: [Int]
    @Binding var alertSound: String
    @Binding var soundInFocus: Bool
    @Binding var keepCompleted: Bool
    let syncProvider: SyncProvider
    let syncFolderDisplayPath: String
    let syncFolderFullPath: String
    let hasCustomSyncFolder: Bool
    let syncFolderNotice: SyncFolderNotice?
    let completedCount: Int
    let maxPanelHeight: CGFloat
    var useOpaqueButtonFallback: Bool = false
    let onChooseSyncFolder: () -> Void
    let onShowSyncFolderInFinder: () -> Void
    let onUseDefaultSyncFolder: () -> Void
    let onClearCompleted: () -> Void
    let onSendTestAlert: () -> Void
    let onDone: () -> Void

    @State private var headerHeight: CGFloat = 44
    @State private var bodyHeight: CGFloat = 0
    @State private var sentTestAlert = false
    @State private var testHovered = false
    @State private var testResetWorkItem: DispatchWorkItem?
    @State private var clearHovered = false
    @State private var confirmingClearCompleted = false
    @State private var clearResetWorkItem: DispatchWorkItem?
    @State private var soundOptions: [String] = MacAlertSounds.pickerOptions()

    private var maxBodyHeight: CGFloat {
        max(120, maxPanelHeight - headerHeight)
    }

    private var needsScroll: Bool {
        bodyHeight > maxBodyHeight + 0.5
    }

    @ViewBuilder
    private var doneButton: some View {
        if #available(macOS 26.0, *), !useOpaqueButtonFallback {
            Button(action: onDone) {
                Text("Done")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.wrOnAccent)
            }
            .buttonStyle(.glassProminent)
            .tint(Color.wrAccent)
            .controlSize(.small)
            .help("Done (Esc)")
            .pointingHandCursor(true)
        } else if useOpaqueButtonFallback {
            Button(action: onDone) {
                Text("Done")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.wrOnAccent)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.wrAccent))
            }
            .buttonStyle(.plain)
            .help("Done (Esc)")
        } else {
            Button(action: onDone) {
                Text("Done")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.wrOnAccent)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.wrAccent)
            .controlSize(.small)
            .help("Done (Esc)")
            .pointingHandCursor(true)
        }
    }

    private var topBar: some View {
        ZStack {
            Text("Settings")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.primary)

            HStack {
                Spacer(minLength: 8)
                doneButton
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 11)
        .padding(.bottom, 9)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)
        }
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10.5, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
    }

    private func cardContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
            )
            .clipShape(RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous))
    }

    private func triggerTestAlert() {
        onSendTestAlert()
        testResetWorkItem?.cancel()
        withAnimation(.easeInOut(duration: 0.15)) {
            sentTestAlert = true
        }
        let item = DispatchWorkItem {
            withAnimation(.easeInOut(duration: 0.2)) {
                sentTestAlert = false
            }
        }
        testResetWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: item)
    }

    private func triggerClearCompletedStep() {
        if confirmingClearCompleted {
            clearResetWorkItem?.cancel()
            clearResetWorkItem = nil
            confirmingClearCompleted = false
            onClearCompleted()
            return
        }
        withAnimation(.easeInOut(duration: 0.15)) {
            confirmingClearCompleted = true
        }
        clearResetWorkItem?.cancel()
        let item = DispatchWorkItem {
            withAnimation(.easeInOut(duration: 0.2)) {
                confirmingClearCompleted = false
            }
        }
        clearResetWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: item)
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .measureHeight(SettingsHeaderHeightKey.self)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 9) {
                    VStack(alignment: .leading, spacing: 4) {
                        sectionLabel("APPEARANCE")
                        cardContainer {
                            SegmentedPillPicker(
                                options: AppAppearance.allCases,
                                selection: $appearance,
                                label: \.label,
                                fontSize: 11.5,
                                verticalPadding: 4,
                                fullWidth: true
                            )
                            .padding(6)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        let orderedDays = WeekendDays.orderedWeekdays()
                        let selectedSet = Set(weekendDays)
                        let atMaximum = selectedSet.count >= 6

                        sectionLabel("WEEKEND")
                        cardContainer {
                            HStack(spacing: 4) {
                                ForEach(orderedDays, id: \.self) { isoDay in
                                    let isSelected = selectedSet.contains(isoDay)
                                    let isDisabled = atMaximum && !isSelected
                                    let symbol = WeekendDays.shortSymbol(for: isoDay)

                                    Button {
                                        withAnimation(.easeInOut(duration: 0.14)) {
                                            weekendDays = WeekendDays.toggling(isoDay, in: weekendDays)
                                        }
                                    } label: {
                                        Text(symbol)
                                            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                            .foregroundStyle(isSelected ? Color.wrOnAccent : Color.primary)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.8)
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 5)
                                            .background(
                                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                    .fill(isSelected ? Color.wrAccent : Color.primary.opacity(0.06))
                                            )
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .opacity(isDisabled ? 0.35 : 1.0)
                                    .disabled(isDisabled)
                                    .pointingHandCursor(!isDisabled)
                                    .accessibilityLabel(symbol)
                                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                                }
                            }
                            .padding(6)
                        }

                        Text("Weekdays repeats skip these days. Each reminder keeps the weekend it was created with.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 4)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        sectionLabel("SYNC FOLDER")
                        cardContainer {
                            VStack(alignment: .leading, spacing: 0) {
                                HStack(alignment: .center, spacing: 10) {
                                    Image(systemName: syncProvider.macSymbolName)
                                        .font(.system(size: 13.5, weight: .medium))
                                        .foregroundStyle(syncProvider == .local ? Color.secondary : Color.wrAccent)
                                        .frame(width: 24, height: 24)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill(
                                                    syncProvider == .local
                                                        ? Color.primary.opacity(0.06)
                                                        : Color.wrAccent.opacity(0.12)
                                                )
                                        )
                                        .accessibilityHidden(true)

                                    VStack(alignment: .leading, spacing: 1.5) {
                                        Text(syncProvider.macDisplayName)
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(syncFolderDisplayPath)
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8.5)
                                .help(syncFolderFullPath)

                                Rectangle()
                                    .fill(Color.primary.opacity(0.07))
                                    .frame(height: 0.5)
                                    .padding(.leading, 12)

                                HStack(spacing: 6) {
                                    SettingsActionPillButton(
                                        title: "Choose…",
                                        isProminent: true,
                                        action: onChooseSyncFolder
                                    )
                                    SettingsActionPillButton(
                                        title: "Show in Finder",
                                        isProminent: false,
                                        action: onShowSyncFolderInFinder
                                    )
                                    if hasCustomSyncFolder {
                                        SettingsActionPillButton(
                                            title: "Use Default",
                                            isProminent: false,
                                            action: onUseDefaultSyncFolder
                                        )
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7.5)
                            }
                        }

                        if let syncFolderNotice {
                            Text(syncFolderNotice.text)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(syncFolderNotice.isError ? Color.wrOverdue : Color.wrSoon)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 4)
                                .padding(.top, 1)
                        }

                        Text("Pick a folder in iCloud Drive, OneDrive or Google Drive to sync with your other devices.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 4)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        sectionLabel("COMPLETED")
                        cardContainer {
                            VStack(spacing: 0) {
                                HStack(alignment: .center, spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Keep completed reminders")
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(.primary)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Text("Done reminders move to Completed instead of being deleted.")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                    Toggle("Keep completed reminders", isOn: $keepCompleted)
                                        .labelsHidden()
                                        .toggleStyle(.switch)
                                        .controlSize(.small)
                                        .tint(Color.wrAccent)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)

                                if completedCount > 0 {
                                    Rectangle()
                                        .fill(Color.primary.opacity(0.07))
                                        .frame(height: 0.5)
                                        .padding(.leading, 12)

                                    Button(action: triggerClearCompletedStep) {
                                        HStack(spacing: 6) {
                                            Image(systemName: confirmingClearCompleted ? "exclamationmark.triangle.fill" : "trash")
                                                .font(.system(size: 11.5, weight: .medium))
                                            Text(confirmingClearCompleted ? "Click again to clear all" : "Clear Completed…")
                                                .font(.system(size: 12, weight: confirmingClearCompleted ? .semibold : .medium))
                                            Spacer(minLength: 8)
                                            Text("\(completedCount)")
                                                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                                .foregroundStyle(confirmingClearCompleted ? Color.wrOverdue : Color.secondary)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1.5)
                                                .background(
                                                    Capsule()
                                                        .fill(confirmingClearCompleted ? Color.wrOverdue.opacity(0.14) : Color.primary.opacity(0.07))
                                                )
                                        }
                                        .foregroundStyle(Color.wrOverdue)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7.5)
                                        .background(
                                            Color.wrOverdue.opacity(
                                                confirmingClearCompleted ? 0.14 : (clearHovered ? 0.08 : 0)
                                            )
                                        )
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .onHover { clearHovered = $0 }
                                    .pointingHandCursor(true)
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        sectionLabel("ALERT SOUND")
                        cardContainer {
                            VStack(spacing: 0) {
                                ForEach(Array(soundOptions.enumerated()), id: \.element) { index, name in
                                    if index > 0 {
                                        Rectangle()
                                            .fill(Color.primary.opacity(0.07))
                                            .frame(height: 0.5)
                                            .padding(.leading, 12)
                                    }
                                    SettingsSoundRow(
                                        name: name,
                                        isSelected: alertSound == name
                                    ) {
                                        alertSound = name
                                        MacAlertSounds.preview(soundName: name)
                                    }
                                }
                            }
                        }
                    }

                    cardContainer {
                        HStack(alignment: .center, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Play sound even in Focus / Do Not Disturb")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text("Plays sound directly instead of via Notification Center.")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            Toggle("Play sound even in Focus / Do Not Disturb", isOn: $soundInFocus)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .tint(Color.wrAccent)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                    }

                    Button(action: triggerTestAlert) {
                        HStack(spacing: 6) {
                            Image(systemName: sentTestAlert ? "checkmark.circle.fill" : "bell.badge")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(sentTestAlert ? Color.wrSuccess : Color.wrAccent)
                            Text(sentTestAlert ? "Sent" : "Send Test Alert")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(sentTestAlert ? Color.wrSuccess : Color.wrAccent)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
                                .fill(
                                    sentTestAlert
                                        ? Color.wrSuccess.opacity(0.12)
                                        : Color.wrAccent.opacity(testHovered ? 0.14 : 0.08)
                                )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
                                .strokeBorder(
                                    sentTestAlert
                                        ? Color.wrSuccess.opacity(0.30)
                                        : Color.wrAccent.opacity(testHovered ? 0.35 : 0.20),
                                    lineWidth: 0.75
                                )
                        )
                        .contentShape(RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .onHover { testHovered = $0 }
                    .pointingHandCursor(true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .measureHeight(SettingsBodyHeightKey.self)
            }
            .scrollIndicators(.automatic)
            .scrollDisabled(!needsScroll)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onPreferenceChange(SettingsHeaderHeightKey.self) { value in
            if value > 0 { headerHeight = value }
        }
        .onPreferenceChange(SettingsBodyHeightKey.self) { value in
            if value > 0 { bodyHeight = value }
        }
        .onAppear {
            soundOptions = MacAlertSounds.pickerOptions()
        }
        .onChange(of: completedCount) { _, newCount in
            if newCount == 0 {
                clearResetWorkItem?.cancel()
                clearResetWorkItem = nil
                confirmingClearCompleted = false
            }
        }
        .onDisappear {
            MacAlertSounds.stopPreview()
            testResetWorkItem?.cancel()
            testResetWorkItem = nil
            clearResetWorkItem?.cancel()
            clearResetWorkItem = nil
            confirmingClearCompleted = false
        }
    }
}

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

private struct CompletedCardView: View {
    let entry: CompletedEntry
    let now: Date
    let isExpanded: Bool
    let isSimulatedHover: Bool
    let onToggleExpand: () -> Void
    let onRestore: () -> Void
    let onDeletePermanently: () -> Void
    let onCopyText: (String) -> Void

    @State private var isCardHovered = false
    @State private var isRestoreHovered = false
    @State private var isTrashHovered = false

    private var effectiveHovered: Bool {
        isCardHovered || isSimulatedHover
    }

    private var hasNotes: Bool {
        !entry.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasSubtasks: Bool {
        !entry.subtasks.isEmpty
    }

    private var hasDetails: Bool {
        hasNotes || hasSubtasks
    }

    private var captionTextLabel: some View {
        Text(Format.completedCaption(for: entry, relativeTo: now))
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    private var subtaskChip: some View {
        let doneCount = entry.subtasks.filter(\.done).count
        let totalCount = entry.subtasks.count
        return HStack(spacing: 2.5) {
            Image(systemName: "checklist")
            Text("\(doneCount)/\(totalCount)")
                .monospacedDigit()
        }
        .font(.system(size: 10.5))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(doneCount) of \(totalCount) subtasks done")
    }

    @ViewBuilder
    private var captionRow: some View {
        if !hasSubtasks {
            Text(Format.completedCaption(for: entry, relativeTo: now))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 7) {
                    captionTextLabel
                    subtaskChip
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(Format.completedCaption(for: entry, relativeTo: now))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    subtaskChip
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                Button(action: onRestore) {
                    ZStack {
                        Circle()
                            .fill(isRestoreHovered ? Color.wrAccent : Color.wrSuccess)
                        Image(systemName: isRestoreHovered ? "arrow.uturn.backward" : "checkmark")
                            .font(.system(size: isRestoreHovered ? 9.5 : 10, weight: .bold))
                            .foregroundStyle(Color.wrOnAccent)
                    }
                    .frame(width: 20, height: 20)
                    .frame(width: 24, height: 24)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Restore")
                .accessibilityLabel("Restore \(entry.title)")
                .onHover { isRestoreHovered = $0 }
                .pointingHandCursor(true)
                .padding(.top, 3)

                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .strikethrough(true, color: .secondary)
                        .lineLimit(isExpanded ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(entry.title)

                    captionRow
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 4) {
                    if hasDetails {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .frame(width: 14, height: 14)
                    }

                    if effectiveHovered {
                        Button(action: onDeletePermanently) {
                            Image(systemName: "trash")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(isTrashHovered ? Color.wrOverdue : Color.secondary.opacity(0.75))
                                .frame(width: 22, height: 22)
                                .background(
                                    Circle()
                                        .fill(isTrashHovered ? Color.wrOverdue.opacity(0.14) : Color.clear)
                                )
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Delete permanently")
                        .accessibilityLabel("Delete permanently")
                        .onHover { isTrashHovered = $0 }
                        .pointingHandCursor(true)
                        .transition(.opacity)
                    }
                }
                .frame(height: 30)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .onTapGesture {
                guard hasDetails else { return }
                onToggleExpand()
            }
            .pointingHandCursor(hasDetails)

            if isExpanded && hasDetails {
                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.5)
                    .padding(.horizontal, 10)

                VStack(alignment: .leading, spacing: 8) {
                    if hasSubtasks {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(entry.subtasks) { subtask in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    ZStack {
                                        Circle()
                                            .fill(subtask.done ? Color.wrSuccess.opacity(0.75) : Color.clear)
                                        Circle()
                                            .strokeBorder(
                                                subtask.done ? Color.wrSuccess.opacity(0.75) : Color.secondary.opacity(0.45),
                                                lineWidth: 1.25
                                            )
                                        if subtask.done {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 8.5, weight: .bold))
                                                .foregroundStyle(Color.wrOnAccent)
                                        }
                                    }
                                    .frame(width: 14, height: 14)
                                    .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + 3.5 }

                                    Text(subtask.title)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                        .strikethrough(subtask.done, color: .secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .multilineTextAlignment(.leading)
                                }
                            }
                        }
                    }

                    if hasSubtasks && hasNotes {
                        Rectangle()
                            .fill(Color.primary.opacity(0.08))
                            .frame(height: 0.5)
                    }

                    if hasNotes {
                        MarkdownNotesView(
                            notes: entry.notes,
                            style: .mac,
                            onCopy: onCopyText
                        )
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 10)
                .transition(.opacity)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
                .fill(Color.primary.opacity(effectiveHovered ? 0.08 : 0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(effectiveHovered ? 0.10 : 0.06), lineWidth: 0.75)
        )
        .onHover { hovering in
            isCardHovered = hovering
            if !hovering {
                isTrashHovered = false
            }
        }
        .contextMenu {
            Button("Restore") {
                onRestore()
            }
            Button("Copy Title") {
                onCopyText(entry.title)
            }
            Divider()
            Button("Delete Permanently", role: .destructive) {
                onDeletePermanently()
            }
        }
    }
}

private struct CompletedPanelView: View {
    let entries: [CompletedEntry]
    let now: Date
    let expandedLines: Set<String>
    let simulatedHoverLine: String?
    let maxPanelHeight: CGFloat
    var useOpaqueButtonFallback: Bool = false
    let onToggleExpand: (String) -> Void
    let onRestore: (String) -> Void
    let onDeletePermanently: (String) -> Void
    let onClearAll: () -> Void
    let onCopyText: (String) -> Void
    let onDone: () -> Void

    @State private var headerHeight: CGFloat = 44
    @State private var bodyHeight: CGFloat = 0
    @State private var clearHovered = false
    @State private var confirmingClear = false
    @State private var clearResetWorkItem: DispatchWorkItem?

    private var groups: [CompletedDayGroup] {
        CompletedDayGroup.group(entries, now: now)
    }

    private var maxBodyHeight: CGFloat {
        max(120, maxPanelHeight - headerHeight)
    }

    private var needsScroll: Bool {
        bodyHeight > maxBodyHeight + 0.5
    }

    @ViewBuilder
    private var doneButton: some View {
        if #available(macOS 26.0, *), !useOpaqueButtonFallback {
            Button(action: onDone) {
                Text("Done")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.wrOnAccent)
            }
            .buttonStyle(.glassProminent)
            .tint(Color.wrAccent)
            .controlSize(.small)
            .help("Done (Esc)")
            .pointingHandCursor(true)
        } else if useOpaqueButtonFallback {
            Button(action: onDone) {
                Text("Done")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.wrOnAccent)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.wrAccent))
            }
            .buttonStyle(.plain)
            .help("Done (Esc)")
        } else {
            Button(action: onDone) {
                Text("Done")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.wrOnAccent)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.wrAccent)
            .controlSize(.small)
            .help("Done (Esc)")
            .pointingHandCursor(true)
        }
    }

    private func triggerClearStep() {
        if confirmingClear {
            clearResetWorkItem?.cancel()
            clearResetWorkItem = nil
            confirmingClear = false
            onClearAll()
            return
        }
        withAnimation(.easeInOut(duration: 0.15)) {
            confirmingClear = true
        }
        clearResetWorkItem?.cancel()
        let item = DispatchWorkItem {
            withAnimation(.easeInOut(duration: 0.2)) {
                confirmingClear = false
            }
        }
        clearResetWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: item)
    }

    private var topBar: some View {
        ZStack {
            Text("Completed")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.primary)

            HStack {
                if !entries.isEmpty {
                    Button(action: triggerClearStep) {
                        Text(confirmingClear ? "Clear All?" : "Clear")
                            .font(.system(size: 12, weight: confirmingClear ? .semibold : .regular))
                            .foregroundStyle(Color.wrOverdue)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3.5)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color.wrOverdue.opacity(confirmingClear ? 0.14 : (clearHovered ? 0.08 : 0)))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(Color.wrOverdue.opacity(confirmingClear ? 0.30 : 0), lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(confirmingClear ? "Click again to delete all completed reminders" : "Clear all completed reminders")
                    .onHover { clearHovered = $0 }
                    .pointingHandCursor(true)
                }

                Spacer(minLength: 8)

                doneButton
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 11)
        .padding(.bottom, 9)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .measureHeight(CompletedHeaderHeightKey.self)

            ScrollView(.vertical) {
                Group {
                    if entries.isEmpty {
                        VStack(spacing: 6) {
                            Image(systemName: "checkmark.circle")
                                .font(.system(size: 28))
                                .foregroundStyle(.secondary)
                                .padding(.bottom, 2)
                            Text("No completed reminders")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.primary)
                            Text("Reminders you mark done will appear here")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                        .padding(.horizontal, 16)
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                                Text(group.title)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.top, index == 0 ? 2 : 8)
                                    .padding(.bottom, 1)

                                ForEach(group.entries) { entry in
                                    CompletedCardView(
                                        entry: entry,
                                        now: now,
                                        isExpanded: expandedLines.contains(entry.line),
                                        isSimulatedHover: simulatedHoverLine == entry.line,
                                        onToggleExpand: {
                                            onToggleExpand(entry.line)
                                        },
                                        onRestore: {
                                            onRestore(entry.line)
                                        },
                                        onDeletePermanently: {
                                            onDeletePermanently(entry.line)
                                        },
                                        onCopyText: onCopyText
                                    )
                                    .id(entry.line)
                                    .transition(.asymmetric(
                                        insertion: .opacity,
                                        removal: .opacity.combined(with: .move(edge: .trailing))
                                    ))
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .measureHeight(CompletedBodyHeightKey.self)
            }
            .scrollIndicators(.automatic)
            .scrollDisabled(!needsScroll)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onPreferenceChange(CompletedHeaderHeightKey.self) { value in
            if value > 0 { headerHeight = value }
        }
        .onPreferenceChange(CompletedBodyHeightKey.self) { value in
            if value > 0 { bodyHeight = value }
        }
        .onChange(of: entries) { _, newEntries in
            if newEntries.isEmpty {
                clearResetWorkItem?.cancel()
                clearResetWorkItem = nil
                confirmingClear = false
            }
        }
        .onDisappear {
            clearResetWorkItem?.cancel()
            clearResetWorkItem = nil
            confirmingClear = false
        }
    }
}

@available(macOS 15.0, *)
private struct SelectionAwareNotesEditor: View {
    @Binding var text: String
    @Binding var pendingFormatRequest: MarkdownFormatRequest?
    var focusBinding: FocusState<ComposerFocusField?>.Binding

    @State private var selection: TextSelection?

    private func currentRange() -> Range<String.Index> {
        guard let selection else {
            return text.endIndex..<text.endIndex
        }
        switch selection.indices {
        case .selection(let range):
            return clamp(range)
        case .multiSelection(let rangeSet):
            if let first = rangeSet.ranges.first {
                return clamp(first)
            }
            return text.endIndex..<text.endIndex
        @unknown default:
            return text.endIndex..<text.endIndex
        }
    }

    private func clamp(_ range: Range<String.Index>) -> Range<String.Index> {
        let lower = min(max(range.lowerBound, text.startIndex), text.endIndex)
        let upper = min(max(range.upperBound, lower), text.endIndex)
        return lower..<upper
    }

    var body: some View {
        TextField("", text: $text, selection: $selection, axis: .vertical)
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .lineLimit(3...8)
            .focused(focusBinding, equals: .notes)
            .accessibilityLabel("Notes")
            .onKeyPress(.return, phases: .down) { press in
                if press.modifiers.isEmpty {
                    NSApp.sendAction(
                        #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)),
                        to: nil,
                        from: nil
                    )
                    return .handled
                }
                return .ignored
            }
            .onChange(of: pendingFormatRequest) { _, request in
                guard let request else { return }
                let result = MarkdownEditing.apply(request.action, to: text, selection: currentRange())
                text = result.text
                if result.selection.isEmpty {
                    selection = TextSelection(insertionPoint: result.selection.lowerBound)
                } else {
                    selection = TextSelection(range: result.selection)
                }
                focusBinding.wrappedValue = .notes
                pendingFormatRequest = nil
            }
    }
}

private struct LegacyNotesEditor: View {
    @Binding var text: String
    @Binding var pendingFormatRequest: MarkdownFormatRequest?
    var focusBinding: FocusState<ComposerFocusField?>.Binding

    var body: some View {
        TextField("", text: $text, axis: .vertical)
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .lineLimit(3...8)
            .focused(focusBinding, equals: .notes)
            .accessibilityLabel("Notes")
            .onKeyPress(.return, phases: .down) { press in
                if press.modifiers.isEmpty {
                    NSApp.sendAction(
                        #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)),
                        to: nil,
                        from: nil
                    )
                    return .handled
                }
                return .ignored
            }
            .onChange(of: pendingFormatRequest) { _, request in
                guard let request else { return }
                let end = text.endIndex
                let result = MarkdownEditing.apply(request.action, to: text, selection: end..<end)
                text = result.text
                focusBinding.wrappedValue = .notes
                pendingFormatRequest = nil
            }
    }
}

private enum ComposerFocusField: Hashable {
    case title
    case notes
}

private enum ComposerNotesTab: String, CaseIterable, Identifiable {
    case write
    case preview

    var id: String { rawValue }
    var label: String {
        switch self {
        case .write: return "Write"
        case .preview: return "Preview"
        }
    }
}

private enum CustomRepeatUnit: String, CaseIterable, Identifiable {
    case day
    case week
    case month
    case year

    var id: String { rawValue }

    var label: String {
        switch self {
        case .day: return "Day"
        case .week: return "Week"
        case .month: return "Month"
        case .year: return "Year"
        }
    }

    var ruleUnit: RepeatRule.Unit {
        switch self {
        case .day: return .day
        case .week: return .week
        case .month: return .month
        case .year: return .year
        }
    }

    init(ruleUnit: RepeatRule.Unit) {
        switch ruleUnit {
        case .day, .weekday: self = .day
        case .week: self = .week
        case .month: self = .month
        case .year: self = .year
        }
    }
}

private struct ComposerSubtaskRow: View {
    @Binding var subtask: Subtask
    var focusBinding: FocusState<String?>.Binding
    let onReturn: () -> Void
    let onBackspaceEmpty: () -> Bool
    let onRemove: () -> Void

    @State private var isRowHovered = false
    @State private var isRemoveHovered = false

    var body: some View {
        HStack(alignment: .center, spacing: 7) {
            Button {
                withAnimation(.easeInOut(duration: 0.14)) {
                    subtask.done.toggle()
                }
            } label: {
                ZStack {
                    Circle()
                        .fill(subtask.done ? Color.wrAccent : Color.clear)
                    Circle()
                        .strokeBorder(
                            subtask.done ? Color.wrAccent : Color.secondary.opacity(0.55),
                            lineWidth: 1.25
                        )
                    if subtask.done {
                        Image(systemName: "checkmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(Color.wrOnAccent)
                    }
                }
                .frame(width: 15, height: 15)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHandCursor(true)
            .accessibilityLabel("\(subtask.title.isEmpty ? "Subtask" : subtask.title), \(subtask.done ? "done" : "not done")")

            TextField("Subtask", text: $subtask.title)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(subtask.done ? Color.secondary : Color.primary)
                .strikethrough(subtask.done, color: .secondary)
                .focused(focusBinding, equals: subtask.id)
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.isEmpty else { return .ignored }
                    onReturn()
                    return .handled
                }
                .onKeyPress(.delete, phases: .down) { press in
                    guard press.modifiers.isEmpty else { return .ignored }
                    return onBackspaceEmpty() ? .handled : .ignored
                }

            Button(action: onRemove) {
                Image(systemName: "minus.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(isRemoveHovered ? Color.wrOverdue : Color.secondary.opacity(0.75))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(isRowHovered ? 1 : 0)
            .allowsHitTesting(isRowHovered)
            .help("Remove subtask")
            .accessibilityLabel("Remove subtask")
            .onHover { isRemoveHovered = $0 }
            .pointingHandCursor(isRowHovered)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .onHover { hovering in
            isRowHovered = hovering
            if !hovering { isRemoveHovered = false }
        }
    }
}

private struct MarkdownToolbarButton: View {
    let systemImage: String?
    let textGlyph: String?
    let tooltip: String
    let accessibilityText: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Group {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 11, weight: .medium))
                } else if let textGlyph {
                    Text(textGlyph)
                        .font(.system(size: 11.5, weight: .bold))
                }
            }
            .foregroundStyle(isHovered ? Color.wrAccent : Color.secondary)
            .frame(width: 24, height: 22)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.primary.opacity(isHovered ? 0.09 : 0))
            )
            .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(tooltip)
        .accessibilityLabel(accessibilityText)
        .onHover { isHovered = $0 }
        .pointingHandCursor(true)
    }
}

private struct ReminderComposerView: View {
    @Binding var draft: ComposerDraft
    @Binding var isPreview: Bool
    @Binding var pendingFormatRequest: MarkdownFormatRequest?
    let weekendDays: [Int]
    let maxPanelHeight: CGFloat
    var useOpaqueButtonFallback: Bool = false
    let onNotesFocusChange: (Bool) -> Void
    let onCopyText: (String) -> Void
    let onCancel: () -> Void
    let onSave: () -> Void
    let onDelete: (() -> Void)?

    private struct RepeatPreset: Equatable {
        let title: String
        let rule: RepeatRule
    }

    private static let repeatPresets: [RepeatPreset] = [
        RepeatPreset(title: "Every day", rule: RepeatRule(unit: .day, every: 1)),
        RepeatPreset(title: "Every weekday", rule: RepeatRule(unit: .weekday, every: 1)),
        RepeatPreset(title: "Every week", rule: RepeatRule(unit: .week, every: 1)),
        RepeatPreset(title: "Every 2 weeks", rule: RepeatRule(unit: .week, every: 2)),
        RepeatPreset(title: "Every month", rule: RepeatRule(unit: .month, every: 1)),
        RepeatPreset(title: "Every year", rule: RepeatRule(unit: .year, every: 1)),
    ]

    @FocusState private var focusedField: ComposerFocusField?
    @FocusState private var focusedSubtask: String?
    @State private var cancelHovered = false
    @State private var deleteHovered = false
    @State private var addSubtaskHovered = false
    @State private var confirmingDelete = false
    @State private var deleteResetWorkItem: DispatchWorkItem?
    @State private var hoveredChip: ComposerWhenOption? = nil
    @State private var isCustomRepeat = false
    @State private var customEvery = 2
    @State private var customUnit: CustomRepeatUnit = .day
    @State private var headerHeight: CGFloat = 44
    @State private var bodyHeight: CGFloat = 0

    private var maxBodyHeight: CGFloat {
        max(120, maxPanelHeight - headerHeight)
    }

    private var needsScroll: Bool {
        bodyHeight > maxBodyHeight + 0.5
    }

    private var laterTodayAvailable: Bool {
        ReminderPresets.laterTodayDate(from: draft.referenceNow) != nil
    }

    private var isDateSelected: Bool {
        draft.selectedDate != nil
    }

    private var notesTabBinding: Binding<ComposerNotesTab> {
        Binding(
            get: { isPreview ? .preview : .write },
            set: { newTab in
                isPreview = (newTab == .preview)
                if newTab == .preview && focusedField == .notes {
                    focusedField = nil
                }
            }
        )
    }

    private static func matchesPreset(_ preset: RepeatPreset, rule: RepeatRule) -> Bool {
        if preset.rule.unit == .weekday {
            return rule.unit == .weekday
        }
        return preset.rule == rule
    }

    private var repeatMenuLabel: String {
        guard isDateSelected, let rule = draft.repeatRule else {
            return "Never"
        }
        if !isCustomRepeat, let preset = Self.repeatPresets.first(where: { Self.matchesPreset($0, rule: rule) }) {
            return preset.title
        }
        return rule.shortLabel
    }

    private func syncRepeatStateFromDraft() {
        if let rule = draft.repeatRule {
            let matchesPreset = Self.repeatPresets.contains(where: { Self.matchesPreset($0, rule: rule) })
            isCustomRepeat = !matchesPreset
            customEvery = min(99, max(1, rule.every))
            customUnit = CustomRepeatUnit(ruleUnit: rule.unit)
        } else {
            isCustomRepeat = false
            customEvery = 2
            customUnit = .day
        }
    }

    private func selectRepeatPreset(_ rule: RepeatRule?) {
        let resolved: RepeatRule?
        if let rule, rule.unit == .weekday {
            resolved = RepeatRule(unit: .weekday, every: 1, weekend: weekendDays)
        } else {
            resolved = rule
        }
        withAnimation(.easeInOut(duration: 0.16)) {
            isCustomRepeat = false
            draft.repeatRule = resolved
        }
    }

    private func selectCustomRepeat() {
        withAnimation(.easeInOut(duration: 0.16)) {
            isCustomRepeat = true
            draft.repeatRule = RepeatRule(unit: customUnit.ruleUnit, every: customEvery)
        }
    }

    @ViewBuilder
    private var primaryActionButton: some View {
        let label = draft.isEditing ? "Save" : "Add"
        let tip = draft.isEditing ? "Save Changes ⌘↩" : "Add Reminder ⌘↩"
        if #available(macOS 26.0, *), !useOpaqueButtonFallback {
            Button(action: onSave) {
                Text(label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(draft.isSaveDisabled ? Color.primary.opacity(0.35) : Color.wrOnAccent)
            }
            .buttonStyle(.glassProminent)
            .tint(Color.wrAccent)
            .controlSize(.small)
            .disabled(draft.isSaveDisabled)
            .help(tip)
            .pointingHandCursor(!draft.isSaveDisabled)
        } else if useOpaqueButtonFallback {
            Button(action: onSave) {
                Text(label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(draft.isSaveDisabled ? Color.primary.opacity(0.35) : Color.wrOnAccent)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 4)
                    .background(
                        Capsule()
                            .fill(draft.isSaveDisabled ? Color.primary.opacity(0.10) : Color.wrAccent)
                    )
            }
            .buttonStyle(.plain)
            .disabled(draft.isSaveDisabled)
            .help(tip)
        } else {
            Button(action: onSave) {
                Text(label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(draft.isSaveDisabled ? Color.primary.opacity(0.35) : Color.wrOnAccent)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.wrAccent)
            .controlSize(.small)
            .disabled(draft.isSaveDisabled)
            .help(tip)
            .pointingHandCursor(!draft.isSaveDisabled)
        }
    }

    private var topBar: some View {
        ZStack {
            Text(draft.isEditing ? "Edit Reminder" : "New Reminder")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.primary)

            HStack {
                Button(action: onCancel) {
                    Text("Cancel")
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(cancelHovered ? Color.primary : Color.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.primary.opacity(cancelHovered ? 0.08 : 0))
                        )
                }
                .buttonStyle(.plain)
                .help("Cancel (Esc)")
                .onHover { cancelHovered = $0 }
                .pointingHandCursor(true)

                Spacer(minLength: 8)

                primaryActionButton
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 11)
        .padding(.bottom, 9)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)
        }
    }

    private var markdownToolbar: some View {
        HStack(spacing: 2) {
            MarkdownToolbarButton(systemImage: "bold", textGlyph: nil, tooltip: "Bold ⌘B", accessibilityText: "Bold") {
                pendingFormatRequest = MarkdownFormatRequest(action: .bold)
            }
            MarkdownToolbarButton(systemImage: "italic", textGlyph: nil, tooltip: "Italic ⌘I", accessibilityText: "Italic") {
                pendingFormatRequest = MarkdownFormatRequest(action: .italic)
            }
            MarkdownToolbarButton(systemImage: "strikethrough", textGlyph: nil, tooltip: "Strikethrough", accessibilityText: "Strikethrough") {
                pendingFormatRequest = MarkdownFormatRequest(action: .strikethrough)
            }
            MarkdownToolbarButton(systemImage: nil, textGlyph: "H", tooltip: "Heading", accessibilityText: "Heading") {
                pendingFormatRequest = MarkdownFormatRequest(action: .heading)
            }
            MarkdownToolbarButton(systemImage: "list.bullet", textGlyph: nil, tooltip: "Bullet list", accessibilityText: "Bullet list") {
                pendingFormatRequest = MarkdownFormatRequest(action: .bulletList)
            }
            MarkdownToolbarButton(systemImage: "list.number", textGlyph: nil, tooltip: "Numbered list", accessibilityText: "Numbered list") {
                pendingFormatRequest = MarkdownFormatRequest(action: .numberedList)
            }
            MarkdownToolbarButton(systemImage: "checklist", textGlyph: nil, tooltip: "Checkbox", accessibilityText: "Checkbox") {
                pendingFormatRequest = MarkdownFormatRequest(action: .checkbox)
            }
            MarkdownToolbarButton(systemImage: "text.quote", textGlyph: nil, tooltip: "Quote", accessibilityText: "Quote") {
                pendingFormatRequest = MarkdownFormatRequest(action: .quote)
            }
            MarkdownToolbarButton(systemImage: "chevron.left.forwardslash.chevron.right", textGlyph: nil, tooltip: "Inline code", accessibilityText: "Inline code") {
                pendingFormatRequest = MarkdownFormatRequest(action: .inlineCode)
            }
            MarkdownToolbarButton(systemImage: "curlybraces", textGlyph: nil, tooltip: "Code block", accessibilityText: "Code block") {
                pendingFormatRequest = MarkdownFormatRequest(action: .codeBlock)
            }
            MarkdownToolbarButton(systemImage: "link", textGlyph: nil, tooltip: "Link ⌘K", accessibilityText: "Link") {
                pendingFormatRequest = MarkdownFormatRequest(action: .link)
            }
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 4)
    }

    private var titleAndNotesCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Wraps up to 3 lines so long titles stay readable while editing;
            // Return still saves (newlines aren't allowed in titles anyway).
            TextField("What do you need to do?", text: $draft.title, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 15, weight: .medium))
                .lineLimit(1...3)
                .focused($focusedField, equals: .title)
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.isEmpty else { return .ignored }
                    if !draft.isSaveDisabled {
                        onSave()
                    }
                    return .handled
                }
                .onSubmit {
                    if !draft.isSaveDisabled {
                        onSave()
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)

            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)
                .padding(.horizontal, 12)

            HStack(spacing: 8) {
                Text("Notes")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                Spacer(minLength: 4)

                SegmentedPillPicker(
                    options: ComposerNotesTab.allCases,
                    selection: notesTabBinding,
                    label: \.label,
                    fontSize: 10.5,
                    verticalPadding: 2.5,
                    fullWidth: false
                )
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 6)

            if !isPreview {
                markdownToolbar

                Rectangle()
                    .fill(Color.primary.opacity(0.06))
                    .frame(height: 0.5)
                    .padding(.horizontal, 12)

                ZStack(alignment: .topLeading) {
                    if draft.notes.isEmpty {
                        Text("Notes (Markdown supported)")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.tertiary)
                            .allowsHitTesting(false)
                    }
                    if #available(macOS 15.0, *) {
                        SelectionAwareNotesEditor(
                            text: $draft.notes,
                            pendingFormatRequest: $pendingFormatRequest,
                            focusBinding: $focusedField
                        )
                    } else {
                        LegacyNotesEditor(
                            text: $draft.notes,
                            pendingFormatRequest: $pendingFormatRequest,
                            focusBinding: $focusedField
                        )
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            } else {
                Group {
                    if draft.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("Nothing to preview")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    } else {
                        MarkdownNotesView(
                            notes: draft.notes,
                            style: .mac,
                            onCopy: onCopyText
                        )
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 54, alignment: .topLeading)
                .padding(.horizontal, 12)
                .padding(.top, 4)
                .padding(.bottom, 10)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
    }

    private func appendSubtask() {
        let existing = Set(draft.subtasks.map(\.id))
        let created = Subtask(id: Subtask.makeID(existing: existing), title: "", done: false)
        withAnimation(.easeInOut(duration: 0.16)) {
            draft.subtasks.append(created)
        }
        focusSubtaskSoon(created.id)
    }

    private func removeSubtask(id: String, focusPrevious: Bool = false) {
        guard let index = draft.subtasks.firstIndex(where: { $0.id == id }) else { return }
        let nextFocus: String? = (focusPrevious && index > 0) ? draft.subtasks[index - 1].id : nil
        if focusedSubtask == id {
            focusedSubtask = nextFocus
        }
        withAnimation(.easeInOut(duration: 0.16)) {
            _ = draft.subtasks.remove(at: index)
        }
        if let nextFocus {
            focusSubtaskSoon(nextFocus)
        }
    }

    private func handleSubtaskReturn(id: String) {
        guard let index = draft.subtasks.firstIndex(where: { $0.id == id }) else { return }
        if draft.subtasks[index].title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            focusedSubtask = nil
            withAnimation(.easeInOut(duration: 0.16)) {
                _ = draft.subtasks.remove(at: index)
            }
            return
        }
        let existing = Set(draft.subtasks.map(\.id))
        let inserted = Subtask(id: Subtask.makeID(existing: existing), title: "", done: false)
        withAnimation(.easeInOut(duration: 0.16)) {
            draft.subtasks.insert(inserted, at: index + 1)
        }
        focusSubtaskSoon(inserted.id)
    }

    private func handleSubtaskBackspaceEmpty(id: String) -> Bool {
        guard let index = draft.subtasks.firstIndex(where: { $0.id == id }),
              draft.subtasks[index].title.isEmpty else {
            return false
        }
        removeSubtask(id: id, focusPrevious: true)
        return true
    }

    private func focusSubtaskSoon(_ id: String) {
        focusedField = nil
        focusedSubtask = id
        DispatchQueue.main.async {
            if draft.subtasks.contains(where: { $0.id == id }) {
                focusedSubtask = id
            }
        }
    }

    private var subtasksSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Subtasks")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, draft.subtasks.isEmpty ? 4 : 6)

            ForEach($draft.subtasks) { $subtask in
                let subtaskID = subtask.id
                ComposerSubtaskRow(
                    subtask: $subtask,
                    focusBinding: $focusedSubtask,
                    onReturn: { handleSubtaskReturn(id: subtaskID) },
                    onBackspaceEmpty: { handleSubtaskBackspaceEmpty(id: subtaskID) },
                    onRemove: { removeSubtask(id: subtaskID) }
                )

                Rectangle()
                    .fill(Color.primary.opacity(0.07))
                    .frame(height: 0.5)
                    .padding(.horizontal, 12)
            }

            Button(action: appendSubtask) {
                HStack(spacing: 5) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                    Text("Add subtask")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(Color.wrAccent)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(addSubtaskHovered ? 0.05 : 0))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { addSubtaskHovered = $0 }
            .pointingHandCursor(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
        .clipShape(RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous))
    }

    private func whenChip(_ label: String, option: ComposerWhenOption) -> some View {
        let isSelected = (draft.whenOption == option)
        let isHovered = (hoveredChip == option)
        return Button {
            selectWhenOption(option)
        } label: {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(isSelected ? Color.wrOnAccent : Color.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(isSelected ? Color.wrAccent : Color.primary.opacity(isHovered ? 0.11 : 0.06))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            isSelected ? Color.clear : Color.primary.opacity(isHovered ? 0.12 : 0.07),
                            lineWidth: 0.5
                        )
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                hoveredChip = option
            } else if hoveredChip == option {
                hoveredChip = nil
            }
        }
        .pointingHandCursor(true)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func selectWhenOption(_ option: ComposerWhenOption) {
        if option == .custom, let existing = draft.selectedDate {
            draft.customDate = existing
        }
        withAnimation(.easeInOut(duration: 0.18)) {
            draft.whenOption = option
        }
    }

    private var repeatSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)

            HStack(spacing: 8) {
                Text("Repeat")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isDateSelected ? Color.primary : Color.secondary)

                Spacer(minLength: 8)

                Menu {
                    Button {
                        selectRepeatPreset(nil)
                    } label: {
                        if draft.repeatRule == nil {
                            Label("Never", systemImage: "checkmark")
                        } else {
                            Text("Never")
                        }
                    }

                    ForEach(Self.repeatPresets, id: \.title) { preset in
                        Button {
                            selectRepeatPreset(preset.rule)
                        } label: {
                            if !isCustomRepeat, let current = draft.repeatRule, Self.matchesPreset(preset, rule: current) {
                                Label(preset.title, systemImage: "checkmark")
                            } else {
                                Text(preset.title)
                            }
                        }
                    }

                    Divider()

                    Button {
                        selectCustomRepeat()
                    } label: {
                        if isCustomRepeat {
                            Label("Custom…", systemImage: "checkmark")
                        } else {
                            Text("Custom…")
                        }
                    }
                } label: {
                    (Text(repeatMenuLabel)
                        .font(.system(size: 12, weight: .medium))
                     + Text(" ")
                     + Text(Image(systemName: "chevron.up.chevron.down"))
                        .font(.system(size: 9, weight: .semibold)))
                    .foregroundStyle(isDateSelected ? Color.wrAccent : Color.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(isDateSelected ? 0.06 : 0.03))
                    )
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(!isDateSelected)
                .pointingHandCursor(isDateSelected)
            }

            if !isDateSelected {
                Text("Pick a date to repeat")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            } else if isCustomRepeat {
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        Text("Every \(customEvery)")
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(.primary)
                            .fixedSize()
                        Stepper("Every", value: $customEvery, in: 1...99)
                            .labelsHidden()
                            .controlSize(.small)
                    }

                    SegmentedPillPicker(
                        options: CustomRepeatUnit.allCases,
                        selection: $customUnit,
                        label: \.label,
                        fontSize: 10.5,
                        verticalPadding: 3,
                        fullWidth: true
                    )
                }
                .transition(.opacity)
            } else if let skips = draft.repeatRule?.skipsCaption() {
                Text(skips)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var whenSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("When")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)

            ChipFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                whenChip("No date", option: .noDate)
                if laterTodayAvailable {
                    whenChip("Later today", option: .laterToday)
                }
                whenChip("Tomorrow 9:00", option: .tomorrow)
                whenChip("Next week", option: .nextWeek)
                whenChip("Custom", option: .custom)
            }

            if draft.whenOption == .custom {
                HStack(spacing: 8) {
                    DatePicker(
                        "Due date",
                        selection: $draft.customDate,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .datePickerStyle(.stepperField)
                    .labelsHidden()
                    .controlSize(.regular)
                    .tint(Color.wrAccent)

                    Spacer(minLength: 0)
                }
                .padding(.top, 2)
                .transition(.opacity)
            }

            HStack(spacing: 5) {
                Image(systemName: draft.whenOption == .noDate ? "calendar.badge.minus" : "clock")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(draft.previewText)
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.top, 1)

            repeatSection
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
    }

    private func triggerDeleteStep() {
        if confirmingDelete {
            deleteResetWorkItem?.cancel()
            deleteResetWorkItem = nil
            confirmingDelete = false
            onDelete?()
            return
        }
        withAnimation(.easeInOut(duration: 0.15)) {
            confirmingDelete = true
        }
        deleteResetWorkItem?.cancel()
        let item = DispatchWorkItem {
            withAnimation(.easeInOut(duration: 0.2)) {
                confirmingDelete = false
            }
        }
        deleteResetWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: item)
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .measureHeight(ComposerHeaderHeightKey.self)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        titleAndNotesCard

                        Text(verbatim: "Markdown: **bold**, _italic_, lists, - [ ] tasks, `code`, ``` blocks, > quotes, tables, links.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 4)
                    }

                    subtasksSection

                    whenSection

                    if draft.isEditing, onDelete != nil {
                        Button(action: triggerDeleteStep) {
                            HStack(spacing: 5) {
                                Image(systemName: confirmingDelete ? "exclamationmark.triangle.fill" : "trash")
                                    .font(.system(size: 11.5, weight: .medium))
                                Text(confirmingDelete ? "Click again to delete" : "Delete Reminder")
                                    .font(.system(size: 12, weight: confirmingDelete ? .semibold : .medium))
                            }
                            .foregroundStyle(Color.wrOverdue)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.wrOverdue.opacity(confirmingDelete ? 0.14 : (deleteHovered ? 0.08 : 0)))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(
                                        Color.wrOverdue.opacity(confirmingDelete ? 0.30 : 0),
                                        lineWidth: 0.75
                                    )
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .onHover { deleteHovered = $0 }
                        .pointingHandCursor(true)
                        .padding(.top, 2)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .measureHeight(ComposerBodyHeightKey.self)
            }
            .scrollIndicators(.automatic)
            .scrollDisabled(!needsScroll)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onPreferenceChange(ComposerHeaderHeightKey.self) { value in
            if value > 0 { headerHeight = value }
        }
        .onPreferenceChange(ComposerBodyHeightKey.self) { value in
            if value > 0 { bodyHeight = value }
        }
        .onChange(of: focusedField) { _, newFocus in
            onNotesFocusChange(newFocus == .notes && !isPreview)
        }
        .onChange(of: isPreview) { _, preview in
            onNotesFocusChange(focusedField == .notes && !preview)
        }
        .onChange(of: customEvery) { _, newEvery in
            if isCustomRepeat {
                draft.repeatRule = RepeatRule(unit: customUnit.ruleUnit, every: newEvery)
            }
        }
        .onChange(of: customUnit) { _, newUnit in
            if isCustomRepeat {
                draft.repeatRule = RepeatRule(unit: newUnit.ruleUnit, every: customEvery)
            }
        }
        .onAppear {
            syncRepeatStateFromDraft()
            DispatchQueue.main.async {
                focusedField = .title
            }
        }
        .onDisappear {
            onNotesFocusChange(false)
            deleteResetWorkItem?.cancel()
            deleteResetWorkItem = nil
        }
    }
}

private struct PanelRootView: View {
    private static let listTopAnchorID = "panel-list-top-anchor"

    private enum PanelMode: Equatable {
        case list
        case composer
        case settings
        case completed
    }

    @ObservedObject var model: RemindersModel
    var reportsDesiredHeight: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var headerHeight: CGFloat = 44
    @State private var listHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 39
    @State private var composerHeaderHeight: CGFloat = 0
    @State private var composerBodyHeight: CGFloat = 0
    @State private var settingsHeaderHeight: CGFloat = 0
    @State private var settingsBodyHeight: CGFloat = 0
    @State private var completedHeaderHeight: CGFloat = 0
    @State private var completedBodyHeight: CGFloat = 0
    @State private var cachedDraft: ComposerDraft? = nil

    private var panelMode: PanelMode {
        if model.isShowingSettings { return .settings }
        if model.isShowingCompleted { return .completed }
        if model.isComposing { return .composer }
        return .list
    }

    private var maxListHeight: CGFloat {
        max(80, model.maxPanelHeight - headerHeight - footerHeight)
    }

    private var needsScroll: Bool {
        listHeight > maxListHeight + 0.5
    }

    private var composerTotalHeight: CGFloat {
        guard composerHeaderHeight > 0, composerBodyHeight > 0 else { return 0 }
        return composerHeaderHeight + composerBodyHeight
    }

    private var settingsTotalHeight: CGFloat {
        guard settingsHeaderHeight > 0, settingsBodyHeight > 0 else { return 0 }
        return settingsHeaderHeight + settingsBodyHeight
    }

    private var completedTotalHeight: CGFloat {
        guard completedHeaderHeight > 0, completedBodyHeight > 0 else { return 0 }
        return completedHeaderHeight + completedBodyHeight
    }

    private var desiredPanelHeight: CGFloat? {
        switch panelMode {
        case .settings:
            guard settingsTotalHeight > 0 else { return nil }
            return min(model.maxPanelHeight, ceil(settingsTotalHeight))
        case .completed:
            guard completedTotalHeight > 0 else { return nil }
            return min(model.maxPanelHeight, ceil(completedTotalHeight))
        case .composer:
            guard composerTotalHeight > 0 else { return nil }
            return min(model.maxPanelHeight, ceil(composerTotalHeight))
        case .list:
            let contentList = listHeight > 0 ? listHeight : 140
            return min(model.maxPanelHeight, ceil(headerHeight + contentList + footerHeight))
        }
    }

    private func reportDesiredHeight() {
        guard reportsDesiredHeight, let height = desiredPanelHeight else { return }
        model.onDesiredHeightChange?(height)
    }

    private var modeTransitionAnimation: Animation {
        .easeInOut(duration: 0.2)
    }

    private var listTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .slightSlide(y: -8))
    }

    private var sheetTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .slightSlide(y: 10))
    }

    @ViewBuilder
    private var listContent: some View {
        let sections = model.sections
        let loginBinding = Binding<Bool>(
            get: { model.openAtLogin },
            set: { _ in model.onToggleOpenAtLogin?() }
        )

        VStack(spacing: 0) {
            PanelHeaderView(
                now: model.now,
                cloudStatus: model.cloudStatus,
                syncProvider: model.syncProvider,
                cloudLastChange: model.cloudLastChange,
                cloudCheckedAt: model.cloudCheckedAt,
                localPath: model.remindersDisplayPath,
                onSettings: { model.openSettings() },
                onNew: { model.openNewComposer() },
                useOpaqueButtonFallback: !reportsDesiredHeight
            )
            .measureHeight(HeaderHeightKey.self)

            ScrollViewReader { scrollProxy in
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        Color.clear
                            .frame(height: 0)
                            .id(Self.listTopAnchorID)

                        Group {
                            if sections.isEmpty {
                                EmptyStateView()
                            } else {
                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                                        Text(section.title)
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(section.isDue ? Color.wrOverdue : Color.secondary)
                                            .padding(.horizontal, 6)
                                            .padding(.top, index == 0 ? 2 : 8)
                                            .padding(.bottom, 1)

                                        ForEach(section.reminders) { reminder in
                                            #if SNAPSHOT
                                                let simulatedHover = (model.simulatedHoverID == reminder.id)
                                            #else
                                                let simulatedHover = false
                                            #endif
                                            ReminderCardView(
                                                reminder: reminder,
                                                now: model.now,
                                                isDue: section.isDue,
                                                isExpanded: model.expandedIDs.contains(reminder.id),
                                                isHighlighted: model.highlightedReminderID == reminder.id,
                                                isSimulatedHover: simulatedHover,
                                                onToggleExpand: {
                                                    withAnimation(.easeInOut(duration: 0.25)) {
                                                        model.toggleExpanded(reminder.id)
                                                    }
                                                },
                                                onEdit: {
                                                    model.openEditComposer(for: reminder)
                                                },
                                                onMarkDone: {
                                                    model.onMarkDone?(reminder.id)
                                                },
                                                onToggleSubtask: { subtaskID, done in
                                                    model.onToggleSubtask?(reminder.id, subtaskID, done)
                                                },
                                                onDelete: {
                                                    withAnimation(.easeInOut(duration: 0.22)) {
                                                        model.reminders.removeAll { $0.id == reminder.id }
                                                        model.expandedIDs.remove(reminder.id)
                                                    }
                                                    model.deleteReminder(id: reminder.id)
                                                },
                                                onCopyText: { text in
                                                    model.onCopyText?(text)
                                                }
                                            )
                                            .id(reminder.id)
                                            .transition(.asymmetric(
                                                insertion: .opacity,
                                                removal: .opacity.combined(with: .move(edge: .trailing))
                                            ))
                                        }
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 8)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    .measureHeight(ListHeightKey.self)
                }
                .scrollIndicators(.automatic)
                .scrollDisabled(!needsScroll)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onChange(of: needsScroll) { _, canScroll in
                    if !canScroll {
                        scrollProxy.scrollTo(Self.listTopAnchorID, anchor: .top)
                    }
                }
                .onChange(of: listHeight) { oldValue, newValue in
                    if !needsScroll, newValue < oldValue {
                        scrollProxy.scrollTo(Self.listTopAnchorID, anchor: .top)
                    }
                }
                .onChange(of: model.scrollTargetReminderID) { _, targetID in
                    guard let targetID else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            scrollProxy.scrollTo(targetID, anchor: .center)
                        }
                        if model.scrollTargetReminderID == targetID {
                            model.scrollTargetReminderID = nil
                        }
                    }
                }
            }

            PanelFooterView(
                openAtLogin: loginBinding,
                showCompleted: model.keepCompleted || !model.completed.isEmpty,
                completedCount: model.completed.count,
                onOpenCompleted: { model.openCompleted() },
                onQuit: { model.onQuit?() }
            )
            .measureHeight(FooterHeightKey.self)
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            switch panelMode {
            case .settings:
                SettingsPanelView(
                    appearance: $model.appearance,
                    weekendDays: $model.weekendDays,
                    alertSound: $model.alertSound,
                    soundInFocus: $model.soundInFocus,
                    keepCompleted: $model.keepCompleted,
                    syncProvider: model.syncProvider,
                    syncFolderDisplayPath: model.syncFolderDisplayPath,
                    syncFolderFullPath: model.syncFolderFullPath,
                    hasCustomSyncFolder: model.hasCustomSyncFolder,
                    syncFolderNotice: model.syncFolderNotice,
                    completedCount: model.completed.count,
                    maxPanelHeight: model.maxPanelHeight,
                    useOpaqueButtonFallback: !reportsDesiredHeight,
                    onChooseSyncFolder: { model.onChooseSyncFolder?() },
                    onShowSyncFolderInFinder: { model.onShowSyncFolderInFinder?() },
                    onUseDefaultSyncFolder: { model.onUseDefaultSyncFolder?() },
                    onClearCompleted: { model.onClearCompleted?() },
                    onSendTestAlert: { model.onSendTestAlert?() },
                    onDone: { model.closeSettings() }
                )
                .transition(sheetTransition)
            case .completed:
                #if SNAPSHOT
                    let simHoverLine = model.simulatedCompletedHoverLine
                #else
                    let simHoverLine: String? = nil
                #endif
                CompletedPanelView(
                    entries: model.completed,
                    now: model.now,
                    expandedLines: model.expandedCompletedLines,
                    simulatedHoverLine: simHoverLine,
                    maxPanelHeight: model.maxPanelHeight,
                    useOpaqueButtonFallback: !reportsDesiredHeight,
                    onToggleExpand: { line in
                        withAnimation(.easeInOut(duration: 0.25)) {
                            model.toggleCompletedExpanded(line)
                        }
                    },
                    onRestore: { line in
                        model.onRestoreCompleted?(line)
                    },
                    onDeletePermanently: { line in
                        model.onDeleteCompleted?(line)
                    },
                    onClearAll: {
                        model.onClearCompleted?()
                    },
                    onCopyText: { text in
                        model.onCopyText?(text)
                    },
                    onDone: { model.closeCompleted() }
                )
                .transition(sheetTransition)
            case .composer:
                let draftBinding = Binding<ComposerDraft>(
                    get: { model.composer ?? cachedDraft ?? ComposerDraft.new(now: model.now) },
                    set: { newValue in
                        guard model.composer != nil else { return }
                        model.composer = newValue
                    }
                )
                ReminderComposerView(
                    draft: draftBinding,
                    isPreview: $model.composerNotesPreview,
                    pendingFormatRequest: $model.markdownFormatRequest,
                    weekendDays: model.weekendDays,
                    maxPanelHeight: model.maxPanelHeight,
                    useOpaqueButtonFallback: !reportsDesiredHeight,
                    onNotesFocusChange: { focused in
                        if reportsDesiredHeight {
                            model.isNotesFieldFocused = focused
                        }
                    },
                    onCopyText: { text in
                        model.onCopyText?(text)
                    },
                    onCancel: { model.cancelComposer() },
                    onSave: { model.submitComposer() },
                    onDelete: model.composer?.editingReminderID.map { id in
                        { model.deleteReminder(id: id) }
                    }
                )
                .transition(sheetTransition)
            case .list:
                listContent
                    .transition(listTransition)
            }
        }
        .tint(Color.wrAccent)
        .animation(modeTransitionAnimation, value: panelMode)
        .frame(width: panelWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .onChange(of: model.composer) { _, newDraft in
            if let newDraft {
                cachedDraft = newDraft
            }
        }
        .onChange(of: panelMode) { _, newMode in
            if newMode != .composer {
                composerHeaderHeight = 0
                composerBodyHeight = 0
                #if SNAPSHOT
                    if reportsDesiredHeight {
                        model.measuredComposerHeight = 0
                    }
                #endif
            }
            if newMode != .settings {
                settingsHeaderHeight = 0
                settingsBodyHeight = 0
                #if SNAPSHOT
                    if reportsDesiredHeight {
                        model.measuredSettingsHeight = 0
                    }
                #endif
            }
            if newMode != .completed {
                completedHeaderHeight = 0
                completedBodyHeight = 0
                #if SNAPSHOT
                    if reportsDesiredHeight {
                        model.measuredCompletedHeight = 0
                    }
                #endif
            }
            if newMode == .list {
                reportDesiredHeight()
            }
        }
        .onChange(of: model.maxPanelHeight) { _, _ in
            reportDesiredHeight()
        }
        .onPreferenceChange(HeaderHeightKey.self) { value in
            if value > 0 {
                #if SNAPSHOT
                    if reportsDesiredHeight {
                        model.measuredHeaderHeight = value
                    }
                #endif
                if abs(headerHeight - value) > 0.1 {
                    headerHeight = value
                    reportDesiredHeight()
                }
            }
        }
        .onPreferenceChange(ListHeightKey.self) { value in
            if value > 0 {
                #if SNAPSHOT
                    if reportsDesiredHeight {
                        model.measuredListHeight = value
                    }
                #endif
                if abs(listHeight - value) > 0.1 {
                    listHeight = value
                    reportDesiredHeight()
                }
            }
        }
        .onPreferenceChange(FooterHeightKey.self) { value in
            if value > 0 {
                #if SNAPSHOT
                    if reportsDesiredHeight {
                        model.measuredFooterHeight = value
                    }
                #endif
                if abs(footerHeight - value) > 0.1 {
                    footerHeight = value
                    reportDesiredHeight()
                }
            }
        }
        .onPreferenceChange(ComposerHeaderHeightKey.self) { value in
            if value > 0 {
                let changed = abs(composerHeaderHeight - value) > 0.1
                composerHeaderHeight = value
                #if SNAPSHOT
                    if reportsDesiredHeight, composerBodyHeight > 0 {
                        model.measuredComposerHeight = composerHeaderHeight + composerBodyHeight
                    }
                #endif
                if changed {
                    reportDesiredHeight()
                }
            }
        }
        .onPreferenceChange(ComposerBodyHeightKey.self) { value in
            if value > 0 {
                let changed = abs(composerBodyHeight - value) > 0.1
                composerBodyHeight = value
                #if SNAPSHOT
                    if reportsDesiredHeight, composerHeaderHeight > 0 {
                        model.measuredComposerHeight = composerHeaderHeight + composerBodyHeight
                    }
                #endif
                if changed {
                    reportDesiredHeight()
                }
            }
        }
        .onPreferenceChange(SettingsHeaderHeightKey.self) { value in
            if value > 0 {
                let changed = abs(settingsHeaderHeight - value) > 0.1
                settingsHeaderHeight = value
                #if SNAPSHOT
                    if reportsDesiredHeight, settingsBodyHeight > 0 {
                        model.measuredSettingsHeight = settingsHeaderHeight + settingsBodyHeight
                    }
                #endif
                if changed {
                    reportDesiredHeight()
                }
            }
        }
        .onPreferenceChange(SettingsBodyHeightKey.self) { value in
            if value > 0 {
                let changed = abs(settingsBodyHeight - value) > 0.1
                settingsBodyHeight = value
                #if SNAPSHOT
                    if reportsDesiredHeight, settingsHeaderHeight > 0 {
                        model.measuredSettingsHeight = settingsHeaderHeight + settingsBodyHeight
                    }
                #endif
                if changed {
                    reportDesiredHeight()
                }
            }
        }
        .onPreferenceChange(CompletedHeaderHeightKey.self) { value in
            if value > 0 {
                let changed = abs(completedHeaderHeight - value) > 0.1
                completedHeaderHeight = value
                #if SNAPSHOT
                    if reportsDesiredHeight, completedBodyHeight > 0 {
                        model.measuredCompletedHeight = completedHeaderHeight + completedBodyHeight
                    }
                #endif
                if changed {
                    reportDesiredHeight()
                }
            }
        }
        .onPreferenceChange(CompletedBodyHeightKey.self) { value in
            if value > 0 {
                let changed = abs(completedBodyHeight - value) > 0.1
                completedBodyHeight = value
                #if SNAPSHOT
                    if reportsDesiredHeight, completedHeaderHeight > 0 {
                        model.measuredCompletedHeight = completedHeaderHeight + completedBodyHeight
                    }
                #endif
                if changed {
                    reportDesiredHeight()
                }
            }
        }
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private var store = ReminderStore()
    private let model = RemindersModel()
    private var statusItem: NSStatusItem!
    private var panel: ReminderPanel?
    private var hostingView: NSHostingView<PanelRootView>?
    private var isPanelOpen = false
    private var isRevealingPanel = false
    private var isPresentingModalDialog = false
    private var pendingHeightResize = false
    private var resizeAnimationGeneration = 0
    private var lastDesiredHeight: CGFloat = 260
    private var networkSatisfied = true
    #if !SNAPSHOT
        private var globalClickMonitor: Any?
        private var fileWatcher: ReminderFileWatcher?
        private var pathMonitor: NWPathMonitor?
        private let pathMonitorQueue = DispatchQueue(label: "\(bundleID).network-monitor", qos: .utility)
        private var uploadFollowUpTimer: Timer?
        private var uploadFollowUpDeadline: Date?
        private var panelCloudRefreshTimer: Timer?
    #endif

    private var loginAgent: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(bundleID).plist")
    }

    private var isOpenAtLogin: Bool {
        #if SNAPSHOT
            return false
        #else
            return FileManager.default.fileExists(atPath: loginAgent.path)
        #endif
    }

    func applicationDidFinishLaunching(_: Notification) {
        #if SNAPSHOT
            setvbuf(stdout, nil, _IOLBF, 0)
        #else
            if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).count > 1 {
                NSApp.terminate(nil)
                return
            }
            applyAppearance(model.appearance)
            let center = UNUserNotificationCenter.current()
            center.delegate = self
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        #endif

        configureModelCallbacks()
        syncModelFolderInfo()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.toolTip = "Work reminders"
            button.target = self
            button.action = #selector(togglePanel)
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }

        #if !SNAPSHOT
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] path in
                let satisfied = (path.status == .satisfied)
                DispatchQueue.main.async {
                    guard let self else { return }
                    if self.networkSatisfied != satisfied {
                        self.networkSatisfied = satisfied
                        self.refreshCloudStatus()
                    }
                }
            }
            monitor.start(queue: pathMonitorQueue)
            pathMonitor = monitor
        #endif

        reload()

        #if SNAPSHOT
            snapshot()
        #else
            restartFileWatcher()

            let timer = Timer(timeInterval: pollEvery, repeats: true) { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    syncLog.debug("periodic poll reload")
                    self.store.requestLatestFromCloud()
                    self.reload()
                }
            }
            timer.tolerance = 5
            RunLoop.main.add(timer, forMode: .common)
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.store.requestLatestFromCloud()
                self.reload()
            }
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] notification in
                guard let self, self.isPanelOpen, !self.isPresentingModalDialog else { return }
                if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                   app.processIdentifier == ProcessInfo.processInfo.processIdentifier {
                    return
                }
                self.closePanel()
            }
        #endif
    }

    #if !SNAPSHOT
        func applicationWillTerminate(_: Notification) {
            fileWatcher?.stop()
            pathMonitor?.cancel()
            pathMonitor = nil
            stopUploadFollowUp()
            stopPanelCloudRefreshTimer()
        }
    #endif

    private func configureModelCallbacks() {
        model.onMarkDone = { [weak self] id in
            self?.markDone(id: id)
        }
        model.onToggleSubtask = { [weak self] reminderID, subtaskID, done in
            self?.toggleSubtask(reminderID: reminderID, subtaskID: subtaskID, done: done)
        }
        model.onCopyText = { [weak self] text in
            self?.copyText(text)
        }
        model.onSaveComposer = { [weak self] draft in
            self?.saveComposer(draft)
        }
        model.onDeleteReminder = { [weak self] id in
            self?.deleteReminder(id: id)
        }
        model.onRestoreCompleted = { [weak self] exactLine in
            self?.restoreCompleted(exactLine: exactLine)
        }
        model.onDeleteCompleted = { [weak self] exactLine in
            self?.deleteCompleted(exactLine: exactLine)
        }
        model.onClearCompleted = { [weak self] in
            self?.clearCompleted()
        }
        model.onToggleOpenAtLogin = { [weak self] in
            self?.toggleOpenAtLogin()
        }
        model.onQuit = { [weak self] in
            self?.quit()
        }
        model.onDesiredHeightChange = { [weak self] height in
            self?.handleDesiredHeightChange(height)
        }
        model.onAppearanceChange = { [weak self] appearance in
            self?.applyAppearance(appearance)
        }
        model.onSendTestAlert = { [weak self] in
            self?.sendTestAlert()
        }
        model.onChooseSyncFolder = { [weak self] in
            self?.chooseSyncFolder()
        }
        model.onShowSyncFolderInFinder = { [weak self] in
            self?.showSyncFolderInFinder()
        }
        model.onUseDefaultSyncFolder = { [weak self] in
            self?.useDefaultSyncFolder()
        }
    }

    private func syncModelFolderInfo() {
        model.remindersDisplayPath = store.displayRemindersPath
        model.syncFolderFullPath = store.resolvedDirectoryPath
        model.syncFolderDisplayPath = store.displayDirectoryPath
        model.syncProvider = store.syncProvider
        #if SNAPSHOT
            model.hasCustomSyncFolder = false
        #else
            let saved = UserDefaults.standard.string(forKey: MacSettingsKeys.syncFolderPath)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            model.hasCustomSyncFolder = !saved.isEmpty
        #endif
    }

    private func restartFileWatcher() {
        #if !SNAPSHOT
            fileWatcher?.stop()
            fileWatcher = nil
            let watcher = ReminderFileWatcher(directoryURL: store.directoryURL) { [weak self] in
                guard let self else { return }
                self.reload()
                syncLog.notice("reloaded from file watcher (\(self.model.reminders.count) reminders)")
            }
            if watcher.start() {
                fileWatcher = watcher
            }
        #endif
    }

    private func persistSyncFolderPreference(targetURL: URL, saveAsCustom: Bool) {
        if saveAsCustom {
            let resolvedPath = targetURL.resolvingSymlinksInPath().path
            UserDefaults.standard.set(resolvedPath, forKey: MacSettingsKeys.syncFolderPath)
        } else {
            UserDefaults.standard.removeObject(forKey: MacSettingsKeys.syncFolderPath)
        }
    }

    private func applySwitchedStore(_ newStore: ReminderStore, notice: SyncFolderNotice?) {
        #if !SNAPSHOT
            stopUploadFollowUp()
        #endif
        store = newStore
        model.syncFolderNotice = notice
        syncModelFolderInfo()
        restartFileWatcher()
        #if !SNAPSHOT
            store.requestLatestFromCloud()
        #endif
        reload()
    }

    private func runModalFromPanel(_ body: () -> Void) {
        isPresentingModalDialog = true
        let shouldRestorePanel = isPanelOpen
        if shouldRestorePanel {
            panel?.orderOut(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        body()
        isPresentingModalDialog = false
        if shouldRestorePanel, isPanelOpen {
            panel?.makeKeyAndOrderFront(nil)
        }
    }

    private func chooseSyncFolder() {
        #if !SNAPSHOT
            runModalFromPanel {
                let openPanel = NSOpenPanel()
                openPanel.canChooseFiles = false
                openPanel.canChooseDirectories = true
                openPanel.allowsMultipleSelection = false
                openPanel.canCreateDirectories = true
                openPanel.prompt = "Use This Folder"
                openPanel.message = "Choose a folder to store your reminders."
                let cloudStorage = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/CloudStorage", isDirectory: true)
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: cloudStorage.path, isDirectory: &isDir), isDir.boolValue {
                    openPanel.directoryURL = cloudStorage
                } else {
                    openPanel.directoryURL = store.directoryURL.resolvingSymlinksInPath()
                }
                guard openPanel.runModal() == .OK, let targetURL = openPanel.url else {
                    return
                }
                switchSyncFolder(to: targetURL, saveAsCustom: true)
            }
        #endif
    }

    private func showSyncFolderInFinder() {
        #if !SNAPSHOT
            let resolvedDir = store.directoryURL.resolvingSymlinksInPath()
            let resolvedReminders = resolvedDir.appendingPathComponent("reminders.tsv")
            if FileManager.default.fileExists(atPath: resolvedReminders.path) {
                NSWorkspace.shared.activateFileViewerSelecting([resolvedReminders])
            } else {
                NSWorkspace.shared.open(resolvedDir)
            }
        #endif
    }

    private func useDefaultSyncFolder() {
        #if !SNAPSHOT
            runModalFromPanel {
                let defaultURL = SyncFolderResolver.defaultDirectoryURL()
                switchSyncFolder(to: defaultURL, saveAsCustom: false)
            }
        #endif
    }

    private func switchSyncFolder(to targetURL: URL, saveAsCustom: Bool) {
        let plan = SyncFolderSwitcher.planSwitch(from: store, to: targetURL)
        switch plan {
        case .sameFolder:
            persistSyncFolderPreference(targetURL: targetURL, saveAsCustom: saveAsCustom)
            applySwitchedStore(ReminderStore(directoryURL: targetURL), notice: nil)

        case .unwritable(let message):
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Can't Use This Folder"
            alert.informativeText = message
            alert.addButton(withTitle: "OK")
            alert.runModal()
            model.syncFolderNotice = SyncFolderNotice(text: message, isError: true)

        case .useExistingTarget(let count):
            persistSyncFolderPreference(targetURL: targetURL, saveAsCustom: saveAsCustom)
            let msg = SyncFolderSwitcher.usingExistingMessage(count: count)
            applySwitchedStore(
                ReminderStore(directoryURL: targetURL),
                notice: SyncFolderNotice(text: msg, isError: false)
            )

        case .askCopyCurrent(let currentCount):
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "Copy your reminders to the new folder?"
            let noun = currentCount == 1 ? "1 reminder" : "\(currentCount) reminders"
            alert.informativeText = "Your current folder has \(noun). Your old folder will not be changed or deleted."
            alert.addButton(withTitle: "Copy")
            alert.addButton(withTitle: "Start Empty")
            alert.addButton(withTitle: "Cancel")
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                switch SyncFolderSwitcher.copyData(from: store, to: targetURL) {
                case .success:
                    persistSyncFolderPreference(targetURL: targetURL, saveAsCustom: saveAsCustom)
                    applySwitchedStore(ReminderStore(directoryURL: targetURL), notice: nil)
                case .failure(.targetNotEmpty):
                    let infoAlert = NSAlert()
                    infoAlert.alertStyle = .informational
                    infoAlert.messageText = "Folder Already Has Reminders"
                    infoAlert.informativeText = SyncFolderSwitchError.targetNotEmpty.localizedDescription
                    infoAlert.addButton(withTitle: "OK")
                    infoAlert.runModal()
                    let count = SyncFolderSwitcher.existingReminderCount(in: targetURL)
                    persistSyncFolderPreference(targetURL: targetURL, saveAsCustom: saveAsCustom)
                    let msg = SyncFolderSwitcher.usingExistingMessage(count: count)
                    applySwitchedStore(
                        ReminderStore(directoryURL: targetURL),
                        notice: SyncFolderNotice(text: msg, isError: false)
                    )
                case .failure(let error):
                    let errAlert = NSAlert()
                    errAlert.alertStyle = .warning
                    errAlert.messageText = "Could Not Copy Reminders"
                    errAlert.informativeText = error.localizedDescription
                    errAlert.addButton(withTitle: "OK")
                    errAlert.runModal()
                    model.syncFolderNotice = SyncFolderNotice(text: error.localizedDescription, isError: true)
                }
            case .alertSecondButtonReturn:
                persistSyncFolderPreference(targetURL: targetURL, saveAsCustom: saveAsCustom)
                applySwitchedStore(ReminderStore(directoryURL: targetURL), notice: nil)
            default:
                break
            }

        case .switchDirectly:
            persistSyncFolderPreference(targetURL: targetURL, saveAsCustom: saveAsCustom)
            applySwitchedStore(ReminderStore(directoryURL: targetURL), notice: nil)
        }
    }

    private func applyAppearance(_ appearance: AppAppearance) {
        #if !SNAPSHOT
            switch appearance {
            case .system:
                NSApp.appearance = nil
            case .light:
                NSApp.appearance = NSAppearance(named: .aqua)
            case .dark:
                NSApp.appearance = NSAppearance(named: .darkAqua)
            }
        #endif
    }

    // Show banners even while the app's panel is open.
    func userNotificationCenter(
        _: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        if notification.request.content.sound != nil {
            completionHandler([.banner, .sound])
        } else {
            completionHandler([.banner])
        }
    }

    // MARK: Loading & Notifications

    private func reload() {
        let now = Date()
        let nowRaw = Format.rawMinute(now)
        var (loaded, notified) = store.load()
        let loadedCompleted = store.loadCompleted()

        var dueCount = 0
        for reminder in loaded where reminder.isDue(at: now, nowRaw: nowRaw) {
            dueCount += 1
            if !NotifiedEntries.matches(id: reminder.id, dueRaw: reminder.dueRaw, in: notified) {
                notified.insert(NotifiedEntries.key(id: reminder.id, dueRaw: reminder.dueRaw))
                notify(reminder)
                store.appendNotified(id: reminder.id, dueRaw: reminder.dueRaw)
            }
        }

        let validIDs = Set(loaded.map(\.id))
        let validCompletedLines = Set(loadedCompleted.map(\.line))
        model.reminders = loaded
        model.completed = loadedCompleted
        model.now = now
        model.expandedIDs = model.expandedIDs.intersection(validIDs)
        model.expandedCompletedLines = model.expandedCompletedLines.intersection(validCompletedLines)
        model.openAtLogin = isOpenAtLogin

        updateStatusButton(dueCount: dueCount)
        refreshCloudStatus(now: now)
    }

    private func refreshCloudStatus(now: Date = Date()) {
        #if SNAPSHOT
            if let simulated = Self.simulatedCloudStatus() {
                let lastChange = store.cloudStatus(networkSatisfied: true).lastChange ?? now
                model.updateCloudStatus(status: simulated, lastChange: lastChange, checkedAt: now)
                updateStatusButtonTooltip()
                return
            }
        #endif
        let result = store.cloudStatus(networkSatisfied: networkSatisfied)
        model.updateCloudStatus(status: result.status, lastChange: result.lastChange, checkedAt: now)
        updateStatusButtonTooltip()
    }

    private func updateStatusButtonTooltip() {
        let tip = "Work reminders — \(model.cloudStatus.shortLabel(for: model.syncProvider))"
        if statusItem?.button?.toolTip != tip {
            statusItem?.button?.toolTip = tip
        }
    }

    #if !SNAPSHOT
        private func startUploadFollowUp() {
            stopUploadFollowUp()
            if model.cloudStatus == .local {
                return
            }
            uploadFollowUpDeadline = Date().addingTimeInterval(60)
            let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.refreshCloudStatus()
                let expired = self.uploadFollowUpDeadline.map { Date() >= $0 } ?? true
                if self.model.cloudStatus != .uploading || expired {
                    self.stopUploadFollowUp()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            uploadFollowUpTimer = timer
        }

        private func stopUploadFollowUp() {
            uploadFollowUpTimer?.invalidate()
            uploadFollowUpTimer = nil
            uploadFollowUpDeadline = nil
        }

        private func startPanelCloudRefreshTimer() {
            stopPanelCloudRefreshTimer()
            let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
                guard let self, self.isPanelOpen else {
                    self?.stopPanelCloudRefreshTimer()
                    return
                }
                self.refreshCloudStatus()
            }
            timer.tolerance = 1
            RunLoop.main.add(timer, forMode: .common)
            panelCloudRefreshTimer = timer
        }

        private func stopPanelCloudRefreshTimer() {
            panelCloudRefreshTimer?.invalidate()
            panelCloudRefreshTimer = nil
        }
    #endif

    private func notify(_ reminder: Reminder) {
        postNotification(
            identifier: "work-reminder-\(reminder.id)-\(UUID().uuidString)",
            title: "Work reminder",
            body: reminder.title
        )
    }

    private func sendTestAlert() {
        postNotification(
            identifier: "work-reminder-test-\(UUID().uuidString)",
            title: "Work reminder",
            body: "Test alert from Work Reminders"
        )
    }

    private func postNotification(identifier: String, title: String, body: String) {
        let decision = MacAlertSoundPolicy.resolve(
            selectedSound: model.alertSound,
            soundInFocus: model.soundInFocus
        )
        #if SNAPSHOT
            print("would notify: \(body) (sound=\(decision.notificationSoundName ?? "none"), direct=\(decision.playDirectly ?? "none"))")
        #else
            if let directSound = decision.playDirectly {
                MacAlertSounds.playDirectly(soundName: directSound)
            }
            let center = UNUserNotificationCenter.current()
            center.getNotificationSettings { settings in
                let sendViaUN = {
                    let content = UNMutableNotificationContent()
                    content.title = title
                    content.body = body
                    if let soundName = decision.notificationSoundName {
                        content.sound = UNNotificationSound(named: UNNotificationSoundName(soundName))
                    } else {
                        content.sound = nil
                    }
                    let request = UNNotificationRequest(
                        identifier: identifier,
                        content: content,
                        trigger: nil
                    )
                    center.add(request) { error in
                        if error != nil {
                            Self.notifyViaAppleScript(
                                title: title,
                                body: body,
                                sound: decision.notificationSoundName
                            )
                        }
                    }
                }
                switch settings.authorizationStatus {
                case .authorized, .provisional:
                    sendViaUN()
                case .notDetermined:
                    center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                        if granted {
                            sendViaUN()
                        } else {
                            Self.notifyViaAppleScript(
                                title: title,
                                body: body,
                                sound: decision.notificationSoundName
                            )
                        }
                    }
                default:
                    Self.notifyViaAppleScript(
                        title: title,
                        body: body,
                        sound: decision.notificationSoundName
                    )
                }
            }
        #endif
    }

    #if !SNAPSHOT
        private static func notifyViaAppleScript(title: String, body: String, sound: String?) {
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                if let sound, !sound.isEmpty {
                    process.arguments = [
                        "-e", "on run argv",
                        "-e", "display notification (item 2 of argv) with title (item 1 of argv) sound name (item 3 of argv)",
                        "-e", "end run",
                        "--", title, body, sound,
                    ]
                } else {
                    process.arguments = [
                        "-e", "on run argv",
                        "-e", "display notification (item 2 of argv) with title (item 1 of argv)",
                        "-e", "end run",
                        "--", title, body,
                    ]
                }
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try? process.run()
                process.waitUntilExit()
            }
        }
    #endif

    // MARK: Menu Bar Button

    private func updateStatusButton(dueCount: Int) {
        guard let button = statusItem?.button else { return }
        if dueCount > 0 {
            let image = tintedSymbol("bell.badge.fill", colors: [.wrOverdueNS])
            button.image = image
            button.imagePosition = .imageLeading
            let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
            button.attributedTitle = NSAttributedString(
                string: "\(dueCount)",
                attributes: [.font: font, .foregroundColor: NSColor.wrOverdueNS]
            )
        } else {
            let image = NSImage(systemSymbolName: "bell", accessibilityDescription: "Work reminders")
            image?.isTemplate = true
            button.image = image
            button.imagePosition = .imageOnly
            button.title = ""
        }
    }

    private func tintedSymbol(_ name: String, colors: [NSColor]) -> NSImage? {
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        let config = NSImage.SymbolConfiguration(paletteColors: colors)
        let colored = base.withSymbolConfiguration(config) ?? base
        colored.isTemplate = false
        return colored
    }

    // MARK: Panel Lifecycle

    private func ensurePanel() -> ReminderPanel {
        if let existing = panel {
            return existing
        }

        let initialRect = NSRect(x: 0, y: 0, width: panelWidth, height: lastDesiredHeight)
        let newPanel = ReminderPanel(contentRect: initialRect)
        newPanel.onEscape = { [weak self] in
            guard let self else { return }
            if self.model.isShowingSettings {
                self.model.closeSettings()
            } else if self.model.isShowingCompleted {
                self.model.closeCompleted()
            } else if self.model.isComposing {
                self.model.cancelComposer()
            } else {
                self.closePanel()
            }
        }
        newPanel.onQuitShortcut = { [weak self] in self?.quit() }
        newPanel.onNewShortcut = { [weak self] in self?.model.openNewComposer() }
        newPanel.onSettingsShortcut = { [weak self] in self?.model.openSettings() }
        newPanel.onSaveShortcut = { [weak self] in self?.model.submitComposer() }
        newPanel.onMarkdownShortcut = { [weak self] action in self?.model.requestMarkdownFormat(action) }
        newPanel.canHandleMarkdownShortcut = { [weak self] in
            guard let self else { return false }
            return self.model.isNotesFieldFocused && !self.model.composerNotesPreview
        }
        newPanel.isComposing = { [weak self] in self?.model.isComposing ?? false }
        newPanel.isShowingSettings = { [weak self] in self?.model.isShowingSettings ?? false }
        newPanel.isShowingCompleted = { [weak self] in self?.model.isShowingCompleted ?? false }

        let host = NSHostingView(rootView: PanelRootView(model: model))
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = true
        host.frame = NSRect(origin: .zero, size: initialRect.size)
        host.autoresizingMask = [.width, .height]

        let container = PanelHostContainerView(frame: NSRect(origin: .zero, size: initialRect.size))
        container.autoresizingMask = [.width, .height]
        container.addSubview(host)

        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: NSRect(origin: .zero, size: initialRect.size))
            glass.style = .regular
            glass.cornerRadius = panelCornerRadius
            glass.autoresizingMask = [.width, .height]
            glass.contentView = container
            newPanel.contentView = glass
        } else {
            let effect = NSVisualEffectView(frame: NSRect(origin: .zero, size: initialRect.size))
            effect.material = .popover
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = panelCornerRadius
            effect.layer?.cornerCurve = .continuous
            effect.layer?.masksToBounds = true
            effect.autoresizingMask = [.width, .height]
            effect.addSubview(container)
            newPanel.contentView = effect
        }

        panel = newPanel
        hostingView = host
        return newPanel
    }

    private func statusButtonScreenFrame() -> (buttonRect: NSRect, windowFrame: NSRect, screen: NSScreen)? {
        guard let button = statusItem?.button, let buttonWindow = button.window else { return nil }
        let buttonRectInWindow = button.convert(button.bounds, to: nil)
        let buttonScreenRect = buttonWindow.convertToScreen(buttonRectInWindow)
        guard let screen = buttonWindow.screen ?? NSScreen.main ?? NSScreen.screens.first else { return nil }
        return (buttonScreenRect, buttonWindow.frame, screen)
    }

    private func panelAnchor() -> (x: CGFloat, topY: CGFloat, maxHeight: CGFloat)? {
        guard let info = statusButtonScreenFrame() else { return nil }
        let visible = info.screen.visibleFrame
        let maxHeight = floor(visible.height * 0.70)
        let topY = (info.windowFrame.minY > 0 ? info.windowFrame.minY : visible.maxY) - panelTopGap
        var x = info.buttonRect.minX > 0 ? info.buttonRect.minX : (visible.maxX - panelWidth - panelScreenMargin)
        let minX = visible.minX + panelScreenMargin
        let maxX = visible.maxX - panelWidth - panelScreenMargin
        if maxX >= minX {
            x = min(max(x, minX), maxX)
        } else {
            x = minX
        }
        return (round(x), topY, maxHeight)
    }

    private func updatePanelAnchor(_ panel: ReminderPanel) {
        guard let anchor = panelAnchor() else { return }
        model.maxPanelHeight = anchor.maxHeight
        panel.maxPanelHeight = anchor.maxHeight
        panel.anchorTopY = anchor.topY
        panel.anchorX = anchor.x
    }

    private func computePanelFrame(height: CGFloat) -> NSRect {
        guard let anchor = panelAnchor() else {
            return NSRect(x: 100, y: 100, width: panelWidth, height: round(height))
        }
        let clampedHeight = round(max(120, min(anchor.maxHeight, height)))
        return NSRect(x: anchor.x, y: anchor.topY - clampedHeight, width: panelWidth, height: clampedHeight)
    }

    @objc private func togglePanel() {
        if isPanelOpen {
            closePanel()
        } else {
            openPanel()
        }
    }

    private func openPanel() {
        #if !SNAPSHOT
            store.requestLatestFromCloud()
        #endif
        reload()

        let panel = ensurePanel()
        updatePanelAnchor(panel)

        isPanelOpen = true
        isRevealingPanel = true
        pendingHeightResize = false
        resizeAnimationGeneration += 1

        panel.alphaValue = 0
        panel.setFrame(computePanelFrame(height: lastDesiredHeight), display: true)
        panel.makeKeyAndOrderFront(nil)
        panel.syncContentViewFrame()
        hostingView?.layoutSubtreeIfNeeded()

        setStatusButtonHighlighted(true)
        #if !SNAPSHOT
            installGlobalClickMonitor()
            startPanelCloudRefreshTimer()
        #endif

        // Allow SwiftUI one layout pass to report the exact content height before fading in.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isPanelOpen, let panel = self.panel else { return }
            self.updatePanelAnchor(panel)
            self.hostingView?.layoutSubtreeIfNeeded()
            panel.setFrame(self.computePanelFrame(height: self.lastDesiredHeight), display: true)
            panel.syncContentViewFrame()
            self.hostingView?.layoutSubtreeIfNeeded()
            panel.invalidateShadow()
            self.isRevealingPanel = false
            let postRevealTarget = self.computePanelFrame(height: self.lastDesiredHeight)
            if abs(panel.frame.height - postRevealTarget.height) > 0.5
                || abs(panel.frame.maxY - postRevealTarget.maxY) > 0.5
                || abs(panel.frame.origin.x - postRevealTarget.origin.x) > 0.5 {
                panel.setFrame(postRevealTarget, display: true)
                panel.syncContentViewFrame()
                panel.invalidateShadow()
            }
            self.setStatusButtonHighlighted(true)

            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = panelFadeDuration
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        }
    }

    private func closePanel(immediate: Bool = false) {
        guard isPanelOpen else { return }
        isPanelOpen = false
        isRevealingPanel = false
        pendingHeightResize = false
        resizeAnimationGeneration += 1
        #if !SNAPSHOT
            stopPanelCloudRefreshTimer()
            removeGlobalClickMonitor()
        #endif
        setStatusButtonHighlighted(false)

        guard let panel else { return }
        if immediate {
            panel.alphaValue = 0
            panel.orderOut(nil)
            return
        }

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = panelFadeDuration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, !self.isPanelOpen else { return }
            panel.orderOut(nil)
        })
    }

    private func setStatusButtonHighlighted(_ highlighted: Bool) {
        statusItem?.button?.highlight(highlighted)
    }

    private func handleDesiredHeightChange(_ height: CGFloat) {
        let clamped = round(max(120, min(model.maxPanelHeight, height)))
        lastDesiredHeight = clamped

        // While closed or revealing, defer the actual window resize: openPanel()'s
        // reveal pass applies the final frame cleanly outside makeKeyAndOrderFront.
        guard isPanelOpen, !isRevealingPanel else { return }
        guard !pendingHeightResize else { return }
        pendingHeightResize = true

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingHeightResize = false
            guard self.isPanelOpen, !self.isRevealingPanel, let panel = self.panel else { return }
            self.updatePanelAnchor(panel)
            let target = self.computePanelFrame(height: self.lastDesiredHeight)
            guard abs(panel.frame.height - target.height) > 0.5
                || abs(panel.frame.maxY - target.maxY) > 0.5
                || abs(panel.frame.origin.x - target.origin.x) > 0.5 else {
                panel.syncContentViewFrame()
                return
            }

            self.resizeAnimationGeneration += 1
            let generation = self.resizeAnimationGeneration
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                (panel as NSWindow).animator().setFrame(target, display: true)
            }, completionHandler: { [weak self] in
                guard let self, let panel = self.panel else { return }
                guard self.resizeAnimationGeneration == generation else { return }
                panel.syncContentViewFrame()
                panel.invalidateShadow()
                if self.isPanelOpen, !self.isRevealingPanel, !self.pendingHeightResize {
                    let latestTarget = self.computePanelFrame(height: self.lastDesiredHeight)
                    if abs(panel.frame.height - latestTarget.height) > 0.5
                        || abs(panel.frame.maxY - latestTarget.maxY) > 0.5
                        || abs(panel.frame.origin.x - latestTarget.origin.x) > 0.5 {
                        self.handleDesiredHeightChange(self.lastDesiredHeight)
                    }
                }
            })
        }
    }

    #if !SNAPSHOT
        private func installGlobalClickMonitor() {
            removeGlobalClickMonitor()
            globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] _ in
                guard let self, self.isPanelOpen, !self.isPresentingModalDialog else { return }
                let location = NSEvent.mouseLocation
                if let panel = self.panel, panel.frame.contains(location) {
                    return
                }
                if NSApp.windows.contains(where: { $0.isVisible && $0.frame.contains(location) }) {
                    return
                }
                if let info = self.statusButtonScreenFrame(), info.buttonRect.contains(location) {
                    return
                }
                self.closePanel()
            }
        }

        private func removeGlobalClickMonitor() {
            if let monitor = globalClickMonitor {
                NSEvent.removeMonitor(monitor)
                globalClickMonitor = nil
            }
        }
    #endif

    // MARK: Actions

    private func markDone(id: String) {
        let now = Date()
        let keep = model.keepCompleted
        if let existing = model.reminders.first(where: { $0.id == id }),
           let rule = existing.repeatRule,
           let currentDue = existing.dueDate {
            let nextDue = rule.nextDue(after: currentDue, now: now)
            let resetSubtasks = existing.subtasks.map { Subtask(id: $0.id, title: $0.title, done: false) }
            var nextMeta = existing.meta
            nextMeta.repeatRule = rule
            nextMeta.subtasks = resetSubtasks
            nextMeta.completedAt = nil
            let optimistic = Reminder(
                id: existing.id,
                dueRaw: Format.rawMinute(nextDue),
                dueDate: nextDue,
                title: existing.title,
                details: existing.details,
                notes: existing.notes,
                meta: nextMeta,
                extraColumns: existing.extraColumns
            )
            withAnimation(.easeInOut(duration: 0.22)) {
                var updated = model.reminders
                if let index = updated.firstIndex(where: { $0.id == id }) {
                    updated[index] = optimistic
                }
                model.reminders = ReminderStore.sortReminders(updated)
            }
            let succeeded: Bool
            if keep {
                succeeded = store.completeKeeping(id: id, now: now) != nil
            } else {
                succeeded = store.mutate(id: id) { line in
                    line.advancedForCompletion(now: now)?.line
                } != nil
            }
            reload()
            if succeeded {
                model.flashHighlight(id: id)
                #if !SNAPSHOT
                    startUploadFollowUp()
                #endif
            }
            return
        }

        withAnimation(.easeInOut(duration: 0.22)) {
            model.reminders.removeAll { $0.id == id }
            model.expandedIDs.remove(id)
        }
        let ok: Bool
        if keep {
            ok = store.completeKeeping(id: id, now: now) != nil
        } else {
            ok = store.markDone(id: id)
        }
        reload()
        #if !SNAPSHOT
            if ok { startUploadFollowUp() }
        #endif
    }

    private func restoreCompleted(exactLine: String) {
        withAnimation(.easeInOut(duration: 0.22)) {
            model.completed.removeAll { $0.line == exactLine }
            model.expandedCompletedLines.remove(exactLine)
        }
        let restoredID = store.restoreCompleted(exactLine: exactLine)
        reload()
        #if !SNAPSHOT
            if restoredID != nil { startUploadFollowUp() }
        #endif
    }

    private func deleteCompleted(exactLine: String) {
        withAnimation(.easeInOut(duration: 0.22)) {
            model.completed.removeAll { $0.line == exactLine }
            model.expandedCompletedLines.remove(exactLine)
        }
        let ok = store.deleteCompleted(exactLine: exactLine)
        reload()
        #if !SNAPSHOT
            if ok { startUploadFollowUp() }
        #endif
    }

    private func clearCompleted() {
        withAnimation(.easeInOut(duration: 0.22)) {
            model.completed = []
            model.expandedCompletedLines.removeAll()
        }
        let ok = store.clearCompleted()
        reload()
        #if !SNAPSHOT
            if ok { startUploadFollowUp() }
        #endif
    }

    private func toggleSubtask(reminderID: String, subtaskID: String, done: Bool) {
        withAnimation(.easeInOut(duration: 0.14)) {
            if let rIndex = model.reminders.firstIndex(where: { $0.id == reminderID }),
               let sIndex = model.reminders[rIndex].subtasks.firstIndex(where: { $0.id == subtaskID }) {
                let existing = model.reminders[rIndex]
                var updatedSubtasks = existing.subtasks
                updatedSubtasks[sIndex].done = done
                var updatedMeta = existing.meta
                updatedMeta.subtasks = updatedSubtasks
                model.reminders[rIndex] = Reminder(
                    id: existing.id,
                    dueRaw: existing.dueRaw,
                    dueDate: existing.dueDate,
                    title: existing.title,
                    details: existing.details,
                    notes: existing.notes,
                    meta: updatedMeta,
                    extraColumns: existing.extraColumns
                )
            }
        }
        let mutated = store.mutate(id: reminderID) { line in
            line.settingSubtask(id: subtaskID, done: done)
        }
        reload()
        #if !SNAPSHOT
            if mutated != nil { startUploadFollowUp() }
        #endif
    }

    private func deleteReminder(id: String) {
        model.reminders.removeAll { $0.id == id }
        model.expandedIDs.remove(id)
        let ok = store.delete(id: id)
        reload()
        #if !SNAPSHOT
            if ok { startUploadFollowUp() }
        #endif
    }

    private func saveComposer(_ draft: ComposerDraft) {
        let cleanTitle = ReminderLine.sanitizeField(draft.title)
        guard !cleanTitle.isEmpty else { return }

        let id: String
        if let existingID = draft.editingReminderID {
            id = existingID
        } else {
            let existingIDs = Set(model.reminders.map(\.id))
            id = ReminderLine.makeID(title: cleanTitle, existingIDs: existingIDs)
        }

        let line = draft.makeLine(id: id)
        if let optimistic = ReminderStore.parseReminders(from: line + "\n").first {
            var updated = model.reminders
            if let index = updated.firstIndex(where: { $0.id == id }) {
                updated[index] = optimistic
            } else {
                updated.append(optimistic)
            }
            model.reminders = ReminderStore.sortReminders(updated)
        }
        model.composer = nil

        let ok: Bool
        if draft.isEditing {
            ok = store.update(id: id, line: line)
        } else {
            ok = store.add(line: line)
        }
        reload()
        #if !SNAPSHOT
            if ok { startUploadFollowUp() }
        #endif
        model.flashHighlight(id: id)
    }

    private func copyText(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func quit() {
        NSApp.terminate(nil)
    }

    private func toggleOpenAtLogin() {
        #if SNAPSHOT
            return
        #else
            let files = FileManager.default
            do {
                if files.fileExists(atPath: loginAgent.path) {
                    try files.removeItem(at: loginAgent)
                } else {
                    let agent: [String: Any] = [
                        "Label": bundleID,
                        "ProgramArguments": [Bundle.main.executablePath ?? ""],
                        "RunAtLoad": true,
                        "LimitLoadToSessionType": "Aqua",
                        "ProcessType": "Interactive",
                    ]
                    try files.createDirectory(at: loginAgent.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try PropertyListSerialization.data(fromPropertyList: agent, format: .xml, options: 0)
                        .write(to: loginAgent, options: .atomic)
                }
            } catch {
                let alert = NSAlert()
                alert.messageText = "Could not change Open at Login"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
            model.openAtLogin = isOpenAtLogin
        #endif
    }

    #if SNAPSHOT
        // Test build only: exercises panel open/close/reload/expand/collapse/done
        // scenarios, verifies panel top-edge and height invariants at each step,
        // captures light/dark collapsed & expanded PNGs, then exits.
        private var snapshotTaken = false
        private var snapshotFailures = 0

        private static func simulatedCloudStateName() -> String? {
            guard let raw = ProcessInfo.processInfo.environment["WR_SIMULATE_CLOUD"], !raw.isEmpty else {
                return nil
            }
            return raw
        }

        private static func simulatedCloudStatus(
            for rawValue: String? = simulatedCloudStateName()
        ) -> CloudSyncStatus? {
            guard let rawValue, !rawValue.isEmpty else { return nil }
            switch rawValue {
            case "synced":
                return .synced
            case "uploading":
                return .uploading
            case "downloading":
                return .downloading
            case "uploadFailed", "uploadfailed", "upload-failed":
                return .uploadFailed("Network connection lost")
            case "downloadFailed", "downloadfailed", "download-failed":
                return .downloadFailed("Server unavailable")
            case "conflict":
                return .conflict
            case "offline":
                return .offline
            case "local":
                return .local
            default:
                return nil
            }
        }

        private func printCloudTooltips(now: Date, lastChange: Date?) {
            let activeStateName = Self.simulatedCloudStateName() ?? "real"
            let activeProvider = model.syncProvider
            let activeLines = model.cloudStatus.tooltipLines(
                lastChange: model.cloudLastChange,
                checkedAt: model.cloudCheckedAt,
                now: model.now,
                localPath: model.remindersDisplayPath,
                provider: activeProvider
            )
            let expectedMenuTip = "Work reminders — \(model.cloudStatus.shortLabel(for: activeProvider))"
            let actualMenuTip = statusItem.button?.toolTip ?? ""
            let menuTipOK = (actualMenuTip == expectedMenuTip)
            print("=== CLOUD STATUS (\(activeStateName)) ===")
            print("  symbol:       \(model.cloudStatus.symbolName(for: activeProvider))")
            print("  menuTooltip:  \(actualMenuTip)")
            print("  tooltipLines: \(activeLines.joined(separator: " | "))")
            print("  [\(menuTipOK ? "PASS" : "FAIL")] cloud-menubar-tooltip: actual=\"\(actualMenuTip)\" expected=\"\(expectedMenuTip)\"")
            if !menuTipOK {
                snapshotFailures += 1
            }

            let allStates: [(String, CloudSyncStatus)] = [
                ("synced", .synced),
                ("uploading", .uploading),
                ("downloading", .downloading),
                ("uploadFailed", .uploadFailed("Network connection lost")),
                ("downloadFailed", .downloadFailed("Server unavailable")),
                ("conflict", .conflict),
                ("offline", .offline),
                ("local", .local),
            ]
            print("=== ALL CLOUD STATE TOOLTIPS ===")
            for (name, state) in allStates {
                let lines = state.tooltipLines(
                    lastChange: lastChange,
                    checkedAt: now,
                    now: now,
                    localPath: model.remindersDisplayPath,
                    provider: activeProvider
                )
                print("  [\(name)] symbol=\(state.symbolName(for: activeProvider)) menu=\"Work reminders — \(state.shortLabel(for: activeProvider))\"")
                for line in lines {
                    print("    \(line)")
                }
            }
            fflush(stdout)
        }

        private func checkInvariants(step: String, expectScrollAtTop: Bool = false) {
            let panelFrame = panel?.frame ?? .zero
            let contentFrame = panel?.contentView?.frame ?? .zero
            let hostFrame = hostingView?.frame ?? .zero
            let hostInWindow: NSRect = {
                guard let host = hostingView else { return .zero }
                return host.convert(host.bounds, to: nil)
            }()
            let info = statusButtonScreenFrame()
            let statusWindowFrame = info?.windowFrame ?? .zero
            let visibleMaxY = info?.screen.visibleFrame.maxY ?? 0
            let expectedTopY = (statusWindowFrame.minY > 0 ? statusWindowFrame.minY : visibleMaxY) - panelTopGap

            let isShowingSettings = model.isShowingSettings
            let isShowingCompleted = model.isShowingCompleted
            let isComposing = model.isComposing
            let measuredH = model.measuredHeaderHeight
            let measuredL = model.measuredListHeight
            let measuredF = model.measuredFooterHeight
            let measuredC = model.measuredComposerHeight
            let measuredS = model.measuredSettingsHeight
            let measuredCompleted = model.measuredCompletedHeight
            let rawSum = isShowingSettings
                ? measuredS
                : (isShowingCompleted ? measuredCompleted : (isComposing ? measuredC : (measuredH + measuredL + measuredF)))
            let expectedHeight = max(120, min(model.maxPanelHeight, ceil(rawSum)))

            let contentScreenTopY = panelFrame.minY + contentFrame.maxY
            let hostScreenTopY = panelFrame.minY + hostInWindow.maxY
            let topOK = abs(panelFrame.maxY - expectedTopY) <= 0.5
                && abs(contentScreenTopY - expectedTopY) <= 0.5
                && abs(hostScreenTopY - expectedTopY) <= 0.5
                && (statusWindowFrame.minY <= 0 || panelFrame.maxY <= statusWindowFrame.minY - panelTopGap + 0.5)

            let measuredOK = isShowingSettings
                ? (measuredS > 0)
                : (isShowingCompleted ? (measuredCompleted > 0) : (isComposing ? (measuredC > 0) : (measuredH > 0 && measuredL > 0 && measuredF > 0)))
            let heightOK = measuredOK
                && abs(panelFrame.height - expectedHeight) <= 1.0
                && abs(contentFrame.height - panelFrame.height) <= 0.5
                && abs(hostFrame.height - panelFrame.height) <= 0.5

            print("=== STEP: \(step) ===")
            print("  panel.frame:             \(panelFrame) (maxY=\(panelFrame.maxY))")
            print("  panel.contentView.frame: \(contentFrame) (screenMaxY=\(contentScreenTopY))")
            print("  hostingView.frame:       \(hostFrame) (screenMaxY=\(hostScreenTopY))")
            print("  statusWindow.frame:      \(statusWindowFrame)")
            print("  expectedTopY:            \(expectedTopY)")
            if isShowingSettings {
                print("  measured heights:        settings=\(String(format: "%.1f", measuredS)) expected=\(String(format: "%.1f", expectedHeight)) max=\(String(format: "%.1f", model.maxPanelHeight))")
            } else if isShowingCompleted {
                print("  measured heights:        completed=\(String(format: "%.1f", measuredCompleted)) expected=\(String(format: "%.1f", expectedHeight)) max=\(String(format: "%.1f", model.maxPanelHeight))")
            } else if isComposing {
                print("  measured heights:        composer=\(String(format: "%.1f", measuredC)) expected=\(String(format: "%.1f", expectedHeight)) max=\(String(format: "%.1f", model.maxPanelHeight))")
            } else {
                print("  measured heights:        header=\(String(format: "%.1f", measuredH)) list=\(String(format: "%.1f", measuredL)) footer=\(String(format: "%.1f", measuredF)) sum=\(String(format: "%.1f", rawSum)) expected=\(String(format: "%.1f", expectedHeight)) max=\(String(format: "%.1f", model.maxPanelHeight))")
            }
            print("  [\(topOK ? "PASS" : "FAIL")] invariant-top: panel.maxY=\(panelFrame.maxY) contentTopY=\(contentScreenTopY) hostTopY=\(hostScreenTopY) expectedTopY=\(expectedTopY)")
            print("  [\(heightOK ? "PASS" : "FAIL")] invariant-height: panel.h=\(panelFrame.height) content.h=\(contentFrame.height) host.h=\(hostFrame.height) expected=\(expectedHeight)")
            let openOK = isPanelOpen && (panel?.isVisible == true)
            if !openOK {
                print("  [FAIL] invariant-open: isPanelOpen=\(isPanelOpen) isVisible=\(panel?.isVisible ?? false)")
            }
            if !topOK || !heightOK || !openOK {
                snapshotFailures += 1
            }
            if expectScrollAtTop, let host = hostingView,
               let scrollView = Self.findSubviews(of: NSScrollView.self, in: host).first {
                let offsetY = scrollView.contentView.bounds.origin.y
                let scrollOK = abs(offsetY) <= 1.0
                print("  [\(scrollOK ? "PASS" : "FAIL")] invariant-scroll-top: clipView.bounds.origin.y=\(String(format: "%.1f", offsetY))")
                if !scrollOK {
                    snapshotFailures += 1
                }
            }
            fflush(stdout)
        }

        private func writeSnapshotReminders(_ content: String) {
            try? content.write(to: store.remindersURL, atomically: true, encoding: .utf8)
        }

        private func snapshot() {
            guard !snapshotTaken else { return }
            snapshotTaken = true
            // The scenarios rewrite reminders.tsv; never let them run against the real
            // (iCloud) data folder.
            let testDir = ProcessInfo.processInfo.environment["WORK_REMINDERS_DIR"] ?? ""
            let realDir = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".config/work-reminders").resolvingSymlinksInPath().path
            if testDir.isEmpty || URL(fileURLWithPath: testDir).resolvingSymlinksInPath().path == realDir {
                print("SNAPSHOT refused: set WORK_REMINDERS_DIR to a temporary test folder")
                exit(2)
            }
            let dir = ProcessInfo.processInfo.environment["SNAPSHOT_DIR"] ?? "/tmp"
            let light = NSAppearance(named: .aqua)
            let dark = NSAppearance(named: .darkAqua)
            NSApp.appearance = light

            let originalTSV = (try? String(contentsOf: store.remindersURL, encoding: .utf8)) ?? ""
            let now = Date()
            let cal = Calendar.current
            let dayPlus2 = Format.isoDay(cal.date(byAdding: .day, value: 2, to: now) ?? now)
            let dayPlus3 = Format.isoDay(cal.date(byAdding: .day, value: 3, to: now) ?? now)
            let dayPlus4 = Format.isoDay(cal.date(byAdding: .day, value: 4, to: now) ?? now)

            let extra1 = "snap-extra-1\t\(dayPlus2) 11:00\tReview Q4 capacity plan\tCheck cluster utilization ;; `check-capacity --q4`"
            let extra2 = "snap-extra-2\t\(dayPlus3) 14:30\tSync with design team"
            let extra3 = "snap-extra-3\t\(dayPlus4) 09:00\tSend weekly status update\tInclude launch metrics"

            let originalLines = originalTSV.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            let withTwoAppended = (originalLines + [extra1, extra2]).joined(separator: "\n") + "\n"
            let removedOneAddedOne = (Array(originalLines.dropFirst()) + [extra1, extra2, extra3]).joined(separator: "\n") + "\n"

            // Step 1: Open panel via status button
            Self.after(0.5) {
                self.statusItem.button?.performClick(nil)

                Self.after(0.8) {
                    let buttonFrame = self.statusButtonScreenFrame()?.buttonRect ?? .zero
                    let isKey = self.panel?.isKeyWindow ?? false
                    print("statusButton screen frame: \(buttonFrame)")
                    print("panel.isKeyWindow: \(isKey)")
                    self.checkInvariants(step: "1-initial-open")

                    // Step 2: Close panel
                    self.closePanel()

                    Self.after(0.4) {
                        // Step 3: Append two reminders while closed and reload()
                        self.writeSnapshotReminders(withTwoAppended)
                        self.reload()

                        Self.after(0.4) {
                            // Step 4: Reopen panel
                            self.statusItem.button?.performClick(nil)

                            Self.after(0.8) {
                                self.checkInvariants(step: "2-reopen-after-closed-append-2")

                                // Step 5: While open, remove one and add one, then reload()
                                self.writeSnapshotReminders(removedOneAddedOne)
                                self.reload()

                                Self.after(0.7) {
                                    self.checkInvariants(step: "3-open-remove-1-add-1")

                                    // Step 6: Expand a card with details
                                    let expID = self.model.firstExpandableID
                                    if let expID {
                                        withAnimation(.easeInOut(duration: 0.25)) {
                                            self.model.toggleExpanded(expID)
                                        }
                                    }

                                    Self.after(0.7) {
                                        self.checkInvariants(step: "4-expand-card")

                                        // Step 7: Collapse the card
                                        if let expID {
                                            withAnimation(.easeInOut(duration: 0.25)) {
                                                self.model.toggleExpanded(expID)
                                            }
                                        }

                                        Self.after(0.7) {
                                            self.checkInvariants(step: "5-collapse-card")

                                            // Step 8: Mark one done
                                            if let firstID = self.model.reminders.first?.id {
                                                withAnimation(.easeInOut(duration: 0.22)) {
                                                    self.model.reminders.removeAll { $0.id == firstID }
                                                    self.model.expandedIDs.remove(firstID)
                                                }
                                                self.store.markDone(id: firstID)
                                                self.reload()
                                            }

                                            Self.after(0.7) {
                                                self.checkInvariants(step: "6-mark-one-done")

                                                // Step 9: Overflow (many items) then shrink back to original 4
                                                var manyLines = originalLines
                                                for i in 1...12 {
                                                    let d = Format.isoDay(cal.date(byAdding: .day, value: i + 1, to: now) ?? now)
                                                    manyLines.append("overflow-\(i)\t\(d) 10:00\tOverflow reminder item number \(i)")
                                                }
                                                self.writeSnapshotReminders(manyLines.joined(separator: "\n") + "\n")
                                                self.reload()

                                                Self.after(0.7) {
                                                    self.checkInvariants(step: "7-overflow-capped")

                                                    // Scroll the overflowed list down before shrinking back
                                                    if let host = self.hostingView,
                                                       let scrollView = Self.findSubviews(of: NSScrollView.self, in: host).first {
                                                        scrollView.contentView.scroll(to: NSPoint(x: 0, y: 200))
                                                        scrollView.reflectScrolledClipView(scrollView.contentView)
                                                        print("  scrolled overflow list to y=\(String(format: "%.1f", scrollView.contentView.bounds.origin.y))")
                                                    }

                                                    // Restore original 4 reminders while open
                                                    self.writeSnapshotReminders(originalTSV)
                                                    self.reload()

                                                    Self.after(0.7) {
                                                        self.checkInvariants(step: "8-shrink-back-to-original", expectScrollAtTop: true)

                                                        // Verify anchor clamps external upward resize attempts
                                                        if let panel = self.panel {
                                                            let saved = panel.frame
                                                            panel.setContentSize(NSSize(width: panelWidth, height: 950))
                                                            let afterContentSize = panel.frame
                                                            panel.setFrame(NSRect(x: saved.origin.x, y: saved.origin.y, width: panelWidth, height: 800), display: true)
                                                            let afterUpwardFrame = panel.frame
                                                            let info = self.statusButtonScreenFrame()
                                                            let expectedTopY = ((info?.windowFrame.minY ?? 0) > 0 ? info!.windowFrame.minY : (info?.screen.visibleFrame.maxY ?? 0)) - panelTopGap
                                                            let clampOK = abs(afterContentSize.maxY - expectedTopY) <= 0.5
                                                                && abs(afterContentSize.height - self.model.maxPanelHeight) <= 0.5
                                                                && abs(afterUpwardFrame.maxY - expectedTopY) <= 0.5
                                                                && abs(afterUpwardFrame.height - self.model.maxPanelHeight) <= 0.5
                                                            print("=== STEP: 8b-anchor-clamp-external-resize ===")
                                                            print("  after setContentSize(950): \(afterContentSize) (maxY=\(afterContentSize.maxY))")
                                                            print("  after upward setFrame(800): \(afterUpwardFrame) (maxY=\(afterUpwardFrame.maxY))")
                                                            print("  [\(clampOK ? "PASS" : "FAIL")] invariant-anchor-clamp: maxY=\(afterUpwardFrame.maxY) expectedTopY=\(expectedTopY) clampedH=\(afterUpwardFrame.height) maxH=\(self.model.maxPanelHeight)")
                                                            if !clampOK {
                                                                self.snapshotFailures += 1
                                                            }
                                                            panel.setFrame(saved, display: true)
                                                        }

                                                        // Close and reopen on original 4 reminders, then capture PNGs
                                                        self.closePanel()
                                                        Self.after(0.4) {
                                                            self.statusItem.button?.performClick(nil)
                                                            Self.after(0.8) {
                                                                self.checkInvariants(step: "9-reopen-original-light")
                                                                self.panel?.appearance = light
                                                                self.capturePanel(to: "\(dir)/panel-light.png", isDark: false)

                                                                let headerCropHeight = ceil(max(self.model.measuredHeaderHeight, 46)) + 12
                                                                self.printCloudTooltips(now: self.model.now, lastChange: self.model.cloudLastChange)
                                                                if let simName = Self.simulatedCloudStateName(), Self.simulatedCloudStatus(for: simName) != nil {
                                                                    self.capturePanel(
                                                                        to: "\(dir)/header-cloud-\(simName)-light.png",
                                                                        isDark: false,
                                                                        cropTopHeight: headerCropHeight
                                                                    )
                                                                } else {
                                                                    let savedStatus = self.model.cloudStatus
                                                                    for (name, status) in [
                                                                        ("synced", CloudSyncStatus.synced),
                                                                        ("uploading", CloudSyncStatus.uploading),
                                                                        ("uploadFailed", CloudSyncStatus.uploadFailed("Network connection lost")),
                                                                        ("offline", CloudSyncStatus.offline),
                                                                    ] {
                                                                        self.model.cloudStatus = status
                                                                        self.capturePanel(
                                                                            to: "\(dir)/header-cloud-\(name)-light.png",
                                                                            isDark: false,
                                                                            cropTopHeight: headerCropHeight
                                                                        )
                                                                    }
                                                                    self.model.cloudStatus = savedStatus
                                                                }

                                                                let expandableID = self.model.firstExpandableID
                                                                if let expandableID {
                                                                    withAnimation(.easeInOut(duration: 0.25)) {
                                                                        _ = self.model.expandedIDs.insert(expandableID)
                                                                    }
                                                                } else {
                                                                    print("no reminder with details to expand (light)")
                                                                }

                                                                Self.after(0.7) {
                                                                    self.checkInvariants(step: "10-expanded-light")
                                                                    self.capturePanel(to: "\(dir)/panel-expanded-light.png", isDark: false)

                                                                    self.model.expandedIDs.removeAll()
                                                                    NSApp.appearance = dark
                                                                    self.panel?.appearance = dark

                                                                    Self.after(0.7) {
                                                                        self.checkInvariants(step: "11-collapsed-dark")
                                                                        self.capturePanel(to: "\(dir)/panel-dark.png", isDark: true)

                                                                        let darkHeaderCropHeight = ceil(max(self.model.measuredHeaderHeight, 46)) + 12
                                                                        if let simName = Self.simulatedCloudStateName() {
                                                                            if simName == "synced" {
                                                                                self.capturePanel(
                                                                                    to: "\(dir)/header-cloud-synced-dark.png",
                                                                                    isDark: true,
                                                                                    cropTopHeight: darkHeaderCropHeight
                                                                                )
                                                                            }
                                                                        } else {
                                                                            let savedStatus = self.model.cloudStatus
                                                                            self.model.cloudStatus = .synced
                                                                            self.capturePanel(
                                                                                to: "\(dir)/header-cloud-synced-dark.png",
                                                                                isDark: true,
                                                                                cropTopHeight: darkHeaderCropHeight
                                                                            )
                                                                            self.model.cloudStatus = savedStatus
                                                                        }

                                                                        if let expandableID {
                                                                            withAnimation(.easeInOut(duration: 0.25)) {
                                                                                _ = self.model.expandedIDs.insert(expandableID)
                                                                            }
                                                                        } else {
                                                                            print("no reminder with details to expand (dark)")
                                                                        }

                                                                        Self.after(0.7) {
                                                                            self.checkInvariants(step: "12-expanded-dark")
                                                                            self.capturePanel(to: "\(dir)/panel-expanded-dark.png", isDark: true)

                                                                            // Hover simulation on list card (light)
                                                                            self.model.expandedIDs.removeAll()
                                                                            NSApp.appearance = light
                                                                            self.panel?.appearance = light
                                                                            self.model.simulatedHoverID = self.model.reminders.first?.id

                                                                            Self.after(0.6) {
                                                                                self.checkInvariants(step: "13-list-hover-edit-light")
                                                                                self.capturePanel(to: "\(dir)/list-hover-edit-light.png", isDark: false)
                                                                                self.model.simulatedHoverID = nil

                                                                                // Force a live cloud status change and checkedAt minute change while open,
                                                                                // then expand a card and open the composer to assert height invariants hold.
                                                                                let altStatus: CloudSyncStatus = (self.model.cloudStatus == .synced) ? .uploading : .synced
                                                                                let nextMinute = self.model.cloudCheckedAt.addingTimeInterval(60)
                                                                                let nextLastChange = (self.model.cloudLastChange ?? self.model.now).addingTimeInterval(60)
                                                                                self.model.updateCloudStatus(
                                                                                    status: altStatus,
                                                                                    lastChange: nextLastChange,
                                                                                    checkedAt: nextMinute
                                                                                )
                                                                                self.updateStatusButtonTooltip()
                                                                                if let expandableID {
                                                                                    withAnimation(.easeInOut(duration: 0.25)) {
                                                                                        _ = self.model.expandedIDs.insert(expandableID)
                                                                                    }
                                                                                }

                                                                                Self.after(0.7) {
                                                                                    self.checkInvariants(step: "13b-cloud-change-expand")

                                                                                    let secondMinute = self.model.cloudCheckedAt.addingTimeInterval(60)
                                                                                    self.model.updateCloudStatus(
                                                                                        status: .offline,
                                                                                        lastChange: nextLastChange,
                                                                                        checkedAt: secondMinute
                                                                                    )
                                                                                    self.updateStatusButtonTooltip()
                                                                                    self.model.openNewComposer()

                                                                                    Self.after(0.7) {
                                                                                        self.checkInvariants(step: "13c-cloud-change-composer")

                                                                                        self.model.expandedIDs.removeAll()
                                                                                        self.model.cancelComposer()
                                                                                        self.refreshCloudStatus()

                                                                                        Self.after(0.5) {
                                                                                            // Composer new (light)
                                                                                            self.model.openNewComposer()
                                                                                            Self.after(0.7) {
                                                                                                self.checkInvariants(step: "14-composer-new-light")
                                                                                                self.capturePanel(to: "\(dir)/composer-new-light.png", isDark: false)

                                                                                                // Composer new (dark)
                                                                                                NSApp.appearance = dark
                                                                                                self.panel?.appearance = dark
                                                                                                Self.after(0.6) {
                                                                                                    self.checkInvariants(step: "15-composer-new-dark")
                                                                                                    self.capturePanel(to: "\(dir)/composer-new-dark.png", isDark: true)

                                                                                                    // Composer edit (light): reminder with notes & backtick command, custom date selected
                                                                                                    NSApp.appearance = light
                                                                                                    self.panel?.appearance = light
                                                                                                    self.model.cancelComposer()
                                                                                                    Self.after(0.5) {
                                                                                                        let editTarget = self.model.reminders.first(where: { !$0.codeCommands.isEmpty })
                                                                                                            ?? self.model.reminders.first(where: { !$0.details.isEmpty })
                                                                                                            ?? self.model.reminders.first
                                                                                                        if let editTarget {
                                                                                                            self.model.openEditComposer(for: editTarget)
                                                                                                            self.model.composer?.whenOption = .custom
                                                                                                        }
                                                                                                        Self.after(0.7) {
                                                                                                            self.checkInvariants(step: "16-composer-edit-light")
                                                                                                            self.capturePanel(to: "\(dir)/composer-edit-light.png", isDark: false)

                                                                                                            self.model.cancelComposer()
                                                                                                            Self.after(0.5) {
                                                                                                                self.runV2ShowcaseSnapshots(
                                                                                                                    dir: dir,
                                                                                                                    originalTSV: originalTSV,
                                                                                                                    light: light,
                                                                                                                    dark: dark
                                                                                                                )
                                                                                                            }
                                                                                                        }
                                                                                                    }
                                                                                                }
                                                                                            }
                                                                                        }
                                                                                    }
                                                                                }
                                                                            }
                                                                        }
                                                                    }
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        private func runV2ShowcaseSnapshots(
            dir: String,
            originalTSV: String,
            light: NSAppearance?,
            dark: NSAppearance?
        ) {
            let showcaseID = "standup-notes-a1b2c3"
            let showcaseNotes = [
                "## Release checklist",
                "- Check canary metrics",
                "  - Verify p99 latency",
                "- [x] Run smoke tests",
                "- [ ] Notify #releases",
                "",
                "```bash",
                "kubectl logs -f deploy/api --since=10m",
                "```",
                "",
                "> Rollback if error rate > 2%",
                "",
                "| Env | Owner |",
                "|---|---|",
                "| staging | Sam |",
                "| prod | Lee |",
                "",
                "See [PR #4821](https://github.com/example/repo/pull/4821)",
            ].joined(separator: "\n")
            let showcaseMeta = ReminderMeta(
                repeatRule: RepeatRule(unit: .weekday, every: 1),
                subtasks: [
                    Subtask(id: "s1aaaa", title: "Collect updates", done: true),
                    Subtask(id: "s2bbbb", title: "Verify staging metrics", done: false),
                    Subtask(id: "s3cccc", title: "Post in #team", done: false),
                ]
            )
            let originalLines = ReminderStore.splitLines(originalTSV)
            let dueForShowcase = originalLines.first.map { ReminderStore.secondField(of: $0) } ?? "2026-12-27 09:30"
            let showcaseLine = ReminderLine.make(
                id: showcaseID,
                dueRaw: dueForShowcase,
                title: "Send stand-up notes",
                notes: showcaseNotes,
                meta: showcaseMeta
            )
            let restLines = originalLines.filter { ReminderStore.firstField(of: $0) != showcaseID }
            let showcaseTSV = ([showcaseLine] + restLines).joined(separator: "\n") + "\n"

            writeSnapshotReminders(showcaseTSV)
            reload()
            model.expandedIDs = [showcaseID]
            NSApp.appearance = light
            panel?.appearance = light

            // 1. List with sample reminders & expanded markdown + subtasks card (light + dark)
            Self.after(0.7) {
                self.checkInvariants(step: "16b-list-markdown-light")
                self.capturePanel(to: "\(dir)/list-markdown-light.png", isDark: false)

                NSApp.appearance = dark
                self.panel?.appearance = dark
                Self.after(0.6) {
                    self.checkInvariants(step: "16c-list-markdown-dark")
                    self.capturePanel(to: "\(dir)/list-markdown-dark.png", isDark: true)

                    // 2. Composer editing reminder with repeat "Every weekday" and 3 subtasks (Write + Preview, light + dark)
                    self.model.expandedIDs.removeAll()
                    if let target = self.model.reminders.first(where: { $0.id == showcaseID }) {
                        self.model.openEditComposer(for: target)
                        self.model.composer?.whenOption = .tomorrow
                        self.model.composer?.notes = [
                            "## Stand-up",
                            "- Summarize **blockers** & _wins_",
                            "- [x] Sync metrics · See [PR #4821](https://github.com/example/repo/pull/4821)",
                        ].joined(separator: "\n")
                    }
                    self.model.composerNotesPreview = false
                    NSApp.appearance = light
                    self.panel?.appearance = light

                    Self.after(0.7) {
                        self.checkInvariants(step: "16d-composer-v2-write-light")
                        self.capturePanel(to: "\(dir)/composer-v2-write-light.png", isDark: false)

                        self.model.composerNotesPreview = true
                        Self.after(0.7) {
                            self.checkInvariants(step: "16e-composer-v2-preview-light")
                            self.capturePanel(to: "\(dir)/composer-v2-preview-light.png", isDark: false)

                            self.model.composerNotesPreview = false
                            NSApp.appearance = dark
                            self.panel?.appearance = dark
                            Self.after(0.7) {
                                self.checkInvariants(step: "16f-composer-v2-write-dark")
                                self.capturePanel(to: "\(dir)/composer-v2-write-dark.png", isDark: true)

                                self.model.composerNotesPreview = true
                                Self.after(0.7) {
                                    self.checkInvariants(step: "16g-composer-v2-preview-dark")
                                    self.capturePanel(to: "\(dir)/composer-v2-preview-dark.png", isDark: true)

                                    // 3. Seed 3 completed entries across 2 days (one with subtasks & notes) + keepCompleted ON
                                    let snapCal = Calendar.current
                                    let snapNow = self.model.now
                                    let todayStart = snapCal.startOfDay(for: snapNow)
                                    let yesterdayStart = snapCal.date(byAdding: .day, value: -1, to: todayStart) ?? snapNow
                                    let comp1Time = snapCal.date(bySettingHour: 14, minute: 5, second: 0, of: todayStart) ?? snapNow
                                    let comp1Due = snapCal.date(bySettingHour: 9, minute: 0, second: 0, of: todayStart) ?? snapNow
                                    let comp2Time = snapCal.date(bySettingHour: 10, minute: 20, second: 0, of: todayStart) ?? snapNow
                                    let comp2Due = snapCal.date(bySettingHour: 10, minute: 0, second: 0, of: todayStart) ?? snapNow
                                    let comp3Time = snapCal.date(bySettingHour: 17, minute: 45, second: 0, of: yesterdayStart) ?? snapNow
                                    let comp3Due = snapCal.date(bySettingHour: 16, minute: 0, second: 0, of: yesterdayStart) ?? snapNow

                                    let completedEntry1 = CompletedLog.entry(
                                        for: ReminderTSVLine(
                                            id: "deploy-billing-a1b2c3",
                                            due: Format.rawMinute(comp1Due),
                                            title: "Deploy billing service v2.4",
                                            notesField: NotesCodec.field(fromNotes: "Verified canary error rate < 0.1%\n`kubectl rollout status deploy/billing`"),
                                            meta: ReminderMeta(
                                                repeatRule: nil,
                                                subtasks: [
                                                    Subtask(id: "cs1aaa", title: "Run DB migration", done: true),
                                                    Subtask(id: "cs2bbb", title: "Check canary metrics", done: true),
                                                    Subtask(id: "cs3ccc", title: "Post rollout summary", done: false),
                                                ]
                                            )
                                        ),
                                        completedAt: comp1Time
                                    ).text
                                    let completedEntry2 = CompletedLog.entry(
                                        for: ReminderTSVLine(
                                            id: "review-capacity-d4e5f6",
                                            due: Format.rawMinute(comp2Due),
                                            title: "Review Q4 capacity plan",
                                            notesField: NotesCodec.field(fromNotes: "Cluster headroom looks healthy through Q1.")
                                        ),
                                        completedAt: comp2Time
                                    ).text
                                    let completedEntry3 = CompletedLog.entry(
                                        for: ReminderTSVLine(
                                            id: "design-feedback-g7h8i9",
                                            due: Format.rawMinute(comp3Due),
                                            title: "Send design feedback to Alex"
                                        ),
                                        completedAt: comp3Time
                                    ).text
                                    let completedTSV = [completedEntry3, completedEntry2, completedEntry1].joined(separator: "\n") + "\n"
                                    try? completedTSV.write(to: self.store.completedURL, atomically: true, encoding: .utf8)
                                    self.model.keepCompleted = true
                                    self.reload()

                                    // 4. Settings view with SYNC FOLDER & COMPLETED sections (light + dark)
                                    self.model.openSettings()
                                    NSApp.appearance = light
                                    self.panel?.appearance = light
                                    Self.after(0.7) {
                                        self.checkInvariants(step: "16h-settings-light")
                                        self.capturePanel(to: "\(dir)/settings-light.png", isDark: false)

                                        NSApp.appearance = dark
                                        self.panel?.appearance = dark
                                        Self.after(0.6) {
                                            self.checkInvariants(step: "16i-settings-dark")
                                            self.capturePanel(to: "\(dir)/settings-dark.png", isDark: true)

                                            // 4b. Settings with a custom OneDrive sync folder (light + dark)
                                            let savedProvider = self.model.syncProvider
                                            let savedDisplayPath = self.model.syncFolderDisplayPath
                                            let savedFullPath = self.model.syncFolderFullPath
                                            let savedHasCustom = self.model.hasCustomSyncFolder
                                            self.model.syncProvider = .oneDrive
                                            self.model.syncFolderDisplayPath = "~/Library/CloudStorage/OneDrive-Personal/Work Reminders"
                                            self.model.syncFolderFullPath = "/Users/example/Library/CloudStorage/OneDrive-Personal/Work Reminders"
                                            self.model.hasCustomSyncFolder = true
                                            NSApp.appearance = light
                                            self.panel?.appearance = light
                                            Self.after(0.6) {
                                                self.checkInvariants(step: "16i2-settings-sync-folder-light")
                                                self.capturePanel(to: "\(dir)/settings-sync-folder-light.png", isDark: false)

                                                NSApp.appearance = dark
                                                self.panel?.appearance = dark
                                                Self.after(0.6) {
                                                    self.checkInvariants(step: "16i3-settings-sync-folder-dark")
                                                    self.capturePanel(to: "\(dir)/settings-sync-folder-dark.png", isDark: true)

                                                    self.model.syncProvider = savedProvider
                                                    self.model.syncFolderDisplayPath = savedDisplayPath
                                                    self.model.syncFolderFullPath = savedFullPath
                                                    self.model.hasCustomSyncFolder = savedHasCustom

                                                    // 5. Completed view (light + dark + expanded with subtasks/notes)
                                                    self.model.openCompleted()
                                                    NSApp.appearance = light
                                                    self.panel?.appearance = light
                                                    Self.after(0.7) {
                                                        self.checkInvariants(step: "16j-completed-light")
                                                        self.capturePanel(to: "\(dir)/completed-light.png", isDark: false)

                                                        NSApp.appearance = dark
                                                        self.panel?.appearance = dark
                                                        Self.after(0.6) {
                                                            self.checkInvariants(step: "16k-completed-dark")
                                                            self.capturePanel(to: "\(dir)/completed-dark.png", isDark: true)

                                                            NSApp.appearance = light
                                                            self.panel?.appearance = light
                                                            self.model.expandedCompletedLines = [completedEntry1]
                                                            self.model.simulatedCompletedHoverLine = completedEntry2
                                                            Self.after(0.7) {
                                                                self.checkInvariants(step: "16l-completed-expanded-light")
                                                                self.capturePanel(to: "\(dir)/completed-expanded-light.png", isDark: false)

                                                                self.model.expandedCompletedLines.removeAll()
                                                                self.model.simulatedCompletedHoverLine = nil
                                                                self.model.closeCompleted()
                                                                Self.after(0.7) {
                                                                    self.checkInvariants(step: "16m-list-with-completed-footer")
                                                                    self.capturePanel(to: "\(dir)/list-completed-footer-light.png", isDark: false)

                                                                    try? FileManager.default.removeItem(at: self.store.completedURL)
                                                                    self.model.keepCompleted = false
                                                                    self.writeSnapshotReminders(originalTSV)
                                                                    self.reload()
                                                                    NSApp.appearance = light
                                                                    self.panel?.appearance = light
                                                                    Self.after(0.5) {
                                                                        self.runScriptedComposerFlow()
                                                                    }
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        private func runScriptedComposerFlow() {
            let assertCheck: (Bool, String) -> Void = { ok, label in
                print("  [\(ok ? "PASS" : "FAIL")] \(label)")
                if !ok { self.snapshotFailures += 1 }
                fflush(stdout)
            }

            // 1. Open composer, fill title, notes (with backtick command) & preset, then save
            model.openNewComposer()
            model.composer?.title = "Verify macOS inline composer"
            model.composer?.notes = "Check staging logs\n`tail -f /tmp/work-reminders.log`"
            model.composer?.whenOption = .tomorrow

            Self.after(0.6) {
                self.checkInvariants(step: "17-scripted-composer-new")
                let expectedDueAfterAdd = self.model.composer?.resolvedDueRaw ?? ""
                self.model.submitComposer()

                Self.after(0.6) {
                    self.checkInvariants(step: "18-scripted-after-add")
                    let tsvAfterAdd = (try? String(contentsOf: self.store.remindersURL, encoding: .utf8)) ?? ""
                    let linesAfterAdd = ReminderStore.splitLines(tsvAfterAdd)
                    let addedModelItem = self.model.reminders.first { $0.title == "Verify macOS inline composer" }
                    let addedID = addedModelItem?.id ?? ""
                    let addedLineIndex = linesAfterAdd.firstIndex { ReminderStore.firstField(of: $0) == addedID }
                    let expectedDetails = "Check staging logs ;; `tail -f /tmp/work-reminders.log`"
                    let lineMatches = addedLineIndex.map { linesAfterAdd[$0] == "\(addedID)\t\(expectedDueAfterAdd)\tVerify macOS inline composer\t\(expectedDetails)" } ?? false

                    assertCheck(!self.model.isComposing, "scripted-add: returned to list mode")
                    assertCheck(addedModelItem != nil, "scripted-add: new reminder present in model.reminders")
                    assertCheck(addedLineIndex != nil && lineMatches, "scripted-add: new line present in reminders.tsv")

                    // Seed notified entries (both id\tdue and legacy bare id) for the new reminder
                    self.store.appendNotified(id: addedID, dueRaw: expectedDueAfterAdd)
                    if let existingNotified = try? String(contentsOf: self.store.notifiedURL, encoding: .utf8) {
                        let legacyAppended = existingNotified + "\(addedID)\n"
                        try? legacyAppended.write(to: self.store.notifiedURL, atomically: true, encoding: .utf8)
                    }

                    // 2. Edit its due -> verify in-place replacement & notified entries cleared
                    if let item = addedModelItem {
                        self.model.openEditComposer(for: item)
                        let nextWeekRaw = Format.rawMinute(ReminderPresets.nextWeekDate(from: self.model.now))
                        if nextWeekRaw != expectedDueAfterAdd {
                            self.model.composer?.whenOption = .nextWeek
                        } else {
                            // On Sunday, tomorrow and nextWeek are both Monday 09:00; pick a distinct custom date.
                            self.model.composer?.whenOption = .custom
                            self.model.composer?.customDate = Calendar.current.date(byAdding: .day, value: 4, to: self.model.now) ?? self.model.now
                        }
                    }

                    Self.after(0.6) {
                        self.checkInvariants(step: "19-scripted-composer-edit")
                        let expectedDueAfterEdit = self.model.composer?.resolvedDueRaw ?? ""
                        self.model.submitComposer()

                        Self.after(0.6) {
                            self.checkInvariants(step: "20-scripted-after-edit")
                            let tsvAfterEdit = (try? String(contentsOf: self.store.remindersURL, encoding: .utf8)) ?? ""
                            let linesAfterEdit = ReminderStore.splitLines(tsvAfterEdit)
                            let editedLineIndex = linesAfterEdit.firstIndex { ReminderStore.firstField(of: $0) == addedID }
                            let inPlaceOK = (addedLineIndex != nil && editedLineIndex == addedLineIndex)
                            let dueUpdatedInFile = editedLineIndex.map { ReminderStore.secondField(of: linesAfterEdit[$0]) == expectedDueAfterEdit } ?? false
                            let dueUpdatedInModel = self.model.reminders.first(where: { $0.id == addedID })?.dueRaw == expectedDueAfterEdit

                            let notifiedAfterEdit = (try? String(contentsOf: self.store.notifiedURL, encoding: .utf8)) ?? ""
                            let remainingNotified = ReminderStore.splitLines(notifiedAfterEdit).filter { NotifiedEntries.belongsTo(id: addedID, line: $0) }

                            assertCheck(!self.model.isComposing, "scripted-edit: returned to list mode")
                            assertCheck(inPlaceOK && dueUpdatedInFile && dueUpdatedInModel, "scripted-edit: line updated in place with new due")
                            assertCheck(remainingNotified.isEmpty, "scripted-edit: notified entries cleared after due change")

                            // 3. Delete it -> verify gone from file & model
                            self.model.deleteReminder(id: addedID)

                            Self.after(0.6) {
                                self.checkInvariants(step: "21-scripted-after-delete")
                                let tsvAfterDelete = (try? String(contentsOf: self.store.remindersURL, encoding: .utf8)) ?? ""
                                let linesAfterDelete = ReminderStore.splitLines(tsvAfterDelete)
                                let goneFromFile = !linesAfterDelete.contains { ReminderStore.firstField(of: $0) == addedID }
                                let goneFromModel = !self.model.reminders.contains { $0.id == addedID }

                                assertCheck(!self.model.isComposing, "scripted-delete: stayed in list mode")
                                assertCheck(goneFromFile && goneFromModel, "scripted-delete: reminder removed from file and model")
                                print("SNAPSHOT SUMMARY: failures=\(self.snapshotFailures)")
                                fflush(stdout)
                                exit(self.snapshotFailures == 0 ? 0 : 1)
                            }
                        }
                    }
                }
            }
        }

        private func capturePanel(to path: String, isDark: Bool, cropTopHeight: CGFloat? = nil) {
            guard let panel else {
                print("capture skipped (no panel): \(path)")
                return
            }
            let size = panel.frame.size
            guard size.width > 0, size.height > 0 else {
                print("capture failed (zero size): \(path)")
                return
            }

            // Render the SwiftUI panel content at the live panel's exact size in an
            // offscreen window without NSGlassEffectView vibrancy masks (which are
            // composited by WindowServer and otherwise drop colors in CPU captures),
            // then composite over an opaque rounded-rect backdrop.
            let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
            let snapWindow = NSWindow(
                contentRect: NSRect(x: -10000, y: -10000, width: size.width, height: size.height),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            snapWindow.appearance = appearance
            snapWindow.isOpaque = false
            snapWindow.backgroundColor = .clear
            snapWindow.ignoresMouseEvents = true

            let snapHost = NSHostingView(rootView: PanelRootView(model: model, reportsDesiredHeight: false))
            snapHost.sizingOptions = []
            snapHost.wantsLayer = true
            snapHost.frame = NSRect(origin: .zero, size: size)
            snapHost.appearance = appearance
            snapWindow.contentView = snapHost
            snapWindow.orderBack(nil)
            snapHost.layoutSubtreeIfNeeded()
            snapHost.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
            CATransaction.flush()

            let scale = max(1, Int(round(panel.backingScaleFactor)))
            let pixelW = Int(round(size.width)) * scale
            let pixelH = Int(round(size.height)) * scale

            guard let outRep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixelW,
                pixelsHigh: pixelH,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else {
                snapWindow.orderOut(nil)
                print("capture failed (output rep): \(path)")
                return
            }
            outRep.size = size

            let bounds = NSRect(origin: .zero, size: size)
            NSGraphicsContext.saveGraphicsState()
            if let ctx = NSGraphicsContext(bitmapImageRep: outRep) {
                NSGraphicsContext.current = ctx
                let cg = ctx.cgContext

                let clipPath = CGPath(
                    roundedRect: bounds,
                    cornerWidth: panelCornerRadius,
                    cornerHeight: panelCornerRadius,
                    transform: nil
                )
                cg.addPath(clipPath)
                cg.clip()

                let bgColor = NSColor.wrHex(isDark ? 0x151928 : 0xF1F3F8)
                cg.setFillColor(bgColor.cgColor)
                cg.fill(bounds)

                if let layer = snapHost.layer {
                    cg.saveGState()
                    if layer.isGeometryFlipped {
                        cg.translateBy(x: 0, y: size.height)
                        cg.scaleBy(x: 1, y: -1)
                    }
                    layer.render(in: cg)
                    cg.restoreGState()
                }

                // Draw native AppKit switch controls that don't populate backing CALayers in layer.render.
                for sw in Self.findSubviews(of: NSSwitch.self, in: snapHost) {
                    guard let swRep = sw.bitmapImageRepForCachingDisplay(in: sw.bounds) else { continue }
                    sw.cacheDisplay(in: sw.bounds, to: swRep)
                    let rectInHost = sw.convert(sw.bounds, to: snapHost)
                    let drawRect: NSRect
                    if snapHost.isFlipped {
                        drawRect = NSRect(
                            x: rectInHost.origin.x,
                            y: size.height - rectInHost.origin.y - rectInHost.height,
                            width: rectInHost.width,
                            height: rectInHost.height
                        )
                    } else {
                        drawRect = rectInHost
                    }
                    swRep.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
                }

                cg.setStrokeColor(NSColor(white: isDark ? 1.0 : 0.0, alpha: isDark ? 0.14 : 0.10).cgColor)
                cg.setLineWidth(1.0)
                let strokeRect = bounds.insetBy(dx: 0.5, dy: 0.5)
                cg.addPath(CGPath(
                    roundedRect: strokeRect,
                    cornerWidth: panelCornerRadius - 0.5,
                    cornerHeight: panelCornerRadius - 0.5,
                    transform: nil
                ))
                cg.strokePath()
            }
            NSGraphicsContext.restoreGraphicsState()
            snapWindow.orderOut(nil)

            let finalRep: NSBitmapImageRep
            let reportW: Int
            let reportH: Int
            if let cropTopHeight, let cgImage = outRep.cgImage {
                let cropPixelH = max(1, min(pixelH, Int(round(cropTopHeight)) * scale))
                if let cropped = cgImage.cropping(to: CGRect(x: 0, y: 0, width: pixelW, height: cropPixelH)) {
                    finalRep = NSBitmapImageRep(cgImage: cropped)
                    reportW = cropped.width
                    reportH = cropped.height
                } else {
                    finalRep = outRep
                    reportW = pixelW
                    reportH = pixelH
                }
            } else {
                finalRep = outRep
                reportW = pixelW
                reportH = pixelH
            }

            guard let png = finalRep.representation(using: .png, properties: [:]) else {
                print("capture failed (png): \(path)")
                return
            }
            do {
                try png.write(to: URL(fileURLWithPath: path))
                print("captured \(URL(fileURLWithPath: path).lastPathComponent) \(reportW)x\(reportH)")
            } catch {
                print("capture write failed for \(path): \(error)")
            }
        }

        private static func findSubviews<T: NSView>(of type: T.Type, in view: NSView) -> [T] {
            var found: [T] = []
            if let match = view as? T { found.append(match) }
            for sub in view.subviews {
                found.append(contentsOf: findSubviews(of: type, in: sub))
            }
            return found
        }

        private static func after(_ seconds: TimeInterval, _ work: @escaping () -> Void) {
            RunLoop.main.add(Timer(timeInterval: seconds, repeats: false) { _ in work() }, forMode: .common)
        }
    #endif
}

#if SELFTEST
// MARK: - Self Tests

private struct SelfTestFailure: Error {
    let message: String
}

private func stExpect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() {
        throw SelfTestFailure(message: message)
    }
}

private func stExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ label: String = "") throws {
    if actual != expected {
        let prefix = label.isEmpty ? "" : "\(label): "
        throw SelfTestFailure(message: "\(prefix)expected \(expected), got \(actual)")
    }
}

private func stMakeDate(_ raw: String) throws -> Date {
    guard let date = Format.parseDue(raw) else {
        throw SelfTestFailure(message: "failed to parse fixed date \(raw)")
    }
    return date
}

private func withTempDir(_ body: (URL) throws -> Void) throws {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("work-reminders-selftest-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try body(dir)
}

private func testSanitizeAndMakeParseRoundTrip() throws {
    try stExpectEqual(ReminderLine.sanitizeField("  hello\tworld  "), "hello world", "tabs and trim")
    try stExpectEqual(ReminderLine.sanitizeField("line1\nline2\r\nline3\rline4"), "line1 line2 line3 line4", "newlines")
    try stExpectEqual(ReminderLine.sanitizeField("   \t\r\n  "), "", "whitespace only")

    let date = try stMakeDate("2026-12-30 14:15")
    try stExpectEqual(ReminderLine.dueField(for: date), "2026-12-30 14:15", "dueField dated")
    try stExpectEqual(ReminderLine.dueField(for: nil), "someday", "dueField undated")

    // Title with tab & newline sanitized, empty notes -> 3 fields
    let three = ReminderLine.make(
        id: "review-pr-abc123",
        due: date,
        title: "  Review\tPR\n4821  ",
        notes: "",
        meta: .empty
    )
    try stExpectEqual(three, "review-pr-abc123\t2026-12-30 14:15\tReview PR 4821", "3-field line")

    // Multi-line notes with blank lines and backtick command -> details -> notes round-trip
    let notes = """
    Fixes have run a full week.

      `open ~/projects/report.html`  
    Check\tgateway   errors.
    """
    let four = ReminderLine.make(
        id: "checkout-report-a1b2c3",
        due: date,
        title: "Refresh checkout report",
        notes: notes,
        meta: .empty
    )
    // Spec §1 NotesCodec preserves blank lines, leading indentation, and internal spaces,
    // expands tabs to 4 spaces, and strips only trailing whitespace per line.
    try stExpectEqual(
        four,
        "checkout-report-a1b2c3\t2026-12-30 14:15\tRefresh checkout report\tFixes have run a full week. ;;  ;;   `open ~/projects/report.html` ;; Check    gateway   errors.",
        "4-field line"
    )

    let parsed = ReminderStore.parseReminders(from: four + "\n")
    try stExpectEqual(parsed.count, 1, "parsed count")
    try stExpectEqual(parsed[0].id, "checkout-report-a1b2c3")
    try stExpectEqual(parsed[0].dueRaw, "2026-12-30 14:15")
    try stExpectEqual(parsed[0].dueDate, date)
    try stExpectEqual(parsed[0].title, "Refresh checkout report")
    try stExpectEqual(parsed[0].details, [
        .text("Fixes have run a full week."),
        .text("  `open ~/projects/report.html`"),
        .text("Check    gateway   errors."),
    ], "parsed details")
    try stExpectEqual(parsed[0].codeCommands, ["open ~/projects/report.html"], "codeCommands")

    let roundTrippedNotes = ReminderLine.notesText(from: parsed[0].details)
    try stExpectEqual(
        roundTrippedNotes,
        "Fixes have run a full week.\n  `open ~/projects/report.html`\nCheck    gateway   errors.",
        "notesText round-trip"
    )
    try stExpectEqual(
        ReminderStore.parseDetails(ReminderLine.detailsField(fromNotes: roundTrippedNotes)),
        parsed[0].details,
        "details <-> notes round-trip"
    )

    // Undated (someday) -> displays as "No date", free-text unparsable displays as-is
    let undatedLine = ReminderLine.make(
        id: "clean-up-111222",
        due: nil,
        title: "Clean up plugin",
        notes: "   \n\t\n  ",
        meta: .empty
    )
    try stExpectEqual(undatedLine, "clean-up-111222\tsomeday\tClean up plugin", "someday line")
    let parsedUndated = ReminderStore.parseReminders(from: undatedLine + "\n")
    try stExpectEqual(parsedUndated.count, 1)
    try stExpectEqual(parsedUndated[0].dueRaw, "someday")
    try stExpectEqual(parsedUndated[0].dueDate, nil)
    try stExpectEqual(Format.schedule(for: parsedUndated[0], now: date), "No date", "someday displays No date")

    let rawDueLine = ReminderLine.make(
        id: "roadmap-1",
        dueRaw: "  next   quarter  ",
        title: "Plan Q1",
        notes: "",
        meta: .empty
    )
    try stExpectEqual(rawDueLine, "roadmap-1\tnext quarter\tPlan Q1", "raw due preserved")
    let parsedRaw = ReminderStore.parseReminders(from: rawDueLine + "\n")
    try stExpectEqual(Format.schedule(for: parsedRaw[0], now: date), "next quarter", "unparsable due shown as-is")

    let emptyRawLine = ReminderLine.make(id: "empty-raw", dueRaw: "   ", title: "Fallback", notes: "", meta: .empty)
    try stExpectEqual(emptyRawLine, "empty-raw\tsomeday\tFallback", "empty raw due falls back to someday")
}

private func testMakeIDSluggingCapAndCollision() throws {
    // Basic ASCII slug
    let basic = ReminderLine.makeID(
        title: "  Checkout report: refresh #2!  ",
        existingIDs: [],
        randomSuffix: { "abc123" }
    )
    try stExpectEqual(basic, "checkout-report-refresh-2-abc123", "basic slug")

    // Non-ASCII title -> fallback "reminder"
    let persian = ReminderLine.makeID(
        title: "یادآوری خرید نان و شیر",
        existingIDs: [],
        randomSuffix: { "xyz789" }
    )
    try stExpectEqual(persian, "reminder-xyz789", "non-ASCII fallback")

    // Punctuation/whitespace only -> fallback "reminder"
    let symbols = ReminderLine.makeID(
        title: " --- !!! ??? ",
        existingIDs: [],
        randomSuffix: { "000111" }
    )
    try stExpectEqual(symbols, "reminder-000111", "symbols fallback")

    // Empty title -> fallback "reminder"
    let empty = ReminderLine.makeID(title: "", existingIDs: [], randomSuffix: { "123456" })
    try stExpectEqual(empty, "reminder-123456", "empty fallback")

    // 32-char cap exact
    let longExact = ReminderLine.makeID(
        title: "abcdefghijklmnopqrstuvwxyz0123456789extra",
        existingIDs: [],
        randomSuffix: { "s12345" }
    )
    try stExpectEqual(longExact, "abcdefghijklmnopqrstuvwxyz012345-s12345", "32-char cap")

    // 32-char cap trimming trailing hyphen
    let longTrailingHyphen = ReminderLine.makeID(
        title: "a234567890123456789012345678901 nextword",
        existingIDs: [],
        randomSuffix: { "q9w8e7" }
    )
    try stExpectEqual(longTrailingHyphen, "a234567890123456789012345678901-q9w8e7", "32-char trailing hyphen trimmed")

    // Collision retry
    let suffixes = ["dup001", "dup002", "ok0003"]
    var nextIndex = 0
    let retried = ReminderLine.makeID(
        title: "Standup",
        existingIDs: ["standup-dup001", "standup-dup002"],
        randomSuffix: {
            let value = suffixes[nextIndex]
            nextIndex += 1
            return value
        }
    )
    try stExpectEqual(retried, "standup-ok0003", "collision retry")
    try stExpectEqual(nextIndex, 3, "suffix retries")

    // Default random suffix: 6 chars in [a-z0-9]
    let generated = ReminderLine.makeID(title: "Test", existingIDs: [])
    try stExpect(generated.hasPrefix("test-"), "default suffix prefix")
    let suffix = String(generated.dropFirst("test-".count))
    try stExpectEqual(suffix.count, 6, "default suffix length")
    let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789")
    try stExpect(suffix.allSatisfy { allowed.contains($0) }, "default suffix charset")
}

private func testStoreAddUpdateDeleteAndReadFailure() throws {
    try withTempDir { dir in
        let store = ReminderStore(directoryURL: dir)
        store.ensureFilesExist()

        let line1 = "id-1\t2026-12-25 09:00\tFirst item"
        let line2 = "id-2\t2026-12-26 10:00\tSecond item\tSome note"
        let line3 = "id-3\tsomeday\tThird item"

        try stExpect(store.add(line: line1), "add line1")
        try stExpect(store.add(line: line2), "add line2")
        try stExpect(store.add(line: line3), "add line3")

        let afterAdds = try String(contentsOf: store.remindersURL, encoding: .utf8)
        try stExpectEqual(afterAdds, [line1, line2, line3].joined(separator: "\n") + "\n", "file after adds")

        // Update middle item -> keeps exact line position
        let line2Edited = "id-2\t2026-12-27 11:30\tSecond edited\tUpdated ;; `run-cmd`"
        try stExpect(store.update(id: "id-2", line: line2Edited), "update id-2")
        let afterUpdate = try String(contentsOf: store.remindersURL, encoding: .utf8)
        try stExpectEqual(afterUpdate, [line1, line2Edited, line3].joined(separator: "\n") + "\n", "update keeps position")

        // Update missing id -> appends at end
        let line4 = "id-4\t2026-12-28 09:00\tRe-added item"
        try stExpect(store.update(id: "id-4", line: line4), "update missing id appends")
        let afterAppend = try String(contentsOf: store.remindersURL, encoding: .utf8)
        try stExpectEqual(afterAppend, [line1, line2Edited, line3, line4].joined(separator: "\n") + "\n", "missing id appended")

        // Delete middle item
        try stExpect(store.delete(id: "id-2"), "delete id-2")
        let afterDelete = try String(contentsOf: store.remindersURL, encoding: .utf8)
        try stExpectEqual(afterDelete, [line1, line3, line4].joined(separator: "\n") + "\n", "file after delete")

        // Never write when the read fails (invalid UTF-8 bytes in reminders.tsv)
        let badBytes = Data([0xFF, 0xFE, 0x80, 0x81])
        try badBytes.write(to: store.remindersURL)

        try stExpect(!store.add(line: "id-5\tsomeday\tShould fail"), "add fails on unreadable UTF-8")
        try stExpect(!store.update(id: "id-1", line: line1), "update fails on unreadable UTF-8")
        try stExpect(!store.delete(id: "id-1"), "delete fails on unreadable UTF-8")

        let preservedBytes = try Data(contentsOf: store.remindersURL)
        try stExpectEqual(preservedBytes, badBytes, "original bytes untouched after read failure")
    }
}

private func testNotifiedMatchingAndClearing() throws {
    // Pure matching checks
    let entries: Set<String> = [
        "legacy-id",
        "dated-id\t2026-12-25 09:00",
    ]
    try stExpect(NotifiedEntries.matches(id: "legacy-id", dueRaw: "2026-12-25 09:00", in: entries), "legacy bare id matches")
    try stExpect(NotifiedEntries.matches(id: "legacy-id", dueRaw: "2027-01-01 12:00", in: entries), "legacy bare id matches any due")
    try stExpect(NotifiedEntries.matches(id: "dated-id", dueRaw: "2026-12-25 09:00", in: entries), "id+due exact match")
    try stExpect(!NotifiedEntries.matches(id: "dated-id", dueRaw: "2026-12-26 09:00", in: entries), "id+due mismatch on rescheduled due")
    try stExpect(!NotifiedEntries.matches(id: "other-id", dueRaw: "2026-12-25 09:00", in: entries), "unknown id does not match")

    // File-level clearing behavior
    try withTempDir { dir in
        let store = ReminderStore(directoryURL: dir)
        store.ensureFilesExist()

        let lineA = "item-a\t2026-12-24 09:00\tAlpha"
        let lineB = "item-b\t2026-12-24 10:00\tBeta"
        let lineC = "item-c\t2026-12-24 11:00\tGamma"
        try stExpect(store.add(line: lineA), "add A")
        try stExpect(store.add(line: lineB), "add B")
        try stExpect(store.add(line: lineC), "add C")

        // Seed both legacy bare id and new id\tdue entries
        let initialNotified = [
            "item-a",
            "item-a\t2026-12-24 09:00",
            "item-b",
            "item-b\t2026-12-24 10:00",
            "item-c\t2026-12-24 11:00",
        ].joined(separator: "\n") + "\n"
        try initialNotified.write(to: store.notifiedURL, atomically: true, encoding: .utf8)

        // Edit item-a WITHOUT changing due -> notified entries preserved
        try stExpect(store.update(id: "item-a", line: "item-a\t2026-12-24 09:00\tAlpha renamed"), "update A same due")
        let notifiedAfterSameDue = store.load().notified
        try stExpect(NotifiedEntries.matches(id: "item-a", dueRaw: "2026-12-24 09:00", in: notifiedAfterSameDue), "same-due edit keeps notified")

        // Edit item-a WITH changed due -> removes every notified line for item-a, keeps item-b & item-c
        try stExpect(store.update(id: "item-a", line: "item-a\t2026-12-25 09:00\tAlpha rescheduled"), "update A new due")
        let notifiedAfterReschedule = store.load().notified
        try stExpect(!NotifiedEntries.matches(id: "item-a", dueRaw: "2026-12-25 09:00", in: notifiedAfterReschedule), "rescheduled A no longer notified")
        try stExpect(!notifiedAfterReschedule.contains("item-a"), "legacy bare item-a cleared")
        try stExpect(!notifiedAfterReschedule.contains("item-a\t2026-12-24 09:00"), "old id+due item-a cleared")
        try stExpect(NotifiedEntries.matches(id: "item-b", dueRaw: "2026-12-24 10:00", in: notifiedAfterReschedule), "item-b untouched")
        try stExpect(NotifiedEntries.matches(id: "item-c", dueRaw: "2026-12-24 11:00", in: notifiedAfterReschedule), "item-c untouched")

        // markDone item-b removes both legacy bare id and id\tdue forms, leaves item-c
        try stExpect(store.markDone(id: "item-b"), "markDone B")
        let notifiedAfterDone = store.load().notified
        try stExpect(!notifiedAfterDone.contains("item-b"), "markDone clears legacy bare id")
        try stExpect(!notifiedAfterDone.contains("item-b\t2026-12-24 10:00"), "markDone clears id+due")
        try stExpect(notifiedAfterDone.contains("item-c\t2026-12-24 11:00"), "item-c still notified")

        // appendNotified writes id\tdueRaw format
        store.appendNotified(id: "item-a", dueRaw: "2026-12-25 09:00")
        let notifiedAfterAppend = store.load().notified
        try stExpect(notifiedAfterAppend.contains("item-a\t2026-12-25 09:00"), "appendNotified writes id\\tdueRaw")
    }
}

private func testPresetDates() throws {
    // Fixed now: Thu Dec 24, 2026 10:00
    let thu1000 = try stMakeDate("2026-12-24 10:00")
    try stExpectEqual(
        ReminderPresets.laterTodayDate(from: thu1000).map(Format.rawMinute),
        "2026-12-24 11:00",
        "laterToday 10:00 -> 11:00"
    )
    try stExpectEqual(
        Format.rawMinute(ReminderPresets.tomorrowDate(from: thu1000)),
        "2026-12-25 09:00",
        "tomorrow Thu -> Fri 09:00"
    )
    try stExpectEqual(
        Format.rawMinute(ReminderPresets.nextWeekDate(from: thu1000)),
        "2026-12-28 09:00",
        "nextWeek Thu -> Mon Dec 28 09:00"
    )

    // Rounding up to 15 min
    let thu1001 = try stMakeDate("2026-12-24 10:01")
    try stExpectEqual(
        ReminderPresets.laterTodayDate(from: thu1001).map(Format.rawMinute),
        "2026-12-24 11:15",
        "laterToday 10:01 -> 11:15"
    )
    let thu1015 = try stMakeDate("2026-12-24 10:15")
    try stExpectEqual(
        ReminderPresets.laterTodayDate(from: thu1015).map(Format.rawMinute),
        "2026-12-24 11:15",
        "laterToday 10:15 -> 11:15"
    )
    let thu1016 = try stMakeDate("2026-12-24 10:16")
    try stExpectEqual(
        ReminderPresets.laterTodayDate(from: thu1016).map(Format.rawMinute),
        "2026-12-24 11:30",
        "laterToday 10:16 -> 11:30"
    )
    let thu100001 = thu1000.addingTimeInterval(1)
    try stExpectEqual(
        ReminderPresets.laterTodayDate(from: thu100001).map(Format.rawMinute),
        "2026-12-24 11:15",
        "laterToday 10:00:01 -> 11:15"
    )

    // Boundary & unavailable late at night
    let thu2245 = try stMakeDate("2026-12-24 22:45")
    try stExpectEqual(
        ReminderPresets.laterTodayDate(from: thu2245).map(Format.rawMinute),
        "2026-12-24 23:45",
        "laterToday 22:45 -> 23:45"
    )
    let thu2246 = try stMakeDate("2026-12-24 22:46")
    try stExpectEqual(ReminderPresets.laterTodayDate(from: thu2246), nil, "laterToday 22:46 -> nil")

    let thu2330 = try stMakeDate("2026-12-24 23:30")
    try stExpectEqual(ReminderPresets.laterTodayDate(from: thu2330), nil, "laterToday 23:30 -> nil")

    // Next week from Monday (+7) and Sunday (+1) and year boundary
    let monDec28 = try stMakeDate("2026-12-28 08:00")
    try stExpectEqual(
        Format.rawMinute(ReminderPresets.nextWeekDate(from: monDec28)),
        "2027-01-04 09:00",
        "nextWeek Mon -> next Mon (+7)"
    )
    let sunDec27 = try stMakeDate("2026-12-27 18:00")
    try stExpectEqual(
        Format.rawMinute(ReminderPresets.nextWeekDate(from: sunDec27)),
        "2026-12-28 09:00",
        "nextWeek Sun -> Mon (+1)"
    )
    let dec31 = try stMakeDate("2026-12-31 20:00")
    try stExpectEqual(
        Format.rawMinute(ReminderPresets.tomorrowDate(from: dec31)),
        "2027-01-01 09:00",
        "tomorrow across year boundary"
    )
}

private func testComposerDraftPreselection() throws {
    let now = try stMakeDate("2026-12-24 10:00")

    let newDraft = ComposerDraft.new(now: now)
    try stExpectEqual(newDraft.whenOption, .tomorrow, "new draft defaults to tomorrow")
    try stExpectEqual(newDraft.resolvedDueRaw, "2026-12-25 09:00", "new draft dueRaw")

    let undatedReminder = Reminder(id: "u1", dueRaw: "someday", dueDate: nil, title: "Someday", details: [])
    let undatedDraft = ComposerDraft.edit(undatedReminder, now: now)
    try stExpectEqual(undatedDraft.whenOption, .noDate, "edit someday -> noDate")
    try stExpectEqual(undatedDraft.previewText, "No date", "noDate preview")

    let rawReminder = Reminder(id: "r1", dueRaw: "next quarter", dueDate: nil, title: "Roadmap", details: [])
    let rawDraft = ComposerDraft.edit(rawReminder, now: now)
    try stExpectEqual(rawDraft.whenOption, .keepRaw("next quarter"), "edit unparsable -> keepRaw")
    try stExpectEqual(rawDraft.resolvedDueRaw, "next quarter", "keepRaw preserved")

    let customDate = try stMakeDate("2026-12-25 14:30")
    let customReminder = Reminder(id: "c1", dueRaw: "2026-12-25 14:30", dueDate: customDate, title: "Call", details: [.code("echo hi")])
    let customDraft = ComposerDraft.edit(customReminder, now: now)
    try stExpectEqual(customDraft.whenOption, .custom, "edit non-preset date -> custom")
    try stExpectEqual(customDraft.notes, "`echo hi`", "edit notes populated")
}

private func testCloudSyncStatusMapperPriority() throws {
    let uploadErr = NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Disk full"])
    let downloadErr = NSError(domain: "test", code: 2, userInfo: [NSLocalizedDescriptionKey: "Timed out"])
    let blankErr = NSError(domain: "test", code: 3, userInfo: [NSLocalizedDescriptionKey: "   \n  "])

    // One test per individual state
    try stExpectEqual(
        CloudSyncStatus.from(
            isUbiquitous: false, isUploaded: true, isUploading: false, uploadError: nil,
            downloadingStatus: .current, isDownloading: false, downloadError: nil,
            hasConflicts: false, networkSatisfied: true
        ),
        .local,
        "local state"
    )
    try stExpectEqual(
        CloudSyncStatus.from(
            isUbiquitous: true, isUploaded: true, isUploading: false, uploadError: nil,
            downloadingStatus: .current, isDownloading: false, downloadError: nil,
            hasConflicts: true, networkSatisfied: true
        ),
        .conflict,
        "conflict state"
    )
    try stExpectEqual(
        CloudSyncStatus.from(
            isUbiquitous: true, isUploaded: true, isUploading: false, uploadError: uploadErr,
            downloadingStatus: .current, isDownloading: false, downloadError: nil,
            hasConflicts: false, networkSatisfied: true
        ),
        .uploadFailed("Disk full"),
        "uploadFailed state"
    )
    try stExpectEqual(
        CloudSyncStatus.from(
            isUbiquitous: true, isUploaded: true, isUploading: false, uploadError: blankErr,
            downloadingStatus: .current, isDownloading: false, downloadError: nil,
            hasConflicts: false, networkSatisfied: true
        ),
        .uploadFailed("Unknown error"),
        "blank error message fallback"
    )
    try stExpectEqual(
        CloudSyncStatus.from(
            isUbiquitous: true, isUploaded: true, isUploading: false, uploadError: nil,
            downloadingStatus: .current, isDownloading: false, downloadError: downloadErr,
            hasConflicts: false, networkSatisfied: true
        ),
        .downloadFailed("Timed out"),
        "downloadFailed state"
    )
    try stExpectEqual(
        CloudSyncStatus.from(
            isUbiquitous: true, isUploaded: true, isUploading: false, uploadError: nil,
            downloadingStatus: .current, isDownloading: false, downloadError: nil,
            hasConflicts: false, networkSatisfied: false
        ),
        .offline,
        "offline state"
    )
    try stExpectEqual(
        CloudSyncStatus.from(
            isUbiquitous: true, isUploaded: false, isUploading: false, uploadError: nil,
            downloadingStatus: .current, isDownloading: false, downloadError: nil,
            hasConflicts: false, networkSatisfied: true
        ),
        .uploading,
        "uploading via !isUploaded"
    )
    try stExpectEqual(
        CloudSyncStatus.from(
            isUbiquitous: true, isUploaded: true, isUploading: true, uploadError: nil,
            downloadingStatus: .current, isDownloading: false, downloadError: nil,
            hasConflicts: false, networkSatisfied: true
        ),
        .uploading,
        "uploading via isUploading"
    )
    try stExpectEqual(
        CloudSyncStatus.from(
            isUbiquitous: true, isUploaded: true, isUploading: false, uploadError: nil,
            downloadingStatus: .notDownloaded, isDownloading: false, downloadError: nil,
            hasConflicts: false, networkSatisfied: true
        ),
        .downloading,
        "downloading via .notDownloaded"
    )
    try stExpectEqual(
        CloudSyncStatus.from(
            isUbiquitous: true, isUploaded: true, isUploading: false, uploadError: nil,
            downloadingStatus: .downloaded, isDownloading: false, downloadError: nil,
            hasConflicts: false, networkSatisfied: true
        ),
        .downloading,
        "downloading via .downloaded (stale)"
    )
    try stExpectEqual(
        CloudSyncStatus.from(
            isUbiquitous: true, isUploaded: true, isUploading: false, uploadError: nil,
            downloadingStatus: .current, isDownloading: true, downloadError: nil,
            hasConflicts: false, networkSatisfied: true
        ),
        .downloading,
        "downloading via isDownloading"
    )
    try stExpectEqual(
        CloudSyncStatus.from(
            isUbiquitous: true, isUploaded: true, isUploading: false, uploadError: nil,
            downloadingStatus: .current, isDownloading: false, downloadError: nil,
            hasConflicts: false, networkSatisfied: true
        ),
        .synced,
        "synced state"
    )
    try stExpectEqual(
        CloudSyncStatus.from(
            isUbiquitous: true, isUploaded: true, isUploading: false, uploadError: nil,
            downloadingStatus: nil, isDownloading: false, downloadError: nil,
            hasConflicts: false, networkSatisfied: true
        ),
        .synced,
        "synced state when downloadingStatus is nil"
    )

    // Priority order combinations:
    // local > conflict > uploadFailed > downloadFailed > offline > uploading > downloading > synced
    try stExpectEqual(
        CloudSyncStatus.from(
            isUbiquitous: false, isUploaded: false, isUploading: true, uploadError: uploadErr,
            downloadingStatus: .notDownloaded, isDownloading: true, downloadError: downloadErr,
            hasConflicts: true, networkSatisfied: false
        ),
        .local,
        "local beats everything"
    )
    try stExpectEqual(
        CloudSyncStatus.from(
            isUbiquitous: true, isUploaded: false, isUploading: true, uploadError: uploadErr,
            downloadingStatus: .notDownloaded, isDownloading: true, downloadError: downloadErr,
            hasConflicts: true, networkSatisfied: false
        ),
        .conflict,
        "conflict beats uploadFailed, downloadFailed, offline, uploading"
    )
    try stExpectEqual(
        CloudSyncStatus.from(
            isUbiquitous: true, isUploaded: false, isUploading: true, uploadError: nil,
            downloadingStatus: .current, isDownloading: false, downloadError: nil,
            hasConflicts: true, networkSatisfied: true
        ),
        .conflict,
        "conflict + uploading -> conflict"
    )
    try stExpectEqual(
        CloudSyncStatus.from(
            isUbiquitous: true, isUploaded: false, isUploading: true, uploadError: uploadErr,
            downloadingStatus: .notDownloaded, isDownloading: true, downloadError: downloadErr,
            hasConflicts: false, networkSatisfied: false
        ),
        .uploadFailed("Disk full"),
        "uploadFailed + offline + downloadFailed -> uploadFailed"
    )
    try stExpectEqual(
        CloudSyncStatus.from(
            isUbiquitous: true, isUploaded: true, isUploading: false, uploadError: nil,
            downloadingStatus: .notDownloaded, isDownloading: true, downloadError: downloadErr,
            hasConflicts: false, networkSatisfied: false
        ),
        .downloadFailed("Timed out"),
        "downloadFailed + offline + downloading -> downloadFailed"
    )
    try stExpectEqual(
        CloudSyncStatus.from(
            isUbiquitous: true, isUploaded: false, isUploading: true, uploadError: nil,
            downloadingStatus: .notDownloaded, isDownloading: true, downloadError: nil,
            hasConflicts: false, networkSatisfied: false
        ),
        .offline,
        "offline + uploading + downloading -> offline"
    )
    try stExpectEqual(
        CloudSyncStatus.from(
            isUbiquitous: true, isUploaded: false, isUploading: false, uploadError: nil,
            downloadingStatus: .notDownloaded, isDownloading: true, downloadError: nil,
            hasConflicts: false, networkSatisfied: true
        ),
        .uploading,
        "uploading + downloading -> uploading"
    )

    // Symbols, pulse, short labels
    try stExpectEqual(CloudSyncStatus.synced.symbolName, "checkmark.icloud")
    try stExpectEqual(CloudSyncStatus.uploading.symbolName, "icloud.and.arrow.up")
    try stExpectEqual(CloudSyncStatus.downloading.symbolName, "icloud.and.arrow.down")
    try stExpectEqual(CloudSyncStatus.uploadFailed("x").symbolName, "exclamationmark.icloud")
    try stExpectEqual(CloudSyncStatus.downloadFailed("x").symbolName, "exclamationmark.icloud")
    try stExpectEqual(CloudSyncStatus.conflict.symbolName, "exclamationmark.icloud")
    try stExpectEqual(CloudSyncStatus.offline.symbolName, "icloud.slash")
    try stExpectEqual(CloudSyncStatus.local.symbolName, "internaldrive")

    try stExpect(CloudSyncStatus.uploading.shouldPulse, "uploading pulses")
    try stExpect(CloudSyncStatus.downloading.shouldPulse, "downloading pulses")
    try stExpect(!CloudSyncStatus.synced.shouldPulse, "synced does not pulse")
    try stExpect(!CloudSyncStatus.offline.shouldPulse, "offline does not pulse")

    try stExpectEqual(CloudSyncStatus.synced.shortLabel, "Synced with iCloud")
    try stExpectEqual(CloudSyncStatus.uploadFailed("x").shortLabel, "iCloud upload failed")
}

private func testCloudSyncTooltipFormatting() throws {
    let now = try stMakeDate("2026-12-25 15:30")
    let checkedAt = try stMakeDate("2026-12-25 15:29")
    let todayChange = try stMakeDate("2026-12-25 14:05")
    let yesterdayChange = try stMakeDate("2026-12-24 21:15")
    let earlierSameYear = try stMakeDate("2026-12-20 09:40")
    let previousYear = try stMakeDate("2025-11-03 08:00")

    try stExpectEqual(
        CloudSyncStatus.synced.tooltipLines(lastChange: todayChange, checkedAt: checkedAt, now: now),
        ["Synced with iCloud", "Last change: Today at 14:05", "Checked: 15:29"],
        "synced today"
    )
    try stExpectEqual(
        CloudSyncStatus.synced.tooltipLines(lastChange: yesterdayChange, checkedAt: checkedAt, now: now),
        ["Synced with iCloud", "Last change: Yesterday at 21:15", "Checked: 15:29"],
        "synced yesterday"
    )
    try stExpectEqual(
        CloudSyncStatus.synced.tooltipLines(lastChange: earlierSameYear, checkedAt: checkedAt, now: now),
        ["Synced with iCloud", "Last change: Sun, Dec 20 at 09:40", "Checked: 15:29"],
        "synced earlier same year"
    )
    try stExpectEqual(
        CloudSyncStatus.synced.tooltipLines(lastChange: previousYear, checkedAt: checkedAt, now: now),
        ["Synced with iCloud", "Last change: Mon, Nov 3, 2025 at 08:00", "Checked: 15:29"],
        "synced previous year"
    )
    try stExpectEqual(
        CloudSyncStatus.synced.tooltipLines(lastChange: nil, checkedAt: checkedAt, now: now),
        ["Synced with iCloud", "Checked: 15:29"],
        "synced without lastChange"
    )
    try stExpectEqual(
        CloudSyncStatus.uploading.tooltipLines(lastChange: todayChange, checkedAt: checkedAt, now: now),
        ["Uploading changes to iCloud…", "Checked: 15:29"],
        "uploading tooltip"
    )
    try stExpectEqual(
        CloudSyncStatus.downloading.tooltipLines(lastChange: todayChange, checkedAt: checkedAt, now: now),
        ["Downloading the latest from iCloud…", "Checked: 15:29"],
        "downloading tooltip"
    )
    try stExpectEqual(
        CloudSyncStatus.uploadFailed("Quota exceeded").tooltipLines(lastChange: todayChange, checkedAt: checkedAt, now: now),
        ["iCloud upload failed: Quota exceeded", "Your changes are saved on this Mac."],
        "uploadFailed tooltip"
    )
    try stExpectEqual(
        CloudSyncStatus.downloadFailed("Server unavailable").tooltipLines(lastChange: todayChange, checkedAt: checkedAt, now: now),
        ["Couldn't download from iCloud: Server unavailable", "Checked: 15:29"],
        "downloadFailed tooltip"
    )
    try stExpectEqual(
        CloudSyncStatus.conflict.tooltipLines(lastChange: todayChange, checkedAt: checkedAt, now: now),
        ["iCloud has conflicting versions of reminders.tsv", "Checked: 15:29"],
        "conflict tooltip"
    )
    try stExpectEqual(
        CloudSyncStatus.offline.tooltipLines(lastChange: todayChange, checkedAt: checkedAt, now: now),
        ["Offline — changes will sync when you're back online", "Last change: Today at 14:05"],
        "offline tooltip with lastChange"
    )
    try stExpectEqual(
        CloudSyncStatus.offline.tooltipLines(lastChange: nil, checkedAt: checkedAt, now: now),
        ["Offline — changes will sync when you're back online"],
        "offline tooltip without lastChange"
    )
    try stExpectEqual(
        CloudSyncStatus.local.tooltipLines(lastChange: todayChange, checkedAt: checkedAt, now: now, localPath: "/tmp/test/reminders.tsv"),
        ["Stored on this Mac", "/tmp/test/reminders.tsv"],
        "local tooltip with path"
    )
    try stExpectEqual(
        CloudSyncStatus.local.tooltipLines(lastChange: todayChange, checkedAt: checkedAt, now: now),
        ["Stored on this Mac"],
        "local tooltip without path"
    )

    // Provider-neutral wording & symbols for OneDrive, Google Drive, Dropbox, and unknown cloud
    try stExpectEqual(CloudSyncStatus.synced.shortLabel(for: .oneDrive), "Synced with OneDrive")
    try stExpectEqual(CloudSyncStatus.uploading.shortLabel(for: .googleDrive), "Uploading to Google Drive…")
    try stExpectEqual(CloudSyncStatus.uploadFailed("x").shortLabel(for: .dropbox), "Dropbox upload failed")
    try stExpectEqual(CloudSyncStatus.synced.shortLabel(for: .local), "Synced with the cloud")
    try stExpectEqual(CloudSyncStatus.local.shortLabel(for: .oneDrive), "Stored on this Mac")

    try stExpectEqual(CloudSyncStatus.synced.symbolName(for: .oneDrive), "arrow.triangle.2.circlepath")
    try stExpectEqual(CloudSyncStatus.uploading.symbolName(for: .googleDrive), "arrow.up.circle")
    try stExpectEqual(CloudSyncStatus.downloading.symbolName(for: .googleDrive), "arrow.down.circle")
    try stExpectEqual(CloudSyncStatus.uploadFailed("x").symbolName(for: .oneDrive), "exclamationmark.triangle")
    try stExpectEqual(CloudSyncStatus.offline.symbolName(for: .oneDrive), "wifi.slash")
    try stExpectEqual(CloudSyncStatus.local.symbolName(for: .oneDrive), "internaldrive")

    try stExpectEqual(
        CloudSyncStatus.synced.tooltipLines(lastChange: todayChange, checkedAt: checkedAt, now: now, provider: .oneDrive),
        ["Synced with OneDrive", "Last change: Today at 14:05", "Checked: 15:29"],
        "OneDrive synced tooltip"
    )
    try stExpectEqual(
        CloudSyncStatus.uploading.tooltipLines(lastChange: todayChange, checkedAt: checkedAt, now: now, provider: .googleDrive),
        ["Uploading changes to Google Drive…", "Checked: 15:29"],
        "Google Drive uploading tooltip"
    )
    try stExpectEqual(
        CloudSyncStatus.conflict.tooltipLines(lastChange: todayChange, checkedAt: checkedAt, now: now, provider: .local),
        ["The cloud has conflicting versions of reminders.tsv", "Checked: 15:29"],
        "unknown provider conflict tooltip"
    )
}

private func testStoreCloudStatusLocalTempDir() throws {
    try withTempDir { dir in
        let realDir = dir.appendingPathComponent("real", isDirectory: true)
        let linkDir = dir.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linkDir, withDestinationURL: realDir)

        let store = ReminderStore(directoryURL: linkDir)
        // Missing file -> returns .local, nil without creating any file
        let missing = store.cloudStatus(networkSatisfied: true)
        try stExpectEqual(missing.status, .local, "missing file status")
        try stExpectEqual(missing.lastChange, nil, "missing file lastChange")
        try stExpect(!FileManager.default.fileExists(atPath: store.remindersURL.path), "cloudStatus must not create missing file")

        // Existing local file through symlink -> returns .local + modification date
        store.ensureFilesExist()
        let existing = store.cloudStatus(networkSatisfied: false)
        try stExpectEqual(existing.status, .local, "temp dir file is local even when offline")
        try stExpect(existing.lastChange != nil, "existing file has modification date")
    }
}

private func testV2ParseEditPreserveAndCodeCommands() throws {
    let now = try stMakeDate("2026-12-24 10:00")
    let mdNotes = """
    # Weekly release

    - Check CI
      - Verify iOS build
    - Run `inline_cmd` in terminal

    `open ~/release-notes.md`

    ```sh
    swift test
      echo done
    ```
    """
    let meta = ReminderMeta(
        repeatRule: RepeatRule(unit: .week, every: 1),
        subtasks: [
            Subtask(id: "ab12cd", title: "Tag release", done: false),
            Subtask(id: "ef34gh", title: "Post summary", done: true),
        ]
    )
    let originalLine = ReminderLine.make(
        id: "release-weekly-1",
        dueRaw: "2026-12-28 09:00",
        title: "Weekly release",
        notes: mdNotes,
        meta: meta
    )

    // 1. Parsing a 5-field line
    let parsed = ReminderStore.parseReminders(from: originalLine + "\n")
    try stExpectEqual(parsed.count, 1, "parsed 5-field count")
    let reminder = parsed[0]
    try stExpectEqual(reminder.id, "release-weekly-1")
    try stExpectEqual(reminder.notes, mdNotes, "parsed markdown notes intact")
    try stExpectEqual(reminder.meta, meta, "parsed meta intact")
    try stExpectEqual(reminder.repeatRule, meta.repeatRule, "parsed repeatRule")
    try stExpectEqual(reminder.subtasks, meta.subtasks, "parsed subtasks")

    // 2. Editing (ComposerDraft -> line) preserves meta and notes byte-for-byte
    var draft = ComposerDraft.edit(reminder, now: now)
    try stExpectEqual(draft.notes, mdNotes, "draft loads markdown notes")
    try stExpectEqual(draft.meta, meta, "draft loads meta")

    let unchangedLine = draft.makeLine(id: reminder.id)
    try stExpectEqual(Array(unchangedLine.utf8), Array(originalLine.utf8), "round-trip edit preserves line byte-for-byte")

    draft.title = "Weekly release (updated)"
    let editedLine = draft.makeLine(id: reminder.id)
    let reparsed = ReminderStore.parseReminders(from: editedLine + "\n")
    try stExpectEqual(reparsed.count, 1)
    try stExpectEqual(reparsed[0].title, "Weekly release (updated)")
    try stExpectEqual(reparsed[0].notes, mdNotes, "title edit preserves markdown notes")
    try stExpectEqual(reparsed[0].meta, meta, "title edit preserves meta")

    // 3. Mac codeCommands from markdown notes (command blocks + fenced code blocks, ignoring inline code)
    try stExpectEqual(
        reminder.codeCommands,
        ["open ~/release-notes.md", "swift test\n  echo done"],
        "Mac codeCommands from markdown notes"
    )
}

private func testStoreMutate() throws {
    try withTempDir { dir in
        let store = ReminderStore(directoryURL: dir)
        store.ensureFilesExist()

        let notes = "## Stand-up\n\n- Check PRs\n  - nested\n\n```sh\necho ok\n```"
        let initialMeta = ReminderMeta(
            repeatRule: RepeatRule(unit: .day, every: 1),
            subtasks: [
                Subtask(id: "sub001", title: "First step", done: true),
                Subtask(id: "sub002", title: "Second step", done: false),
            ]
        )
        let line1 = ReminderLine.make(
            id: "daily-1",
            dueRaw: "2026-12-27 09:00",
            title: "Daily stand-up",
            notes: notes,
            meta: initialMeta
        )
        let line2 = "other-2\t2026-12-28 10:00\tOther task"
        try stExpect(store.add(line: line1), "seed line1")
        try stExpect(store.add(line: line2), "seed line2")

        let initialNotified = [
            "daily-1",
            "daily-1\t2026-12-27 09:00",
            "other-2\t2026-12-28 10:00",
        ].joined(separator: "\n") + "\n"
        try initialNotified.write(to: store.notifiedURL, atomically: true, encoding: .utf8)

        // 1. settingSubtask writes only that subtask and leaves notified untouched
        let subMut = store.mutate(id: "daily-1") { line in
            line.settingSubtask(id: "sub002", done: true)
        }
        try stExpect(subMut != nil, "settingSubtask returned mutation")
        let afterSubtask = store.load()
        let updated1 = try stExpectUnwrap(afterSubtask.reminders.first(where: { $0.id == "daily-1" }), "daily-1 present")
        try stExpectEqual(updated1.dueRaw, "2026-12-27 09:00", "due unchanged")
        try stExpectEqual(updated1.notes, notes, "notes byte-for-byte unchanged")
        try stExpectEqual(updated1.subtasks.map(\.done), [true, true], "only target subtask flipped")
        try stExpect(afterSubtask.notified.contains("daily-1\t2026-12-27 09:00"), "notified untouched when due unchanged")

        // 2. Concurrent disk edit after model snapshot: mutate reads fresh line so newer notes are kept
        let externalNotes = notes + "\n\n> Added from iPhone"
        let externalLine = ReminderLine.make(
            id: "daily-1",
            dueRaw: "2026-12-27 09:00",
            title: "Daily stand-up",
            notes: externalNotes,
            meta: updated1.meta
        )
        try ([externalLine, line2].joined(separator: "\n") + "\n")
            .write(to: store.remindersURL, atomically: true, encoding: .utf8)

        let concurrentMut = store.mutate(id: "daily-1") { line in
            line.settingSubtask(id: "sub001", done: false)
        }
        try stExpect(concurrentMut != nil, "concurrent subtask mutate succeeded")
        let afterConcurrent = try stExpectUnwrap(
            store.load().reminders.first(where: { $0.id == "daily-1" }),
            "daily-1 after concurrent mutate"
        )
        try stExpectEqual(Array(afterConcurrent.notes.utf8), Array(externalNotes.utf8), "newer notes from disk preserved")
        try stExpectEqual(afterConcurrent.subtasks.map(\.done), [false, true], "sub001 flipped while keeping newer notes")

        // 3. Repeat advance: next due written, subtasks reset, notes preserved byte-for-byte, notified cleared
        let now = try stMakeDate("2026-12-27 12:00")
        let advMut = store.mutate(id: "daily-1") { line in
            line.advancedForCompletion(now: now)?.line
        }
        try stExpect(advMut != nil, "repeat advance returned mutation")
        let afterAdvance = store.load()
        let advanced = try stExpectUnwrap(afterAdvance.reminders.first(where: { $0.id == "daily-1" }), "daily-1 after advance")
        try stExpectEqual(advanced.dueRaw, "2026-12-28 09:00", "advanced due date")
        try stExpectEqual(advanced.repeatRule, RepeatRule(unit: .day, every: 1), "repeat rule kept")
        try stExpectEqual(advanced.subtasks.map(\.done), [false, false], "subtasks reset to false")
        try stExpectEqual(Array(advanced.notes.utf8), Array(externalNotes.utf8), "notes preserved byte-for-byte on advance")
        try stExpect(!afterAdvance.notified.contains("daily-1"), "legacy notified cleared")
        try stExpect(!afterAdvance.notified.contains("daily-1\t2026-12-27 09:00"), "id+due notified cleared")
        try stExpect(afterAdvance.notified.contains("other-2\t2026-12-28 10:00"), "other reminder notified untouched")

        // 4. Unknown id and nil transform -> returns nil and file is untouched
        let bytesBefore = try Data(contentsOf: store.remindersURL)
        let missingMut = store.mutate(id: "does-not-exist") { $0 }
        try stExpect(missingMut == nil, "unknown id returns nil")
        let nilTransformMut = store.mutate(id: "daily-1") { _ in nil }
        try stExpect(nilTransformMut == nil, "nil transform returns nil")
        let bytesAfter = try Data(contentsOf: store.remindersURL)
        try stExpectEqual(bytesAfter, bytesBefore, "file untouched when id missing or transform nil")
    }
}

private func stExpectUnwrap<T>(_ value: T?, _ message: String) throws -> T {
    guard let value else {
        throw SelfTestFailure(message: message)
    }
    return value
}

private func testComposerDraftRepeatAndSubtasks() throws {
    let now = try stMakeDate("2026-12-27 10:00")
    var draft = ComposerDraft.new(now: now)
    draft.title = "Weekly deploy"
    draft.notes = "## Notes\n- Check logs"
    draft.whenOption = .tomorrow
    draft.repeatRule = RepeatRule(unit: .weekday, every: 1)
    draft.subtasks = [
        Subtask(id: "aaa111", title: "Run migrations", done: true),
        Subtask(id: "bbb222", title: "   \t  ", done: false),
        Subtask(id: "ccc333", title: "  Notify team  ", done: false),
    ]

    let line = draft.makeLine(id: "weekly-deploy-1")
    let parsed = ReminderStore.parseReminders(from: line + "\n")
    try stExpectEqual(parsed.count, 1, "parsed count")
    let r = parsed[0]
    try stExpectEqual(r.repeatRule, RepeatRule(unit: .weekday, every: 1), "repeat preserved for dated draft")
    try stExpectEqual(r.subtasks, [
        Subtask(id: "aaa111", title: "Run migrations", done: true),
        Subtask(id: "ccc333", title: "Notify team", done: false),
    ], "empty subtask dropped and ids preserved")

    // Undated drops repeat but keeps subtasks
    var undatedDraft = draft
    undatedDraft.whenOption = .noDate
    let undatedParsed = ReminderStore.parseReminders(from: undatedDraft.makeLine(id: "u1") + "\n")
    try stExpectEqual(undatedParsed[0].dueRaw, "someday")
    try stExpectEqual(undatedParsed[0].repeatRule, nil, "repeat dropped for undated due")
    try stExpectEqual(undatedParsed[0].subtasks.count, 2, "subtasks kept for undated due")

    // Free-text due drops repeat but keeps subtasks
    var rawDraft = draft
    rawDraft.whenOption = .keepRaw("next quarter")
    let rawParsed = ReminderStore.parseReminders(from: rawDraft.makeLine(id: "r1") + "\n")
    try stExpectEqual(rawParsed[0].dueRaw, "next quarter")
    try stExpectEqual(rawParsed[0].repeatRule, nil, "repeat dropped for free-text due")
    try stExpectEqual(rawParsed[0].subtasks.count, 2, "subtasks kept for free-text due")
}

private func testAlertSoundDecisionAndSystemSounds() throws {
    // 1. None
    try stExpectEqual(
        MacAlertSoundPolicy.resolve(selectedSound: "None", soundInFocus: false),
        MacAlertSoundDecision(notificationSoundName: nil, playDirectly: nil),
        "None with Focus off"
    )
    try stExpectEqual(
        MacAlertSoundPolicy.resolve(selectedSound: "None", soundInFocus: true),
        MacAlertSoundDecision(notificationSoundName: nil, playDirectly: nil),
        "None with Focus on"
    )
    // 2. Sound with Focus off
    try stExpectEqual(
        MacAlertSoundPolicy.resolve(selectedSound: "Glass", soundInFocus: false),
        MacAlertSoundDecision(notificationSoundName: "Glass", playDirectly: nil),
        "Glass with Focus off"
    )
    // 3. Sound with Focus on
    try stExpectEqual(
        MacAlertSoundPolicy.resolve(selectedSound: "Glass", soundInFocus: true),
        MacAlertSoundDecision(notificationSoundName: nil, playDirectly: "Glass"),
        "Glass with Focus on"
    )

    // System sound list contains Glass and no extensions
    let sounds = MacAlertSounds.availableSystemSounds()
    try stExpect(sounds.contains("Glass"), "system sounds contains Glass")
    try stExpect(sounds.allSatisfy { !$0.contains(".") }, "system sounds have no extensions")
    try stExpectEqual(sounds, sounds.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, "system sounds sorted")
}

private func testCompletedStoreOperations() throws {
    try withTempDir { dir in
        let store = ReminderStore(directoryURL: dir)
        store.ensureFilesExist()

        // 1. Missing completed.tsv -> empty and does not create file
        try stExpect(!FileManager.default.fileExists(atPath: store.completedURL.path), "completed.tsv initially absent")
        try stExpectEqual(store.loadCompleted(), [], "missing completed.tsv loads empty")
        try stExpect(!FileManager.default.fileExists(atPath: store.completedURL.path), "loadCompleted does not create file")
        try stExpect(store.clearCompleted(), "clearCompleted on missing file succeeds")
        try stExpect(!FileManager.default.fileExists(atPath: store.completedURL.path), "clearCompleted on missing file does not create file")

        // Seed reminders: one non-repeating with notes+subtasks, one repeating with subtasks+notes, one other
        let nonRepNotes = "## Report\n- Check numbers\n`open ~/report.pdf`"
        let nonRepMeta = ReminderMeta(
            repeatRule: nil,
            subtasks: [
                Subtask(id: "nr1111", title: "Export CSV", done: true),
                Subtask(id: "nr2222", title: "Email team", done: false),
            ]
        )
        let nonRepLine = ReminderLine.make(
            id: "nonrep-1",
            dueRaw: "2026-12-27 09:00",
            title: "Send Q4 report",
            notes: nonRepNotes,
            meta: nonRepMeta
        )

        let repNotes = "Check build dashboard"
        let repMeta = ReminderMeta(
            repeatRule: RepeatRule(unit: .day, every: 1),
            subtasks: [
                Subtask(id: "rp1111", title: "Check CI", done: true),
                Subtask(id: "rp2222", title: "Post summary", done: false),
            ]
        )
        let repLine = ReminderLine.make(
            id: "rep-1",
            dueRaw: "2026-12-27 10:00",
            title: "Daily triage",
            notes: repNotes,
            meta: repMeta
        )

        let otherLine = "other-2\t2026-12-28 11:00\tKeep untouched"

        try stExpect(store.add(line: nonRepLine), "seed nonRep")
        try stExpect(store.add(line: repLine), "seed rep")
        try stExpect(store.add(line: otherLine), "seed other")
        store.appendNotified(id: "nonrep-1", dueRaw: "2026-12-27 09:00")
        store.appendNotified(id: "rep-1", dueRaw: "2026-12-27 10:00")
        store.appendNotified(id: "other-2", dueRaw: "2026-12-28 11:00")

        // 2. completeKeeping on non-repeating: line moves to completed.tsv, removed from reminders.tsv, notified cleared
        let t1 = try stMakeDate("2026-12-27 14:05")
        let nonRepOutcome = store.completeKeeping(id: "nonrep-1", now: t1)
        guard case .removed(let nonRepCompletedLine)? = nonRepOutcome else {
            throw SelfTestFailure(message: "expected .removed outcome for non-repeating reminder")
        }
        let afterNonRep = store.load()
        try stExpect(!afterNonRep.reminders.contains(where: { $0.id == "nonrep-1" }), "nonrep-1 removed from reminders.tsv")
        try stExpectEqual(afterNonRep.reminders.count, 2, "remaining active reminders count")
        try stExpect(!afterNonRep.notified.contains("nonrep-1\t2026-12-27 09:00"), "nonrep-1 notified cleared")
        try stExpect(afterNonRep.notified.contains("other-2\t2026-12-28 11:00"), "other-2 notified untouched")

        let completedAfter1 = store.loadCompleted()
        try stExpectEqual(completedAfter1.count, 1, "completed count after non-repeating")
        try stExpectEqual(completedAfter1[0].line, nonRepCompletedLine, "completed line matches outcome")
        try stExpectEqual(completedAfter1[0].tsv.id, "nonrep-1")
        try stExpectEqual(completedAfter1[0].tsv.due, "2026-12-27 09:00")
        try stExpectEqual(completedAfter1[0].title, "Send Q4 report")
        try stExpectEqual(completedAfter1[0].notes, nonRepNotes)
        try stExpectEqual(completedAfter1[0].subtasks, nonRepMeta.subtasks)
        try stExpectEqual(completedAfter1[0].tsv.meta.repeatRule, nil)
        try stExpectEqual(completedAfter1[0].completedAt, t1)

        // 3. completeKeeping on repeating: snapshot has old due & no repeat rule; active line advances & resets subtasks
        let t2 = try stMakeDate("2026-12-27 15:30")
        let repOutcome = store.completeKeeping(id: "rep-1", now: t2)
        guard case .advanced(let repCompletedLine, let nextDue)? = repOutcome else {
            throw SelfTestFailure(message: "expected .advanced outcome for repeating reminder")
        }
        try stExpectEqual(Format.rawMinute(nextDue), "2026-12-28 10:00", "nextDue advanced by 1 day")

        let afterRep = store.load()
        let activeRep = try stExpectUnwrap(afterRep.reminders.first(where: { $0.id == "rep-1" }), "rep-1 still active")
        try stExpectEqual(activeRep.dueRaw, "2026-12-28 10:00", "active rep due advanced")
        try stExpectEqual(activeRep.repeatRule, RepeatRule(unit: .day, every: 1), "active rep keeps repeat rule")
        try stExpectEqual(activeRep.subtasks.map(\.done), [false, false], "active rep subtasks reset")
        try stExpectEqual(activeRep.notes, repNotes, "active rep notes preserved")
        try stExpect(!afterRep.notified.contains("rep-1\t2026-12-27 10:00"), "rep-1 old notified cleared")

        let completedAfter2 = store.loadCompleted()
        try stExpectEqual(completedAfter2.count, 2, "completed count after repeating")
        // Sorted newest first: rep-1 (15:30) before nonrep-1 (14:05)
        try stExpectEqual(completedAfter2[0].line, repCompletedLine, "newest completed entry first")
        try stExpectEqual(completedAfter2[0].tsv.id, "rep-1")
        try stExpectEqual(completedAfter2[0].tsv.due, "2026-12-27 10:00", "snapshot retains old due")
        try stExpectEqual(completedAfter2[0].tsv.meta.repeatRule, nil, "snapshot drops repeat rule")
        try stExpectEqual(completedAfter2[0].subtasks.map(\.done), [true, false], "snapshot preserves subtask states")
        try stExpectEqual(completedAfter2[0].notes, repNotes, "snapshot preserves notes")
        try stExpectEqual(completedAfter2[0].completedAt, t2)

        // 4. Failure-safety: second write failing rolls back completed.tsv and keeps reminder + notified untouched
        let remindersBeforeFail = try Data(contentsOf: store.remindersURL)
        let completedBeforeFail = try Data(contentsOf: store.completedURL)
        let notifiedBeforeFail = try Data(contentsOf: store.notifiedURL)

        store.failNextRemindersWrite = true
        let failedNonRep = store.completeKeeping(id: "other-2", now: try stMakeDate("2026-12-27 16:00"))
        try stExpectEqual(failedNonRep, nil, "completeKeeping returns nil when reminders write fails (non-repeating)")
        try stExpectEqual(try Data(contentsOf: store.remindersURL), remindersBeforeFail, "reminders.tsv untouched after failure")
        try stExpectEqual(try Data(contentsOf: store.completedURL), completedBeforeFail, "completed.tsv rolled back after failure")
        try stExpectEqual(try Data(contentsOf: store.notifiedURL), notifiedBeforeFail, "notified untouched after failure")

        store.failNextRemindersWrite = true
        let failedRep = store.completeKeeping(id: "rep-1", now: try stMakeDate("2026-12-28 12:00"))
        try stExpectEqual(failedRep, nil, "completeKeeping returns nil when reminders write fails (repeating)")
        try stExpectEqual(try Data(contentsOf: store.remindersURL), remindersBeforeFail, "repeating reminder untouched after failure")
        try stExpectEqual(try Data(contentsOf: store.completedURL), completedBeforeFail, "completed.tsv rolled back after repeating failure")

        // 5. restoreCompleted without ID collision -> keeps original ID, strips completedAt, removes from completed.tsv
        let restoredNonRepID = store.restoreCompleted(exactLine: nonRepCompletedLine)
        try stExpectEqual(restoredNonRepID, "nonrep-1", "restore without collision keeps original id")
        let afterRestore1 = store.load()
        let restoredNonRep = try stExpectUnwrap(afterRestore1.reminders.first(where: { $0.id == "nonrep-1" }), "nonrep-1 restored")
        try stExpectEqual(restoredNonRep.dueRaw, "2026-12-27 09:00")
        try stExpectEqual(restoredNonRep.title, "Send Q4 report")
        try stExpectEqual(restoredNonRep.notes, nonRepNotes)
        try stExpectEqual(restoredNonRep.subtasks, nonRepMeta.subtasks)
        try stExpectEqual(restoredNonRep.meta.completedAt, nil, "completedAt stripped on restore")
        try stExpectEqual(store.loadCompleted().map(\.line), [repCompletedLine], "restored entry removed from completed.tsv")

        // 6. restoreCompleted WITH ID collision (rep-1 already active in reminders.tsv) -> fresh ID generated, active rep-1 intact
        let restoredRepID = try stExpectUnwrap(store.restoreCompleted(exactLine: repCompletedLine), "restore with collision succeeds")
        try stExpect(restoredRepID != "rep-1", "colliding id replaced with fresh id")
        try stExpect(restoredRepID.hasPrefix("daily-triage-"), "fresh id slugged from title")
        let afterRestore2 = store.load()
        let untouchedActiveRep = try stExpectUnwrap(afterRestore2.reminders.first(where: { $0.id == "rep-1" }), "existing active rep-1 preserved")
        try stExpectEqual(untouchedActiveRep.dueRaw, "2026-12-28 10:00", "existing active rep-1 due unchanged")
        let restoredCopy = try stExpectUnwrap(afterRestore2.reminders.first(where: { $0.id == restoredRepID }), "restored copy present")
        try stExpectEqual(restoredCopy.dueRaw, "2026-12-27 10:00", "restored copy has snapshot due")
        try stExpectEqual(restoredCopy.meta.completedAt, nil, "restored copy has nil completedAt")
        try stExpectEqual(restoredCopy.subtasks.map(\.done), [true, false], "restored copy keeps snapshot subtasks")
        try stExpectEqual(store.loadCompleted(), [], "completed.tsv empty after restoring last entry")

        // 7. deleteCompleted removes exact line only, ignores non-matching lines
        let dupA = CompletedLog.entry(for: ReminderTSVLine(id: "x1", due: "2026-12-27 09:00", title: "Task X"), completedAt: t1).text
        let dupB = CompletedLog.entry(for: ReminderTSVLine(id: "x1", due: "2026-12-27 09:00", title: "Task X"), completedAt: t2).text
        try ([dupA, dupB].joined(separator: "\n") + "\n").write(to: store.completedURL, atomically: true, encoding: .utf8)

        try stExpect(!store.deleteCompleted(exactLine: "not-in-file\t2026-12-27 09:00\tNope"), "deleteCompleted returns false for missing line")
        try stExpectEqual(store.loadCompleted().count, 2, "count unchanged after missing delete")
        try stExpect(store.deleteCompleted(exactLine: dupA), "deleteCompleted removes matching exact line")
        try stExpectEqual(store.loadCompleted().map(\.line), [dupB], "only exact line deleted, sibling kept")

        // 8. clearCompleted empties completed.tsv
        try stExpect(store.clearCompleted(), "clearCompleted succeeds")
        try stExpectEqual(store.loadCompleted(), [], "completed.tsv empty after clearCompleted")
        try stExpectEqual(try String(contentsOf: store.completedURL, encoding: .utf8), "", "completed.tsv text empty")
    }
}

private func testCompletedFormatting() throws {
    let now = try stMakeDate("2026-12-28 16:00")
    let today = try stMakeDate("2026-12-28 14:05")
    let yesterday = try stMakeDate("2026-12-27 17:45")
    let earlierSameYear = try stMakeDate("2026-12-20 09:30")

    try stExpectEqual(Format.completedDayTitle(today, relativeTo: now), "Today", "today title")
    try stExpectEqual(Format.completedDayTitle(yesterday, relativeTo: now), "Yesterday", "yesterday title")
    try stExpectEqual(Format.completedDayTitle(earlierSameYear, relativeTo: now), "Sunday, Dec 20", "earlier title")
    try stExpectEqual(Format.completedDayTitle(nil, relativeTo: now), "Earlier", "nil date title")

    let datedLine = CompletedLog.entry(
        for: ReminderTSVLine(id: "a", due: "2026-12-28 09:00", title: "Alpha"),
        completedAt: today
    ).text
    let datedEntry = try stExpectUnwrap(CompletedLog.entries(in: datedLine + "\n").first, "dated entry")
    try stExpectEqual(
        Format.completedCaption(for: datedEntry, relativeTo: now),
        "Completed 14:05 · was due Mon 09:00",
        "dated completed caption"
    )

    let undatedLine = CompletedLog.entry(
        for: ReminderTSVLine(id: "b", due: "someday", title: "Beta"),
        completedAt: today
    ).text
    let undatedEntry = try stExpectUnwrap(CompletedLog.entries(in: undatedLine + "\n").first, "undated entry")
    try stExpectEqual(
        Format.completedCaption(for: undatedEntry, relativeTo: now),
        "Completed 14:05",
        "undated completed caption"
    )
}

private func testSyncFolderResolutionPriority() throws {
    let fakeHome = URL(fileURLWithPath: "/Users/alice", isDirectory: true)
    let explicitURL = URL(fileURLWithPath: "/tmp/explicit-dir", isDirectory: true)

    // 1. explicit > env > saved > default
    let r1 = SyncFolderResolver.resolve(
        explicitURL: explicitURL,
        environmentPath: "/tmp/env-dir",
        savedPath: "/tmp/saved-dir",
        home: fakeHome
    )
    try stExpectEqual(r1, ResolvedSyncFolder(url: explicitURL, source: .explicit), "explicit wins over env and saved")

    // 2. env > saved > default
    let r2 = SyncFolderResolver.resolve(
        explicitURL: nil,
        environmentPath: "~/env-dir",
        savedPath: "/tmp/saved-dir",
        home: fakeHome
    )
    try stExpectEqual(
        r2,
        ResolvedSyncFolder(url: URL(fileURLWithPath: "/Users/alice/env-dir", isDirectory: true), source: .environment),
        "env wins over saved and expands tilde"
    )

    // 3. saved > default (blank env ignored)
    let r3 = SyncFolderResolver.resolve(
        explicitURL: nil,
        environmentPath: "   ",
        savedPath: "~/Library/CloudStorage/OneDrive-Personal/Reminders",
        home: fakeHome
    )
    try stExpectEqual(
        r3,
        ResolvedSyncFolder(
            url: URL(fileURLWithPath: "/Users/alice/Library/CloudStorage/OneDrive-Personal/Reminders", isDirectory: true),
            source: .savedSetting
        ),
        "saved wins when env blank"
    )

    // 4. default when all nil/empty
    let r4 = SyncFolderResolver.resolve(
        explicitURL: nil,
        environmentPath: nil,
        savedPath: "",
        home: fakeHome
    )
    try stExpectEqual(
        r4,
        ResolvedSyncFolder(url: URL(fileURLWithPath: "/Users/alice/.config/work-reminders", isDirectory: true), source: .defaultPath),
        "default path when nothing configured"
    )

    // 5. ReminderStore uses isolated UserDefaults & environment according to priority
    let suiteName = "dev.ai-sub.work-reminders.selftest.\(UUID().uuidString)"
    let defaults = try stExpectUnwrap(UserDefaults(suiteName: suiteName), "isolated UserDefaults suite")
    defer { defaults.removePersistentDomain(forName: suiteName) }

    defaults.set("/tmp/from-defaults", forKey: MacSettingsKeys.syncFolderPath)
    let fromDefaults = ReminderStore(directoryURL: nil, environment: [:], defaults: defaults, homeDirectory: fakeHome)
    try stExpectEqual(fromDefaults.source, .savedSetting, "store reads saved setting")
    try stExpectEqual(fromDefaults.directoryURL.path, "/tmp/from-defaults")

    let fromEnv = ReminderStore(
        directoryURL: nil,
        environment: ["WORK_REMINDERS_DIR": "/tmp/from-env"],
        defaults: defaults,
        homeDirectory: fakeHome
    )
    try stExpectEqual(fromEnv.source, .environment, "env overrides saved setting in ReminderStore")
    try stExpectEqual(fromEnv.directoryURL.path, "/tmp/from-env")

    defaults.removeObject(forKey: MacSettingsKeys.syncFolderPath)
    let fromDefault = ReminderStore(directoryURL: nil, environment: [:], defaults: defaults, homeDirectory: fakeHome)
    try stExpectEqual(fromDefault.source, .defaultPath, "default used when no saved setting")
    try stExpectEqual(fromDefault.directoryURL.path, "/Users/alice/.config/work-reminders")
}

private func testSyncFolderSwitchRules() throws {
    try withTempDir { root in
        let fm = FileManager.default
        let sourceDir = root.appendingPathComponent("source", isDirectory: true)
        try fm.createDirectory(at: sourceDir, withIntermediateDirectories: true)

        let sourceStore = ReminderStore(directoryURL: sourceDir)
        sourceStore.ensureFilesExist()

        let srcRemindersText = "r1\t2026-12-28 09:00\tFirst reminder\tSome note\nr2\tsomeday\tSecond reminder\n"
        let srcCompletedText = "c1\t2026-12-27 09:00\tDone item\t\t{\"completedAt\":\"2026-12-27 10:00\"}\n"
        let srcNotifiedText = "r1\t2026-12-28 09:00\n"
        try srcRemindersText.write(to: sourceStore.remindersURL, atomically: true, encoding: .utf8)
        try srcCompletedText.write(to: sourceStore.completedURL, atomically: true, encoding: .utf8)
        try srcNotifiedText.write(to: sourceStore.notifiedURL, atomically: true, encoding: .utf8)

        let origRemindersBytes = try Data(contentsOf: sourceStore.remindersURL)
        let origCompletedBytes = try Data(contentsOf: sourceStore.completedURL)
        let origNotifiedBytes = try Data(contentsOf: sourceStore.notifiedURL)

        // 1. Copy into empty target (no reminders.tsv, no completed.tsv, no notified)
        let emptyTarget = root.appendingPathComponent("empty-target", isDirectory: true)
        try fm.createDirectory(at: emptyTarget, withIntermediateDirectories: true)

        try stExpectEqual(
            SyncFolderSwitcher.planSwitch(from: sourceStore, to: emptyTarget),
            .askCopyCurrent(currentReminderCount: 2),
            "empty target with non-empty source asks to copy"
        )
        let copyRes1 = SyncFolderSwitcher.copyData(from: sourceStore, to: emptyTarget)
        guard case .success = copyRes1 else {
            throw SelfTestFailure(message: "copy into empty target failed: \(copyRes1)")
        }
        try stExpectEqual(try Data(contentsOf: emptyTarget.appendingPathComponent("reminders.tsv")), origRemindersBytes, "reminders.tsv copied byte-for-byte")
        try stExpectEqual(try Data(contentsOf: emptyTarget.appendingPathComponent("completed.tsv")), origCompletedBytes, "completed.tsv copied byte-for-byte")
        try stExpectEqual(try Data(contentsOf: emptyTarget.appendingPathComponent("notified")), origNotifiedBytes, "notified copied when absent")

        // Originals must be untouched
        try stExpectEqual(try Data(contentsOf: sourceStore.remindersURL), origRemindersBytes, "source reminders untouched")
        try stExpectEqual(try Data(contentsOf: sourceStore.completedURL), origCompletedBytes, "source completed untouched")
        try stExpectEqual(try Data(contentsOf: sourceStore.notifiedURL), origNotifiedBytes, "source notified untouched")

        // 2. Copy into target with empty reminders.tsv AND pre-existing notified -> notified NOT overwritten
        let targetWithNotified = root.appendingPathComponent("target-with-notified", isDirectory: true)
        try fm.createDirectory(at: targetWithNotified, withIntermediateDirectories: true)
        try "".write(to: targetWithNotified.appendingPathComponent("reminders.tsv"), atomically: true, encoding: .utf8)
        let existingNotifiedBytes = Data("existing-id\t2026-12-20 08:00\n".utf8)
        try existingNotifiedBytes.write(to: targetWithNotified.appendingPathComponent("notified"))

        try stExpectEqual(
            SyncFolderSwitcher.planSwitch(from: sourceStore, to: targetWithNotified),
            .askCopyCurrent(currentReminderCount: 2),
            "empty reminders.tsv in target asks to copy"
        )
        let copyRes2 = SyncFolderSwitcher.copyData(from: sourceStore, to: targetWithNotified)
        guard case .success = copyRes2 else {
            throw SelfTestFailure(message: "copy into target with notified failed: \(copyRes2)")
        }
        try stExpectEqual(try Data(contentsOf: targetWithNotified.appendingPathComponent("reminders.tsv")), origRemindersBytes, "reminders copied over empty file")
        try stExpectEqual(try Data(contentsOf: targetWithNotified.appendingPathComponent("notified")), existingNotifiedBytes, "existing notified in target is preserved")

        // 3. Target already has reminders -> planSwitch returns useExistingTarget and writes nothing
        let populatedTarget = root.appendingPathComponent("populated-target", isDirectory: true)
        try fm.createDirectory(at: populatedTarget, withIntermediateDirectories: true)
        let targetExistingData = Data("t1\t2026-12-30 10:00\tExisting target reminder\n".utf8)
        let populatedRemindersURL = populatedTarget.appendingPathComponent("reminders.tsv")
        try targetExistingData.write(to: populatedRemindersURL)

        try stExpectEqual(
            SyncFolderSwitcher.planSwitch(from: sourceStore, to: populatedTarget),
            .useExistingTarget(reminderCount: 1),
            "populated target uses existing data"
        )
        try stExpectEqual(try Data(contentsOf: populatedRemindersURL), targetExistingData, "populated target untouched")
        try stExpect(!fm.fileExists(atPath: populatedTarget.appendingPathComponent("completed.tsv").path), "no completed.tsv written to populated target")
        try stExpect(!fm.fileExists(atPath: populatedTarget.appendingPathComponent("notified").path), "no notified written to populated target")
        try stExpectEqual(
            SyncFolderSwitcher.usingExistingMessage(count: 1),
            "Using the 1 reminder in this folder. Your old folder is unchanged."
        )
        try stExpectEqual(
            SyncFolderSwitcher.usingExistingMessage(count: 3),
            "Using the 3 reminders in this folder. Your old folder is unchanged."
        )

        // 4. Same folder (via symlink) -> .sameFolder
        let symlinkToSource = root.appendingPathComponent("source-link", isDirectory: true)
        try fm.createSymbolicLink(at: symlinkToSource, withDestinationURL: sourceDir)
        try stExpectEqual(
            SyncFolderSwitcher.planSwitch(from: sourceStore, to: symlinkToSource),
            .sameFolder,
            "symlink to same directory returns sameFolder"
        )

        // 5. Empty source -> empty target -> .switchDirectly
        let emptySourceDir = root.appendingPathComponent("empty-source", isDirectory: true)
        let emptyTarget2 = root.appendingPathComponent("empty-target-2", isDirectory: true)
        try fm.createDirectory(at: emptySourceDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: emptyTarget2, withIntermediateDirectories: true)
        let emptySourceStore = ReminderStore(directoryURL: emptySourceDir)
        try stExpectEqual(
            SyncFolderSwitcher.planSwitch(from: emptySourceStore, to: emptyTarget2),
            .switchDirectly,
            "empty source to empty target switches directly"
        )

        // 6. Unwritable target -> .unwritable
        let readOnlyDir = root.appendingPathComponent("readonly-target", isDirectory: true)
        try fm.createDirectory(at: readOnlyDir, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyDir.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: readOnlyDir.path) }

        let unwritablePlan = SyncFolderSwitcher.planSwitch(from: sourceStore, to: readOnlyDir)
        guard case .unwritable = unwritablePlan else {
            throw SelfTestFailure(message: "expected .unwritable for read-only folder, got \(unwritablePlan)")
        }

        // 7. Target with existing completed.tsv history + source completed.tsv -> merged without duplicates, source untouched
        let sharedCompletedLine = "c-shared\t2026-12-26 09:00\tShared done item\t\t{\"completedAt\":\"2026-12-26 10:00\"}"
        let srcCompletedOnlyLine = "c-src\t2026-12-27 09:00\tSource done item\t\t{\"completedAt\":\"2026-12-27 10:00\"}"
        let dstCompletedOnlyLine = "c-dst\t2026-12-25 09:00\tTarget done item\t\t{\"completedAt\":\"2026-12-25 10:00\"}"

        let mergeSourceDir = root.appendingPathComponent("merge-source", isDirectory: true)
        let mergeTargetDir = root.appendingPathComponent("merge-target", isDirectory: true)
        try fm.createDirectory(at: mergeSourceDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: mergeTargetDir, withIntermediateDirectories: true)

        let mergeSourceStore = ReminderStore(directoryURL: mergeSourceDir)
        mergeSourceStore.ensureFilesExist()
        try srcRemindersText.write(to: mergeSourceStore.remindersURL, atomically: true, encoding: .utf8)
        let mergeSrcCompletedData = Data(([sharedCompletedLine, srcCompletedOnlyLine].joined(separator: "\n") + "\n").utf8)
        try mergeSrcCompletedData.write(to: mergeSourceStore.completedURL)

        let mergeDstCompletedURL = mergeTargetDir.appendingPathComponent("completed.tsv")
        let mergeDstCompletedData = Data(([dstCompletedOnlyLine, sharedCompletedLine].joined(separator: "\n") + "\n").utf8)
        try mergeDstCompletedData.write(to: mergeDstCompletedURL)

        try stExpectEqual(
            SyncFolderSwitcher.planSwitch(from: mergeSourceStore, to: mergeTargetDir),
            .askCopyCurrent(currentReminderCount: 2),
            "target without reminders.tsv but with completed.tsv asks to copy"
        )
        let mergeCopyRes = SyncFolderSwitcher.copyData(from: mergeSourceStore, to: mergeTargetDir)
        guard case .success = mergeCopyRes else {
            throw SelfTestFailure(message: "copy with completed.tsv merge failed: \(mergeCopyRes)")
        }
        let mergedCompletedText = try String(contentsOf: mergeDstCompletedURL, encoding: .utf8)
        let expectedMergedCompleted = [dstCompletedOnlyLine, sharedCompletedLine, srcCompletedOnlyLine].joined(separator: "\n") + "\n"
        try stExpectEqual(mergedCompletedText, expectedMergedCompleted, "target and source completed history merged without duplicates")
        try stExpectEqual(try Data(contentsOf: mergeSourceStore.completedURL), mergeSrcCompletedData, "source completed.tsv untouched after merge")

        // 8. Race re-check: plan says askCopyCurrent, then sync client writes reminders.tsv -> copyData returns .targetNotEmpty and touches nothing
        let raceTarget = root.appendingPathComponent("race-target", isDirectory: true)
        try fm.createDirectory(at: raceTarget, withIntermediateDirectories: true)

        try stExpectEqual(
            SyncFolderSwitcher.planSwitch(from: sourceStore, to: raceTarget),
            .askCopyCurrent(currentReminderCount: 2),
            "race target initially asks to copy"
        )
        let syncedInReminderBytes = Data("cloud-1\t2026-12-31 12:00\tDelivered by sync client\n".utf8)
        let raceRemindersURL = raceTarget.appendingPathComponent("reminders.tsv")
        try syncedInReminderBytes.write(to: raceRemindersURL)

        let raceCopyRes = SyncFolderSwitcher.copyData(from: sourceStore, to: raceTarget)
        guard case .failure(.targetNotEmpty) = raceCopyRes else {
            throw SelfTestFailure(message: "copyData should return .targetNotEmpty, got \(raceCopyRes)")
        }
        try stExpectEqual(
            SyncFolderSwitchError.targetNotEmpty.errorDescription,
            "The new folder now has its own reminders, so nothing was copied."
        )
        try stExpectEqual(try Data(contentsOf: raceRemindersURL), syncedInReminderBytes, "race target reminders.tsv bytes unchanged")
        try stExpect(!fm.fileExists(atPath: raceTarget.appendingPathComponent("completed.tsv").path), "race target completed.tsv not created")
        try stExpect(!fm.fileExists(atPath: raceTarget.appendingPathComponent("notified").path), "race target notified not created")
        try stExpectEqual(SyncFolderSwitcher.existingReminderCount(in: raceTarget), 1, "caller sees target reminder count")

        // 9. Whitespace-only target reminders.tsv IS treated as empty -> askCopyCurrent
        let whitespaceTarget = root.appendingPathComponent("whitespace-target", isDirectory: true)
        try fm.createDirectory(at: whitespaceTarget, withIntermediateDirectories: true)
        try "   \n\t \r\n ".write(to: whitespaceTarget.appendingPathComponent("reminders.tsv"), atomically: true, encoding: .utf8)
        try stExpectEqual(
            SyncFolderSwitcher.planSwitch(from: sourceStore, to: whitespaceTarget),
            .askCopyCurrent(currentReminderCount: 2),
            "whitespace-only reminders.tsv treated as empty"
        )

        // 10. Target containing garbage text (0 parsed reminders) -> .useExistingTarget(0), no copy offered, bytes unchanged
        let garbageTarget = root.appendingPathComponent("garbage-target", isDirectory: true)
        try fm.createDirectory(at: garbageTarget, withIntermediateDirectories: true)
        let garbageBytes = Data("not valid tsv at all\njust random notes\n".utf8)
        let garbageRemindersURL = garbageTarget.appendingPathComponent("reminders.tsv")
        try garbageBytes.write(to: garbageRemindersURL)

        try stExpectEqual(
            SyncFolderSwitcher.planSwitch(from: sourceStore, to: garbageTarget),
            .useExistingTarget(reminderCount: 0),
            "garbage text target must not offer overwrite"
        )
        try stExpectEqual(try Data(contentsOf: garbageRemindersURL), garbageBytes, "garbage target bytes unchanged")
        let garbageCopyRes = SyncFolderSwitcher.copyData(from: sourceStore, to: garbageTarget)
        guard case .failure(.targetNotEmpty) = garbageCopyRes else {
            throw SelfTestFailure(message: "copyData should refuse to overwrite garbage text, got \(garbageCopyRes)")
        }
        try stExpectEqual(try Data(contentsOf: garbageRemindersURL), garbageBytes, "garbage target bytes unchanged after copyData")

        // 11. Target containing invalid UTF-8 bytes -> .useExistingTarget(0), no copy offered, bytes unchanged
        let badUTF8Target = root.appendingPathComponent("bad-utf8-target", isDirectory: true)
        try fm.createDirectory(at: badUTF8Target, withIntermediateDirectories: true)
        let badUTF8Bytes = Data([0xFF, 0xFE, 0x80, 0x01])
        let badUTF8RemindersURL = badUTF8Target.appendingPathComponent("reminders.tsv")
        try badUTF8Bytes.write(to: badUTF8RemindersURL)

        try stExpectEqual(
            SyncFolderSwitcher.planSwitch(from: sourceStore, to: badUTF8Target),
            .useExistingTarget(reminderCount: 0),
            "invalid UTF-8 target must not offer overwrite"
        )
        try stExpectEqual(try Data(contentsOf: badUTF8RemindersURL), badUTF8Bytes, "invalid UTF-8 bytes unchanged")

        // 12. Target with unreadable reminders.tsv -> .unwritable("Can't read reminders.tsv in this folder: …")
        let unreadableTarget = root.appendingPathComponent("unreadable-target", isDirectory: true)
        try fm.createDirectory(at: unreadableTarget, withIntermediateDirectories: true)
        let unreadableRemindersURL = unreadableTarget.appendingPathComponent("reminders.tsv")
        try Data("r9\t2026-12-30 09:00\tSecret\n".utf8).write(to: unreadableRemindersURL)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadableRemindersURL.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadableRemindersURL.path) }

        let unreadablePlan = SyncFolderSwitcher.planSwitch(from: sourceStore, to: unreadableTarget)
        guard case .unwritable(let unreadableMsg) = unreadablePlan else {
            throw SelfTestFailure(message: "expected .unwritable for unreadable reminders.tsv, got \(unreadablePlan)")
        }
        try stExpect(
            unreadableMsg.hasPrefix("Can't read reminders.tsv in this folder: "),
            "unreadable error message prefix: \(unreadableMsg)"
        )
    }
}

private func testMacSplitLinesAndMakeStripsCompletedAt() throws {
    // 1. ReminderStore.splitLines strips one leading BOM and splits on CRLF, CR, and LF
    let mixed = "\u{FEFF}a\t2026-12-23 09:00\tFirst\r\nb\t2026-12-24 09:00\tSecond\rc\t2026-12-25 09:00\tThird\n"
    try stExpectEqual(
        ReminderStore.splitLines(mixed),
        [
            "a\t2026-12-23 09:00\tFirst",
            "b\t2026-12-24 09:00\tSecond",
            "c\t2026-12-25 09:00\tThird",
        ],
        "splitLines BOM + CRLF + CR + LF"
    )
    let parsed = ReminderStore.parseReminders(from: mixed)
    try stExpectEqual(parsed.map(\.id), ["a", "b", "c"], "parseReminders handles BOM + CRLF + CR")
    try stExpectEqual(
        ReminderStore.parseNotified(from: "\u{FEFF}a\t2026-12-23 09:00\rb\r\n"),
        Set(["a\t2026-12-23 09:00", "b"]),
        "parseNotified handles BOM + CR + CRLF"
    )

    // 2. Mac ReminderLine.make strips completedAt (matching iPhone)
    let onlyCompleted = ReminderMeta(completedAt: "2026-12-28 14:05")
    try stExpectEqual(
        ReminderLine.make(id: "t1", dueRaw: "2026-12-28 10:00", title: "Task", notes: "", meta: onlyCompleted),
        "t1\t2026-12-28 10:00\tTask",
        "make strips completedAt-only meta"
    )
    let withSubtasksAndUnknown = ReminderMeta(
        repeatRule: RepeatRule(unit: .weekday, every: 1, weekend: [5]),
        subtasks: [Subtask(id: "s1a2b3", title: "Step", done: false)],
        completedAt: "2026-12-28 14:05",
        unknownFields: ["futureKey": .int(7)]
    )
    try stExpectEqual(
        ReminderLine.make(
            id: "t2",
            dueRaw: "2026-12-28 10:00",
            title: "Task 2",
            notes: "",
            meta: withSubtasksAndUnknown,
            extraColumns: ["col6"]
        ),
        "t2\t2026-12-28 10:00\tTask 2\t\t{\"futureKey\":7,\"repeat\":{\"every\":1,\"unit\":\"weekday\",\"weekend\":[5]},\"subtasks\":[{\"done\":false,\"id\":\"s1a2b3\",\"title\":\"Step\"}]}\tcol6",
        "make strips completedAt while preserving repeat weekend, subtasks, unknown meta, and 6th col"
    )

    // 3. Strict Format.parseDue and empty due / free-text isDue == false
    try stExpect(Format.parseDue("2026-02-30 10:00") == nil, "Mac parseDue rejects Feb 30 rollover")
    try stExpect(Format.parseDue("2026-1-5 9:00") == nil, "Mac parseDue rejects unpadded digits")
    try stExpect(Format.parseDue("2026-12-23 24:00") == nil, "Mac parseDue rejects 24:00")
    try stExpect(Format.parseDue("2026-12-23 23:60") == nil, "Mac parseDue rejects 23:60")
    let emptyDueReminders = ReminderStore.parseReminders(from: "e1\t\tEmpty due\nf1\t2026-02-30 10:00\tRollover\n")
    try stExpectEqual(emptyDueReminders.count, 2)
    guard let now = Format.parseDue("2026-12-25 12:00") else {
        throw SelfTestFailure(message: "failed to parse test date")
    }
    let nowRaw = Format.rawMinute(now)
    for r in emptyDueReminders {
        try stExpect(!r.isDue(at: now, nowRaw: nowRaw), "empty/invalid due is never due on Mac")
    }
    try stExpectEqual(emptyDueReminders.first(where: { $0.id == "e1" })?.dueRaw, "someday")

    // 4. ComposerDraft.edit preserves unknown top-level meta, 6th column, and custom weekday weekend
    let futureLine = "fut-1\t2026-12-29 09:00\tFuture\tNote\t{\"futureFlag\":true,\"repeat\":{\"every\":1,\"unit\":\"weekday\",\"weekend\":[5]}}\tcol6\n"
    let loadedFuture = ReminderStore.parseReminders(from: futureLine)
    try stExpectEqual(loadedFuture.count, 1)
    var editDraft = ComposerDraft.edit(loadedFuture[0], now: now)
    editDraft.title = "Future edited"
    try stExpectEqual(
        editDraft.makeLine(id: "fut-1"),
        "fut-1\t2026-12-29 09:00\tFuture edited\tNote\t{\"futureFlag\":true,\"repeat\":{\"every\":1,\"unit\":\"weekday\",\"weekend\":[5]}}\tcol6",
        "Mac ComposerDraft.edit preserves unknown meta, weekend, and extra columns"
    )
}

private func runSelfTests() {
    let tests: [(String, () throws -> Void)] = [
        ("sanitizeAndMakeParseRoundTrip", testSanitizeAndMakeParseRoundTrip),
        ("makeIDSluggingCapAndCollision", testMakeIDSluggingCapAndCollision),
        ("storeAddUpdateDeleteAndReadFailure", testStoreAddUpdateDeleteAndReadFailure),
        ("notifiedMatchingAndClearing", testNotifiedMatchingAndClearing),
        ("presetDates", testPresetDates),
        ("composerDraftPreselection", testComposerDraftPreselection),
        ("cloudSyncStatusMapperPriority", testCloudSyncStatusMapperPriority),
        ("cloudSyncTooltipFormatting", testCloudSyncTooltipFormatting),
        ("storeCloudStatusLocalTempDir", testStoreCloudStatusLocalTempDir),
        ("v2ParseEditPreserveAndCodeCommands", testV2ParseEditPreserveAndCodeCommands),
        ("storeMutate", testStoreMutate),
        ("composerDraftRepeatAndSubtasks", testComposerDraftRepeatAndSubtasks),
        ("alertSoundDecisionAndSystemSounds", testAlertSoundDecisionAndSystemSounds),
        ("completedStoreOperations", testCompletedStoreOperations),
        ("completedFormatting", testCompletedFormatting),
        ("syncFolderResolutionPriority", testSyncFolderResolutionPriority),
        ("syncFolderSwitchRules", testSyncFolderSwitchRules),
        ("macSplitLinesAndMakeStripsCompletedAt", testMacSplitLinesAndMakeStripsCompletedAt),
    ]

    var failures = 0
    for (name, test) in tests {
        do {
            try test()
            print("PASS \(name)")
        } catch let failure as SelfTestFailure {
            failures += 1
            print("FAIL \(name): \(failure.message)")
        } catch {
            failures += 1
            print("FAIL \(name): \(error)")
        }
    }

    if failures == 0 {
        print("all \(tests.count) tests passed")
        exit(0)
    } else {
        print("\(failures) of \(tests.count) tests failed")
        exit(1)
    }
}
#endif

@main
enum WorkRemindersApp {
    static func main() {
        #if SELFTEST
            runSelfTests()
        #else
            let app = NSApplication.shared
            let delegate = AppDelegate()
            app.delegate = delegate
            app.setActivationPolicy(.accessory)
            app.run()
        #endif
    }
}
