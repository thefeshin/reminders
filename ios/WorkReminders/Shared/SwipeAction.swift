import Foundation

// MARK: - SwipeAction

enum SwipeAction: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case markDone
    case delete
    case edit
    case none

    var id: String { rawValue }

    var label: String {
        switch self {
        case .markDone: return "Mark Done"
        case .delete: return "Delete"
        case .edit: return "Edit"
        case .none: return "None"
        }
    }

    var systemImage: String {
        switch self {
        case .markDone: return "checkmark"
        case .delete: return "trash"
        case .edit: return "pencil"
        case .none: return "nosign"
        }
    }
}

// MARK: - SwipeOutcome & Pure Physics

enum SwipeOutcome: Equatable, Sendable {
    case commit
    case cancel
}

enum SwipePhysics {
    static let commitThresholdFraction: Double = 0.40
    static let commitFlingVelocity: Double = 800
    static let rubberBandStartFraction: Double = 0.60
    static let noneMaxOffset: Double = 12
    static let horizontalLockRatio: Double = 1.5
}

/// Pure decision function for whether releasing a horizontal swipe commits its action or snaps back.
/// - Parameters:
///   - translation: Signed horizontal finger translation in points (+right, -left).
///   - velocity: Signed horizontal release velocity in points/second (+right, -left).
///   - width: Total row width in points.
///   - action: Action configured for the swipe direction.
func swipeOutcome(
    translation: Double,
    velocity: Double,
    width: Double,
    action: SwipeAction
) -> SwipeOutcome {
    guard action != .none,
          width.isFinite, width > 0,
          translation.isFinite, velocity.isFinite,
          translation != 0 else {
        return .cancel
    }

    let isRight = translation > 0
    // A fast fling in the opposite direction cancels even if the finger is still past 40 %.
    let isOpposingFling = isRight
        ? (velocity < -SwipePhysics.commitFlingVelocity)
        : (velocity > SwipePhysics.commitFlingVelocity)
    if isOpposingFling {
        return .cancel
    }

    // A fast fling in the swipe direction commits regardless of distance.
    let isCommitFling = isRight
        ? (velocity > SwipePhysics.commitFlingVelocity)
        : (velocity < -SwipePhysics.commitFlingVelocity)
    if isCommitFling {
        return .commit
    }

    if abs(translation) >= width * SwipePhysics.commitThresholdFraction {
        return .commit
    }

    return .cancel
}

/// Direction-lock predicate for `gestureRecognizerShouldBegin`: horizontal velocity must clearly
/// dominate vertical velocity (`|vx| > 1.5 * |vy|`).
func shouldBeginHorizontalSwipe(vx: Double, vy: Double) -> Bool {
    guard vx.isFinite, vy.isFinite else { return false }
    return abs(vx) > SwipePhysics.horizontalLockRatio * abs(vy)
}

/// Maps raw finger translation to rendered card offset:
/// - `.none` gets light asymptotic resistance capped below 12 pt.
/// - Active actions track 1:1 up to 60 % of `width`, then smoothly rubber-band.
func swipeVisualOffset(
    rawTranslation: Double,
    width: Double,
    action: SwipeAction
) -> Double {
    guard rawTranslation.isFinite, width.isFinite, width > 0, rawTranslation != 0 else {
        return 0
    }
    let sign = rawTranslation >= 0 ? 1.0 : -1.0
    let distance = abs(rawTranslation)

    if action == .none {
        let cap = SwipePhysics.noneMaxOffset
        let resisted = cap * distance / (distance + cap * 4.0)
        return sign * resisted
    }

    let limit = width * SwipePhysics.rubberBandStartFraction
    if distance <= limit {
        return rawTranslation
    }

    let excess = distance - limit
    let maxExtra = width * 0.25
    let damped = (0.35 * excess * maxExtra) / (maxExtra + 0.35 * excess)
    return sign * (limit + damped)
}

// MARK: - Debug Demo Spec

struct SwipeDemoSpec: Equatable, Sendable {
    enum Direction: String, Equatable, Sendable {
        case left
        case right
    }

    let reminderID: String
    let direction: Direction
    let fraction: Double

    /// Parses `<reminder id>:<left|right>:<fraction 0-1>`.
    static func parse(_ raw: String) -> SwipeDemoSpec? {
        guard let lastColon = raw.lastIndex(of: ":") else { return nil }
        let fractionStr = String(raw[raw.index(after: lastColon)...])
        let beforeFraction = raw[..<lastColon]
        guard let prevColon = beforeFraction.lastIndex(of: ":") else { return nil }
        let dirStr = String(beforeFraction[beforeFraction.index(after: prevColon)...]).lowercased()
        let id = String(beforeFraction[..<prevColon])

        guard !id.isEmpty,
              let direction = Direction(rawValue: dirStr),
              let fraction = Double(fractionStr),
              fraction.isFinite else {
            return nil
        }

        let clamped = min(max(fraction, 0), 1)
        return SwipeDemoSpec(reminderID: id, direction: direction, fraction: clamped)
    }
}
