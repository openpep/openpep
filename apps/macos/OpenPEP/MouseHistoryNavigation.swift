// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Observation
import SwiftUI

enum MouseHistoryDirection: Equatable {
    case back
    case forward

    init?(buttonNumber: Int) {
        switch buttonNumber {
        case 3: self = .back
        case 4: self = .forward
        default: return nil
        }
    }

    /// A finished swipe between pages, as in Safari: fingers moving right go back.
    init?(swipeAmount: CGFloat) {
        if swipeAmount > 0 { self = .back } else if swipeAmount < 0 { self = .forward } else { return nil }
    }

    /// Whether a scroll gesture should become a swipe between pages: the system setting is on, the
    /// first movement is clearly horizontal, and the content under the pointer does not itself
    /// scroll sideways.
    static func startsSwipe(deltaX: CGFloat, deltaY: CGFloat, trackingEnabled: Bool,
                            horizontallyScrollable: Bool) -> Bool {
        trackingEnabled && !horizontallyScrollable && abs(deltaX) > 0 && abs(deltaX) > abs(deltaY) * 2
    }
}

/// Back and forward inside the open page (the subjects of the patient's full summary) before the
/// app's own history, like the pages of a site before the browser's history.
@MainActor @Observable
final class InPageHistory {
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    @ObservationIgnored private var owner: AnyHashable?
    @ObservationIgnored private var back: () -> Void = {}
    @ObservationIgnored private var forward: () -> Void = {}

    func update(owner: AnyHashable, canGoBack: Bool, canGoForward: Bool,
                back: @escaping () -> Void, forward: @escaping () -> Void) {
        self.owner = owner
        self.back = back
        self.forward = forward
        if self.canGoBack != canGoBack { self.canGoBack = canGoBack }
        if self.canGoForward != canGoForward { self.canGoForward = canGoForward }
    }

    func clear(owner: AnyHashable) {
        guard self.owner == owner else { return }
        self.owner = nil
        back = {}
        forward = {}
        if canGoBack { canGoBack = false }
        if canGoForward { canGoForward = false }
    }

    /// Goes back inside the page; false when the page has nowhere to go back to.
    func goBack() -> Bool {
        guard canGoBack else { return false }
        back()
        return true
    }

    func goForward() -> Bool {
        guard canGoForward else { return false }
        forward()
        return true
    }
}

private struct InPageHistoryKey: EnvironmentKey {
    static let defaultValue: InPageHistory? = nil
}

extension EnvironmentValues {
    /// Set only around the main window's patient page; sheets and other readers keep their own history.
    var inPageHistory: InPageHistory? {
        get { self[InPageHistoryKey.self] }
        set { self[InPageHistoryKey.self] = newValue }
    }
}

/// The mouse's back and forward buttons, and the swipe between pages (two fingers on the trackpad,
/// one on the Magic Mouse) when the system setting "Swipe between pages" is on.
struct MouseHistoryNavigation: NSViewRepresentable {
    let canGoBack: Bool
    let canGoForward: Bool
    let onBack: () -> Void
    let onForward: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = WindowTrackingView(frame: .zero)
        view.onWindowChange = { [weak coordinator = context.coordinator] number in
            coordinator?.windowNumber = number
        }
        context.coordinator.install(for: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.canGoBack = canGoBack
        context.coordinator.canGoForward = canGoForward
        context.coordinator.onBack = onBack
        context.coordinator.onForward = onForward
        context.coordinator.install(for: nsView)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.removeMonitor()
    }

    final class Coordinator {
        nonisolated(unsafe) var windowNumber: Int?
        var canGoBack = false
        var canGoForward = false
        var onBack: () -> Void = {}
        var onForward: () -> Void = {}
        private var monitor: Any?
        private var swipeMonitor: Any?
        /// Whether the current scroll gesture was already judged (swipe or ordinary scroll).
        private var gestureDecided = false

        @MainActor
        func install(for view: NSView) {
            windowNumber = view.window?.windowNumber
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .otherMouseDown) { [weak self] event in
                guard let self, event.windowNumber == self.windowNumber,
                      let direction = MouseHistoryDirection(buttonNumber: event.buttonNumber) else {
                    return event
                }
                return self.go(direction) ? nil : event
            }
            swipeMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self else { return event }
                nonisolated(unsafe) let event = event
                return MainActor.assumeIsolated { self.handleScroll(event) } ? nil : event
            }
        }

        private func go(_ direction: MouseHistoryDirection) -> Bool {
            switch direction {
            case .back where canGoBack: onBack(); return true
            case .forward where canGoForward: onForward(); return true
            default: return false
            }
        }

        @MainActor
        private func handleScroll(_ event: NSEvent) -> Bool {
            guard event.windowNumber == windowNumber, event.window?.attachedSheet == nil,
                  event.momentumPhase.isEmpty else { return false }
            if event.phase == .began { gestureDecided = false; return false }
            guard event.phase == .changed, !gestureDecided else { return false }
            gestureDecided = true
            guard canGoBack || canGoForward,
                  MouseHistoryDirection.startsSwipe(deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY,
                      trackingEnabled: NSEvent.isSwipeTrackingFromScrollEventsEnabled,
                      horizontallyScrollable: Self.scrollsSideways(at: event)) else { return false }
            var finished = false
            event.trackSwipeEvent(options: [.lockDirection, .clampGestureAmount],
                                  dampenAmountThresholdMin: canGoForward ? -1 : 0,
                                  max: canGoBack ? 1 : 0) { [weak self] amount, phase, _, _ in
                guard phase == .ended, !finished, let direction = MouseHistoryDirection(swipeAmount: amount) else { return }
                finished = true
                _ = self?.go(direction)
            }
            return true
        }

        /// Content that scrolls sideways (a wide table, a long line) keeps the gesture for itself.
        @MainActor
        private static func scrollsSideways(at event: NSEvent) -> Bool {
            guard let content = event.window?.contentView else { return false }
            var view = content.hitTest(content.convert(event.locationInWindow, from: nil))
            while let current = view {
                if let scroll = current as? NSScrollView, let document = scroll.documentView,
                   document.frame.width > scroll.contentView.bounds.width + 1 {
                    return true
                }
                view = current.superview
            }
            return false
        }

        func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            if let swipeMonitor { NSEvent.removeMonitor(swipeMonitor) }
            monitor = nil
            swipeMonitor = nil
        }

        deinit { removeMonitor() }
    }
}

private final class WindowTrackingView: NSView {
    var onWindowChange: (Int?) -> Void = { _ in }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange(window?.windowNumber)
    }
}
