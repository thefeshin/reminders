import Foundation

enum SyncProvider: String, Equatable, Hashable, Sendable {
    case iCloud
    case oneDrive
    case googleDrive
    case dropbox
    case local

    /// Display name for Mac Settings › SYNC FOLDER.
    var macDisplayName: String {
        switch self {
        case .iCloud: return "iCloud Drive"
        case .oneDrive: return "OneDrive"
        case .googleDrive: return "Google Drive"
        case .dropbox: return "Dropbox"
        case .local: return "On this Mac"
        }
    }

    /// Display name for iPhone UI.
    var iosDisplayName: String {
        switch self {
        case .iCloud: return "iCloud Drive"
        case .oneDrive: return "OneDrive"
        case .googleDrive: return "Google Drive"
        case .dropbox: return "Dropbox"
        case .local: return "Folder"
        }
    }

    /// Provider name used inside status sentences ("Synced with <name>", "Uploading to <name>…").
    /// Falls back to `"the cloud"` when the provider is unknown.
    var cloudStatusName: String {
        switch self {
        case .iCloud: return "iCloud"
        case .oneDrive: return "OneDrive"
        case .googleDrive: return "Google Drive"
        case .dropbox: return "Dropbox"
        case .local: return "the cloud"
        }
    }

    /// Short title-case provider prefix ("<name> upload failed", "<name> conflict", "<name>: <error>").
    var cloudStatusPrefix: String {
        switch self {
        case .iCloud: return "iCloud"
        case .oneDrive: return "OneDrive"
        case .googleDrive: return "Google Drive"
        case .dropbox: return "Dropbox"
        case .local: return "Cloud"
        }
    }

    /// Sentence-initial provider subject ("<name> didn't deliver…", "<name> has conflicting versions…").
    var cloudStatusSubject: String {
        switch self {
        case .iCloud: return "iCloud"
        case .oneDrive: return "OneDrive"
        case .googleDrive: return "Google Drive"
        case .dropbox: return "Dropbox"
        case .local: return "The cloud"
        }
    }

    /// SF Symbol for folder rows on Mac.
    var macSymbolName: String {
        switch self {
        case .iCloud: return "icloud"
        case .oneDrive, .googleDrive, .dropbox: return "cloud"
        case .local: return "folder"
        }
    }

    /// Detects the sync provider from a symlink-resolved filesystem path.
    /// Pure function: does not touch the filesystem.
    static func detect(path: String, home: String = NSHomeDirectory()) -> SyncProvider {
        let normalizedPath = normalizePath(path)
        guard !normalizedPath.isEmpty else { return .local }
        let normalizedHome = normalizePath(home)

        // 1. Paths inside the user's home directory (macOS standard cloud mounts).
        if !normalizedHome.isEmpty, hasPathPrefix(normalizedPath, prefix: normalizedHome) {
            let relative: String
            if normalizedPath == normalizedHome {
                relative = ""
            } else {
                let dropCount = normalizedHome == "/" ? 1 : normalizedHome.count + 1
                relative = String(normalizedPath.dropFirst(dropCount))
            }

            if hasPathPrefix(relative, prefix: "Library/Mobile Documents/com~apple~CloudDocs") {
                return .iCloud
            }

            if hasPathPrefix(relative, prefix: "Library/CloudStorage") {
                if relative == "Library/CloudStorage" {
                    return .local
                }
                let afterRoot = String(relative.dropFirst("Library/CloudStorage/".count))
                let mountName = afterRoot.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: true)
                    .first
                    .map(String.init) ?? ""
                return detectCloudStorageMount(mountName)
            }

            if hasPathPrefix(relative, prefix: "Dropbox") {
                return .dropbox
            }
        }

        // 2. iOS iCloud Drive paths (/private/var/mobile/... or /var/mobile/...).
        let iosCloudDocsPrefixes = [
            "/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs",
            "/var/mobile/Library/Mobile Documents/com~apple~CloudDocs",
        ]
        for prefix in iosCloudDocsPrefixes where hasPathPrefix(normalizedPath, prefix: prefix) {
            return .iCloud
        }

        // 3. iOS CloudStorage root (/private/var/mobile/Library/CloudStorage/... or /var/mobile/Library/CloudStorage/...).
        let iosCloudStoragePrefixes = [
            "/private/var/mobile/Library/CloudStorage",
            "/var/mobile/Library/CloudStorage",
        ]
        for prefix in iosCloudStoragePrefixes where hasPathPrefix(normalizedPath, prefix: prefix) {
            if normalizedPath == prefix {
                return .local
            }
            let afterRoot = String(normalizedPath.dropFirst(prefix.count + 1))
            let mountName = afterRoot.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: true)
                .first
                .map(String.init) ?? ""
            return detectCloudStorageMount(mountName)
        }

        // 4. iOS File Provider storage paths (e.g. AppGroup/.../File Provider Storage/... or PluginKitPlugin/...).
        let lowerPath = normalizedPath.lowercased()
        let fileProviderMarkers = [
            "/file provider storage/",
            "/fileprovider/",
            "/pluginkitplugin/",
        ]
        if fileProviderMarkers.contains(where: { lowerPath.contains($0) }) {
            return detectFileProviderHint(inLowercasedPath: lowerPath)
        }

        return .local
    }

    private static func normalizePath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        var collapsed = trimmed
        while collapsed.contains("//") {
            collapsed = collapsed.replacingOccurrences(of: "//", with: "/")
        }
        while collapsed.count > 1 && collapsed.hasSuffix("/") {
            collapsed.removeLast()
        }
        return collapsed
    }

    private static func hasPathPrefix(_ path: String, prefix: String) -> Bool {
        if prefix == "/" {
            return path.hasPrefix("/")
        }
        return path == prefix || path.hasPrefix(prefix + "/")
    }

    private static func detectCloudStorageMount(_ mountName: String) -> SyncProvider {
        let lower = mountName.lowercased()
        if lower.hasPrefix("onedrive") {
            return .oneDrive
        }
        if lower.hasPrefix("googledrive") || lower.hasPrefix("google drive") {
            return .googleDrive
        }
        if lower.hasPrefix("dropbox") {
            return .dropbox
        }
        if lower.hasPrefix("icloud") {
            return .iCloud
        }
        return .local
    }

    private static func detectFileProviderHint(inLowercasedPath lower: String) -> SyncProvider {
        if lower.contains("com~apple~clouddocs") || lower.contains("com.apple.clouddocs") {
            return .iCloud
        }
        if lower.contains("onedrive") || lower.contains("com.microsoft.skydrive") {
            return .oneDrive
        }
        if lower.contains("googledrive") || lower.contains("google drive") || lower.contains("com.google.drive") {
            return .googleDrive
        }
        if lower.contains("dropbox") || lower.contains("com.getdropbox") {
            return .dropbox
        }
        return .local
    }
}
