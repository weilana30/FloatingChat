import AppKit
import CoreGraphics

// Region picker: dims every screen, lets the user drag out a rectangle (cut out of the dim),
// and returns a CaptureTarget.region. Also provides RegionFlash, a brief outline shown at send time.

private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

private func displayID(of screen: NSScreen) -> CGDirectDisplayID {
    (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
}

private final class RegionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class RegionView: NSView {
    unowned let owner: RegionPicker
    let displayID: CGDirectDisplayID
    var sel: NSRect?
    private var dragging = false
    private var anchor = NSPoint.zero
    private var cursorPos: NSPoint?

    init(frame: NSRect, owner: RegionPicker, displayID: CGDirectDisplayID) {
        self.owner = owner; self.displayID = displayID
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with e: NSEvent) { cursorPos = convert(e.locationInWindow, from: nil) }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        owner.beganDrag(in: self)
        dragging = true; anchor = p; cursorPos = p
        sel = NSRect(origin: p, size: .zero)
        needsDisplay = true
    }

    override func mouseDragged(with e: NSEvent) {
        guard dragging else { return }
        let p = convert(e.locationInWindow, from: nil)
        cursorPos = p
        sel = NSRect(x: min(anchor.x, p.x), y: min(anchor.y, p.y), width: abs(anchor.x - p.x), height: abs(anchor.y - p.y)).intersection(bounds)
        needsDisplay = true
    }

    override func mouseUp(with e: NSEvent) {
        guard dragging else { return }
        dragging = false
        confirm()   // release confirms
    }

    private func confirm() {
        guard let r = sel, r.width >= 12, r.height >= 12 else { owner.finish(nil); return }
        // View is bottom-left origin; SCK wants top-left within the display.
        owner.finish(.region(displayID: displayID, rect: CGRect(x: r.minX, y: bounds.height - r.maxY, width: r.width, height: r.height).integral))
    }

    override func rightMouseDown(with e: NSEvent) { owner.finish(nil) }
    override func keyDown(with e: NSEvent) {
        if e.keyCode == 53 { owner.finish(nil) }
        else if e.keyCode == 36 || e.keyCode == 76 { if let r = sel, r.width >= 12, r.height >= 12 { confirm() } }
    }

    override func draw(_ dirty: NSRect) {
        let dim = NSBezierPath(rect: bounds)
        if let sel, sel.width > 0 || sel.height > 0 { dim.append(NSBezierPath(rect: sel)); dim.windingRule = .evenOdd }
        NSColor(white: 0, alpha: 0.25).setFill()
        dim.fill()
        guard let sel, sel.width > 0 || sel.height > 0 else { return }

        // Accent glow + 1pt white border.
        NSGraphicsContext.saveGraphicsState()
        let glow = NSShadow()
        glow.shadowColor = NSColor.controlAccentColor.withAlphaComponent(0.7)
        glow.shadowBlurRadius = 6; glow.shadowOffset = .zero
        glow.set()
        NSColor.white.setStroke()
        let border = NSBezierPath(rect: sel.insetBy(dx: -0.5, dy: -0.5)); border.lineWidth = 1; border.stroke()
        NSGraphicsContext.restoreGraphicsState()

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white]
        func pill(_ text: String, at o: NSPoint, fill: NSColor) {
            let ts = (text as NSString).size(withAttributes: attrs)
            let pr = NSRect(x: o.x, y: o.y, width: ts.width + 16, height: ts.height + 6)
            fill.setFill()
            NSBezierPath(roundedRect: pr, xRadius: pr.height / 2, yRadius: pr.height / 2).fill()
            (text as NSString).draw(at: NSPoint(x: pr.minX + 8, y: pr.minY + 3), withAttributes: attrs)
        }

        // Live size label near the cursor.
        let text = "\(Int(sel.width)) \u{00D7} \(Int(sel.height))"
        let w = (text as NSString).size(withAttributes: attrs).width + 16, hgt = (text as NSString).size(withAttributes: attrs).height + 6
        let cur = cursorPos ?? NSPoint(x: sel.maxX, y: sel.minY)
        var o = NSPoint(x: cur.x + 14, y: cur.y - 14 - hgt)
        if o.x + w > bounds.maxX - 4 { o.x = cur.x - 14 - w }
        if o.y < bounds.minY + 4 { o.y = cur.y + 14 }
        pill(text, at: o, fill: NSColor.black.withAlphaComponent(0.72))
    }
}

@MainActor
final class RegionPicker {
    static let shared = RegionPicker()
    private var completion: ((CaptureTarget?) -> Void)?
    private var panels: [RegionPanel] = []
    private var hidden: [NSWindow] = []

    var isOpen: Bool { completion != nil }

    func pick() async -> CaptureTarget? {
        guard Capture.hasPermission else { Capture.requestPermission(); return nil }
        if completion != nil { finish(nil) }
        return await withCheckedContinuation { cont in
            completion = { cont.resume(returning: $0) }
            hidden = NSApp.windows.filter { $0.isVisible && !($0 is RegionPanel) }
            hidden.forEach { $0.orderOut(nil) }
            for screen in NSScreen.screens {
                let p = RegionPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                p.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
                p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
                p.backgroundColor = .clear; p.isOpaque = false; p.hasShadow = false
                p.isReleasedWhenClosed = false
                let did = displayID(of: screen)
                let v = RegionView(frame: NSRect(origin: .zero, size: screen.frame.size), owner: self, displayID: did)
                p.contentView = v
                p.setFrame(screen.frame, display: true)
                p.alphaValue = 0
                p.makeKeyAndOrderFront(nil)
                p.makeFirstResponder(v)
                panels.append(p)
            }
            NSApp.activate(ignoringOtherApps: true)
            NSCursor.crosshair.set()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = reduceMotion ? 0 : 0.15
                panels.forEach { $0.animator().alphaValue = 1 }
            }
        }
    }

    func cancel() { finish(nil) }

    /// Clear any partial selection drawn on other screens.
    fileprivate func beganDrag(in view: RegionView) {
        for p in panels { if let v = p.contentView as? RegionView, v !== view { v.sel = nil; v.needsDisplay = true } }
    }

    fileprivate func finish(_ picked: CaptureTarget?) {
        guard let done = completion else { return }
        completion = nil
        let ps = panels; panels = []
        let restore = hidden; hidden = []
        let close = {
            ps.forEach { $0.close() }
            restore.forEach { $0.orderFrontRegardless() }
            done(picked)
        }
        if reduceMotion || ps.isEmpty { close(); return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            ps.forEach { $0.animator().alphaValue = 0 }
        }, completionHandler: { MainActor.assumeIsolated { close() } })
    }
}

// MARK: Flash

private final class OutlineView: NSView {
    override func draw(_ dirty: NSRect) {
        let r = bounds.insetBy(dx: 6, dy: 6)
        NSGraphicsContext.saveGraphicsState()
        let glow = NSShadow()
        glow.shadowColor = NSColor.controlAccentColor.withAlphaComponent(0.6)
        glow.shadowBlurRadius = 4; glow.shadowOffset = .zero; glow.set()
        NSColor.white.withAlphaComponent(0.9).setStroke()
        let p = NSBezierPath(rect: r); p.lineWidth = 1; p.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }
}

@MainActor
enum RegionFlash {
    private static var current: NSPanel?

    /// Briefly outlines `rect` (display points, top-left origin) on its display. Fade only under Reduce Motion.
    static func show(displayID: CGDirectDisplayID, rect: CGRect) {
        guard let screen = NSScreen.screens.first(where: { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID }) else { return }
        current?.close()
        let f = screen.frame
        let frame = NSRect(x: f.minX + rect.minX, y: f.maxY - rect.maxY, width: rect.width, height: rect.height).insetBy(dx: -6, dy: -6)
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.backgroundColor = .clear; p.isOpaque = false; p.hasShadow = false
        p.ignoresMouseEvents = true; p.isReleasedWhenClosed = false
        p.contentView = OutlineView(frame: NSRect(origin: .zero, size: frame.size))
        p.alphaValue = reduceMotion ? 0 : 1
        p.orderFrontRegardless()
        current = p
        NSAnimationContext.runAnimationGroup({ ctx in
            if reduceMotion {
                ctx.duration = 0.1; p.animator().alphaValue = 0.8
            } else {
                ctx.duration = 0.35; p.animator().alphaValue = 0
            }
        }, completionHandler: {
            MainActor.assumeIsolated {
                if reduceMotion {
                    NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; p.animator().alphaValue = 0 },
                                                         completionHandler: { MainActor.assumeIsolated { p.close(); if current === p { current = nil } } })
                } else { p.close(); if current === p { current = nil } }
            }
        })
    }
}
