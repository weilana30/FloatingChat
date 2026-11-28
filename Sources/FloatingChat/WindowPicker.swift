import AppKit
import SwiftUI
import CoreGraphics
import ScreenCaptureKit

// Window picker adapted from ReadAloud's WindowPicker: a floating vibrancy grid of live
// window thumbnails plus a "Click a window" crosshair overlay. Returns a CaptureTarget.window.

private let excludedOwners: Set<String> = ["Window Server", "Dock", "Control Center", "Notification Center", "SystemUIServer", "Menubar", "Spotlight"]

private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
private var fadeDuration: Double { reduceMotion ? 0 : 0.15 }
private func pickerAnimation() -> Animation? { reduceMotion ? nil : .easeOut(duration: 0.12) }

private struct HoverWindow: Equatable {
    let info: CaptureWindowInfo
    let frame: CGRect
}

/// On-screen layer-0 windows, front-to-back, excluding our own process.
private func cgWindows() -> [HoverWindow] {
    guard let arr = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
    let me = ProcessInfo.processInfo.processIdentifier
    var out: [HoverWindow] = []
    for d in arr {
        guard (d[kCGWindowLayer as String] as? Int) == 0,
              let pid = d[kCGWindowOwnerPID as String] as? Int32, pid != me,
              let id = d[kCGWindowNumber as String] as? UInt32,
              let bd = d[kCGWindowBounds as String] as? NSDictionary,
              let r = CGRect(dictionaryRepresentation: bd as CFDictionary),
              let owner = d[kCGWindowOwnerName as String] as? String, !excludedOwners.contains(owner),
              (d[kCGWindowAlpha as String] as? Double ?? 1) > 0.01, r.width > 1, r.height > 1 else { continue }
        let t = d[kCGWindowName as String] as? String ?? ""
        out.append(HoverWindow(info: CaptureWindowInfo(id: id, app: owner, title: t, bundleID: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier), frame: r))
    }
    return out
}

private struct PickerItem: Identifiable {
    let info: CaptureWindowInfo
    let sc: SCWindow
    var id: CGWindowID { info.id }
    var icon: NSImage? { info.icon }
    var label: String { info.title.isEmpty ? info.app : info.title }
}

private func loadItems() async -> [PickerItem] {
    let order = Dictionary(cgWindows().enumerated().map { ($1.info.id, $0) }, uniquingKeysWith: { a, _ in a })
    guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else { return [] }
    let me = ProcessInfo.processInfo.processIdentifier
    let items: [PickerItem] = content.windows.compactMap { w in
        guard w.isOnScreen, w.windowLayer == 0, w.frame.width >= 200, w.frame.height >= 150,
              let app = w.owningApplication, app.processID != me, !excludedOwners.contains(app.applicationName),
              !app.applicationName.isEmpty, order[w.windowID] != nil else { return nil }
        let info = CaptureWindowInfo(id: w.windowID, app: app.applicationName, title: w.title ?? "",
                                     bundleID: app.bundleIdentifier.isEmpty ? nil : app.bundleIdentifier)
        return PickerItem(info: info, sc: w)
    }
    return items.sorted { (order[$0.id] ?? .max) < (order[$1.id] ?? .max) }
}

private func captureThumb(_ w: SCWindow, width: Int = 480) async -> CGImage? {
    let cfg = SCStreamConfiguration()
    cfg.width = width
    cfg.height = max(1, Int(CGFloat(width) * w.frame.height / max(1, w.frame.width)))
    cfg.showsCursor = false
    return try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: cfg)
}

// MARK: Grid view

private final class PickerModel: ObservableObject {
    @Published var items: [PickerItem] = []
    @Published var thumbs: [CGWindowID: CGImage] = [:]
    var onPick: (PickerItem) -> Void = { _ in }
    var onCancel: () -> Void = {}
    var onClickMode: () -> Void = {}
}

private struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView(); v.material = .popover; v.blendingMode = .behindWindow; v.state = .active; return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

private let gridColumns = 3, gridWidth: CGFloat = 780, cellHeight: CGFloat = 196, headerHeight: CGFloat = 58

private struct PickerCell: View {
    let item: PickerItem
    let thumb: CGImage?
    let onTap: () -> Void
    @State private var hover = false
    @State private var pressed = false

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.08))
                if let thumb {
                    Image(decorative: thumb, scale: 1).resizable().aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .padding(4)
                } else if let icon = item.icon {
                    Image(nsImage: icon).resizable().frame(width: 40, height: 40).opacity(0.4)
                }
            }
            .frame(height: 136)
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(hover ? 0.25 : 0.1), lineWidth: 0.5))
            .shadow(color: .black.opacity(hover ? 0.3 : 0), radius: hover ? 10 : 0, y: hover ? 4 : 0)
            .scaleEffect(reduceMotion ? 1 : pressed ? 0.97 : hover ? 1.03 : 1)
            HStack(spacing: 5) {
                if let icon = item.icon { Image(nsImage: icon).resizable().frame(width: 16, height: 16) }
                Text(item.label).font(.system(size: 12)).lineLimit(1).truncationMode(.tail)
                    .foregroundStyle(hover ? Color.primary : Color.secondary)
            }
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onHover { h in withAnimation(pickerAnimation()) { hover = h } }
        .onTapGesture {
            withAnimation(pickerAnimation()) { pressed = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                withAnimation(pickerAnimation()) { pressed = false }
                onTap()
            }
        }
    }
}

private struct HeaderButton: View {
    let title: String
    let symbol: String?
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol) }
            Text(title)
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 11).frame(height: 26)
        .background(Capsule().fill(Color.primary.opacity(hover ? 0.16 : 0.08)))
        .contentShape(Capsule())
        .onHover { hover = $0 }
        .onTapGesture(perform: action)
    }
}

private struct PickerView: View {
    @ObservedObject var model: PickerModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Choose a window to share").font(.system(size: 15, weight: .semibold))
                Spacer()
                HeaderButton(title: "Click a window", symbol: "cursorarrow.click") { model.onClickMode() }
                HeaderButton(title: "Cancel", symbol: nil) { model.onCancel() }
            }
            .padding(.horizontal, 20).frame(height: headerHeight)
            Divider().opacity(0.5)
            if model.items.isEmpty {
                Text("No windows found").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let items = model.items
                let rows = stride(from: 0, to: items.count, by: gridColumns).map { Array(items[$0..<min($0 + gridColumns, items.count)]) }
                ScrollView {
                    VStack(spacing: 12) {
                        ForEach(rows.indices, id: \.self) { r in
                            HStack(alignment: .top, spacing: 16) {
                                ForEach(rows[r]) { it in
                                    PickerCell(item: it, thumb: model.thumbs[it.id]) { model.onPick(it) }
                                }
                                ForEach(0..<(gridColumns - rows[r].count), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity) }
                            }
                        }
                    }.padding(20)
                }
            }
        }
        .frame(width: gridWidth)
        .background { VisualEffect() }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
    }
}

private func panelHeight(items: Int) -> CGFloat {
    let rows = max(1, (items + gridColumns - 1) / gridColumns)
    return min(660, max(260, headerHeight + 40 + CGFloat(rows) * cellHeight))
}

private final class PickerPanel: NSPanel {
    var onCancel: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel() }
    override func keyDown(with e: NSEvent) { if e.keyCode == 53 { onCancel() } else { super.keyDown(with: e) } }
}

// MARK: Click-to-pick overlay

private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class OverlayView: NSView {
    unowned let owner: WindowPicker
    init(frame: NSRect, owner: WindowPicker) { self.owner = owner; super.init(frame: frame) }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self))
    }
    override func mouseMoved(with e: NSEvent) { NSCursor.crosshair.set(); owner.updateHover() }
    override func mouseEntered(with e: NSEvent) { owner.updateHover() }
    override func mouseDown(with e: NSEvent) { owner.clickPick() }
    override func rightMouseDown(with e: NSEvent) { owner.finish(nil) }
    override func keyDown(with e: NSEvent) { if e.keyCode == 53 { owner.finish(nil) } }

    override func draw(_ dirty: NSRect) {
        NSColor(white: 0, alpha: 0.01).setFill()     // near-invisible, but lets the panel receive mouse events
        bounds.fill()
        guard let h = owner.hovered, let screen = window?.screen else { return }
        let primaryH = NSScreen.screens[0].frame.height
        var r = CGRect(x: h.frame.minX, y: primaryH - h.frame.maxY, width: h.frame.width, height: h.frame.height)
        r.origin.x -= screen.frame.minX; r.origin.y -= screen.frame.minY
        guard r.intersects(bounds) else { return }
        let path = NSBezierPath(roundedRect: r.insetBy(dx: 1.5, dy: 1.5), xRadius: 10, yRadius: 10)
        NSColor.controlAccentColor.withAlphaComponent(0.18).setFill(); path.fill()
        NSColor.controlAccentColor.setStroke(); path.lineWidth = 3; path.stroke()
        let text = h.info.label
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white]
        var size = (text as NSString).size(withAttributes: attrs)
        size.width = min(size.width, max(80, r.width - 40))
        let pill = NSRect(x: r.minX + 12, y: max(r.minY + 4, r.maxY - 12 - size.height - 8), width: size.width + 16, height: size.height + 8)
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        (text as NSString).draw(with: pill.insetBy(dx: 8, dy: 4), options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin], attributes: attrs)
    }
}

// MARK: Picker controller

@MainActor
final class WindowPicker {
    static let shared = WindowPicker()

    private var completion: ((CaptureTarget?) -> Void)?
    private var gridPanel: PickerPanel?
    private var overlays: [OverlayPanel] = []
    private var resignObserver: NSObjectProtocol?
    private var thumbTasks: [Task<Void, Never>] = []
    private var hiddenWindows: [NSWindow] = []
    fileprivate var hovered: HoverWindow?

    var isOpen: Bool { completion != nil }

    /// Shows the picker; returns the chosen window target, or nil if cancelled.
    /// FloatingChat's own windows are hidden while it is open and restored afterwards.
    func pick() async -> CaptureTarget? {
        guard Capture.hasPermission else { Capture.requestPermission(); return nil }
        if completion != nil { finish(nil) }
        return await withCheckedContinuation { cont in
            completion = { cont.resume(returning: $0) }
            hiddenWindows = NSApp.windows.filter { $0.isVisible && !($0 is PickerPanel) && !($0 is OverlayPanel) }
            hiddenWindows.forEach { $0.orderOut(nil) }
            Task { @MainActor in
                let items = await loadItems()
                if self.completion != nil { self.showGrid(items) }
            }
        }
    }

    private func showGrid(_ items: [PickerItem]) {
        let model = PickerModel()
        model.items = items
        model.onPick = { [weak self] it in self?.fadeOutThenFinish(it.info.target) }
        model.onCancel = { [weak self] in self?.finish(nil) }
        model.onClickMode = { [weak self] in self?.startClickMode() }
        let size = NSSize(width: gridWidth, height: panelHeight(items: items.count))
        let panel = PickerPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .fullSizeContentView],
                                backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isFloatingPanel = true; panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear; panel.isOpaque = false; panel.hasShadow = true; panel.isReleasedWhenClosed = false
        panel.onCancel = { [weak self] in self?.finish(nil) }
        let host = NSHostingView(rootView: PickerView(model: model))
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host
        let screen = NSScreen.main ?? NSScreen.screens[0]
        panel.setFrameOrigin(NSPoint(x: screen.frame.midX - size.width / 2, y: screen.frame.midY - size.height / 2))
        panel.alphaValue = 0
        gridPanel = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { $0.duration = fadeDuration; panel.animator().alphaValue = 1 }
        // No auto-cancel on resign-key: an accessory app often can't keep key focus on macOS 14,
        // which closed the picker instantly. Cancel button / Esc / picking a window close it.
        thumbTasks = items.map { it in
            Task {
                if let img = await captureThumb(it.sc) { await MainActor.run { model.thumbs[it.id] = img } }
            }
        }
    }

    private func fadeOutThenFinish(_ t: CaptureTarget) {
        guard let panel = gridPanel else { finish(t); return }
        NSAnimationContext.runAnimationGroup({ $0.duration = fadeDuration; panel.animator().alphaValue = 0 },
                                             completionHandler: { [weak self] in MainActor.assumeIsolated { self?.finish(t) } })
    }

    // MARK: Click mode

    private func startClickMode() {
        closeGrid()
        hovered = nil
        for screen in NSScreen.screens {
            let p = OverlayPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            p.backgroundColor = .clear; p.isOpaque = false; p.hasShadow = false; p.ignoresMouseEvents = false
            p.acceptsMouseMovedEvents = true; p.isReleasedWhenClosed = false
            let v = OverlayView(frame: NSRect(origin: .zero, size: screen.frame.size), owner: self)
            p.contentView = v
            p.setFrame(screen.frame, display: true)
            p.makeKeyAndOrderFront(nil)
            p.makeFirstResponder(v)
            overlays.append(p)
        }
        NSApp.activate(ignoringOtherApps: true)
        NSCursor.crosshair.set()
        updateHover()
    }

    fileprivate func updateHover() {
        let loc = NSEvent.mouseLocation
        let pt = CGPoint(x: loc.x, y: NSScreen.screens[0].frame.height - loc.y)   // CG: top-left origin of primary screen
        let h = cgWindows().first { $0.frame.contains(pt) }
        if h != hovered { hovered = h; overlays.forEach { $0.contentView?.needsDisplay = true } }
    }

    fileprivate func clickPick() {
        updateHover()
        finish(hovered?.info.target)
    }

    // MARK: Finish

    private func closeGrid() {
        if let o = resignObserver { NotificationCenter.default.removeObserver(o); resignObserver = nil }
        thumbTasks.forEach { $0.cancel() }; thumbTasks = []
        gridPanel?.close(); gridPanel = nil
    }

    fileprivate func finish(_ picked: CaptureTarget?) {
        guard let done = completion else { return }
        completion = nil
        closeGrid()
        overlays.forEach { $0.close() }; overlays = []
        hovered = nil
        hiddenWindows.forEach { $0.orderFrontRegardless() }
        hiddenWindows = []
        done(picked)
    }
}
