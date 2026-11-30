import AppKit
import Observation

// Live region frame: while the screen context is a region, a thin outline with corner handles sits exactly
// around it. Edges / corners resize, the pill on the top edge moves; everything else is click-through.
//
// Click-through approach: one borderless panel whose `ignoresMouseEvents` is true by default and is flipped
// to false only while a mouse-moved monitor (global + local) sees the pointer inside a grab zone (edge band,
// corner handle, pill). The interior therefore never swallows clicks, and during a drag the window keeps
// receiving events regardless of where the pointer goes.
//
// The panel belongs to this process, so every capture path (Capture.isOwn / own-window exclusion) leaves it
// out of screenshots.

private let pad: CGFloat = 8        // window margin around the region (room for the edge band + handles)
private let band: CGFloat = 6       // edge hit half-width
private let minSide: CGFloat = 40

private enum Zone { case move, left, right, top, bottom, topLeft, topRight, bottomLeft, bottomRight
    var cursor: NSCursor {
        switch self {
        case .move: return .openHand
        case .left, .right: return .resizeLeftRight
        case .top, .bottom: return .resizeUpDown
        default: return .crosshair
        }
    }
}

private final class FramePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class FrameView: NSView {
    var onBegin: ((Zone) -> Void)?
    var onDrag: ((Zone) -> Void)?
    var onEnd: (() -> Void)?
    var hover: Zone? { didSet { if hover != oldValue { needsDisplay = true } } }
    var active: Zone?

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var box: NSRect { bounds.insetBy(dx: pad, dy: pad) }

    func zone(at p: NSPoint) -> Zone? {
        let r = box
        // Pill (moves) wins over the top edge.
        if abs(p.x - r.midX) <= 22 && abs(p.y - r.maxY) <= 7 { return .move }
        let hc: CGFloat = 8
        let nearL = abs(p.x - r.minX) <= hc, nearR = abs(p.x - r.maxX) <= hc
        let nearB = abs(p.y - r.minY) <= hc, nearT = abs(p.y - r.maxY) <= hc
        if nearL && nearT { return .topLeft }
        if nearR && nearT { return .topRight }
        if nearL && nearB { return .bottomLeft }
        if nearR && nearB { return .bottomRight }
        let inX = p.x >= r.minX - band && p.x <= r.maxX + band, inY = p.y >= r.minY - band && p.y <= r.maxY + band
        if abs(p.x - r.minX) <= band && inY { return .left }
        if abs(p.x - r.maxX) <= band && inY { return .right }
        if abs(p.y - r.maxY) <= band && inX { return .top }
        if abs(p.y - r.minY) <= band && inX { return .bottom }
        return nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        zone(at: convert(point, from: superview)) == nil ? nil : self
    }

    override func mouseDown(with e: NSEvent) {
        guard let z = zone(at: convert(e.locationInWindow, from: nil)) else { return }
        active = z; hover = z
        z.cursor.set()
        onBegin?(z)
    }
    override func mouseDragged(with e: NSEvent) {
        guard let z = active else { return }
        (z == .move ? NSCursor.closedHand : z.cursor).set()
        onDrag?(z)
    }
    override func mouseUp(with e: NSEvent) {
        guard active != nil else { return }
        active = nil
        onEnd?()
    }

    override func draw(_ dirty: NSRect) {
        let r = box
        let lit = hover != nil || active != nil
        // Dark hairline outside, light line inside, so it reads on any background.
        NSColor(white: 0, alpha: lit ? 0.5 : 0.35).setStroke()
        let outer = NSBezierPath(rect: r.insetBy(dx: -1, dy: -1)); outer.lineWidth = 0.5; outer.stroke()
        NSColor(white: 1, alpha: lit ? 0.85 : 0.55).setStroke()
        let line = NSBezierPath(rect: r); line.lineWidth = 1
        if !lit { line.setLineDash([5, 3], count: 2, phase: 0) }
        line.stroke()

        // Corner handles.
        let hs: CGFloat = 6
        for c in [NSPoint(x: r.minX, y: r.minY), NSPoint(x: r.maxX, y: r.minY), NSPoint(x: r.minX, y: r.maxY), NSPoint(x: r.maxX, y: r.maxY)] {
            let h = NSRect(x: c.x - hs / 2, y: c.y - hs / 2, width: hs, height: hs)
            NSColor(white: 0, alpha: 0.5).setStroke()
            let o = NSBezierPath(roundedRect: h.insetBy(dx: -0.5, dy: -0.5), xRadius: 1.5, yRadius: 1.5); o.lineWidth = 0.5; o.stroke()
            NSColor(white: 1, alpha: lit ? 0.95 : 0.75).setFill()
            NSBezierPath(roundedRect: h, xRadius: 1.5, yRadius: 1.5).fill()
        }

        // Grab pill on the top edge, only while hovered / dragging.
        if lit {
            let p = NSRect(x: r.midX - 18, y: r.maxY - 4, width: 36, height: 8)
            NSColor(white: 0, alpha: 0.5).setStroke()
            let o = NSBezierPath(roundedRect: p.insetBy(dx: -0.5, dy: -0.5), xRadius: 4.5, yRadius: 4.5); o.lineWidth = 0.5; o.stroke()
            NSColor(white: 1, alpha: hover == .move || active == .move ? 0.95 : 0.8).setFill()
            NSBezierPath(roundedRect: p, xRadius: 4, yRadius: 4).fill()
        }
    }
}

private final class SizeLabelView: NSView {
    var text = "" { didSet { needsDisplay = true } }
    static let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white]
    override func draw(_ dirty: NSRect) {
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        let ts = (text as NSString).size(withAttributes: Self.attrs)
        (text as NSString).draw(at: NSPoint(x: (bounds.width - ts.width) / 2, y: (bounds.height - ts.height) / 2), withAttributes: Self.attrs)
    }
}

@MainActor
final class RegionFrame {
    static let shared = RegionFrame()

    private weak var model: ChatModel?
    private let panel: FramePanel
    private let view = FrameView(frame: .zero)
    private let labelPanel: FramePanel
    private let labelView = SizeLabelView(frame: NSRect(x: 0, y: 0, width: 80, height: 20))
    private var monitors: [Any] = []
    private var displayID: CGDirectDisplayID = 0
    private var cocoaRect = NSRect.zero       // current region, global Cocoa coords
    private var dragStartRect = NSRect.zero
    private var dragStartMouse = NSPoint.zero
    private var dragging = false
    private var glowOn = false
    private var fadeToken = 0

    private init() {
        panel = FramePanel(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        labelPanel = FramePanel(contentRect: labelView.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        for p in [panel, labelPanel] {
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .transient, .ignoresCycle]
            p.backgroundColor = .clear; p.isOpaque = false; p.hasShadow = false
            p.isReleasedWhenClosed = false; p.hidesOnDeactivate = false
            p.isExcludedFromWindowsMenu = true
            p.ignoresMouseEvents = true
        }
        panel.contentView = view
        labelPanel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        labelPanel.contentView = labelView

        view.onBegin = { [weak self] z in self?.begin(z) }
        view.onDrag = { [weak self] z in self?.drag(z) }
        view.onEnd = { [weak self] in self?.end() }
    }

    func owns(_ w: NSWindow) -> Bool { w === panel || w === labelPanel }

    func start(model: ChatModel) {
        self.model = model
        glowOn = ObservationGlow.shared.isShowing
        ObservationGlow.shared.onShowingChanged = { [weak self] on in
            MainActor.assumeIsolated { self?.glowOn = on; self?.sync() }
        }
        track()
        sync()
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved], handler: { [weak self] e in
            MainActor.assumeIsolated { self?.pointerMoved() }
            return e
        }) { monitors.append(m) }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync() }
        }
    }

    private func track() {
        guard let model else { return }
        withObservationTracking {
            _ = model.captureEnabled; _ = model.captureTarget
        } onChange: {
            DispatchQueue.main.async { MainActor.assumeIsolated { RegionFrame.shared.sync(); RegionFrame.shared.track() } }
        }
    }

    // MARK: Geometry

    private static func screen(for id: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }
    }

    private static func cocoaRect(_ id: CGDirectDisplayID, _ r: CGRect) -> NSRect? {
        guard let s = screen(for: id) else { return nil }
        return NSRect(x: s.frame.minX + r.minX, y: s.frame.maxY - r.maxY, width: r.width, height: r.height)
    }

    /// Re-evaluates visibility / position from the model and the glow. Called on model/glow changes and when the picker opens/closes.
    /// The frame is shown exactly when the region's observation glow is shown (or while a drag is in progress).
    func sync() {
        guard !dragging else { return }
        guard let model, model.captureEnabled, case .region(let d, let r) = model.captureTarget,
              !RegionPicker.shared.isOpen, glowOn, let cr = Self.cocoaRect(d, r) else { hide(); return }
        displayID = d; cocoaRect = cr
        let f = cr.insetBy(dx: -pad, dy: -pad)
        if panel.frame != f { panel.setFrame(f, display: true); view.needsDisplay = true }
        fadeIn()
    }

    private func fadeIn() {
        fadeToken += 1
        if panel.isVisible && panel.alphaValue >= 0.99 { return }
        if !panel.isVisible { panel.alphaValue = 0; panel.orderFrontRegardless() }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { panel.alphaValue = 1; return }
        NSAnimationContext.runAnimationGroup { $0.duration = 0.25; panel.animator().alphaValue = 1 }
    }

    private func hide() {
        panel.ignoresMouseEvents = true
        view.hover = nil
        labelPanel.orderOut(nil)
        guard panel.isVisible else { return }
        fadeToken += 1
        let tok = fadeToken
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { panel.orderOut(nil); return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; self.panel.animator().alphaValue = 0 },
                                             completionHandler: { MainActor.assumeIsolated { if tok == self.fadeToken { self.panel.orderOut(nil) } } })
    }

    // MARK: Pointer / hover

    private func pointerMoved() {
        guard panel.isVisible, glowOn, !dragging else { return }
        let p = NSEvent.mouseLocation
        let wp = view.convert(panel.convertPoint(fromScreen: p), from: nil)
        let z = panel.frame.contains(p) ? view.zone(at: wp) : nil
        view.hover = z
        panel.ignoresMouseEvents = (z == nil)
        z?.cursor.set()
    }

    // MARK: Drag

    private func begin(_ z: Zone) {
        dragging = true
        dragStartRect = cocoaRect
        dragStartMouse = NSEvent.mouseLocation
        showLabel()
    }

    private func drag(_ z: Zone) {
        guard let scr = Self.screen(for: displayID) else { return }
        let m = NSEvent.mouseLocation
        let b = scr.frame, s = dragStartRect
        var minX = s.minX, maxX = s.maxX, minY = s.minY, maxY = s.maxY
        let dx = m.x - dragStartMouse.x, dy = m.y - dragStartMouse.y
        func clamp(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat { min(max(v, lo), hi) }
        switch z {
        case .move:
            let nx = clamp(s.minX + dx, b.minX, b.maxX - s.width), ny = clamp(s.minY + dy, b.minY, b.maxY - s.height)
            minX = nx; maxX = nx + s.width; minY = ny; maxY = ny + s.height
        default:
            if [.left, .topLeft, .bottomLeft].contains(z) { minX = clamp(s.minX + dx, b.minX, s.maxX - minSide) }
            if [.right, .topRight, .bottomRight].contains(z) { maxX = clamp(s.maxX + dx, s.minX + minSide, b.maxX) }
            if [.bottom, .bottomLeft, .bottomRight].contains(z) { minY = clamp(s.minY + dy, b.minY, s.maxY - minSide) }
            if [.top, .topLeft, .topRight].contains(z) { maxY = clamp(s.maxY + dy, s.minY + minSide, b.maxY) }
        }
        cocoaRect = NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        panel.setFrame(cocoaRect.insetBy(dx: -pad, dy: -pad), display: true)
        view.needsDisplay = true
        ObservationGlow.shared.setLiveRegion(cocoaRect)
        showLabel()
    }

    private func showLabel() {
        labelView.text = "\(Int(cocoaRect.width.rounded())) \u{00D7} \(Int(cocoaRect.height.rounded()))"
        let ts = (labelView.text as NSString).size(withAttributes: SizeLabelView.attrs)
        let size = NSSize(width: ts.width + 16, height: ts.height + 6)
        let m = NSEvent.mouseLocation
        var o = NSPoint(x: m.x + 14, y: m.y - 14 - size.height)
        if let scr = Self.screen(for: displayID) {
            if o.x + size.width > scr.frame.maxX - 4 { o.x = m.x - 14 - size.width }
            if o.y < scr.frame.minY + 4 { o.y = m.y + 14 }
        }
        labelPanel.setFrame(NSRect(origin: o, size: size), display: true)
        labelView.frame = NSRect(origin: .zero, size: size)
        labelPanel.orderFrontRegardless()
    }

    private func end() {
        dragging = false
        labelPanel.orderOut(nil)
        guard let scr = Self.screen(for: displayID), let model else { ObservationGlow.shared.setLiveRegion(nil); sync(); return }
        let local = CGRect(x: cocoaRect.minX - scr.frame.minX, y: scr.frame.maxY - cocoaRect.maxY,
                           width: cocoaRect.width, height: cocoaRect.height).integral
        model.captureTarget = .region(displayID: displayID, rect: local)
        ObservationGlow.shared.setLiveRegion(nil)
        sync()
        pointerMoved()
    }
}
