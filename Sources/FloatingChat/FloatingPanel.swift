import AppKit
import SwiftUI

/// Content container: vibrancy body (rounded) plus, while anchored, a small arrow strip on top.
private final class PanelContainer: NSView {
    static let arrowW: CGFloat = 20
    let body = NSVisualEffectView()
    let arrow = NSVisualEffectView()
    // Glossy-glass layers: solid tint (thicker glass), top sheen, inner hairline; arrow gets a matching tint.
    private let tint = CALayer()
    private let sheen = CAGradientLayer()
    private let innerEdge = CALayer()
    private let arrowTint = CAShapeLayer()
    var inset: CGFloat = 0 { didSet { needsLayout = true } }
    var arrowX: CGFloat = 40 { didSet { needsLayout = true } }
    let nub = HideNubView(frame: .zero)
    /// Side whose edge the panel is snapped to (nil = no nub: anchored, tucked, or not snapped to a side).
    var nubSide: FloatingPanel.Side? { didSet { if nubSide != oldValue { nubChanged() } } }
    private var panelHover = false { didSet { if panelHover != oldValue { updateNub() } } }
    /// Mouse is within this distance (pt) of the edge-facing side of the panel.
    private static let nubBand: CGFloat = 44

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for v in [body, arrow] {
            v.material = .hudWindow
            v.blendingMode = .behindWindow
            v.state = .active
        }
        body.wantsLayer = true
        body.layer?.cornerRadius = 16
        body.layer?.cornerCurve = .continuous
        body.layer?.masksToBounds = true
        let h = FloatingPanel.arrowH + 1
        arrow.maskImage = NSImage(size: NSSize(width: Self.arrowW, height: h), flipped: false) { r in
            NSColor.black.setFill(); Self.arrowPath(r.width, h).fill()
            return true
        }
        arrow.wantsLayer = true
        body.layer?.borderWidth = 0.5
        sheen.startPoint = CGPoint(x: 0.5, y: 1); sheen.endPoint = CGPoint(x: 0.5, y: 0)   // layer coords: y up
        sheen.locations = [0, 0.4]
        sheen.cornerRadius = 15.5; sheen.cornerCurve = .continuous; sheen.masksToBounds = true
        innerEdge.cornerRadius = 15.5; innerEdge.cornerCurve = .continuous; innerEdge.borderWidth = 0.5
        body.layer?.addSublayer(tint); body.layer?.addSublayer(sheen); body.layer?.addSublayer(innerEdge)
        arrow.layer?.addSublayer(arrowTint)
        applyGlassColors()
        addSubview(body)
        addSubview(arrow)
        addSubview(nub)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError() }

    private static func arrowPath(_ w: CGFloat, _ h: CGFloat) -> NSBezierPath {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 0, y: 0))
        p.line(to: NSPoint(x: w, y: 0))
        p.line(to: NSPoint(x: w, y: 1))
        p.line(to: NSPoint(x: w / 2 + 1.2, y: h - 1.2))
        p.curve(to: NSPoint(x: w / 2 - 1.2, y: h - 1.2), controlPoint1: NSPoint(x: w / 2 + 0.5, y: h - 0.2), controlPoint2: NSPoint(x: w / 2 - 0.5, y: h - 0.2))
        p.line(to: NSPoint(x: 0, y: 1))
        p.close()
        return p
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyGlassColors() }

    private func applyGlassColors() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let tintColor = dark ? NSColor(srgbRed: 36/255, green: 38/255, blue: 44/255, alpha: 0.84)
                             : NSColor(srgbRed: 246/255, green: 246/255, blue: 248/255, alpha: 0.86)
        let sheenTop = NSColor.white.withAlphaComponent(dark ? 0.14 : 0.5)
        let inner = NSColor.white.withAlphaComponent(dark ? 0.35 : 0.7)
        let outer = NSColor.black.withAlphaComponent(dark ? 0.4 : 0.18)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        tint.backgroundColor = tintColor.cgColor
        arrowTint.fillColor = tintColor.cgColor
        sheen.colors = [sheenTop.cgColor, NSColor.white.withAlphaComponent(0).cgColor]
        innerEdge.borderColor = inner.cgColor
        body.layer?.borderColor = outer.cgColor
        CATransaction.commit()
    }

    private func nearEdge(_ p: NSPoint) -> Bool {
        guard let s = nubSide else { return false }
        return s == .left ? p.x <= Self.nubBand : p.x >= bounds.width - Self.nubBand
    }
    override func mouseEntered(with event: NSEvent) { panelHover = nearEdge(convert(event.locationInWindow, from: nil)) }
    override func mouseMoved(with event: NSEvent) { panelHover = nearEdge(convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { panelHover = false }

    private func nubChanged() {
        if let s = nubSide { nub.setEdge(s); needsLayout = true }
        panelHover = nubSide != nil && (window.map { w in
            w.frame.contains(NSEvent.mouseLocation) && nearEdge(convert(w.mouseLocationOutsideOfEventStream, from: nil))
        } ?? false)
        updateNub()
    }
    private func updateNub() { nub.setShown(nubSide != nil && panelHover) }

    override func layout() {
        super.layout()
        body.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - inset))
        let h = FloatingPanel.arrowH + 1
        arrow.frame = NSRect(x: arrowX - Self.arrowW / 2, y: bounds.height - FloatingPanel.arrowH - 1, width: Self.arrowW, height: h)
        let ns = HideNubView.size, nw = ns.width + HideNubView.widen
        let nx = nubSide == .left ? HideNubView.inset : bounds.width - HideNubView.inset - nw
        // Upper part of the edge side, so it never sits where the tuck tab appears (centred on the panel).
        let ny = max(body.frame.minY, body.frame.maxY - 56 - ns.height)
        nub.frame = NSRect(x: nx, y: ny, width: nw, height: ns.height)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let b = body.bounds
        tint.frame = b
        sheen.frame = b.insetBy(dx: 0.5, dy: 0.5)
        innerEdge.frame = b.insetBy(dx: 0.5, dy: 0.5)
        arrowTint.frame = arrow.bounds
        arrowTint.path = Self.arrowPath(Self.arrowW, h).cgPath
        CATransaction.commit()
    }
}

/// Small glass "hide to edge" nub overlaid inside the panel on its edge-facing side.
private final class HideNubView: NSView {
    static let size = NSSize(width: 10, height: 40)
    static let widen: CGFloat = 3
    static let inset: CGFloat = 4
    var onClick: (() -> Void)?
    private let glass = NSView()
    private let chevron = NSImageView()
    private var edge: FloatingPanel.Side = .right
    private var hovering = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        glass.wantsLayer = true
        glass.layer?.cornerRadius = 5
        glass.layer?.cornerCurve = .continuous
        glass.layer?.borderWidth = 0.5
        glass.layer?.shadowColor = NSColor.black.cgColor
        glass.layer?.shadowOpacity = 0.18
        glass.layer?.shadowRadius = 3
        glass.layer?.shadowOffset = CGSize(width: 0, height: -0.5)
        chevron.contentTintColor = NSColor.white.withAlphaComponent(0.9)
        addSubview(glass)
        addSubview(chevron)
        toolTip = "Hide to edge"
        alphaValue = 0
        isHidden = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
        paint()
    }
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }
    override func mouseEntered(with event: NSEvent) { setHover(true) }
    override func mouseExited(with event: NSEvent) { setHover(false) }

    func setEdge(_ s: FloatingPanel.Side) {
        edge = s
        let cfg = NSImage.SymbolConfiguration(pointSize: 8, weight: .semibold)
        chevron.image = NSImage(systemSymbolName: s == .right ? "chevron.right" : "chevron.left", accessibilityDescription: "Hide to edge")?.withSymbolConfiguration(cfg)
        needsLayout = true
    }

    private func paint() {
        glass.layer?.backgroundColor = NSColor.white.withAlphaComponent(hovering ? 0.3 : 0.18).cgColor
        glass.layer?.borderColor = NSColor.white.withAlphaComponent(hovering ? 0.6 : 0.45).cgColor
    }

    func setHover(_ on: Bool) {
        guard on != hovering else { return }
        hovering = on
        paint()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        // Our frame has room to widen on hover; the glass hugs the edge-facing side.
        let w = Self.size.width + (hovering ? Self.widen : 0)
        let gx: CGFloat = edge == .right ? bounds.width - w : 0
        glass.frame = NSRect(x: gx, y: 0, width: w, height: bounds.height)
        glass.layer?.shadowPath = CGPath(roundedRect: glass.bounds, cornerWidth: 5, cornerHeight: 5, transform: nil)
        let cs = chevron.image?.size ?? NSSize(width: 6, height: 8)
        chevron.frame = NSRect(x: glass.frame.midX - cs.width / 2, y: bounds.midY - cs.height / 2, width: cs.width, height: cs.height)
    }

    /// Fade in/out (0.15s); fades only, so Reduce Motion needs no special case.
    func setShown(_ on: Bool) {
        if on { isHidden = false }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            animator().alphaValue = on ? 1 : 0
        }, completionHandler: { [weak self] in
            guard let self, !on, self.alphaValue < 0.01 else { return }
            self.isHidden = true
            self.setHover(false)
        })
    }
}

/// The look of the tucked tab: a thin see-through glass capsule ("grabber") on the screen edge with three
/// drag-handle dots. Everything about its appearance lives here, so the design can be swapped without
/// touching the tuck behaviour. The view fills the tab window; `visibleWidth` is the part on screen.
final class TuckTabView: NSView {
    static let visibleWidth: CGFloat = 10        // part of the capsule on screen at rest
    static let hoverWidth: CGFloat = 14          // ... while hovered
    static let pillSize = NSSize(width: 24, height: 40)
    static let pad: CGFloat = 6                  // transparent room for the shadow (inward side)
    static var windowSize: NSSize { NSSize(width: hoverWidth + pad, height: pillSize.height + 16) }

    private let shadowHost = NSView()
    private let vev = NSVisualEffectView()
    private let overlay = NSView()
    private var dots: [NSView] = []
    private let badgeDot = NSView()
    private var side: FloatingPanel.Side = .left
    private var hovering = false
    private(set) var badge = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        shadowHost.wantsLayer = true
        shadowHost.layer?.shadowColor = NSColor.black.cgColor
        shadowHost.layer?.shadowOpacity = 0.15
        shadowHost.layer?.shadowRadius = 5
        shadowHost.layer?.shadowOffset = CGSize(width: 0, height: -1)
        vev.material = .hudWindow; vev.appearance = NSAppearance(named: .vibrantLight); vev.blendingMode = .behindWindow; vev.state = .active
        vev.wantsLayer = true
        vev.layer?.cornerRadius = 6
        vev.layer?.cornerCurve = .continuous
        vev.layer?.masksToBounds = true
        overlay.wantsLayer = true
        overlay.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
        for _ in 0..<3 {
            let d = NSView(); d.wantsLayer = true
            d.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.75).cgColor
            d.layer?.cornerRadius = 1.5
            dots.append(d)
        }
        badgeDot.wantsLayer = true
        badgeDot.alphaValue = 0
        addSubview(shadowHost)
        shadowHost.addSubview(vev)
        vev.addSubview(overlay)
        dots.forEach { vev.addSubview($0) }
        vev.addSubview(badgeDot)
        refreshAppearance()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refreshAppearance() }

    private func refreshAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            vev.layer?.borderColor = NSColor.white.withAlphaComponent(0.4).cgColor
            vev.layer?.borderWidth = 0.5
            badgeDot.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        }
    }

    func setSide(_ s: FloatingPanel.Side) { side = s; needsLayout = true }

    private func pillFrame() -> NSRect {
        let p = Self.pillSize, vis = hovering ? Self.hoverWidth : Self.visibleWidth
        let x: CGFloat = side == .left ? vis - p.width : bounds.width - vis
        return NSRect(x: x, y: (bounds.height - p.height) / 2, width: p.width, height: p.height)
    }

    override func layout() {
        super.layout()
        shadowHost.frame = pillFrame()
        vev.frame = shadowHost.bounds
        overlay.frame = vev.bounds
        // Round only the inward side (the screen-edge side is off-screen anyway).
        vev.layer?.maskedCorners = side == .left ? [.layerMaxXMinYCorner, .layerMaxXMaxYCorner] : [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        shadowHost.layer?.shadowPath = CGPath(roundedRect: shadowHost.bounds, cornerWidth: 6, cornerHeight: 6, transform: nil)
        let p = Self.pillSize
        let mid = (Self.visibleWidth + Self.hoverWidth) / 2   // dots centred between the rest and hover widths
        let cx = side == .left ? p.width - mid / 2 : mid / 2
        let ds: CGFloat = 3, gap: CGFloat = 3
        let top = p.height / 2 + (3 * ds + 2 * gap) / 2
        for (i, d) in dots.enumerated() {
            d.frame = NSRect(x: cx - ds / 2, y: top - ds - CGFloat(i) * (ds + gap), width: ds, height: ds)
        }
        let bd: CGFloat = 5
        badgeDot.frame = NSRect(x: cx - bd / 2, y: p.height - 5 - bd, width: bd, height: bd)
        badgeDot.layer?.cornerRadius = bd / 2
    }

    func setBadge(_ on: Bool) {
        guard on != badge else { return }
        badge = on
        NSAnimationContext.runAnimationGroup { $0.duration = 0.2; badgeDot.animator().alphaValue = on ? 1 : 0 }
    }

    func setHover(_ on: Bool) {
        guard on != hovering else { return }
        hovering = on
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = reduce ? 0.12 : 0.22
            ctx.timingFunction = reduce ? CAMediaTimingFunction(name: .easeOut) : CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1.25)
            shadowHost.animator().frame = pillFrame()
        }
        overlay.layer?.backgroundColor = NSColor.white.withAlphaComponent(on ? 0.22 : 0.12).cgColor
    }
}

/// The tab window shown while the panel is tucked against a screen edge. Hover -> peek, click -> open.
private final class TabPanel: NSPanel {
    var onHover: (() -> Void)?
    var onClick: (() -> Void)?
    private var hoverItem: DispatchWorkItem?
    /// False after a nub-click tuck until the mouse leaves the tab, so the tab under the cursor doesn't peek at once.
    private var armed = true
    private let tabView = TuckTabView(frame: NSRect(origin: .zero, size: TuckTabView.windowSize))

    static var size: NSSize { TuckTabView.windowSize }

    init() {
        super.init(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isOpaque = false; backgroundColor = .clear; hasShadow = false
        hidesOnDeactivate = false; isReleasedWhenClosed = false
        tabView.autoresizingMask = [.width, .height]
        contentView = tabView
        tabView.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }
    override var canBecomeKey: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func setSide(_ side: FloatingPanel.Side) { tabView.setSide(side) }
    func setBadge(_ on: Bool) { tabView.setBadge(on) }
    func hoverLook(_ on: Bool) { tabView.setHover(on) }
    /// Ignore hover-peek until the mouse has left the tab (only if it is currently over it).
    func disarmIfMouseOver() { armed = !frame.insetBy(dx: -4, dy: -4).contains(NSEvent.mouseLocation) }

    override func mouseEntered(with event: NSEvent) {
        tabView.setHover(true)
        hoverItem?.cancel()
        guard armed else { return }
        let w = DispatchWorkItem { [weak self] in self?.onHover?() }
        hoverItem = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: w)
    }
    override func mouseExited(with event: NSEvent) { armed = true; hoverItem?.cancel(); tabView.setHover(false) }
    override func mouseDown(with event: NSEvent) { hoverItem?.cancel(); onClick?() }
    override func orderOut(_ sender: Any?) { tabView.setHover(false); super.orderOut(sender) }
}

/// Floating, non-activating vibrancy panel with an animated bar <-> full mode switch.
/// Anchored to the menu-bar icon by default (with an arrow); can be dragged away (detach), snaps to
/// screen edges, and tucks into a slim tab only when the user pushes it into a left/right edge.
final class FloatingPanel: NSPanel, NSWindowDelegate {
    enum Side: String { case left, right }
    static let barHeight: CGFloat = 90
    static let arrowH: CGFloat = 8
    private static let snapDistance: CGFloat = 80
    private static let snapMargin: CGFloat = 8
    private static let detachDistance: CGFloat = 20

    private let model: ChatModel
    private let defaults = UserDefaults.standard
    private let container = PanelContainer(frame: .zero)
    private var fullHeight: CGFloat
    private var expanded: Bool
    private var animating = false
    private var barH: CGFloat = FloatingPanel.barHeight
    private var animToken = 0
    /// Extra window width currently added for the push-style sidebar, and the side it grew toward.
    private var sidebarGrown: CGFloat = 0
    private var sidebarGrowLeft = true
    private var goalFrame = NSRect.zero
    static let sidebarWidth: CGFloat = 208
    private var baseFrame: NSRect { programmatic > 0 ? goalFrame : frame }

    /// Screen frame of the status item's button (set by AppDelegate).
    var anchorProvider: (() -> NSRect?)?
    private(set) var detached: Bool { didSet { syncNub() } }
    private var side: Side? { didSet { syncNub() } }
    private(set) var tucked = false { didSet { syncNub() } }
    private var inset: CGFloat
    private var zoomedFill = false { didSet { syncNub() } }
    private var preZoom: (frame: NSRect, expanded: Bool, detached: Bool, side: Side?, inset: CGFloat, grown: CGFloat, growLeft: Bool, fullHeight: CGFloat)?
    private var programmatic = 0
    private var dragActive = false { didSet { syncNub() } }
    private var pendingDrag: (p: NSPoint, t: CFTimeInterval)?   // mouse-down on a draggable area, not yet moved
    private var dragGrab = NSPoint.zero                          // mouse offset inside the window
    private var dragSamples: [(t: CFTimeInterval, p: NSPoint)] = []   // raw mouse positions
    private var dragOver: (side: Side, amount: CGFloat)?         // raw distance pushed past a side edge
    private static let rubberBand: CGFloat = 0.35
    private static let pushTuckDistance: CGFloat = 40
    private static let flickTuckSpeed: CGFloat = 900
    // peek (hover-opened) state
    private(set) var peeking = false
    private var peekTimer: Timer?
    private var peekExitAt: CFTimeInterval?
    private var peekStart: CFTimeInterval = 0
    private var tabToken = 0
    /// Test override for the mouse position used by the peek logic (nil = the real mouse).
    var debugMouse: NSPoint?
    private var releaseT: CFTimeInterval = 0
    var testLog: ((String) -> Void)?
    // spring driver
    private var springTimer: Timer?
    private var springHoldsProgrammatic = false
    private var springAlphaDriven = false
    private var hideToken = 0
    private let tabWin = TabPanel()
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    var tabWindowNumber: Int { tabWin.isVisible ? tabWin.windowNumber : 0 }
    var tabFrame: NSRect { tabWin.frame }
    func setTabBadge(_ on: Bool) { tabWin.setBadge(on) }
    var arrowX: CGFloat { container.arrowX }

    /// The hide nub shows only while detached, snapped to a left/right edge, not tucked and not being dragged.
    private func syncNub() { container.nubSide = (detached && !tucked && !dragActive && !zoomedFill) ? side : nil }

    init(model: ChatModel) {
        self.model = model
        let d = UserDefaults.standard
        let h = d.double(forKey: "panel.v2.fullHeight")
        let w = d.double(forKey: "panel.v2.width")
        _ = (h, w)
        let width: CGFloat = 340   // always launch at minimum full-mode size
        fullHeight = 280
        expanded = model.isExpanded
        // Always launch anchored under the icon (forget last session's placement).
        ["panel.v3.detached", "panel.v3.detTopLeft", "panel.v3.edge"].forEach { d.removeObject(forKey: $0) }
        detached = false
        inset = detached ? 0 : Self.arrowH
        side = Side(rawValue: d.string(forKey: "panel.v3.edge") ?? "")
        let height = (expanded ? fullHeight : Self.barHeight) + inset

        var topLeft = NSPoint.zero
        if detached, let s = d.string(forKey: "panel.v3.detTopLeft"), NSScreen.screens.contains(where: { $0.frame.contains(NSPointFromString(s)) }) {
            topLeft = NSPointFromString(s)
        } else {
            detached = false; inset = Self.arrowH; side = nil
            if let vis = NSScreen.main?.visibleFrame { topLeft = NSPoint(x: vis.midX - width / 2, y: vis.maxY - 4) }
        }
        super.init(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                   styleMask: [.nonactivatingPanel, .titled, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        setFrameTopLeftPoint(topLeft)

        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        [.closeButton, .miniaturizeButton, .zoomButton].forEach { standardWindowButton($0)?.isHidden = true }
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isMovableByWindowBackground = false   // dragging is handled in sendEvent (velocity, push-to-tuck)
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        delegate = self
        applyLimits()

        let host = NSHostingView(rootView: ChatView(model: model))
        host.sizingOptions = []
        host.frame = container.body.bounds
        host.autoresizingMask = [.width, .height]
        container.body.addSubview(host)
        container.inset = inset
        container.arrow.alphaValue = detached ? 0 : 1
        contentView = container
        container.frame = NSRect(origin: .zero, size: frame.size)
        container.needsLayout = true
        updateArrow()

        model.panelDetached = detached
        model.onExpandedChange = { [weak self] in self?.setExpanded($0) }
        model.onInputHeightChange = { [weak self] h in self?.setBarHeight(h) }
        model.onSidebarChange = { [weak self] in self?.setSidebar($0) }
        model.onHide = { [weak self] in self?.hide() }
        model.onClose = { [weak self] in self?.hideAndResetPlacement() }
        model.onToggleZoom = { [weak self] in self?.toggleZoom() }
        model.onYellow = { [weak self] in self?.yellow() }
        model.onReattach = { [weak self] in self?.reattach(); self?.present() }
        model.isPanelVisible = { [weak self] in self?.isVisible ?? false }
        model.panelWindowNumber = { [weak self] in self.map { $0.windowNumber > 0 ? $0.windowNumber : nil } ?? nil }

        tabWin.onHover = { [weak self] in self?.untuck(peek: true) }
        tabWin.onClick = { [weak self] in self?.untuck() }
        container.nub.onClick = { [weak self] in self?.tuck(reason: "nub") }
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Dictation.shared.stop() }
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    // MARK: Show / hide

    func present() {
        if tucked { untuck(); return }
        if peeking { promotePeek("present") }
        hideToken += 1
        let wasVisible = isVisible && alphaValue > 0.99
        if !wasVisible || !detached {
            let (f, ax) = targetFrame()
            programmatic += 1; setFrame(f, display: false); programmatic -= 1
            if let ax { container.arrowX = ax }
        }
        if !isVisible || alphaValue < 0.99 {
            alphaValue = 0
            orderFrontRegardless()
            animateIn()
        } else {
            orderFrontRegardless()
        }
        makeKey()
        model.focusTick += 1
        model.onReplyReady?(false)
    }

    func toggle() { isVisible ? hide() : present() }

    /// Close (X) button: hide, then forget any detached/snapped/tucked placement so the next show is anchored under the icon.
    func hideAndResetPlacement() {
        guard isVisible else { resetPlacement(); return }
        hide(then: { [weak self] in self?.resetPlacement() })
    }

    private func resetPlacement() {
        if zoomedFill { zoomedFill = false; preZoom = nil; model.panelZoomed = false; sidebarGrown = 0; model.sidebarOpen = false }
        dragActive = false
        detached = false; side = nil
        defaults.set(false, forKey: "panel.v3.detached")
        defaults.removeObject(forKey: "panel.v3.detTopLeft")
        defaults.removeObject(forKey: "panel.v3.edge")
        model.panelDetached = false
        if tabWin.isVisible { tabWin.orderOut(nil) }
        tucked = false; peeking = false
        if inset == 0 {
            var r = frame; r.size.height += Self.arrowH; inset = Self.arrowH
            programmatic += 1; setFrame(r, display: false); programmatic -= 1
        }
        container.inset = Self.arrowH
        // X always reopens in full mode at its minimum size (silent: panel is hidden).
        fullHeight = 280
        expanded = true
        defaults.set(true, forKey: "panel.expanded")
        model.isExpanded = true
        applyLimits()
        let (f, ax) = anchoredFrame(contentH: 280, width: 340)
        programmatic += 1; setFrame(f, display: false); programmatic -= 1
        container.arrowX = ax
        container.arrow.alphaValue = 1
        save()
    }

    func hide(then: (() -> Void)? = nil) {
        guard isVisible else { then?(); return }
        hideToken += 1
        let tok = hideToken
        Dictation.shared.stop()
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, tok == self.hideToken else { return }
            self.orderOut(nil)
            self.alphaValue = 1
            then?()
        })
    }

    override func orderOut(_ sender: Any?) {
        Dictation.shared.stop()
        stopPeekTimer(); peeking = false
        if tabWin.isVisible { tabWin.orderOut(nil); tucked = false }
        super.orderOut(sender)
    }

    private func orderOutRaw() { super.orderOut(nil) }

    /// Scale/fade in from the arrow tip (anchored) or from the center (detached).
    private func animateIn() {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            animator().alphaValue = 1
        }
        guard !reduceMotion, let layer = container.layer else { return }
        container.layoutSubtreeIfNeeded()
        let b = container.bounds
        let p = detached ? CGPoint(x: b.midX, y: b.midY) : CGPoint(x: container.arrowX, y: b.height)
        let c = CGPoint(x: b.midX, y: b.midY)
        let s: CGFloat = 0.9
        var t = CATransform3DMakeTranslation(p.x - c.x, p.y - c.y, 0)
        t = CATransform3DScale(t, s, s, 1)
        t = CATransform3DTranslate(t, -(p.x - c.x), -(p.y - c.y), 0)
        let a = CABasicAnimation(keyPath: "transform")
        a.fromValue = NSValue(caTransform3D: t)
        a.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        a.duration = 0.26
        a.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1.0)
        layer.add(a, forKey: "popIn")
    }

    // Esc: collapse, or hide when already collapsed.
    override func cancelOperation(_ sender: Any?) {
        if model.sidebarOpen { model.sidebarOpen = false; return }
        if model.panelZoomed { return }
        model.isExpanded ? model.setExpanded(false) : hide()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch (flags, event.charactersIgnoringModifiers) {
        case (.command, "d"): model.dictationTick += 1; return true
        case (.command, "k"): model.focusTick += 1; return true
        case (.command, "."): model.stop(); return true
        case (.command, "n"): model.newChatInCurrentProject(); return true
        case (.command, "v"), (.control, "v"):
            if model.attachFromPasteboard() { return true }
            if flags == .control { return NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil) }
            return super.performKeyEquivalent(with: event)
        case (.control, "x"):
            return NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil)
        case (.control, "c"):
            // Control-C as Copy (copies the current selection in the focused field / reply web view).
            return NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
        case ([.command, .shift], "s"): model.toggleCapture(); return true
        case ([.command, .shift], "e"): model.setExpanded(!model.isExpanded); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            // Double-click on the bare header / top strip reattaches a detached panel.
            if detached, !zoomedFill, event.clickCount == 2 {
                let p = event.locationInWindow
                let fromTop = frame.height - p.y
                let inHeader = expanded ? (fromTop < 36 && p.x > 44 && p.x < frame.width - 80) : fromTop < 10
                if inHeader { reattach(); return }
            }
            if !springAlphaDriven { cancelSpring() }
            if peeking { notePeekInteraction("mouseDown") }
            pendingDrag = (!zoomedFill && isDragArea(event)) ? (NSEvent.mouseLocation, event.timestamp) : nil
        case .leftMouseDragged:
            if dragActive { dragMove(to: NSEvent.mouseLocation, at: event.timestamp); return }
            if let pd = pendingDrag {
                let p = NSEvent.mouseLocation
                if hypot(p.x - pd.p.x, p.y - pd.p.y) >= 2 {
                    dragBegin(at: pd.p, t: pd.t)
                    dragMove(to: p, at: event.timestamp)
                    return
                }
            }
        case .leftMouseUp:
            pendingDrag = nil
            if dragActive { dragEnd(at: event.timestamp); return }
        case .keyDown:
            if peeking { notePeekInteraction("keyDown") }
        default: break
        }
        super.sendEvent(event)
    }

    /// Mouse-down landed on empty window background (what `isMovableByWindowBackground` used to decide).
    private func isDragArea(_ event: NSEvent) -> Bool {
        guard let root = contentView?.superview else { return false }
        let hit = root.hitTest(event.locationInWindow)
        let ok = hit?.mouseDownCanMoveWindow ?? false
        testLog?("TEST_HIT view=\(hit.map { String(describing: type(of: $0)) } ?? "nil") canMove=\(ok)")
        return ok
    }

    // MARK: Spring driver

    /// Drives the window frame (and optionally alpha) with a damped spring solved in closed form at
    /// ~120Hz, carrying over an initial velocity (pt/s). Reduce Motion: frame jumps, alpha fades 0.15s.
    private func springFrame(to target: NSRect, velocity: NSRect = .zero, response: Double = 0.3, damping: Double = 0.86,
                             alphaTo: CGFloat? = nil, alphaDuration: Double = 0.18, completion: (() -> Void)? = nil) {
        cancelSpring()
        let reduce = reduceMotion
        let from = reduce ? target : frame
        let startT = CACurrentMediaTime()
        let alpha0 = alphaValue
        let w = 2 * Double.pi / response
        let z = min(damping, 0.98)
        let wd = w * (1 - z * z).squareRoot()
        let e0 = [from.minX - target.minX, from.minY - target.minY, from.width - target.width, from.height - target.height].map(Double.init)
        let v0 = reduce ? [0, 0, 0, 0] : [velocity.minX, velocity.minY, velocity.width, velocity.height].map(Double.init)
        let aDur = reduce ? 0.15 : alphaDuration
        programmatic += 1; springHoldsProgrammatic = true
        springAlphaDriven = alphaTo != nil
        var first = true
        func finish(_ me: FloatingPanel) {
            me.springTimer?.invalidate(); me.springTimer = nil
            me.springAlphaDriven = false
            if me.springHoldsProgrammatic { me.springHoldsProgrammatic = false; me.programmatic -= 1 }
            if me.frame != target { me.setFrame(target, display: true) }
            if let a = alphaTo { me.alphaValue = a }
            me.testLog?("TEST_SNAP end +\(Int((CACurrentMediaTime() - me.releaseT) * 1000))ms dur=\(Int((CACurrentMediaTime() - startT) * 1000))ms final=\(NSStringFromRect(me.frame))")
            completion?()
        }
        let tick: (FloatingPanel) -> Void = { me in
            let t = CACurrentMediaTime() - startT
            var cur = [Double](repeating: 0, count: 4), settled = true
            let ex = exp(-z * w * t), c = cos(wd * t), sn = sin(wd * t)
            for i in 0..<4 {
                let a = e0[i], b = (v0[i] + z * w * a) / wd
                let x = ex * (a * c + b * sn)
                let v = ex * (-z * w * (a * c + b * sn) + wd * (-a * sn + b * c))
                cur[i] = x
                if abs(x) > 0.5 || abs(v) > 20 { settled = false }
            }
            var alphaDone = true
            if let at = alphaTo {
                let k = min(1, t / aDur); let e = 1 - pow(1 - k, 3)
                me.alphaValue = alpha0 + (at - alpha0) * CGFloat(e)
                alphaDone = k >= 1
            }
            if (settled && alphaDone) || t > 1.2 { finish(me); return }
            let f = NSRect(x: target.minX + cur[0], y: target.minY + cur[1],
                           width: max(1, target.width + cur[2]), height: max(1, target.height + cur[3]))
            me.setFrame(f, display: true)
            if first {
                first = false
                me.testLog?("TEST_SNAP start +\(String(format: "%.1f", (CACurrentMediaTime() - me.releaseT) * 1000))ms")
            }
        }
        tick(self)  // first frame in the same run-loop pass as the trigger
        guard springHoldsProgrammatic else { return }
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if let self { tick(self) } }
        }
        RunLoop.main.add(timer, forMode: .common)
        springTimer = timer
    }

    private func cancelSpring() {
        guard springTimer != nil || springHoldsProgrammatic else { return }
        springTimer?.invalidate(); springTimer = nil
        springAlphaDriven = false
        if springHoldsProgrammatic { springHoldsProgrammatic = false; programmatic -= 1 }
    }

    // MARK: Geometry

    private var contentHeight: CGFloat { frame.height - inset }

    private func applyLimits() {
        minSize = NSSize(width: 340 + sidebarGrown, height: (expanded ? 280 : barH) + inset)
        maxSize = NSSize(width: 10000, height: expanded ? 10000 : barH + inset)
    }

    private func screenFor(_ r: NSRect) -> NSScreen? {
        NSScreen.screens.max { a, b in
            let ia = a.frame.intersection(r), ib = b.frame.intersection(r)
            return ia.width * ia.height < ib.width * ib.height
        }.flatMap { $0.frame.intersects(r) ? $0 : nil } ?? NSScreen.main
    }

    private func updateArrow() {
        if let a = anchorProvider?() { container.arrowX = min(max(a.midX - frame.minX, 24), frame.width - 24) }
        else { container.arrowX = frame.width / 2 }
    }

    /// Anchored frame under the status item (arrow tip a few pt below the menu bar).
    private func anchoredFrame(contentH: CGFloat, width: CGFloat) -> (NSRect, CGFloat) {
        let a = anchorProvider?()
        let screen = a.flatMap { r in NSScreen.screens.first { $0.frame.intersects(r) } } ?? NSScreen.main
        let vis = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let cx = a?.midX ?? vis.midX
        var x = cx - (width - sidebarGrown) / 2 - sidebarGrown
        x = min(max(x, vis.minX + 8), vis.maxX - width - 8)
        let topY = (a.map { min($0.minY, vis.maxY) } ?? vis.maxY) - 4
        let h = min(contentH, vis.height - 16 - Self.arrowH) + Self.arrowH
        let y = max(vis.minY, topY - h)
        return (NSRect(x: x, y: y, width: width, height: h), min(max(cx - x, 24), width - 24))
    }

    /// Frame for a detached panel (restored position, clamped/snapped to the side it was tucked to).
    private func detachedFrame(contentH: CGFloat, width: CGFloat) -> NSRect {
        var tl = NSPoint(x: frame.minX, y: frame.maxY - (inset > 0 ? inset : 0))
        if let s = defaults.string(forKey: "panel.v3.detTopLeft") { tl = NSPointFromString(s) }
        let probe = NSRect(x: tl.x, y: tl.y - contentH, width: width, height: contentH)
        let vis = (screenFor(probe) ?? NSScreen.main)?.visibleFrame ?? .zero
        let h = min(contentH, vis.height - 16)
        var x = tl.x
        if let side { x = side == .left ? vis.minX + Self.snapMargin : vis.maxX - width - Self.snapMargin }
        x = min(max(x, vis.minX), vis.maxX - width)
        let y = min(max(tl.y - h, vis.minY), vis.maxY - h)
        return NSRect(x: x, y: y, width: width, height: h)
    }

    private func targetFrame() -> (NSRect, CGFloat?) {
        let ch = expanded ? fullHeight : barH
        if detached {
            inset = 0; container.inset = 0; container.arrow.alphaValue = 0
            return (detachedFrame(contentH: ch, width: frame.width), nil)
        }
        inset = Self.arrowH; container.inset = Self.arrowH; container.arrow.alphaValue = 1
        let (f, ax) = anchoredFrame(contentH: ch, width: frame.width)
        return (f, ax)
    }

    private func animate(to f: NSRect, duration: TimeInterval = 0.28, spring: Bool = false, completion: (() -> Void)? = nil) {
        goalFrame = f
        programmatic += 1
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = reduceMotion ? 0 : duration
            ctx.timingFunction = spring ? CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1.15) : CAMediaTimingFunction(name: .easeInEaseOut)
            animator().setFrame(f, display: true)
        }, completionHandler: { [weak self] in
            self?.programmatic -= 1
            completion?()
        })
    }

    override func becomeKey() { super.becomeKey(); model.panelIsKey = true }
    override func resignKey() { super.resignKey(); model.panelIsKey = false }

    /// Yellow button: bar <-> full (full at its normal size). While zoomedFill, leaves zoom and collapses to the bar.
    private func yellow() {
        if zoomedFill { exitZoom { [weak self] in if self?.model.isExpanded == true { self?.model.setExpanded(false) } }; return }
        if !expanded { fullHeight = 280 }
        model.setExpanded(!model.isExpanded)
    }

    private func toggleZoom() {
        guard !animating else { return }
        if zoomedFill { exitZoom(); return }
        let vis = (screenFor(frame) ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        preZoom = (frame, expanded, detached, side, inset, sidebarGrown, sidebarGrowLeft, fullHeight)
        zoomedFill = true; model.panelZoomed = true
        detached = true; side = nil
        inset = 0; container.inset = 0
        sidebarGrown = 0
        if !expanded {
            expanded = true
            defaults.set(true, forKey: "panel.expanded")
            model.isExpanded = true
        }
        NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0.15; container.arrow.animator().alphaValue = 0 }
        minSize = NSSize(width: 340, height: Self.barHeight)
        maxSize = NSSize(width: 10000, height: 10000)
        animating = true
        animate(to: vis.insetBy(dx: 6, dy: 6)) { [weak self] in
            self?.animating = false
            self?.applyLimits()
        }
    }

    private func exitZoom(then: (() -> Void)? = nil) {
        guard zoomedFill, let p = preZoom, !animating else { return }
        zoomedFill = false; model.panelZoomed = false
        preZoom = nil
        detached = p.detached; side = p.side
        inset = p.inset; container.inset = p.inset
        sidebarGrown = p.grown; sidebarGrowLeft = p.growLeft
        fullHeight = p.fullHeight
        if !p.expanded {
            expanded = false
            defaults.set(false, forKey: "panel.expanded")
            model.sidebarOpen = false
            sidebarGrown = 0
            model.isExpanded = false
        }
        if !p.detached { NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0.2; container.arrow.animator().alphaValue = 1 } }
        minSize = NSSize(width: 340, height: Self.barHeight)
        maxSize = NSSize(width: 10000, height: 10000)
        var target = p.frame
        if !p.expanded && p.grown > 0 { target.size.width -= p.grown; if p.growLeft { target.origin.x += p.grown } }
        animating = true
        animate(to: target) { [weak self] in
            guard let self else { return }
            self.animating = false
            self.applyLimits()
            // The sidebar may have been opened/closed while zoomedFill: reconcile the window growth.
            if self.expanded && self.model.sidebarOpen != (self.sidebarGrown > 0) { self.setSidebar(self.model.sidebarOpen) }
            self.save()
            then?()
        }
    }

    private func setExpanded(_ on: Bool) {
        guard on != expanded else { return }
        if expanded { fullHeight = max(280, contentHeight) }
        expanded = on
        defaults.set(on, forKey: "panel.expanded")
        var f = baseFrame
        let vis = (screenFor(frame) ?? NSScreen.main)?.visibleFrame
        let ch = on ? min(fullHeight, (vis?.height ?? 900) - 16 - inset) : barH
        f.size.height = ch + inset
        f.origin.y = frame.maxY - f.size.height  // top edge pinned
        if let vis, f.origin.y < vis.minY { f.origin.y = vis.minY }
        minSize = NSSize(width: 340, height: Self.barHeight)  // loosen during animation
        maxSize = NSSize(width: 10000, height: 10000)
        animating = true
        animate(to: f) { [weak self] in
            self?.animating = false
            self?.applyLimits()
            self?.save()
        }
    }

    /// Push-style sidebar: grow the window by the sidebar width (toward the side with room), shrink back on close.
    private func setSidebar(_ open: Bool) {
        let sw = Self.sidebarWidth
        if zoomedFill { return }   // zoomedFill: the sidebar opens inside the existing width
        var f = baseFrame
        let vis = (screenFor(f) ?? NSScreen.main)?.visibleFrame ?? .zero
        if open {
            guard sidebarGrown == 0, expanded else { return }
            let roomLeft = f.minX - (vis.minX + 8), roomRight = (vis.maxX - 8) - f.maxX
            let left = detached ? (side == .left ? false : (side == .right ? true : roomLeft >= roomRight)) : true
            let room = max(0, left ? roomLeft : roomRight)
            // grow into the room available, but never squeeze the chat column below 300pt
            let g = max(min(sw, room), sw - max(0, f.width - 300))
            sidebarGrown = g; sidebarGrowLeft = left
            if left { f.origin.x -= g }
            f.size.width += g
        } else {
            guard sidebarGrown > 0 else { return }
            let g = sidebarGrown
            sidebarGrown = 0
            if sidebarGrowLeft { f.origin.x += g }
            f.size.width -= g
        }
        minSize = NSSize(width: 300, height: Self.barHeight)
        maxSize = NSSize(width: 10000, height: 10000)
        animToken += 1
        let tok = animToken
        animating = true
        animate(to: f, duration: 0.3, spring: true) { [weak self] in
            guard let self, tok == self.animToken else { return }
            self.animating = false
            self.applyLimits(); self.save()
        }
    }

    /// Bar mode grows/shrinks with the input field; top edge stays pinned.
    private func setBarHeight(_ h: CGFloat) {
        let nh = max(Self.barHeight, ceil(h))
        guard abs(nh - barH) >= 1 else { return }
        barH = nh
        guard !expanded, !animating else { applyLimits(); return }
        var f = frame
        let vis = (screenFor(frame) ?? NSScreen.main)?.visibleFrame
        f.size.height = min(nh, (vis?.height ?? 800) - 20) + inset
        f.origin.y = frame.maxY - f.size.height
        if let vis, f.origin.y < vis.minY { f.origin.y = vis.minY }
        minSize = NSSize(width: 340, height: Self.barHeight)
        maxSize = NSSize(width: 10000, height: 10000)
        animToken += 1
        let tok = animToken
        animate(to: f, duration: 0.18) { [weak self] in
            guard let self, tok == self.animToken else { return }
            self.applyLimits()
        }
    }

    private func save() {
        guard !animating, !zoomedFill else { return }
        if expanded { fullHeight = contentHeight }
        defaults.set(frame.width, forKey: "panel.v2.width")
        defaults.set(fullHeight, forKey: "panel.v2.fullHeight")
        saveDetached()
    }

    private func saveDetached() {
        defaults.set(detached, forKey: "panel.v3.detached")
        guard detached, inset == 0, !tucked, !zoomedFill else { return }
        defaults.set(NSStringFromPoint(NSPoint(x: frame.minX, y: frame.maxY)), forKey: "panel.v3.detTopLeft")
        defaults.set(side?.rawValue ?? "", forKey: "panel.v3.edge")
    }

    // MARK: Detach / snap / reattach

    // MARK: Drag (handled here so velocity comes from raw event positions)

    private func dragBegin(at p: NSPoint, t: CFTimeInterval) {
        cancelSpring()
        dragActive = true
        dragGrab = NSPoint(x: p.x - frame.minX, y: p.y - frame.minY)
        dragSamples = [(t, p)]
        dragOver = nil
        pendingDrag = nil
    }

    private func dragMove(to p: NSPoint, at t: CFTimeInterval) {
        dragSamples.append((t, p))
        if dragSamples.count > 40 { dragSamples.removeFirst() }
        var o = NSPoint(x: p.x - dragGrab.x, y: p.y - dragGrab.y)
        if !detached {
            let (af, _) = anchoredFrame(contentH: contentHeight, width: frame.width)
            if hypot(o.x - af.minX, o.y + frame.height - af.maxY) > Self.detachDistance { beginDetach() }
        }
        var over: (Side, CGFloat)?
        if detached {
            side = nil
            let w = frame.width
            let vis = (NSScreen.screens.first { $0.frame.contains(p) } ?? screenFor(frame) ?? NSScreen.main)?.visibleFrame ?? .zero
            if o.x < vis.minX { let d = vis.minX - o.x; o.x = vis.minX - d * Self.rubberBand; over = (.left, d) }
            else if o.x + w > vis.maxX { let d = o.x + w - vis.maxX; o.x = vis.maxX - w + d * Self.rubberBand; over = (.right, d) }
        }
        dragOver = over.map { ($0.0, $0.1) }
        programmatic += 1
        setFrame(NSRect(origin: o, size: frame.size), display: true)
        programmatic -= 1
        if !detached { updateArrow() }
        updateTuckHint()
    }

    /// Fades the tab preview in while the panel is pushed far enough past an edge to tuck on release.
    private func updateTuckHint() {
        guard let o = dragOver, o.amount > 8 else { hideTuckHint(); return }
        let vis = (screenFor(frame) ?? NSScreen.main)?.visibleFrame ?? frame
        placeTab(side: o.side, vis: vis, midY: frame.midY)
        if !tabWin.isVisible { tabWin.alphaValue = 0; tabWin.orderFrontRegardless() }
        tabWin.alphaValue = min(1, (o.amount - 8) / (Self.pushTuckDistance - 8)) * 0.95
    }

    private func hideTuckHint() {
        guard !tucked, tabWin.isVisible else { return }
        let tok = tabToken
        NSAnimationContext.runAnimationGroup({ ctx in ctx.duration = 0.15; tabWin.animator().alphaValue = 0 },
                                             completionHandler: { [weak self] in
            guard let self, tok == self.tabToken, !self.tucked, !self.peeking else { return }
            self.tabWin.orderOut(nil)
        })
    }

    private func placeTab(side: Side, vis: NSRect, midY: CGFloat) {
        let ts = TabPanel.size
        let ty = min(max(midY - ts.height / 2, vis.minY + 4), vis.maxY - ts.height - 4)
        tabWin.setSide(side)
        tabWin.setFrame(NSRect(x: side == .left ? vis.minX : vis.maxX - ts.width, y: ty, width: ts.width, height: ts.height), display: true)
    }

    /// Mouse released after a drag: measure velocity over the last ~80ms, then tuck or snap right away.
    private func dragEnd(at t: CFTimeInterval, via: String = "mouseUp") {
        releaseT = CACurrentMediaTime()
        dragActive = false
        pendingDrag = nil
        var v = CGVector.zero
        let recent = dragSamples.filter { t - $0.t <= 0.08 }
        if let f = recent.first, let l = recent.last, l.t > f.t, t - l.t < 0.06 {
            let dt = max(l.t - f.t, 0.008)
            v = CGVector(dx: (l.p.x - f.p.x) / dt, dy: (l.p.y - f.p.y) / dt)
        }
        let over = dragOver
        dragOver = nil
        testLog?("TEST_SNAP release via=\(via) n=\(dragSamples.count) v=(\(Int(v.dx)),\(Int(v.dy))) over=\(over.map { "\($0.side.rawValue):\(Int($0.amount))" } ?? "none") frame=\(NSStringFromRect(frame))")
        dragSamples = []
        guard detached else {
            hideTuckHint()
            let (af, ax) = anchoredFrame(contentH: contentHeight, width: frame.width)
            container.arrowX = ax
            springFrame(to: af, velocity: NSRect(x: v.dx, y: v.dy, width: 0, height: 0)) { [weak self] in self?.save() }
            return
        }
        // Push-to-tuck: pushed well past the edge, or flicked horizontally toward it from the edge zone.
        let vis = (screenFor(frame) ?? NSScreen.main)?.visibleFrame ?? frame
        var tuckSide: Side?
        var reason = ""
        let projY = frame.offsetBy(dx: 0, dy: v.dy * 0.18)
        let nearVert = vis.maxY - projY.maxY < Self.snapDistance || projY.minY - vis.minY < Self.snapDistance
        let cornerBound = nearVert && abs(v.dy) > 600 && abs(v.dy) > 0.6 * abs(v.dx)   // diagonal flick into a corner
        if let o = over, o.amount > Self.pushTuckDistance, !cornerBound { tuckSide = o.side; reason = "push over=\(Int(o.amount))" }
        else if abs(v.dx) > Self.flickTuckSpeed, abs(v.dx) > 1.5 * abs(v.dy) {
            let toward: Side = v.dx < 0 ? .left : .right
            let gap = toward == .left ? frame.minX - vis.minX : vis.maxX - frame.maxX
            if gap < Self.snapDistance { tuckSide = toward; reason = "flick vx=\(Int(v.dx)) gap=\(Int(gap))" }
        }
        if let ts = tuckSide {
            testLog?("TEST_TUCK decision=tuck side=\(ts.rawValue) reason=\(reason)")
            tuckFromDrag(side: ts, vis: vis, velocity: v)
        } else {
            testLog?("TEST_TUCK decision=snap v=(\(Int(v.dx)),\(Int(v.dy))) over=\(Int(over?.amount ?? 0))")
            hideTuckHint()
            finishDrag(velocity: v)
        }
    }

    /// Settle the geometry at the edge (so untuck restores there), then spring straight off-screen.
    private func tuckFromDrag(side newSide: Side, vis: NSRect, velocity: CGVector) {
        var r = frame
        if inset > 0 { r.size.height -= inset; inset = 0; container.inset = 0 }
        container.arrow.alphaValue = 0
        applyLimits()
        var home = r
        home.origin.x = newSide == .left ? vis.minX + Self.snapMargin : vis.maxX - r.width - Self.snapMargin
        home.origin.y = min(max(r.minY, vis.minY + Self.snapMargin), vis.maxY - r.height - Self.snapMargin)
        side = newSide
        defaults.set(true, forKey: "panel.v3.detached")
        defaults.set(NSStringFromPoint(NSPoint(x: home.minX, y: home.maxY)), forKey: "panel.v3.detTopLeft")
        defaults.set(newSide.rawValue, forKey: "panel.v3.edge")
        programmatic += 1; setFrame(r, display: false); programmatic -= 1
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
        tuck(home: home, velocity: velocity, reason: "drag")
    }

    private func beginDetach() {
        detached = true
        model.panelDetached = true
        defaults.set(true, forKey: "panel.v3.detached")
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            container.arrow.animator().alphaValue = 0
        }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
    }

    /// Drag ended: drop the arrow strip, project the release with its velocity, then spring to the
    /// edge/corner nearest the projected point (if within snap range).
    private func finishDrag(velocity: CGVector = .zero) {
        guard detached else { return }
        var r = frame
        if inset > 0 { r.size.height -= inset; inset = 0; container.inset = 0
            programmatic += 1; setFrame(r, display: true); programmatic -= 1 }
        container.arrow.alphaValue = 0
        applyLimits()
        let proj = r.offsetBy(dx: velocity.dx * 0.18, dy: velocity.dy * 0.18)
        let vis = (screenFor(proj) ?? screenFor(r) ?? NSScreen.main)?.visibleFrame ?? r
        var t = r
        var vel = velocity
        var newSide: Side?
        let m = Self.snapMargin
        let dl = proj.minX - vis.minX, dr = vis.maxX - proj.maxX, dt = vis.maxY - proj.maxY, db = proj.minY - vis.minY
        if min(dl, dr) < Self.snapDistance {
            if dl <= dr { t.origin.x = vis.minX + m; newSide = .left } else { t.origin.x = vis.maxX - r.width - m; newSide = .right }
        } else { vel.dx = 0 }
        if min(dt, db) < Self.snapDistance {
            if dt <= db { t.origin.y = vis.maxY - r.height - m } else { t.origin.y = vis.minY + m }
        } else { vel.dy = 0 }
        side = newSide
        if t != r {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            springFrame(to: t, velocity: NSRect(x: vel.dx, y: vel.dy, width: 0, height: 0)) { [weak self] in self?.saveDetached(); self?.invalidateShadow() }
        } else { saveDetached() }
    }

    func reattach() {
        guard detached else { return }
        dragActive = false
        detached = false; side = nil
        defaults.set(false, forKey: "panel.v3.detached")
        model.panelDetached = false
        if tucked { tabWin.orderOut(nil); tucked = false }
        // Grow the frame upward by the arrow strip first (content stays put), then glide to the icon.
        if inset == 0 {
            var r = frame; r.size.height += Self.arrowH; inset = Self.arrowH
            programmatic += 1; setFrame(r, display: false); programmatic -= 1
        }
        container.inset = Self.arrowH
        applyLimits()
        let (f, ax) = anchoredFrame(contentH: contentHeight, width: frame.width)
        container.arrowX = ax
        guard isVisible else { setFrame(f, display: false); container.arrow.alphaValue = 1; return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            container.arrow.animator().alphaValue = 1
        }
        springFrame(to: f) { [weak self] in self?.save() }
    }

    // MARK: Tuck

    /// Something is open that must keep the panel on screen (menu/popover, dictation, streaming, a draft).
    private var holdsOpen: Bool {
        model.isSending || model.hasDraft || model.usagePopover || Dictation.shared.isActive
            || NSApp.windows.contains { w in
                guard w.isVisible, w !== self, w !== tabWin else { return false }
                let n = String(describing: type(of: w))
                return n.contains("Popover") || n.contains("Menu")
            }
    }

    func windowDidResignKey(_ notification: Notification) {
        Dictation.shared.stop()
        // Clicking away clears input focus so clicking back doesn't resume typing.
        initialFirstResponder = nil
        makeFirstResponder(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if peeking { notePeekInteraction("focus") }
    }

    func tuck(home homeOverride: NSRect? = nil, velocity: CGVector = .zero, reason: String = "push") {
        guard let side, detached, !tucked, !zoomedFill, isVisible else { return }
        tucked = true
        peeking = false; stopPeekTimer()
        Dictation.shared.stop()
        tabToken += 1
        let vis = (screenFor(frame) ?? NSScreen.main)?.visibleFrame ?? frame
        let home = homeOverride ?? frame
        var off = home
        off.origin.x = side == .left ? vis.minX - home.width : vis.maxX
        placeTab(side: side, vis: vis, midY: home.midY)
        if !tabWin.isVisible { tabWin.alphaValue = 0; tabWin.orderFrontRegardless() }
        if reason == "nub" { tabWin.disarmIfMouseOver() }
        NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0.25; tabWin.animator().alphaValue = 1 }
        releaseT = CACurrentMediaTime()
        testLog?("TEST_TUCK start reason=\(reason) side=\(side.rawValue) v=\(Int(velocity.dx)) from=\(NSStringFromRect(frame))")
        springFrame(to: off, velocity: NSRect(x: velocity.dx, y: 0, width: 0, height: 0), response: 0.3, damping: 0.98, alphaTo: 0, alphaDuration: 0.2) { [weak self] in
            guard let self else { return }
            if self.tucked { self.orderOutRaw() }
            self.programmatic += 1; self.setFrame(home, display: false); self.programmatic -= 1
            self.alphaValue = 1
            self.testLog?("TEST_TUCK done reason=\(reason) +\(Int((CACurrentMediaTime() - self.releaseT) * 1000))ms tabVisible=\(self.tabWin.isVisible)")
        }
    }

    /// `peek`: hover-opened, no focus; re-tucks when the mouse leaves unless the user interacts.
    func untuck(peek: Bool = false) {
        guard tucked, let side else { tucked = false; tabWin.orderOut(nil); return }
        tucked = false
        tabToken += 1
        let tok = tabToken
        let home = detachedFrame(contentH: contentHeight, width: frame.width)
        var off = home
        let vis = (screenFor(home) ?? NSScreen.main)?.visibleFrame ?? home
        off.origin.x = side == .left ? vis.minX - home.width : vis.maxX
        releaseT = CACurrentMediaTime()
        programmatic += 1
        setFrame(reduceMotion ? home : off, display: false)
        programmatic -= 1
        alphaValue = 0
        orderFrontRegardless()
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            tabWin.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, tok == self.tabToken, !self.tucked else { return }
            self.tabWin.orderOut(nil)
        })
        springFrame(to: home, response: 0.3, damping: 0.88, alphaTo: 1, alphaDuration: 0.15) { [weak self] in
            self?.invalidateShadow()
        }
        tabWin.setBadge(false); model.onReplyReady?(false)
        testLog?("TEST_TUCK untuck peek=\(peek)")
        if peek {
            peeking = true; peekExitAt = nil; peekStart = CACurrentMediaTime()
            startPeekTimer()
        } else {
            peeking = false; stopPeekTimer()
            makeKey()
            model.focusTick += 1
        }
    }

    // MARK: Peek

    private func startPeekTimer() {
        peekTimer?.invalidate()
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.peekTick() }
        }
        RunLoop.main.add(t, forMode: .common)
        peekTimer = t
    }

    private func stopPeekTimer() { peekTimer?.invalidate(); peekTimer = nil; peekExitAt = nil }

    private func peekTick() {
        guard peeking, !tucked else { stopPeekTimer(); return }
        if model.hasDraft || model.isSending || holdsOpen { promotePeek("draft/sending/menu"); return }
        let m = debugMouse ?? NSEvent.mouseLocation
        let region = frame.union(tabWin.frame).insetBy(dx: -3, dy: -3)
        let now = CACurrentMediaTime()
        if region.contains(m) {
            if peekExitAt != nil { testLog?("TEST_TUCK peek re-enter") }
            peekExitAt = nil
        } else if let t0 = peekExitAt {
            if now - t0 >= 0.1 {
                testLog?("TEST_TUCK peek retuck +\(Int((now - t0) * 1000))ms after leave, +\(Int((now - peekStart) * 1000))ms after peek start")
                tuck(reason: "peek-leave")
            }
        } else {
            peekExitAt = now
            testLog?("TEST_TUCK peek leave")
        }
    }

    /// The user clicked / typed / focused while peeking: it is a normal open panel from now on.
    private func notePeekInteraction(_ why: String) { promotePeek(why) }

    private func promotePeek(_ why: String) {
        guard peeking else { return }
        peeking = false
        stopPeekTimer()
        testLog?("TEST_TUCK peek promoted why=\(why)")
        if !isKeyWindow { makeKey() }
    }

    // MARK: Test hooks

    /// Simulate dropping the panel with its content's top-left at (x, y) (screen coords), as after a drag.
    func debugDrop(topLeft: NSPoint) {
        if !isVisible { present() }
        if tucked { untuck() }
        if !detached { beginDetach() }
        let h = contentHeight
        programmatic += 1
        setFrame(NSRect(x: topLeft.x, y: topLeft.y - h - inset, width: frame.width, height: h + inset), display: true)
        programmatic -= 1
        releaseT = CACurrentMediaTime()
        finishDrag()
    }

    /// Simulate a release at `topLeft` with the given velocity (pt/s): same path as a real mouse-up.
    func debugFling(topLeft: NSPoint, velocity: CGVector) {
        if !isVisible { present() }
        if tucked { untuck() }
        cancelSpring()
        if !detached { beginDetach() }
        let h = contentHeight
        programmatic += 1
        setFrame(NSRect(x: topLeft.x, y: topLeft.y - h - inset, width: frame.width, height: h + inset), display: true)
        programmatic -= 1
        let now = CACurrentMediaTime()
        dragActive = true
        dragSamples = [(now - 0.06, NSPoint(x: frame.origin.x - velocity.dx * 0.06, y: frame.origin.y - velocity.dy * 0.06)), (now - 0.002, frame.origin)]
        dragOver = nil
        dragEnd(at: now)
    }

    /// Replay a mouse path through the real drag code. Points are screen coords with times in ms.
    /// The first point should be inside the panel (it becomes the grab point).
    func debugDragSim(_ pts: [(x: Double, y: Double, t: Double)]) {
        guard let f = pts.first, pts.count >= 2 else { return }
        if !isVisible { present() }
        if tucked { untuck() }
        testLog?("TEST_DRAG begin n=\(pts.count) frame=\(NSStringFromRect(frame))")
        dragBegin(at: NSPoint(x: f.x, y: f.y), t: f.t / 1000)
        for p in pts.dropFirst() { dragMove(to: NSPoint(x: p.x, y: p.y), at: p.t / 1000) }
        let l = pts.last!
        testLog?("TEST_DRAG end frame=\(NSStringFromRect(frame)) over=\(dragOver.map { "\($0.side.rawValue):\(Int($0.amount))" } ?? "none") tabAlpha=\(String(format: "%.2f", tabWin.isVisible ? tabWin.alphaValue : 0))")
        dragEnd(at: l.t / 1000, via: "sim")
    }

    func debugHoverTab() {
        guard tucked else { testLog?("TEST_TUCK hoverTab ignored (not tucked)"); return }
        debugMouse = NSPoint(x: tabWin.frame.midX, y: tabWin.frame.midY)
        untuck(peek: true)
    }
    func debugTabHover(_ on: Bool) { tabWin.hoverLook(on) }
    /// Hit-test probe: window-relative offsets from the top-left of the panel.
    func debugProbe(dx: CGFloat, dy: CGFloat) {
        guard let root = contentView?.superview else { return }
        let hit = root.hitTest(NSPoint(x: dx, y: frame.height - dy))
        testLog?("TEST_HIT probe dx=\(Int(dx)) dy=\(Int(dy)) view=\(hit.map { String(describing: type(of: $0)) } ?? "nil") canMove=\(hit?.mouseDownCanMoveWindow ?? false)")
    }
    func debugClickTab() { debugMouse = nil; untuck() }
    func debugMouseAway() { debugMouse = NSPoint(x: frame.midX, y: frame.minY - 2000) }
    func debugMouseInside() { debugMouse = NSPoint(x: frame.midX, y: frame.midY) }
    func debugClickPanel() { notePeekInteraction("test click") }
    var debugState: String { "peeking=\(peeking) tucked=\(tucked) frame=\(NSStringFromRect(frame)) tabVisible=\(tabWin.isVisible)" }

    // MARK: Window delegate

    func windowDidResize(_ notification: Notification) {
        if !detached { updateArrow() }
        if !animating, programmatic == 0 { save() }
        invalidateShadow()
    }
}


private extension NSBezierPath {
    var cgPath: CGPath {
        let path = CGMutablePath(); var pts = [NSPoint](repeating: .zero, count: 3)
        for i in 0..<elementCount {
            switch element(at: i, associatedPoints: &pts) {
            case .moveTo: path.move(to: pts[0])
            case .lineTo: path.addLine(to: pts[0])
            case .curveTo, .cubicCurveTo: path.addCurve(to: pts[2], control1: pts[0], control2: pts[1])
            case .quadraticCurveTo: path.addQuadCurve(to: pts[1], control: pts[0])
            case .closePath: path.closeSubpath()
            @unknown default: break
            }
        }
        return path
    }
}
