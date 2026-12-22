// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import PDFKit
import SwiftUI

/// PDF view where, while placing, a box follows the pointer over any page (also while scrolling)
/// and a click fixes it; afterwards the stamp in the preview can be dragged elsewhere. Fractions refer to the visible, rotated crop box, as local/appearance.mjs expects.
public final class PlacementView: PDFView {
    public struct Placement: Sendable {
        public let page: Int
        public let x, y, width, height: Double

        public init(page: Int, x: Double, y: Double, width: Double, height: Double) { self.page = page; self.x = x; self.y = y; self.width = width; self.height = height }
    }
    private let marker = StampMarker()
    private var monitor: Any?
    private var size: CGFloat = 140
    private var onPlace: ((Placement) -> Void)?
    private var onCancel: (() -> Void)?
    public var isPlacing: Bool { monitor != nil }

    public func startPlacing(size: CGFloat, name: String, brand: String, time: String?, logo: NSImage?, icp: Bool,
                      onPlace: @escaping (Placement) -> Void, onCancel: @escaping () -> Void) {
        stopPlacing()
        self.size = size; self.onPlace = onPlace; self.onCancel = onCancel
        self.time = time
        marker.configure(name: name, brand: brand, time: time, logo: logo, icp: icp)
        marker.isHidden = true
        addSubview(marker)
        window?.acceptsMouseMovedEvents = true
        NSCursor.crosshair.push()
        // Local monitors run on the main thread; the box only carries the event across the isolation check.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
            let box = EventBox(event: event)
            return MainActor.assumeIsolated { () -> EventBox in
                guard let self, let event = box.event else { return box }
                return EventBox(event: self.handle(event)) // nil consumes the event
            }.event
        }
        follow(window?.mouseLocationOutsideOfEventStream)
    }

    /// The date line of the stamp being placed, kept when another certificate restyles it.
    private var time: String?
    /// Another certificate for a stamp already placed: the box dragged around shows its name and mark.
    public func restyle(name: String, brand: String, logo: NSImage?, icp: Bool) {
        marker.configure(name: name, brand: brand, time: time, logo: logo, icp: icp)
        marker.needsDisplay = true
    }

    public func stopPlacing() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        NSCursor.pop()
        marker.removeFromSuperview()
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .keyDown where event.keyCode == 53: // Esc
            stopPlacing(); onCancel?(); return nil
        case .scrollWheel:
            // After the scroll is applied, keep the box under the pointer, on whichever page is there now.
            DispatchQueue.main.async { [weak self] in self?.follow(self?.window?.mouseLocationOutsideOfEventStream) }
            return event
        case .mouseMoved:
            follow(event.locationInWindow); return event
        case .leftMouseDown:
            guard event.window === window, let placement = placement(at: event.locationInWindow) else { return event }
            let done = onPlace
            stopPlacing(); done?(placement)
            return nil
        default:
            return event
        }
    }

    private struct Geometry {
        let page: PDFPage
        let pageRect: NSRect
        let frame: NSRect
        let fraction: CGSize
    }

    private func geometry(_ windowPoint: NSPoint?) -> Geometry? {
        guard let windowPoint else { return nil }
        let point = convert(windowPoint, from: nil)
        guard bounds.contains(point), let page = page(for: point, nearest: false) else { return nil }
        let box = page.bounds(for: .cropBox), rect = convert(box, from: page)
        let rotated = page.rotation % 180 != 0
        let dw = rotated ? box.height : box.width, dh = rotated ? box.width : box.height
        guard dw > 0, dh > 0, rect.width > 0, rect.height > 0 else { return nil }
        // Same size rule as the web page: the chosen width, shrunk to fit small pages.
        let width = min(size, dw * 0.85, dh * 200 / 52 * 0.85)
        let w = width * rect.width / dw, h = w * 52 / 200
        let x = min(max(point.x - w / 2, rect.minX), rect.maxX - w), y = min(max(point.y - h / 2, rect.minY), rect.maxY - h)
        return Geometry(page: page, pageRect: rect, frame: NSRect(x: x, y: y, width: w, height: h),
                        fraction: CGSize(width: width / dw, height: width * 52 / 200 / dh))
    }

    private func follow(_ windowPoint: NSPoint?) {
        guard let geometry = geometry(windowPoint) else { marker.isHidden = true; return }
        marker.frame = geometry.frame
        marker.isHidden = false
        marker.needsDisplay = true
    }

    // MARK: Dragging a placed stamp

    private var placed: Placement?
    private var dragMonitor: Any?
    private var grabOffset: NSPoint? // pointer minus stamp centre, in view coordinates, while dragging
    private var onGrab: (() -> Bool)?
    private var onMove: ((Placement) -> Void)?

    /// After a placement, the stamp in the preview can be dragged to another spot; dropping it calls onMove.
    /// onGrab returns false when the stamp cannot move now (a preview or signature is being prepared).
    public func allowDragging(_ placement: Placement, onGrab: @escaping () -> Bool, onMove: @escaping (Placement) -> Void) {
        clearPlaced()
        placed = placement; self.onGrab = onGrab; self.onMove = onMove
        window?.acceptsMouseMovedEvents = true
        dragMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp, .scrollWheel]) { [weak self] event in
            let box = EventBox(event: event)
            return MainActor.assumeIsolated { () -> EventBox in
                guard let self, let event = box.event else { return box }
                return EventBox(event: self.handleDrag(event)) // nil consumes the event
            }.event
        }
    }

    /// Whether a window point falls on the placed stamp, which is then dragged instead of the document.
    public func isOnPlacedStamp(_ locationInWindow: NSPoint) -> Bool {
        guard let placed, let frame = frame(of: placed) else { return false }
        return frame.contains(convert(locationInWindow, from: nil))
    }

    public func clearPlaced() {
        if let dragMonitor { NSEvent.removeMonitor(dragMonitor) }
        if grabOffset != nil { NSCursor.pop() }
        dragMonitor = nil; placed = nil; grabOffset = nil; onGrab = nil; onMove = nil
        if !isPlacing { marker.removeFromSuperview() }
    }

    /// Where a placement sits now, in view coordinates: the inverse of placement(at:).
    public func frame(of p: Placement) -> NSRect? {
        guard let page = document?.page(at: p.page - 1) else { return nil }
        let rect = convert(page.bounds(for: .cropBox), from: page)
        let w = p.width * rect.width, h = p.height * rect.height
        let y = isFlipped ? rect.minY + p.y * rect.height : rect.maxY - p.y * rect.height - h
        return NSRect(x: rect.minX + p.x * rect.width, y: y, width: w, height: h)
    }

    /// The window point where the stamp centre goes when the pointer is at `point` (view coordinates).
    private func centre(_ point: NSPoint, _ offset: NSPoint) -> NSPoint {
        convert(NSPoint(x: point.x - offset.x, y: point.y - offset.y), to: nil)
    }

    private func handleDrag(_ event: NSEvent) -> NSEvent? {
        guard event.window === window, let placed else { return event }
        let point = convert(event.locationInWindow, from: nil)
        if let offset = grabOffset {
            switch event.type {
            case .leftMouseDragged:
                follow(centre(point, offset)); return nil
            case .scrollWheel:
                DispatchQueue.main.async { [weak self] in
                    guard let self, let offset = self.grabOffset, let mouse = self.window?.mouseLocationOutsideOfEventStream else { return }
                    self.follow(self.centre(self.convert(mouse, from: nil), offset))
                }
                return event
            case .leftMouseUp:
                // Dropped off the pages: the stamp goes back where it was.
                let target = placement(at: centre(point, offset)) ?? placed
                let move = onMove
                clearPlaced(); move?(target)
                return nil
            default:
                return event
            }
        }
        guard let frame = frame(of: placed), bounds.contains(point), frame.contains(point) else { return event }
        switch event.type {
        case .mouseMoved:
            NSCursor.openHand.set(); return event
        case .leftMouseDown:
            guard onGrab?() == true else { return nil }
            grabOffset = NSPoint(x: point.x - frame.midX, y: point.y - frame.midY)
            marker.frame = frame; marker.isHidden = false; marker.needsDisplay = true
            addSubview(marker)
            NSCursor.closedHand.push()
            return nil
        default:
            return event
        }
    }

    /// Swaps in another version of the same PDF (the preview, the signed file, the original again) without
    /// moving the reader: same scale and same scroll offset, so the stamp is seen where it was clicked.
    public func replaceKeepingPosition(_ replacement: PDFDocument?) {
        let clip = documentView?.enclosingScrollView?.contentView
        let origin = clip?.bounds.origin, scale = scaleFactor, auto = autoScales
        autoScales = false
        document = replacement
        scaleFactor = scale
        layoutDocumentView()
        if let clip, let origin {
            clip.scroll(to: origin)
            documentView?.enclosingScrollView?.reflectScrolledClipView(clip)
        }
        autoScales = auto
    }

    /// Scroll offset of the visible area, for SelfCheck --check-keep-position.
    public var scrollOrigin: NSPoint? { documentView?.enclosingScrollView?.contentView.bounds.origin }

    /// Headless check (SelfCheck --check-placement): the placement a click at this window point would give.
    public func placement(at windowPoint: NSPoint, size: CGFloat) -> Placement? {
        self.size = size
        return placement(at: windowPoint)
    }

    private func placement(at windowPoint: NSPoint) -> Placement? {
        guard let g = geometry(windowPoint), let document, case let index = document.index(for: g.page), index != NSNotFound else { return nil }
        let x = (g.frame.minX - g.pageRect.minX) / g.pageRect.width
        let top = isFlipped ? g.frame.minY - g.pageRect.minY : g.pageRect.maxY - g.frame.maxY
        let y = top / g.pageRect.height
        return Placement(page: index + 1, x: min(max(0, x), 1 - g.fraction.width), y: min(max(0, y), 1 - g.fraction.height),
                         width: g.fraction.width, height: g.fraction.height)
    }
}

private struct EventBox: @unchecked Sendable { let event: NSEvent? }

/// Preview of the stamp while it follows the pointer. The real stamp, drawn by appearance.mjs, appears after the click.
final class StampMarker: NSView {
    private var name = "", brand = "", time: String?, logo: NSImage?, icp = false

    func configure(name: String, brand: String, time: String?, logo: NSImage?, icp: Bool) {
        self.name = name; self.brand = brand; self.time = time; self.logo = logo; self.icp = icp
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.withAlphaComponent(0.94).setFill()
        bounds.fill()
        let border = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
        border.setLineDash([4, 3], count: 2, phase: 0)
        NSColor.controlAccentColor.setStroke()
        border.stroke()
        // Units of the 200 × 52 stamp, as in appearance.mjs.
        let k = bounds.width / 200
        let mark: CGFloat = icp ? max(30, 24 / k) : 24
        if let logo {
            let height = icp ? mark * 3432 / 2834 : mark
            logo.draw(in: NSRect(x: (icp ? 7 : 9) * k, y: (52 - height) / 2 * k, width: mark * k, height: height * k))
        }
        let left = (7 + mark + 14) * k, muted = NSColor(red: 0.52, green: 0.57, blue: 0.61, alpha: 1)
        let small = NSFont.systemFont(ofSize: 5.8 * k), strong = NSFont.systemFont(ofSize: 8 * k, weight: .medium)
        let lines: [(String, NSFont, NSColor)] = [("Assinado digitalmente por", small, muted),
            (name, strong, NSColor(red: 0.24, green: 0.3, blue: 0.35, alpha: 1))] + (time.map { [($0, small, muted)] } ?? []) + [(brand, small, muted)]
        var y = (52 + (time == nil ? 26 : 34)) / 2 * k
        for (text, font, color) in lines {
            y -= font.pointSize * 1.35
            NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
                .draw(with: NSRect(x: left, y: y, width: bounds.width - left - 4 * k, height: font.pointSize * 1.4), options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])
        }
    }
}

/// Shows the shared PlacementView in SwiftUI (the Assinador's window and the OpenPEP signing sheet).
public struct PDFHost: NSViewRepresentable {
    public let view: PlacementView

    public init(view: PlacementView) { self.view = view }
    public func makeNSView(context: Context) -> PlacementView { view }
    public func updateNSView(_ nsView: PlacementView, context: Context) {}
}

/// The CPF after the colon stays out of the stamp, as in local/appearance.mjs.
public func certificateName(_ name: String) -> String {
    name.replacingOccurrences(of: #":\s*\d{11,14}\s*$"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
}
