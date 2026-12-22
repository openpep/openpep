// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import PDFKit

/// Viewing aids for the Assinador's document: whole-page fit, zoom steps and dragging to pan.
/// Kept apart from PlacementView, which the OpenPEP documents share.
@MainActor public enum PDFNavigation {
    public static let zoomSteps: [CGFloat] = [0.25, 0.33, 0.5, 0.67, 0.75, 0.9, 1, 1.25, 1.5, 2, 3, 4]

    /// The scale at which `page` fits entirely in the view, with a small margin; nil before the view has a size.
    public static func fitScale(_ view: PDFView, page: PDFPage) -> CGFloat? {
        let box = page.bounds(for: view.displayBox)
        let rotated = page.rotation % 180 != 0
        let (w, h) = rotated ? (box.height, box.width) : (box.width, box.height)
        let size = view.bounds.size
        guard w > 0, h > 0, size.width > 60, size.height > 60 else { return nil }
        let margin: CGFloat = 28
        return min((size.width - margin) / w, (size.height - margin) / h)
    }

    /// Shows the whole current page (the first, right after opening). Returns false if the view has no size yet.
    @discardableResult public static func fitPage(_ view: PDFView, page: PDFPage? = nil) -> Bool {
        guard let page = page ?? view.currentPage ?? view.document?.page(at: 0), let scale = fitScale(view, page: page) else { return false }
        view.autoScales = false
        view.scaleFactor = scale
        view.layoutDocumentView()
        view.go(to: PDFDestination(page: page, at: NSPoint(x: 0, y: page.bounds(for: view.displayBox).maxY)))
        return true
    }

    /// The next zoom step up or down from the current scale.
    public static func step(_ view: PDFView, up: Bool) {
        let current = view.scaleFactor
        let next = up ? zoomSteps.first { $0 > current * 1.01 } : zoomSteps.last { $0 < current * 0.99 }
        guard let next else { return }
        view.autoScales = false
        view.scaleFactor = next
    }
}

/// Dragging the document moves it, like the hand tool, except while the stamp is being placed.
@MainActor public final class PanByDragging {
    private var monitor: Any?
    private var last: NSPoint?

    public init(_ view: PlacementView) {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self, weak view] event in
            let box = PanEventBox(event: event)
            return MainActor.assumeIsolated { () -> PanEventBox in
                guard let self, let view, let event = box.event else { return box }
                return PanEventBox(event: self.handle(event, in: view))
            }.event
        }
    }

    /// Ends the dragging, for a view that goes away while the app keeps running (the Assinador inside OpenPEP).
    public func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if last != nil { NSCursor.pop() }
        monitor = nil; last = nil
    }

    private func handle(_ event: NSEvent, in view: PlacementView) -> NSEvent? {
        switch event.type {
        case .leftMouseDown:
            guard !view.isPlacing, !view.isOnPlacedStamp(event.locationInWindow), event.window === view.window, view.window?.attachedSheet == nil,
                  let clip = view.documentView?.enclosingScrollView?.contentView,
                  clip.bounds.contains(clip.convert(event.locationInWindow, from: nil)) else { return event }
            view.window?.makeFirstResponder(view)
            last = event.locationInWindow
            NSCursor.closedHand.push()
            return nil
        case .leftMouseDragged:
            guard let previous = last, let clip = view.documentView?.enclosingScrollView?.contentView else { return event }
            let dx = event.locationInWindow.x - previous.x, dy = event.locationInWindow.y - previous.y
            last = event.locationInWindow
            var origin = clip.bounds.origin
            origin.x -= dx
            origin.y += clip.isFlipped ? dy : -dy
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
            clip.enclosingScrollView?.reflectScrolledClipView(clip)
            return nil
        case .leftMouseUp:
            guard last != nil else { return event }
            last = nil
            NSCursor.pop()
            return nil
        default:
            return event
        }
    }
}

private struct PanEventBox: @unchecked Sendable { let event: NSEvent? }
