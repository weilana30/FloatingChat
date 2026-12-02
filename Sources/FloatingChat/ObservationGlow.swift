import AppKit
import Observation
import QuartzCore

// "Being observed" indicator: a subtle, click-through, Apple-Intelligence-style outline around whatever
// will be captured, plus a brief shutter flash right after a screenshot is taken.
//
// All overlay windows belong to this process, and every capture path (Capture.snapshot) excludes every
// window owned by this process (display / region filters) or captures one other window only, so the
// overlays can never appear in a screenshot.

@MainActor @Observable
final class ObservationGlowSettings {
    static let shared = ObservationGlowSettings()
    var enabled: Bool { didSet { UserDefaults.standard.set(enabled, forKey: "observation.glow") } }
    private init() { enabled = UserDefaults.standard.object(forKey: "observation.glow") as? Bool ?? true }
}

private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

/// Borderless, transparent, click-through window that is allowed to hang past screen edges.
private final class OverlayPanel: NSPanel {
    let glowView = GlowView(frame: .zero)
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(showsGlow: Bool) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .transient]
        backgroundColor = .clear; isOpaque = false; hasShadow = false
        ignoresMouseEvents = true; isReleasedWhenClosed = false; hidesOnDeactivate = false
        isExcludedFromWindowsMenu = true
        glowView.showsGlow = showsGlow
        contentView = glowView
    }
}

private final class GlowView: NSView {
    var showsGlow = true { didSet { crispParent.isHidden = !showsGlow; blurParent.isHidden = !showsGlow } }

    private let crispParent = CALayer(), crispHost = CALayer(), crispGrad = CAGradientLayer(), crispMask = CALayer()
    private let blurParent = CALayer(), blurHost = CALayer(), blurGrad = CAGradientLayer(), blurMask = CALayer()
    private let whiteRing = CALayer(), sheen = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer = CALayer()
        wantsLayer = true
        layer?.masksToBounds = false
        let colors: [CGColor] = [
            NSColor(red: 1.00, green: 0.55, blue: 0.20, alpha: 1), NSColor(red: 1.00, green: 0.30, blue: 0.55, alpha: 1),
            NSColor(red: 0.68, green: 0.35, blue: 0.95, alpha: 1), NSColor(red: 0.25, green: 0.50, blue: 1.00, alpha: 1),
            NSColor(red: 0.68, green: 0.35, blue: 0.95, alpha: 1), NSColor(red: 1.00, green: 0.30, blue: 0.55, alpha: 1),
            NSColor(red: 1.00, green: 0.55, blue: 0.20, alpha: 1),
        ].map(\.cgColor)
        for (parent, host, grad, mask) in [(blurParent, blurHost, blurGrad, blurMask), (crispParent, crispHost, crispGrad, crispMask)] {
            grad.type = .conic
            grad.colors = colors
            grad.startPoint = CGPoint(x: 0.5, y: 0.5)
            grad.endPoint = CGPoint(x: 0.5, y: 1)
            mask.borderColor = NSColor.black.cgColor
            mask.cornerCurve = .continuous
            host.mask = mask
            host.addSublayer(grad)
            parent.addSublayer(host)
            layer?.addSublayer(parent)
        }
        crispParent.opacity = 0.4
        blurParent.opacity = 0.32
        if let f = CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: 5]) { blurParent.filters = [f] }

        sheen.backgroundColor = NSColor.white.cgColor
        sheen.cornerCurve = .continuous
        sheen.opacity = 0
        whiteRing.borderColor = NSColor.white.cgColor
        whiteRing.cornerCurve = .continuous
        whiteRing.shadowColor = NSColor.white.cgColor
        whiteRing.shadowOpacity = 0.9; whiteRing.shadowRadius = 5; whiteRing.shadowOffset = .zero
        whiteRing.opacity = 0
        layer?.addSublayer(sheen)
        layer?.addSublayer(whiteRing)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Lays out every layer for the area `margin` points inside the view bounds.
    func layoutGlow(margin: CGFloat, radius: CGFloat) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let b = bounds
        let area = b.insetBy(dx: margin, dy: margin)
        let diag = hypot(area.width, area.height) + 4
        for (parent, host, grad, mask, width) in [(blurParent, blurHost, blurGrad, blurMask, CGFloat(9)), (crispParent, crispHost, crispGrad, crispMask, CGFloat(2.5))] {
            parent.frame = b; host.frame = b
            mask.frame = area; mask.borderWidth = width; mask.cornerRadius = radius
            grad.bounds = CGRect(x: 0, y: 0, width: diag, height: diag)
            grad.position = CGPoint(x: area.midX, y: area.midY)
        }
        sheen.frame = area; sheen.cornerRadius = radius
        whiteRing.frame = area; whiteRing.cornerRadius = radius; whiteRing.borderWidth = 2.5
        updateRotation()
    }

    func updateRotation() {
        for grad in [blurGrad, crispGrad] {
            if reduceMotion { grad.removeAnimation(forKey: "spin"); continue }
            if grad.animation(forKey: "spin") == nil {
                let a = CABasicAnimation(keyPath: "transform.rotation.z")
                a.fromValue = 0; a.toValue = -2 * Double.pi
                a.duration = 14; a.repeatCount = .infinity
                grad.add(a, forKey: "spin")
            }
        }
    }

    func shutter() {
        sheen.removeAllAnimations(); whiteRing.removeAllAnimations()
        if reduceMotion {
            let a = CAKeyframeAnimation(keyPath: "opacity")
            a.values = [0, 0.55, 0]; a.keyTimes = [0, 0.4, 1]; a.duration = 0.25
            whiteRing.add(a, forKey: "blip")
            return
        }
        let s = CAKeyframeAnimation(keyPath: "opacity")
        s.values = [0, 0.25, 0]; s.keyTimes = [0, 0.3, 1]; s.duration = 0.42
        s.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeIn)]
        sheen.add(s, forKey: "shutter")
        let r = CAKeyframeAnimation(keyPath: "opacity")
        r.values = [0, 0.8, 0]; r.keyTimes = [0, 0.25, 1]; r.duration = 0.42
        r.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeIn)]
        whiteRing.add(r, forKey: "shutter")
    }
}

@MainActor
final class ObservationGlow {
    static let shared = ObservationGlow()

    private weak var model: ChatModel?
    private var panelShown: () -> Bool = { false }
    private weak var chatWindow: NSWindow?
    private let panel = OverlayPanel(showsGlow: true)
    private var flashPanel: OverlayPanel?
    private var timer: Timer?
    private var interval: TimeInterval = 0
    private var shownKey: CaptureTarget?
    private var shownFrame: NSRect = .zero
    private var showing = false {
        didSet { if showing != oldValue { onShowingChanged?(showing) } }
    }
    /// True while the persistent glow is on screen (or fading in). RegionFrame follows this instead of duplicating the rules.
    var isShowing: Bool { showing }
    var onShowingChanged: ((Bool) -> Void)?
    /// Region rect (global Cocoa coords) being dragged right now; overrides the model's region until cleared.
    private(set) var liveRegion: NSRect?
    private var fadeToken = 0
    private let settings = ObservationGlowSettings.shared

    func start(model: ChatModel, panel chatPanel: NSWindow, panelShown: @escaping () -> Bool) {
        self.model = model
        self.chatWindow = chatPanel
        self.panelShown = panelShown
        let nc = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            nc.addObserver(forName: name, object: chatPanel, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        }
        observeModel()
        tick()
    }

    /// Re-evaluates whenever sharing, the target, or the glow toggle changes (the key/timer triggers alone miss these).
    private func observeModel() {
        withObservationTracking {
            if let m = model { _ = m.captureEnabled; _ = m.captureTarget }
            _ = settings.enabled
        } onChange: { [weak self] in
            guard let glow = self else { return }
            Task { @MainActor in glow.observeModel(); glow.tick() }
        }
    }

    /// Polls only while the glow is visible (to follow the target window / notice hide or tuck).
    private func schedule(_ i: TimeInterval?) {
        guard let i else { timer?.invalidate(); timer = nil; interval = 0; return }
        guard i != interval else { return }
        interval = i
        timer?.invalidate()
        let t = Timer(timeInterval: i, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        t.tolerance = i * 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: Geometry

    private struct Area { var rect: NSRect; var margin: CGFloat; var radius: CGFloat }

    private static func cocoaRect(fromGlobalTopLeft r: CGRect) -> NSRect {
        let h = CGDisplayBounds(CGMainDisplayID()).height
        return NSRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
    }

    private static func windowInfo(_ id: CGWindowID) -> (pid: pid_t, bounds: CGRect)? {
        guard let arr = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]], let d = arr.first,
              (d[kCGWindowIsOnscreen as String] as? Bool) == true,
              let bd = d[kCGWindowBounds as String] as? NSDictionary, let b = CGRect(dictionaryRepresentation: bd),
              let pid = d[kCGWindowOwnerPID as String] as? Int32 else { return nil }
        return (pid, b)
    }

    private static func mouseScreenFrame() -> NSRect? {
        let p = NSEvent.mouseLocation
        return (NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main)?.frame
    }

    private static func regionGlobal(_ displayID: CGDirectDisplayID, _ rect: CGRect) -> CGRect {
        let o = CGDisplayBounds(displayID).origin
        return rect.offsetBy(dx: o.x, dy: o.y)
    }

    private func area(for target: CaptureTarget, fellBack: Bool = false) -> Area? {
        if fellBack { return Self.mouseScreenFrame().map { Area(rect: $0, margin: 0, radius: 10) } }
        switch target {
        case .display:
            return Self.mouseScreenFrame().map { Area(rect: $0, margin: 0, radius: 10) }
        case .window(let id, _, _, _):
            guard let i = Self.windowInfo(id) else { return nil }
            return Area(rect: Self.cocoaRect(fromGlobalTopLeft: i.bounds), margin: 16, radius: 10)
        case .region(let d, let r):
            return Area(rect: Self.cocoaRect(fromGlobalTopLeft: Self.regionGlobal(d, r)), margin: 16, radius: 6)
        }
    }

    // MARK: Persistent glow

    private func tick() {
        guard let model, settings.enabled, model.captureEnabled, panelShown(), chatPanelIsKey() else { hideGlow(); return }
        let target = model.captureTarget
        var a: Area?
        var poll: TimeInterval = 0.3
        switch target {
        case .window(let id, _, _, _):
            if let i = Self.windowInfo(id) { a = Area(rect: Self.cocoaRect(fromGlobalTopLeft: i.bounds), margin: 16, radius: 10) }
            poll = 1.0 / 15
        case .region where liveRegion != nil:
            a = Area(rect: liveRegion!, margin: 16, radius: 6)
        case .display, .region:
            a = area(for: target)
        }
        guard let a else { hideGlow(); return }
        schedule(poll)
        showGlow(a, key: target)
    }

    /// Re-frames the glow immediately (no fade) while a region is being dragged. Pass nil on mouse-up.
    func setLiveRegion(_ r: NSRect?) {
        liveRegion = r
        guard showing, let r, let model else { return }
        showGlow(Area(rect: r, margin: 16, radius: 6), key: model.captureTarget)
    }

    private func chatPanelIsKey() -> Bool { chatWindow?.isKeyWindow ?? false }

    private func showGlow(_ a: Area, key: CaptureTarget) {
        let frame = a.rect.insetBy(dx: -a.margin, dy: -a.margin)
        var sameRegionKind = false
        if case .region = key, case .region? = shownKey { sameRegionKind = true }   // resizing a region is not a new target
        let newTarget = (shownKey != key && !sameRegionKind) || (key == .display && frame != shownFrame)
        if frame != shownFrame || !showing {
            panel.setFrame(frame, display: true)
            panel.glowView.layoutGlow(margin: a.margin, radius: a.radius)
            shownFrame = frame
        }
        shownKey = key
        if showing && !newTarget { return }
        fadeToken += 1
        if !panel.isVisible || !showing || newTarget { panel.alphaValue = 0 }
        panel.orderFrontRegardless()
        showing = true
        NSAnimationContext.runAnimationGroup { $0.duration = 0.25; panel.animator().alphaValue = 1 }
    }

    private func hideGlow() {
        schedule(nil)
        guard showing else { return }
        showing = false; shownKey = nil
        fadeToken += 1
        let tok = fadeToken
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; self.panel.animator().alphaValue = 0 },
                                             completionHandler: { MainActor.assumeIsolated { if tok == self.fadeToken { self.panel.orderOut(nil) } } })
    }

    // MARK: Capture flash

    /// Shutter effect over the captured area. Call right AFTER the screenshot has been taken.
    func flash(_ target: CaptureTarget, fellBack: Bool = false) {
        guard let a = area(for: target, fellBack: fellBack) else { return }
        flashPanel?.close()
        let p = OverlayPanel(showsGlow: false)
        p.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue + 2)
        p.setFrame(a.rect.insetBy(dx: -a.margin, dy: -a.margin), display: false)
        p.glowView.layoutGlow(margin: a.margin, radius: a.radius)
        p.alphaValue = 1
        p.orderFrontRegardless()
        p.glowView.shutter()
        flashPanel = p
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            MainActor.assumeIsolated { p.close(); if self?.flashPanel === p { self?.flashPanel = nil } }
        }
    }

    func toggleEnabled() {
        settings.enabled.toggle()
        if settings.enabled { tick() } else { hideGlow() }
    }
}

extension AppDelegate {
    @objc func toggleObservationGlow() { ObservationGlow.shared.toggleEnabled() }
}
