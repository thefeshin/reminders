import Combine
import SwiftUI
import UIKit

// MARK: - SwipeRowCoordinator

@MainActor
final class SwipeRowCoordinator: ObservableObject {
    @Published private(set) var activeRowID: String?
    @Published private(set) var resetNonce: Int = 0

    func claim(_ id: String) {
        if activeRowID != id {
            activeRowID = id
        }
    }

    func release(_ id: String) {
        if activeRowID == id {
            activeRowID = nil
        }
    }

    func resetAll() {
        guard activeRowID != nil else { return }
        activeRowID = nil
        resetNonce &+= 1
    }
}

// MARK: - SwipeRowAction

struct SwipeRowAction {
    enum Behavior {
        case dismissOffScreen
        case springBack
    }

    let kind: SwipeAction
    let label: String
    let accessibilityLabel: String
    let systemImage: String
    let color: Color
    let behavior: Behavior
    let perform: () -> Void

    static let none = SwipeRowAction(
        kind: .none,
        label: "",
        accessibilityLabel: "",
        systemImage: "",
        color: .clear,
        behavior: .springBack,
        perform: {}
    )

    static func forReminder(
        _ action: SwipeAction,
        onMarkDone: @escaping () -> Void,
        onDelete: @escaping () -> Void,
        onEdit: @escaping () -> Void
    ) -> SwipeRowAction {
        switch action {
        case .markDone:
            return SwipeRowAction(
                kind: .markDone,
                label: "Mark Done",
                accessibilityLabel: "Mark Done",
                systemImage: "checkmark",
                color: .wrSuccess,
                behavior: .dismissOffScreen,
                perform: onMarkDone
            )
        case .delete:
            return SwipeRowAction(
                kind: .delete,
                label: "Delete",
                accessibilityLabel: "Delete",
                systemImage: "trash",
                color: .wrOverdue,
                behavior: .dismissOffScreen,
                perform: onDelete
            )
        case .edit:
            return SwipeRowAction(
                kind: .edit,
                label: "Edit",
                accessibilityLabel: "Edit",
                systemImage: "pencil",
                color: .wrAccent,
                behavior: .springBack,
                perform: onEdit
            )
        case .none:
            return .none
        }
    }

    static func restore(perform: @escaping () -> Void) -> SwipeRowAction {
        SwipeRowAction(
            kind: .markDone,
            label: "Restore",
            accessibilityLabel: "Restore",
            systemImage: "arrow.uturn.backward",
            color: .wrAccent,
            behavior: .dismissOffScreen,
            perform: perform
        )
    }

    static func deletePermanently(perform: @escaping () -> Void) -> SwipeRowAction {
        SwipeRowAction(
            kind: .delete,
            label: "Delete",
            accessibilityLabel: "Delete Permanently",
            systemImage: "trash",
            color: .wrOverdue,
            behavior: .dismissOffScreen,
            perform: perform
        )
    }
}

// MARK: - SwipeableRow

struct SwipeableRow<Header: View, ExpandedContent: View, ContextMenuContent: View>: View {
    let id: String
    @ObservedObject var coordinator: SwipeRowCoordinator
    let isEnabled: Bool
    let isExpanded: Bool
    let leftAction: SwipeRowAction
    let rightAction: SwipeRowAction
    let resetKey: String
    let demoSpec: SwipeDemoSpec?
    @ViewBuilder let header: () -> Header
    @ViewBuilder let expandedContent: () -> ExpandedContent
    @ViewBuilder let contextMenu: () -> ContextMenuContent

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var rowWidth: CGFloat = 0
    @State private var dragOffset: CGFloat = 0
    @State private var hasCrossedCommitThreshold = false
    @State private var isCommitting = false
    @State private var commitHapticTrigger = 0
    @State private var cancelHapticTrigger = 0
    @State private var commitTask: Task<Void, Never>?

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
    }

    private var springBackAnimation: Animation {
        reduceMotion
            ? .easeOut(duration: 0.16)
            : .spring(response: 0.36, dampingFraction: 0.82)
    }

    private var dismissAnimation: Animation {
        reduceMotion
            ? .easeOut(duration: 0.14)
            : .easeIn(duration: 0.20)
    }

    private var iconScaleAnimation: Animation {
        reduceMotion
            ? .easeOut(duration: 0.12)
            : .spring(response: 0.24, dampingFraction: 0.65)
    }

    private var activeDemoOffset: CGFloat? {
        guard let demoSpec, rowWidth > 0 else { return nil }
        let sign: CGFloat = (demoSpec.direction == .left) ? -1 : 1
        return sign * rowWidth * CGFloat(demoSpec.fraction)
    }

    private var effectiveOffset: CGFloat {
        activeDemoOffset ?? dragOffset
    }

    private var effectiveIsCommitted: Bool {
        if let demoSpec {
            let action = (demoSpec.direction == .left) ? leftAction : rightAction
            return action.kind != .none && demoSpec.fraction >= SwipePhysics.commitThresholdFraction
        }
        return hasCrossedCommitThreshold
    }

    private var canInteract: Bool {
        isEnabled && !isCommitting && demoSpec == nil
    }

    private var rightAccessibilityName: String? {
        guard isEnabled, rightAction.kind != .none else { return nil }
        return rightAction.accessibilityLabel
    }

    private var leftAccessibilityName: String? {
        guard isEnabled, leftAction.kind != .none else { return nil }
        if leftAction.accessibilityLabel == rightAccessibilityName {
            return nil
        }
        return leftAction.accessibilityLabel
    }

    var body: some View {
        let offset = effectiveOffset
        let absOffset = abs(offset)
        let isSwiping = absOffset > 0.5
        let cardFillProgress: Double = isExpanded ? 1.0 : min(1.0, Double(absOffset) / 16.0)

        ZStack {
            if isSwiping {
                actionBackground(offset: offset)
            }

            VStack(alignment: .leading, spacing: 0) {
                header()
                    .padding(.horizontal, 14)
                    .padding(.top, 13)
                    .padding(.bottom, isExpanded ? 0 : 13)
                    .contentShape(Rectangle())
                    .gesture(
                        HorizontalSwipeGesture(
                            isEnabled: canInteract,
                            onBegan: handleDragBegan,
                            onChanged: handleDragChanged,
                            onEnded: handleDragEnded,
                            onCancelled: handleDragCancelled
                        )
                    )

                if isExpanded {
                    expandedContent()
                        .padding(.horizontal, 14)
                        .padding(.bottom, 13)
                }
            }
            .clipShape(cardShape)
            .background {
                ZStack {
                    if isSwiping && !isExpanded {
                        cardShape
                            .fill(Color.wrCanvas)
                    }
                    cardShape
                        .fill(Color.wrCard.opacity(cardFillProgress))
                        .shadow(
                            color: (colorScheme == .light && cardFillProgress > 0)
                                ? Color.black.opacity((isExpanded ? 0.06 : 0.05) * cardFillProgress)
                                : .clear,
                            radius: isExpanded ? 18 : 10,
                            x: 0,
                            y: isExpanded ? 8 : 3
                        )
                }
            }
            .overlay {
                cardShape
                    .strokeBorder(
                        (colorScheme == .dark && cardFillProgress > 0)
                            ? Color.wrHairline.opacity(cardFillProgress)
                            : .clear,
                        lineWidth: 0.5
                    )
            }
            .contentShape(.contextMenuPreview, cardShape)
            .contextMenu {
                contextMenu()
            }
            .offset(x: offset)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            if abs(newWidth - rowWidth) > 0.5 {
                rowWidth = newWidth
            }
        }
        .padding(.horizontal, 10)
        .sensoryFeedback(.impact(weight: .medium, intensity: 0.9), trigger: commitHapticTrigger)
        .sensoryFeedback(.impact(weight: .light, intensity: 0.5), trigger: cancelHapticTrigger)
        .modifier(OptionalAccessibilityActionModifier(name: rightAccessibilityName, action: rightAction.perform))
        .modifier(OptionalAccessibilityActionModifier(name: leftAccessibilityName, action: leftAction.perform))
        .onChange(of: coordinator.activeRowID) { _, activeID in
            if activeID != id && !isCommitting && dragOffset != 0 {
                snapBack()
            }
        }
        .onChange(of: coordinator.resetNonce) { _, _ in
            if !isCommitting && dragOffset != 0 {
                snapBack()
            }
        }
        .onChange(of: isEnabled) { _, enabled in
            if !enabled && !isCommitting && dragOffset != 0 {
                snapBack()
            }
        }
        .onChange(of: resetKey) { _, _ in
            if isCommitting || dragOffset != 0 {
                commitTask?.cancel()
                commitTask = nil
                isCommitting = false
                hasCrossedCommitThreshold = false
                dragOffset = 0
            }
        }
        .onDisappear {
            commitTask?.cancel()
            commitTask = nil
            coordinator.release(id)
        }
    }

    @ViewBuilder
    private func actionBackground(offset: CGFloat) -> some View {
        let isRight = offset > 0
        let action = isRight ? rightAction : leftAction

        if action.kind != .none {
            let revealed = min(abs(offset), max(rowWidth, abs(offset)))
            let thresholdDistance = max(1, rowWidth * CGFloat(SwipePhysics.commitThresholdFraction))
            let progress = min(1, revealed / thresholdDistance)
            let badgeOpacity = min(1, max(0, (revealed - 12) / 34))
            let committed = effectiveIsCommitted
            let iconScale: CGFloat = committed
                ? (reduceMotion ? 1.08 : 1.24)
                : (0.85 + 0.15 * progress)
            let edgeSlide: CGFloat = (1 - progress) * (isRight ? -10 : 10)

            ZStack(alignment: isRight ? .leading : .trailing) {
                cardShape
                    .fill(action.color)

                VStack(spacing: 4) {
                    Image(systemName: action.systemImage)
                        .font(.system(size: 18, weight: .semibold))
                        .scaleEffect(iconScale)
                        .animation(iconScaleAnimation, value: committed)

                    Text(action.label)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(Color.wrOnAccent)
                .fixedSize()
                .offset(x: edgeSlide)
                .opacity(badgeOpacity)
                .frame(width: max(0, revealed))
                .padding(.vertical, 8)
            }
            .clipShape(cardShape)
            .accessibilityHidden(true)
        }
    }

    // MARK: - Gesture Handling

    private func handleDragBegan() {
        guard canInteract else { return }
        coordinator.claim(id)
    }

    private func handleDragChanged(_ translationX: CGFloat, _ velocityX: CGFloat) {
        guard canInteract else { return }
        if coordinator.activeRowID != id {
            coordinator.claim(id)
        }

        let width = max(Double(rowWidth), 1)
        let action = (translationX >= 0) ? rightAction : leftAction
        let visual = swipeVisualOffset(
            rawTranslation: Double(translationX),
            width: width,
            action: action.kind
        )
        dragOffset = CGFloat(visual)

        if action.kind == .none {
            if hasCrossedCommitThreshold {
                hasCrossedCommitThreshold = false
            }
            return
        }

        let crossed = abs(Double(translationX)) >= width * SwipePhysics.commitThresholdFraction
        if crossed && !hasCrossedCommitThreshold {
            hasCrossedCommitThreshold = true
            commitHapticTrigger &+= 1
        } else if !crossed && hasCrossedCommitThreshold {
            hasCrossedCommitThreshold = false
            cancelHapticTrigger &+= 1
        }
    }

    private func handleDragEnded(_ translationX: CGFloat, _ velocityX: CGFloat) {
        guard canInteract else { return }
        let width = max(Double(rowWidth), 1)
        let action = (translationX >= 0) ? rightAction : leftAction
        let outcome = swipeOutcome(
            translation: Double(translationX),
            velocity: Double(velocityX),
            width: width,
            action: action.kind
        )

        guard outcome == .commit else {
            snapBack()
            return
        }

        // Fast fling can commit before crossing 40 %; fire the commit haptic once now.
        if !hasCrossedCommitThreshold {
            hasCrossedCommitThreshold = true
            commitHapticTrigger &+= 1
        }

        switch action.behavior {
        case .springBack:
            coordinator.release(id)
            hasCrossedCommitThreshold = false
            withAnimation(springBackAnimation) {
                dragOffset = 0
            }
            action.perform()

        case .dismissOffScreen:
            isCommitting = true
            let directionSign: CGFloat = (translationX >= 0) ? 1 : -1
            let offScreenOffset = directionSign * (max(rowWidth, 360) + 48)
            withAnimation(dismissAnimation) {
                dragOffset = offScreenOffset
            }
            commitTask?.cancel()
            commitTask = Task { @MainActor in
                let delayMs = reduceMotion ? 150 : 210
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled else { return }
                coordinator.release(id)
                action.perform()

                // If the row stays in the list (e.g. a repeating reminder whose due date
                // advanced, or an action that was skipped), restore cleanly to x = 0.
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled else { return }
                isCommitting = false
                hasCrossedCommitThreshold = false
                dragOffset = 0
            }
        }
    }

    private func handleDragCancelled() {
        guard !isCommitting else { return }
        snapBack()
    }

    private func snapBack() {
        coordinator.release(id)
        hasCrossedCommitThreshold = false
        withAnimation(springBackAnimation) {
            dragOffset = 0
        }
    }
}

// MARK: - Optional Accessibility Action

private struct OptionalAccessibilityActionModifier: ViewModifier {
    let name: String?
    let action: () -> Void

    func body(content: Content) -> some View {
        if let name {
            content.accessibilityAction(named: name, action)
        } else {
            content
        }
    }
}

// MARK: - UIKit Pan Gesture Representable

private struct HorizontalSwipeGesture: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    let onBegan: () -> Void
    let onChanged: (_ translationX: CGFloat, _ velocityX: CGFloat) -> Void
    let onEnded: (_ translationX: CGFloat, _ velocityX: CGFloat) -> Void
    let onCancelled: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(
            isEnabled: isEnabled,
            onBegan: onBegan,
            onChanged: onChanged,
            onEnded: onEnded,
            onCancelled: onCancelled
        )
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        pan.delaysTouchesBegan = false
        pan.isEnabled = isEnabled
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onBegan = onBegan
        context.coordinator.onChanged = onChanged
        context.coordinator.onEnded = onEnded
        context.coordinator.onCancelled = onCancelled
        if recognizer.isEnabled != isEnabled {
            recognizer.isEnabled = isEnabled
        }
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let translation = recognizer.translation(in: nil)
        let velocity = recognizer.velocity(in: nil)

        switch recognizer.state {
        case .began:
            context.coordinator.cancelPendingVerticalScrollPanIfNeeded()
            context.coordinator.onBegan()
            context.coordinator.onChanged(translation.x, velocity.x)
        case .changed:
            context.coordinator.onChanged(translation.x, velocity.x)
        case .ended:
            context.coordinator.clearTrackedScrollPan()
            context.coordinator.onEnded(translation.x, velocity.x)
        case .cancelled, .failed:
            context.coordinator.clearTrackedScrollPan()
            context.coordinator.onCancelled()
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled: Bool
        var onBegan: () -> Void
        var onChanged: (CGFloat, CGFloat) -> Void
        var onEnded: (CGFloat, CGFloat) -> Void
        var onCancelled: () -> Void
        private weak var trackedVerticalScrollPan: UIPanGestureRecognizer?

        init(
            isEnabled: Bool,
            onBegan: @escaping () -> Void,
            onChanged: @escaping (CGFloat, CGFloat) -> Void,
            onEnded: @escaping (CGFloat, CGFloat) -> Void,
            onCancelled: @escaping () -> Void
        ) {
            self.isEnabled = isEnabled
            self.onBegan = onBegan
            self.onChanged = onChanged
            self.onEnded = onEnded
            self.onCancelled = onCancelled
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled, let pan = gestureRecognizer as? UIPanGestureRecognizer else {
                clearTrackedScrollPan()
                return false
            }
            if isTouchInsideHorizontalScrollView(pan) {
                clearTrackedScrollPan()
                return false
            }
            let velocity = pan.velocity(in: nil)
            let allowed = shouldBeginHorizontalSwipe(vx: Double(velocity.x), vy: Double(velocity.y))
            if !allowed {
                clearTrackedScrollPan()
            }
            return allowed
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard gestureRecognizer.state == .possible else {
                return false
            }
            guard let scrollPan = otherGestureRecognizer as? UIPanGestureRecognizer,
                  let scrollView = scrollPan.view as? UIScrollView else {
                return false
            }
            if Self.isHorizontalScrollView(scrollView) {
                return false
            }
            if scrollView.isDecelerating {
                return false
            }
            let scrollTranslation = scrollPan.translation(in: scrollView)
            if abs(scrollTranslation.y) > 10 {
                return false
            }
            trackedVerticalScrollPan = scrollPan
            return true
        }

        func cancelPendingVerticalScrollPanIfNeeded() {
            guard let scrollPan = trackedVerticalScrollPan else { return }
            trackedVerticalScrollPan = nil
            guard scrollPan.state == .began || scrollPan.state == .changed else { return }
            let scrollTranslation = scrollPan.translation(in: scrollPan.view)
            if abs(scrollTranslation.y) <= 12 {
                scrollPan.isEnabled = false
                scrollPan.isEnabled = true
            }
        }

        func clearTrackedScrollPan() {
            trackedVerticalScrollPan = nil
        }

        private func isTouchInsideHorizontalScrollView(_ pan: UIPanGestureRecognizer) -> Bool {
            guard let view = pan.view else { return false }
            let location = pan.location(in: view)
            var current: UIView? = view.hitTest(location, with: nil)
            while let node = current {
                if let scrollView = node as? UIScrollView, Self.isHorizontalScrollView(scrollView) {
                    return true
                }
                current = node.superview
            }
            return false
        }

        private static func isHorizontalScrollView(_ scrollView: UIScrollView) -> Bool {
            if scrollView.contentSize.width > scrollView.bounds.width + 1 {
                return true
            }
            if scrollView.alwaysBounceHorizontal && !scrollView.alwaysBounceVertical {
                return true
            }
            return false
        }
    }
}
