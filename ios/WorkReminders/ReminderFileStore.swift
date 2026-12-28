import Foundation
import os

enum DebugLaunchOptions {
    static var dataFolderPath: String? {
        #if DEBUG
        let path = UserDefaults.standard.string(forKey: "WRDataFolder")
        return (path?.isEmpty == false) ? path : nil
        #else
        return nil
        #endif
    }

    static var expandFirst: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "WRExpandFirst")
        #else
        return false
        #endif
    }

    static var expandAll: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "WRExpandAll")
        #else
        return false
        #endif
    }

    static var composerReminderID: String? {
        #if DEBUG
        let id = UserDefaults.standard.string(forKey: "WRComposerID")
        return (id?.isEmpty == false) ? id : nil
        #else
        return nil
        #endif
    }

    static var notesPreview: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "WRNotesPreview")
        #else
        return false
        #endif
    }

    static var forgetFolder: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "WRForgetFolder")
        #else
        return false
        #endif
    }

    static var skipNotificationPrompt: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "WRSkipNotificationPrompt")
        #else
        return false
        #endif
    }

    static var runDemo: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "WRDemo")
        #else
        return false
        #endif
    }

    static var composerMode: String? {
        #if DEBUG
        let mode = UserDefaults.standard.string(forKey: "WRComposer")
        return (mode?.isEmpty == false) ? mode : nil
        #else
        return nil
        #endif
    }

    static var connectFolderPath: String? {
        #if DEBUG
        let path = UserDefaults.standard.string(forKey: "WRConnectFolder")
        return (path?.isEmpty == false) ? path : nil
        #else
        return nil
        #endif
    }

    static var simulateStaleCloud: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "WRSimulateStaleCloud")
        #else
        return false
        #endif
    }

    static var simulateUpload: String? {
        #if DEBUG
        let mode = UserDefaults.standard.string(forKey: "WRSimulateUpload")
        return (mode?.isEmpty == false) ? mode : nil
        #else
        return nil
        #endif
    }

    static var openSettings: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "WRSettings")
        #else
        return false
        #endif
    }

    static var appearanceOverride: String? {
        #if DEBUG
        let value = UserDefaults.standard.string(forKey: "WRAppearance")
        return (value?.isEmpty == false) ? value : nil
        #else
        return nil
        #endif
    }

    static var keepCompleted: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "WRKeepCompleted")
        #else
        return false
        #endif
    }

    static var showCompleted: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "WRShowCompleted")
        #else
        return false
        #endif
    }

    static var swipeDemo: SwipeDemoSpec? {
        #if DEBUG
        guard let raw = UserDefaults.standard.string(forKey: "WRSwipeDemo"), !raw.isEmpty else {
            return nil
        }
        return SwipeDemoSpec.parse(raw)
        #else
        return nil
        #endif
    }
}

enum FolderSource: Equatable, Sendable {
    case local(URL)
    case bookmarked(URL)
    case debugDirect(URL)

    var folderURL: URL {
        switch self {
        case .local(let url), .bookmarked(let url), .debugDirect(let url):
            return url
        }
    }

    var folderName: String {
        switch self {
        case .local:
            return "This iPhone"
        case .bookmarked, .debugDirect:
            let name = folderURL.lastPathComponent
            return name.isEmpty ? "Selected Folder" : name
        }
    }

    var needsSecurityScope: Bool {
        switch self {
        case .bookmarked:
            return true
        case .local, .debugDirect:
            return false
        }
    }

    var isLocal: Bool {
        if case .local = self {
            return true
        }
        return false
    }

    var syncProvider: SyncProvider {
        switch self {
        case .local:
            return .local
        case .bookmarked(let url), .debugDirect(let url):
            return SyncProvider.detect(path: url.resolvingSymlinksInPath().path)
        }
    }
}

enum ReminderFileError: LocalizedError, Equatable, Sendable {
    case fileMissing(folderName: String)
    case bookmarkInvalid(String)
    case readFailed(String)
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .fileMissing(let folderName):
            return "No reminders.tsv in \(folderName)"
        case .bookmarkInvalid(let message):
            return "Could not access saved folder: \(message)"
        case .readFailed(let message):
            return message
        case .writeFailed(let message):
            return message
        }
    }
}

struct RemovedReminderResult: Sendable {
    let removedLine: String
    let index: Int
    let reminders: [Reminder]
}

struct MutatedReminderResult: Sendable {
    let reminders: [Reminder]
    let oldLine: String
    let newLine: String
}

struct CompletedKeepingResult: Sendable {
    enum Action: Sendable {
        case removed(removedLine: String, index: Int)
        case advanced(oldLine: String, newLine: String, nextDue: Date)
    }

    let action: Action
    let completedLine: String
    let reminders: [Reminder]
    let completed: [CompletedEntry]
}

enum UndoCompleteRestoreAction: Sendable {
    case reinsert(line: String, index: Int)
    case replace(id: String, line: String)
}

struct ReminderLoad: Sendable {
    let reminders: [Reminder]
    let freshness: CloudFreshness
    let upload: CloudUploadProbe
}

private final class CoordinationWatchdog: @unchecked Sendable {
    private let lock = NSLock()
    private var isFinished = false
    private var timedOut = false
    private let coordinator: NSFileCoordinator
    private var workItem: DispatchWorkItem?

    init(coordinator: NSFileCoordinator, timeout: TimeInterval) {
        self.coordinator = coordinator
        let item = DispatchWorkItem { [weak self] in
            self?.fire()
        }
        self.workItem = item
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: item)
    }

    private func fire() {
        lock.lock()
        let shouldCancel = !isFinished
        if shouldCancel {
            timedOut = true
        }
        lock.unlock()
        if shouldCancel {
            coordinator.cancel()
        }
    }

    func finish() {
        lock.lock()
        isFinished = true
        let item = workItem
        workItem = nil
        lock.unlock()
        item?.cancel()
    }

    var didTimeOut: Bool {
        lock.lock()
        defer { lock.unlock() }
        return timedOut
    }
}

final class ReminderFileStore: @unchecked Sendable {
    static let shared = ReminderFileStore()
    static let bookmarkKey = "folderBookmark"
    static let fileName = "reminders.tsv"
    static let completedFileName = "completed.tsv"
    private static let maxBackups = 10
    private static let cloudPollInterval: TimeInterval = 0.25
    private static let readTextFreshnessTimeout: TimeInterval = 10
    private static let writeFreshnessTimeout: TimeInterval = 5
    private static let readCoordinationTimeout: TimeInterval = 20
    private static let writeCoordinationTimeout: TimeInterval = 30
    private static func readTimeoutMessage(for fileName: String, provider: SyncProvider) -> String {
        "\(provider.cloudStatusSubject) didn't deliver \(fileName) in time. Check your connection and pull down to try again."
    }
    private static func writeTimeoutMessage(for fileName: String, provider: SyncProvider) -> String {
        "\(provider.cloudStatusSubject) didn't respond in time while saving \(fileName). Check your connection and try again."
    }
    private static let syncLogger = Logger(subsystem: "me.thefeshin.work-reminders", category: "sync")

    private let defaults: UserDefaults
    private let ioQueue = DispatchQueue(label: "me.thefeshin.work-reminders.file-io", qos: .userInitiated)

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    static func localDirectory() -> URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let dir = base.appendingPathComponent("Reminders", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func resolveInitialFolder() -> Result<FolderSource?, ReminderFileError> {
        if DebugLaunchOptions.forgetFolder {
            defaults.removeObject(forKey: Self.bookmarkKey)
            return .success(.local(Self.localDirectory()))
        }
        if let path = DebugLaunchOptions.dataFolderPath {
            return .success(.debugDirect(URL(fileURLWithPath: path, isDirectory: true)))
        }
        guard let data = defaults.data(forKey: Self.bookmarkKey) else {
            return .success(.local(Self.localDirectory()))
        }
        do {
            var isStale = false
            let url = try URL(
                resolvingBookmarkData: data,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            if isStale {
                _ = try? saveBookmark(for: url)
            }
            return .success(.bookmarked(url))
        } catch {
            return .failure(.bookmarkInvalid(error.localizedDescription))
        }
    }

    @discardableResult
    func saveBookmark(for folderURL: URL) throws -> FolderSource {
        let accessing = folderURL.startAccessingSecurityScopedResource()
        defer {
            if accessing {
                folderURL.stopAccessingSecurityScopedResource()
            }
        }
        let data = try folderURL.bookmarkData()
        defaults.set(data, forKey: Self.bookmarkKey)
        return .bookmarked(folderURL)
    }

    func clearBookmark() {
        defaults.removeObject(forKey: Self.bookmarkKey)
    }

    func loadReminders(from source: FolderSource, freshnessTimeout: TimeInterval) async throws -> ReminderLoad {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                let result = self.loadRemindersSync(from: source, freshnessTimeout: freshnessTimeout)
                continuation.resume(with: result)
            }
        }
    }

    func uploadState(for source: FolderSource) async -> CloudUploadProbe {
        guard !source.isLocal else { return .notUbiquitous }
        return await withCheckedContinuation { continuation in
            ioQueue.async {
                let state = self.withSecurityScope(for: source) {
                    let fileURL = source.folderURL.appendingPathComponent(Self.fileName)
                    return self.probeUpload(of: fileURL)
                }
                continuation.resume(returning: state)
            }
        }
    }

    func addReminder(line: String, in source: FolderSource) async throws -> [Reminder] {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                let result = self.addReminderSync(line: line, in: source)
                continuation.resume(with: result)
            }
        }
    }

    func updateReminder(id: String, line: String, in source: FolderSource) async throws -> [Reminder] {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                let result = self.updateReminderSync(id: id, line: line, in: source)
                continuation.resume(with: result)
            }
        }
    }

    func mutateReminder(
        id: String,
        in source: FolderSource,
        transform: @escaping @Sendable (ReminderTSVLine) -> ReminderTSVLine?
    ) async throws -> MutatedReminderResult? {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                let result = self.mutateReminderSync(id: id, in: source, transform: transform)
                continuation.resume(with: result)
            }
        }
    }

    func deleteReminder(id: String, in source: FolderSource) async throws -> RemovedReminderResult? {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                let result = self.deleteReminderSync(id: id, in: source)
                continuation.resume(with: result)
            }
        }
    }

    func markDone(id: String, in source: FolderSource) async throws -> RemovedReminderResult? {
        try await deleteReminder(id: id, in: source)
    }

    func undoMarkDone(line: String, at index: Int, in source: FolderSource) async throws -> [Reminder] {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                let result = self.undoMarkDoneSync(line: line, at: index, in: source)
                continuation.resume(with: result)
            }
        }
    }

    func readText(from source: FolderSource) async throws -> String? {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                let result = self.readTextWithFreshnessSync(
                    fileName: Self.fileName,
                    from: source,
                    freshnessTimeout: Self.readTextFreshnessTimeout
                ).map(\.text)
                continuation.resume(with: result)
            }
        }
    }

    func writeText(_ text: String, to source: FolderSource) async throws {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                let result = self.writeTextSync(text, fileName: Self.fileName, to: source)
                continuation.resume(with: result)
            }
        }
    }

    func loadCompleted(from source: FolderSource, freshnessTimeout: TimeInterval) async throws -> [CompletedEntry] {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                let result = self.readTextWithFreshnessSync(
                    fileName: Self.completedFileName,
                    from: source,
                    freshnessTimeout: freshnessTimeout
                ).map { load -> [CompletedEntry] in
                    guard let text = load.text, !text.isEmpty else { return [] }
                    return CompletedLog.entries(in: text)
                }
                continuation.resume(with: result)
            }
        }
    }

    func readCompletedText(from source: FolderSource) async throws -> String? {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                let result = self.readTextWithFreshnessSync(
                    fileName: Self.completedFileName,
                    from: source,
                    freshnessTimeout: Self.readTextFreshnessTimeout
                ).map(\.text)
                continuation.resume(with: result)
            }
        }
    }

    func writeCompletedText(_ text: String, to source: FolderSource) async throws {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                let result = self.writeTextSync(text, fileName: Self.completedFileName, to: source)
                continuation.resume(with: result)
            }
        }
    }

    func completeKeeping(
        id: String,
        in source: FolderSource,
        now: Date = Date()
    ) async throws -> CompletedKeepingResult? {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                let result = self.completeKeepingSync(id: id, in: source, now: now)
                continuation.resume(with: result)
            }
        }
    }

    func undoCompleteKeeping(
        completedLine: String,
        restoreAction: UndoCompleteRestoreAction,
        in source: FolderSource
    ) async throws -> (reminders: [Reminder], completed: [CompletedEntry]) {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                let result = self.undoCompleteKeepingSync(
                    completedLine: completedLine,
                    restoreAction: restoreAction,
                    in: source
                )
                continuation.resume(with: result)
            }
        }
    }

    func restoreCompleted(
        exactLine: String,
        in source: FolderSource
    ) async throws -> (reminders: [Reminder], completed: [CompletedEntry])? {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                let result = self.restoreCompletedSync(exactLine: exactLine, in: source)
                continuation.resume(with: result)
            }
        }
    }

    func deleteCompleted(
        exactLine: String,
        in source: FolderSource
    ) async throws -> (completed: [CompletedEntry], removed: Bool) {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                let result = self.deleteCompletedSync(exactLine: exactLine, in: source)
                continuation.resume(with: result)
            }
        }
    }

    func appendCompleted(
        exactLine: String,
        in source: FolderSource
    ) async throws -> [CompletedEntry] {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                let result = self.appendCompletedSync(exactLine: exactLine, in: source)
                continuation.resume(with: result)
            }
        }
    }

    func clearCompleted(in source: FolderSource) async throws -> [CompletedEntry] {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                let result = self.clearCompletedSync(in: source)
                continuation.resume(with: result)
            }
        }
    }

    @discardableResult
    func backup(text: String, label: String, prefix: String = "reminders") throws -> URL? {
        guard !text.isEmpty else { return nil }

        let fm = FileManager.default
        let backupsDir = Self.localDirectory().appendingPathComponent("Backups", isDirectory: true)
        try fm.createDirectory(at: backupsDir, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let timestamp = formatter.string(from: Date())

        let sanitizedLabel = label.replacingOccurrences(of: "/", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let safeLabel = sanitizedLabel.isEmpty ? "backup" : sanitizedLabel
        let sanitizedPrefix = prefix.replacingOccurrences(of: "/", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let safePrefix = sanitizedPrefix.isEmpty ? "reminders" : sanitizedPrefix

        var fileURL = backupsDir.appendingPathComponent("\(safePrefix)-\(safeLabel)-\(timestamp).tsv")
        var collisionIndex = 1
        while fm.fileExists(atPath: fileURL.path) {
            fileURL = backupsDir.appendingPathComponent("\(safePrefix)-\(safeLabel)-\(timestamp)-\(collisionIndex).tsv")
            collisionIndex += 1
        }

        try Data(text.utf8).write(to: fileURL, options: .atomic)

        if let contents = try? fm.contentsOfDirectory(
            at: backupsDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            let backups = contents.filter {
                $0.lastPathComponent.hasPrefix("\(safePrefix)-") && $0.pathExtension == "tsv"
            }
            if backups.count > Self.maxBackups {
                let sorted = backups.sorted { lhs, rhs in
                    let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    if lDate != rDate {
                        return lDate > rDate
                    }
                    return lhs.lastPathComponent > rhs.lastPathComponent
                }
                for oldURL in sorted.dropFirst(Self.maxBackups) {
                    try? fm.removeItem(at: oldURL)
                }
            }
        }

        return fileURL
    }

    // MARK: - Synchronous Coordinated I/O (runs on ioQueue)

    private func withSecurityScope<T>(for source: FolderSource, _ body: () -> T) -> T {
        let folderURL = source.folderURL
        let accessing = source.needsSecurityScope ? folderURL.startAccessingSecurityScopedResource() : false
        defer {
            if accessing {
                folderURL.stopAccessingSecurityScopedResource()
            }
        }
        return body()
    }

    private func ensureLatestCloudCopy(of fileURL: URL, timeout: TimeInterval) -> CloudFreshness {
        if DebugLaunchOptions.simulateStaleCloud {
            Self.syncLogger.info("Cloud freshness: simulated stale copy outcome=timedOut elapsed=0.00s")
            return .timedOut
        }

        let start = Date()

        func probeItem() -> (probe: CloudItemProbe, status: String) {
            var url = fileURL
            url.removeAllCachedResourceValues()
            let values: URLResourceValues
            do {
                values = try url.resourceValues(forKeys: [
                    .isUbiquitousItemKey,
                    .ubiquitousItemDownloadingStatusKey,
                    .ubiquitousItemDownloadingErrorKey,
                ])
            } catch {
                return (.notUbiquitous, "unavailable")
            }
            guard values.isUbiquitousItem == true else {
                return (.notUbiquitous, "notUbiquitous")
            }
            let statusName = values.ubiquitousItemDownloadingStatus?.rawValue ?? "unknown"
            if let downloadError = values.ubiquitousItemDownloadingError {
                return (.failed(downloadError.localizedDescription), statusName)
            }
            if values.ubiquitousItemDownloadingStatus == .current {
                return (.current, statusName)
            }
            return (.notCurrent, statusName)
        }

        let initial = probeItem()
        if initial.probe == .notUbiquitous {
            let elapsed = Date().timeIntervalSince(start)
            Self.syncLogger.info(
                "Cloud freshness: status=\(initial.status, privacy: .public) outcome=notCloud elapsed=\(String(format: "%.2f", elapsed), privacy: .public)s"
            )
            return .notCloud
        }

        try? FileManager.default.startDownloadingUbiquitousItem(at: fileURL)

        var lastStatus = initial.status
        let freshness = waitForCurrentCopy(
            timeout: timeout,
            pollInterval: Self.cloudPollInterval,
            probe: {
                let result = probeItem()
                lastStatus = result.status
                return result.probe
            },
            sleep: { Thread.sleep(forTimeInterval: $0) },
            now: Date.init
        )
        let elapsed = Date().timeIntervalSince(start)
        Self.syncLogger.info(
            "Cloud freshness: initialStatus=\(initial.status, privacy: .public) finalStatus=\(lastStatus, privacy: .public) outcome=\(String(describing: freshness), privacy: .public) elapsed=\(String(format: "%.2f", elapsed), privacy: .public)s"
        )
        return freshness
    }

    private func probeUpload(of fileURL: URL) -> CloudUploadProbe {
        if let mode = DebugLaunchOptions.simulateUpload?.lowercased() {
            let simulated: CloudUploadProbe?
            switch mode {
            case "uploading":
                simulated = .pending(isUploading: true)
            case "stuck":
                simulated = .pending(isUploading: false)
            case "failed":
                simulated = .failed("The operation couldn't be completed. (simulated)")
            default:
                simulated = nil
            }
            if let simulated {
                Self.syncLogger.info(
                    "Cloud upload: simulated mode=\(mode, privacy: .public) outcome=\(String(describing: simulated), privacy: .public)"
                )
                return simulated
            }
        }

        var url = fileURL
        url.removeAllCachedResourceValues()
        let values: URLResourceValues
        do {
            values = try url.resourceValues(forKeys: [
                .isUbiquitousItemKey,
                .ubiquitousItemIsUploadedKey,
                .ubiquitousItemIsUploadingKey,
                .ubiquitousItemUploadingErrorKey,
            ])
        } catch {
            let nsError = error as NSError
            Self.syncLogger.info(
                "Cloud upload: outcome=notUbiquitous resourceValuesError domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public) message=\(error.localizedDescription, privacy: .public)"
            )
            return .notUbiquitous
        }

        guard values.isUbiquitousItem == true else {
            Self.syncLogger.info("Cloud upload: outcome=notUbiquitous")
            return .notUbiquitous
        }

        let isUploadedText = values.ubiquitousItemIsUploaded.map(String.init) ?? "nil"
        let isUploadingText = values.ubiquitousItemIsUploading.map(String.init) ?? "nil"

        if let uploadError = values.ubiquitousItemUploadingError {
            let nsError = uploadError as NSError
            Self.syncLogger.error(
                "Cloud upload: outcome=failed isUploaded=\(isUploadedText, privacy: .public) isUploading=\(isUploadingText, privacy: .public) domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public) message=\(uploadError.localizedDescription, privacy: .public)"
            )
            return .failed(uploadError.localizedDescription)
        }

        let probe: CloudUploadProbe
        if values.ubiquitousItemIsUploading == true {
            probe = .pending(isUploading: true)
        } else if values.ubiquitousItemIsUploaded == true {
            probe = .uploaded
        } else {
            probe = .pending(isUploading: false)
        }

        Self.syncLogger.info(
            "Cloud upload: isUploaded=\(isUploadedText, privacy: .public) isUploading=\(isUploadingText, privacy: .public) outcome=\(String(describing: probe), privacy: .public)"
        )
        return probe
    }

    private func readTextWithFreshnessSync(
        fileName: String = ReminderFileStore.fileName,
        from source: FolderSource,
        freshnessTimeout: TimeInterval
    ) -> Result<(text: String?, freshness: CloudFreshness, upload: CloudUploadProbe), Error> {
        withSecurityScope(for: source) {
            let fileURL = source.folderURL.appendingPathComponent(fileName)
            let freshness: CloudFreshness = source.isLocal
                ? .notCloud
                : ensureLatestCloudCopy(of: fileURL, timeout: freshnessTimeout)

            var coordError: NSError?
            var readResult: Result<String?, Error>?

            let coordinator = NSFileCoordinator()
            let watchdog = CoordinationWatchdog(
                coordinator: coordinator,
                timeout: Self.readCoordinationTimeout
            )
            coordinator.coordinate(readingItemAt: fileURL, options: [], error: &coordError) { coordinatedURL in
                do {
                    guard FileManager.default.fileExists(atPath: coordinatedURL.path) else {
                        readResult = .success(nil)
                        return
                    }
                    let text = try String(contentsOf: coordinatedURL, encoding: .utf8)
                    readResult = .success(text)
                } catch {
                    if Self.isFileNotFound(error) {
                        readResult = .success(nil)
                    } else {
                        readResult = .failure(ReminderFileError.readFailed(error.localizedDescription))
                    }
                }
            }
            watchdog.finish()

            if let coordError {
                if Self.isUserCancelled(coordError) || watchdog.didTimeOut {
                    Self.syncLogger.error("Coordinated read of \(fileName, privacy: .public) timed out after \(Self.readCoordinationTimeout, privacy: .public)s")
                    return .failure(ReminderFileError.readFailed(Self.readTimeoutMessage(for: fileName, provider: source.syncProvider)))
                }
                if Self.isFileNotFound(coordError) {
                    return .success((text: nil, freshness: freshness, upload: .notUbiquitous))
                }
                return .failure(ReminderFileError.readFailed(coordError.localizedDescription))
            }
            switch readResult {
            case .success(let text):
                let upload: CloudUploadProbe = (source.isLocal || text == nil)
                    ? .notUbiquitous
                    : probeUpload(of: fileURL)
                return .success((text: text, freshness: freshness, upload: upload))
            case .failure(let error):
                return .failure(error)
            case nil:
                return .failure(ReminderFileError.readFailed("Could not coordinate read of \(fileName)."))
            }
        }
    }

    private func writeTextSync(
        _ text: String,
        fileName: String = ReminderFileStore.fileName,
        to source: FolderSource
    ) -> Result<Void, Error> {
        withSecurityScope(for: source) {
            if source.isLocal {
                try? FileManager.default.createDirectory(
                    at: source.folderURL,
                    withIntermediateDirectories: true
                )
            }
            let fileURL = source.folderURL.appendingPathComponent(fileName)
            var coordError: NSError?
            var writeResult: Result<Void, Error>?

            let coordinator = NSFileCoordinator()
            let watchdog = CoordinationWatchdog(
                coordinator: coordinator,
                timeout: Self.writeCoordinationTimeout
            )
            coordinator.coordinate(writingItemAt: fileURL, options: .forReplacing, error: &coordError) { coordinatedURL in
                do {
                    try Data(text.utf8).write(to: coordinatedURL, options: .atomic)
                    writeResult = .success(())
                } catch {
                    writeResult = .failure(ReminderFileError.writeFailed(error.localizedDescription))
                }
            }
            watchdog.finish()

            if let coordError {
                if Self.isUserCancelled(coordError) || watchdog.didTimeOut {
                    Self.syncLogger.error("Coordinated write of \(fileName, privacy: .public) timed out after \(Self.writeCoordinationTimeout, privacy: .public)s")
                    return .failure(ReminderFileError.writeFailed(Self.writeTimeoutMessage(for: fileName, provider: source.syncProvider)))
                }
                return .failure(ReminderFileError.writeFailed(coordError.localizedDescription))
            }
            return writeResult ?? .failure(ReminderFileError.writeFailed("Could not coordinate write to \(fileName)."))
        }
    }

    private func readModifyWriteSync<T>(
        fileName: String = ReminderFileStore.fileName,
        missingAsEmpty: Bool? = nil,
        in source: FolderSource,
        transform: (String) throws -> (newText: String, value: T)
    ) -> Result<T, Error> {
        let treatMissingAsEmpty = missingAsEmpty ?? source.isLocal
        return withSecurityScope(for: source) {
            if source.isLocal {
                try? FileManager.default.createDirectory(
                    at: source.folderURL,
                    withIntermediateDirectories: true
                )
            }
            let fileURL = source.folderURL.appendingPathComponent(fileName)
            if !source.isLocal {
                let freshness = ensureLatestCloudCopy(of: fileURL, timeout: Self.writeFreshnessTimeout)
                Self.syncLogger.info("Pre-write cloud freshness (\(fileName, privacy: .public)): outcome=\(String(describing: freshness), privacy: .public)")
            }

            var coordError: NSError?
            var opResult: Result<T, Error>?

            let coordinator = NSFileCoordinator()
            let watchdog = CoordinationWatchdog(
                coordinator: coordinator,
                timeout: Self.writeCoordinationTimeout
            )
            coordinator.coordinate(
                readingItemAt: fileURL,
                options: [],
                writingItemAt: fileURL,
                options: .forReplacing,
                error: &coordError
            ) { readURL, writeURL in
                // Always re-read fresh text inside the coordinated block; never write if read fails.
                let currentText: String
                do {
                    if FileManager.default.fileExists(atPath: readURL.path) {
                        currentText = try String(contentsOf: readURL, encoding: .utf8)
                    } else if treatMissingAsEmpty {
                        currentText = ""
                    } else {
                        opResult = .failure(ReminderFileError.fileMissing(folderName: source.folderName))
                        return
                    }
                } catch {
                    if treatMissingAsEmpty && Self.isFileNotFound(error) {
                        currentText = ""
                    } else if Self.isFileNotFound(error) {
                        opResult = .failure(ReminderFileError.fileMissing(folderName: source.folderName))
                        return
                    } else {
                        opResult = .failure(ReminderFileError.readFailed(error.localizedDescription))
                        return
                    }
                }

                let newText: String
                let value: T
                do {
                    (newText, value) = try transform(currentText)
                } catch {
                    opResult = .failure(ReminderFileError.writeFailed(error.localizedDescription))
                    return
                }
                if newText != currentText {
                    do {
                        try Data(newText.utf8).write(to: writeURL, options: .atomic)
                    } catch {
                        opResult = .failure(ReminderFileError.writeFailed(error.localizedDescription))
                        return
                    }
                }
                opResult = .success(value)
            }
            watchdog.finish()

            if let coordError {
                if Self.isUserCancelled(coordError) || watchdog.didTimeOut {
                    Self.syncLogger.error("Coordinated update of \(fileName, privacy: .public) timed out after \(Self.writeCoordinationTimeout, privacy: .public)s")
                    return .failure(ReminderFileError.writeFailed(Self.writeTimeoutMessage(for: fileName, provider: source.syncProvider)))
                }
                if Self.isFileNotFound(coordError) {
                    if treatMissingAsEmpty {
                        // File does not exist yet (e.g. first write to completed.tsv in iCloud).
                        do {
                            let (newText, value) = try transform("")
                            if !newText.isEmpty {
                                switch writeTextSync(newText, fileName: fileName, to: source) {
                                case .success:
                                    return .success(value)
                                case .failure(let error):
                                    return .failure(error)
                                }
                            }
                            return .success(value)
                        } catch {
                            return .failure(ReminderFileError.writeFailed(error.localizedDescription))
                        }
                    }
                    return .failure(ReminderFileError.fileMissing(folderName: source.folderName))
                }
                return .failure(ReminderFileError.writeFailed(coordError.localizedDescription))
            }
            return opResult ?? .failure(ReminderFileError.writeFailed("Could not coordinate update to \(fileName)."))
        }
    }

    private func loadRemindersSync(
        from source: FolderSource,
        freshnessTimeout: TimeInterval
    ) -> Result<ReminderLoad, Error> {
        switch readTextWithFreshnessSync(from: source, freshnessTimeout: freshnessTimeout) {
        case .success((let text?, let freshness, let upload)):
            return .success(ReminderLoad(
                reminders: ReminderParser.parseReminders(from: text),
                freshness: freshness,
                upload: upload
            ))
        case .success((nil, let freshness, let upload)):
            if source.isLocal {
                return .success(ReminderLoad(reminders: [], freshness: freshness, upload: upload))
            }
            return .failure(ReminderFileError.fileMissing(folderName: source.folderName))
        case .failure(let error):
            return .failure(error)
        }
    }

    private func addReminderSync(line: String, in source: FolderSource) -> Result<[Reminder], Error> {
        readModifyWriteSync(in: source) { currentText in
            let existingLines = ReminderParser.splitLines(currentText)
            let existingIDs = Set(existingLines.map { ReminderParser.firstField(of: $0) }.filter { !$0.isEmpty })

            var lineToAppend = line
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            if let currentID = fields.first, !currentID.isEmpty, existingIDs.contains(currentID) {
                let title = fields.count >= 3 ? fields[2] : ""
                let newID = ReminderLine.makeID(title: title, existingIDs: existingIDs)
                var updatedFields = fields
                updatedFields[0] = newID
                lineToAppend = updatedFields.joined(separator: "\t")
            }

            let updatedText = appendReminder(line: lineToAppend, to: currentText)
            return (newText: updatedText, value: ReminderParser.parseReminders(from: updatedText))
        }
    }

    private func updateReminderSync(id: String, line: String, in source: FolderSource) -> Result<[Reminder], Error> {
        readModifyWriteSync(in: source) { currentText in
            let updatedText = replaceReminder(id: id, with: line, in: currentText)
                ?? appendReminder(line: line, to: currentText)
            return (newText: updatedText, value: ReminderParser.parseReminders(from: updatedText))
        }
    }

    private func mutateReminderSync(
        id: String,
        in source: FolderSource,
        transform: (ReminderTSVLine) -> ReminderTSVLine?
    ) -> Result<MutatedReminderResult?, Error> {
        readModifyWriteSync(in: source) { currentText in
            guard let mutated = mutateReminderLine(id: id, in: currentText, transform: transform) else {
                return (newText: currentText, value: nil)
            }
            let updated = ReminderParser.parseReminders(from: mutated.text)
            let result = MutatedReminderResult(
                reminders: updated,
                oldLine: mutated.oldLine,
                newLine: mutated.newLine
            )
            return (newText: mutated.text, value: result)
        }
    }

    private func deleteReminderSync(id: String, in source: FolderSource) -> Result<RemovedReminderResult?, Error> {
        readModifyWriteSync(in: source) { currentText in
            guard let removal = removeReminder(id: id, from: currentText) else {
                return (newText: currentText, value: nil)
            }
            let updated = ReminderParser.parseReminders(from: removal.text)
            let result = RemovedReminderResult(
                removedLine: removal.removedLine,
                index: removal.index,
                reminders: updated
            )
            return (newText: removal.text, value: result)
        }
    }

    private func undoMarkDoneSync(line: String, at index: Int, in source: FolderSource) -> Result<[Reminder], Error> {
        readModifyWriteSync(in: source) { currentText in
            let updatedText = reinsert(line: line, at: index, into: currentText)
            return (newText: updatedText, value: ReminderParser.parseReminders(from: updatedText))
        }
    }

    private func completeKeepingSync(
        id: String,
        in source: FolderSource,
        now: Date
    ) -> Result<CompletedKeepingResult?, Error> {
        let initialRead = readTextWithFreshnessSync(
            fileName: Self.fileName,
            from: source,
            freshnessTimeout: Self.writeFreshnessTimeout
        )
        let activeText: String
        switch initialRead {
        case .success((let text?, _, _)):
            activeText = text
        case .success((nil, _, _)):
            if source.isLocal {
                return .success(nil)
            }
            return .failure(ReminderFileError.fileMissing(folderName: source.folderName))
        case .failure(let error):
            return .failure(error)
        }

        let lines = ReminderParser.splitLines(activeText)
        guard let targetLine = lines.first(where: { ReminderParser.firstField(of: $0) == id }),
              let targetTSV = ReminderTSVLine(line: targetLine) else {
            return .success(nil)
        }

        let entryLine = CompletedLog.entry(for: targetTSV, completedAt: now).text

        // Step 1: Append snapshot to completed.tsv FIRST.
        let appendResult = readModifyWriteSync(
            fileName: Self.completedFileName,
            missingAsEmpty: true,
            in: source
        ) { currentCompleted in
            let updatedText = CompletedLog.appending(entryLine, to: currentCompleted)
            return (newText: updatedText, value: CompletedLog.entries(in: updatedText))
        }

        let updatedCompleted: [CompletedEntry]
        switch appendResult {
        case .success(let entries):
            updatedCompleted = entries
        case .failure(let error):
            return .failure(error)
        }

        // Step 2: Advance (repeating) or remove (non-repeating) in reminders.tsv.
        let activeUpdate = readModifyWriteSync(
            fileName: Self.fileName,
            missingAsEmpty: source.isLocal,
            in: source
        ) { currentActive -> (newText: String, value: (action: CompletedKeepingResult.Action, reminders: [Reminder])?) in
            let freshLines = ReminderParser.splitLines(currentActive)
            guard let matchLine = freshLines.first(where: { ReminderParser.firstField(of: $0) == id }),
                  let freshTSV = ReminderTSVLine(line: matchLine) else {
                return (newText: currentActive, value: nil)
            }

            if let advanced = freshTSV.advancedForCompletion(now: now),
               let mutated = mutateReminderLine(id: id, in: currentActive, transform: { _ in advanced.line }) {
                let updatedReminders = ReminderParser.parseReminders(from: mutated.text)
                return (
                    newText: mutated.text,
                    value: (
                        action: .advanced(oldLine: mutated.oldLine, newLine: mutated.newLine, nextDue: advanced.nextDue),
                        reminders: updatedReminders
                    )
                )
            }

            guard let removal = removeReminder(id: id, from: currentActive) else {
                return (newText: currentActive, value: nil)
            }
            let updatedReminders = ReminderParser.parseReminders(from: removal.text)
            return (
                newText: removal.text,
                value: (
                    action: .removed(removedLine: removal.removedLine, index: removal.index),
                    reminders: updatedReminders
                )
            )
        }

        switch activeUpdate {
        case .success(let outcome?):
            return .success(CompletedKeepingResult(
                action: outcome.action,
                completedLine: entryLine,
                reminders: outcome.reminders,
                completed: updatedCompleted
            ))
        case .success(nil):
            // Reminder disappeared concurrently; best-effort rollback of completed.tsv.
            _ = deleteCompletedSync(exactLine: entryLine, in: source)
            return .success(nil)
        case .failure(let error):
            // Second write failed; best-effort rollback of completed.tsv and rethrow.
            _ = deleteCompletedSync(exactLine: entryLine, in: source)
            return .failure(error)
        }
    }

    private func undoCompleteKeepingSync(
        completedLine: String,
        restoreAction: UndoCompleteRestoreAction,
        in source: FolderSource
    ) -> Result<(reminders: [Reminder], completed: [CompletedEntry]), Error> {
        // Restore reminders.tsv first so the active reminder is never lost.
        let restoreResult: Result<[Reminder], Error>
        switch restoreAction {
        case .reinsert(let line, let index):
            restoreResult = undoMarkDoneSync(line: line, at: index, in: source)
        case .replace(let id, let line):
            restoreResult = updateReminderSync(id: id, line: line, in: source)
        }

        let updatedReminders: [Reminder]
        switch restoreResult {
        case .success(let reminders):
            updatedReminders = reminders
        case .failure(let error):
            return .failure(error)
        }

        let removeResult = deleteCompletedSync(exactLine: completedLine, in: source)
        switch removeResult {
        case .success(let removed):
            return .success((reminders: updatedReminders, completed: removed.completed))
        case .failure(let error):
            return .failure(error)
        }
    }

    private func restoreCompletedSync(
        exactLine: String,
        in source: FolderSource
    ) -> Result<(reminders: [Reminder], completed: [CompletedEntry])?, Error> {
        guard let entryTSV = ReminderTSVLine(line: exactLine) else {
            return .success(nil)
        }

        // Step 1: Append restored line to reminders.tsv.
        let appendResult = readModifyWriteSync(
            fileName: Self.fileName,
            missingAsEmpty: source.isLocal,
            in: source
        ) { currentActive -> (newText: String, value: [Reminder]) in
            let existingLines = ReminderParser.splitLines(currentActive)
            let existingIDs = Set(existingLines.map { ReminderParser.firstField(of: $0) }.filter { !$0.isEmpty })
            let restored = CompletedLog.restoredLine(from: entryTSV, existingIDs: existingIDs)
            let updatedText = appendReminder(line: restored, to: currentActive)
            return (newText: updatedText, value: ReminderParser.parseReminders(from: updatedText))
        }

        let updatedReminders: [Reminder]
        switch appendResult {
        case .success(let reminders):
            updatedReminders = reminders
        case .failure(let error):
            return .failure(error)
        }

        // Step 2: Remove entry from completed.tsv.
        let removeResult = deleteCompletedSync(exactLine: exactLine, in: source)
        switch removeResult {
        case .success(let removed):
            return .success((reminders: updatedReminders, completed: removed.completed))
        case .failure(let error):
            return .failure(error)
        }
    }

    private func deleteCompletedSync(
        exactLine: String,
        in source: FolderSource
    ) -> Result<(completed: [CompletedEntry], removed: Bool), Error> {
        readModifyWriteSync(
            fileName: Self.completedFileName,
            missingAsEmpty: true,
            in: source
        ) { currentText in
            let result = CompletedLog.removing(exactLine: exactLine, from: currentText)
            return (
                newText: result.text,
                value: (completed: CompletedLog.entries(in: result.text), removed: result.removed)
            )
        }
    }

    private func appendCompletedSync(
        exactLine: String,
        in source: FolderSource
    ) -> Result<[CompletedEntry], Error> {
        readModifyWriteSync(
            fileName: Self.completedFileName,
            missingAsEmpty: true,
            in: source
        ) { currentText in
            let updatedText = CompletedLog.appending(exactLine, to: currentText)
            return (newText: updatedText, value: CompletedLog.entries(in: updatedText))
        }
    }

    private func clearCompletedSync(in source: FolderSource) -> Result<[CompletedEntry], Error> {
        readModifyWriteSync(
            fileName: Self.completedFileName,
            missingAsEmpty: true,
            in: source
        ) { currentText in
            guard !currentText.isEmpty else {
                return (newText: "", value: [])
            }
            _ = try self.backup(text: currentText, label: "clear", prefix: "completed")
            return (newText: "", value: [])
        }
    }

    private static func isUserCancelled(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSUserCancelledError {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isUserCancelled(underlying)
        }
        return false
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
}
