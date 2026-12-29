import Foundation

enum CloudItemProbe: Equatable, Sendable {
    case notUbiquitous
    case current
    case notCurrent
    case failed(String)
}

enum CloudFreshness: Equatable, Sendable {
    case notCloud
    case current
    case timedOut
    case failed(String)
}

enum CloudUploadProbe: Equatable, Sendable {
    case notUbiquitous
    case uploaded
    case pending(isUploading: Bool)
    case failed(String)
}

enum CloudSyncFooter: Equatable, Sendable {
    case updated
    case uploading
    case notUploaded
    case uploadFailed(String)
    case downloadTimedOut
    case downloadFailed(String)
}

let cloudUploadGraceInterval: TimeInterval = 30

func cloudSyncFooter(
    download: CloudFreshness,
    upload: CloudUploadProbe,
    secondsSinceLastLocalWrite: TimeInterval?
) -> CloudSyncFooter? {
    if download == .notCloud && upload == .notUbiquitous {
        return nil
    }

    if case .failed(let message) = upload {
        return .uploadFailed(message)
    }

    switch download {
    case .failed(let message):
        return .downloadFailed(message)
    case .timedOut:
        return .downloadTimedOut
    case .current, .notCloud:
        break
    }

    if case .pending = upload {
        if let elapsed = secondsSinceLastLocalWrite, elapsed <= cloudUploadGraceInterval {
            return .uploading
        }
        return .notUploaded
    }

    return .updated
}

/// Polls `probe` until the item is current, not in iCloud, failed, or `timeout` elapsed.
/// Probes once immediately; sleeps `pollInterval` between probes.
func waitForCurrentCopy(
    timeout: TimeInterval,
    pollInterval: TimeInterval,
    probe: () -> CloudItemProbe,
    sleep: (TimeInterval) -> Void,
    now: () -> Date
) -> CloudFreshness {
    let start = now()
    let step = max(0, pollInterval)
    while true {
        switch probe() {
        case .notUbiquitous:
            return .notCloud
        case .current:
            return .current
        case .failed(let message):
            return .failed(message)
        case .notCurrent:
            let elapsed = now().timeIntervalSince(start)
            if elapsed >= timeout {
                return .timedOut
            }
            let remaining = timeout - elapsed
            let delay = step > 0 ? min(step, remaining) : remaining
            if delay <= 0 {
                return .timedOut
            }
            sleep(delay)
        }
    }
}
