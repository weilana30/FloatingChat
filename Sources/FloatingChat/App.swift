import AppKit
import Carbon.HIToolbox
import ImageIO

@main
enum Main {
    static func main() {
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            let delegate = AppDelegate()
            app.delegate = delegate
            app.setActivationPolicy(.accessory)
            app.run()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: AppDelegate?
    private var hotKeyRef: EventHotKeyRef?
    private var badge: NSView?
    private var statusItem: NSStatusItem!
    fileprivate var panel: FloatingPanel!
    fileprivate let model = ChatModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        installEditMenu()
        panel = FloatingPanel(model: model)
        panel.anchorProvider = { [weak self] in self?.statusItem?.button?.window?.frame }
        registerHotKey()
        // New items appear leftmost; autosaveName remembers any ⌘-drag repositioning.
        // (Crowded notched menu bars can hide the leftmost item — see README.)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.autosaveName = "FloatingChat"
        if let button = statusItem.button {
            button.image = Self.robotIcon()
            button.target = self
            button.action = #selector(statusClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            let dot = NSView(frame: NSRect(x: button.bounds.maxX - 9, y: button.bounds.maxY - 9, width: 6, height: 6))
            dot.autoresizingMask = [.minXMargin, .minYMargin]
            dot.wantsLayer = true
            dot.layer?.backgroundColor = NSColor.systemRed.cgColor
            dot.layer?.cornerRadius = 3
            dot.isHidden = true
            button.addSubview(dot)
            badge = dot
        }
        installTestHook()
        ObservationGlow.shared.start(model: model, panel: panel, panelShown: { [weak self] in guard let p = self?.panel else { return false }; return p.isVisible && !p.tucked && p.alphaValue > 0.01 })
        RegionFrame.shared.start(model: model)
        model.onReplyReady = { [weak self] on in self?.badge?.isHidden = !on; self?.panel.setTabBadge(on && self?.panel.tucked == true) }
    }

    // Global hotkey: Option+Space toggles the panel.
    private func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { AppDelegate.shared?.panel.toggle() } }
            return noErr
        }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x46434854), id: 1)  // 'FCHT'
        RegisterEventHotKey(UInt32(kVK_Space), UInt32(optionKey), id, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    /// Accessory apps show no menu bar, but key equivalents (⌘C/⌘V/⌘X/⌘A/⌘Z) route through NSApp.mainMenu.
    private func installEditMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        appItem.submenu = NSMenu()
        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: ""); main.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        func add(_ t: String, _ sel: Selector, _ k: String, _ m: NSEvent.ModifierFlags = .command) {
            let i = NSMenuItem(title: t, action: sel, keyEquivalent: k)
            i.keyEquivalentModifierMask = m
            edit.addItem(i)
        }
        add("Undo", Selector(("undo:")), "z")
        add("Redo", Selector(("redo:")), "z", [.command, .shift])
        edit.addItem(.separator())
        add("Cut", #selector(NSText.cut(_:)), "x")
        add("Copy", #selector(NSText.copy(_:)), "c")
        add("Paste", #selector(NSText.paste(_:)), "v")
        add("Select All", #selector(NSText.selectAll(_:)), "a")
        editItem.submenu = edit
        NSApp.mainMenu = main
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "New Chat", action: #selector(newChat), keyEquivalent: "").target = self
        let recent = model.chats.filter { !$0.messages.isEmpty }.sorted { $0.updatedAt > $1.updatedAt }.prefix(8)
        if !recent.isEmpty {
            let rItem = NSMenuItem(title: "Recent Chats", action: nil, keyEquivalent: "")
            let rm = NSMenu()
            for c in recent {
                let t = c.title.isEmpty ? "New Chat" : c.title
                let it = rm.addItem(withTitle: t, action: #selector(pickChat(_:)), keyEquivalent: "")
                it.target = self
                it.representedObject = c.id.uuidString
                it.state = c.id == model.currentChatID ? .on : .off
            }
            rItem.submenu = rm
            menu.addItem(rItem)
        }
        menu.addItem(.separator())
        let capItem = NSMenuItem(title: "Screen Context", action: nil, keyEquivalent: "")
        let cap = NSMenu()
        for (title, sym, tag, on) in [("Full Screen", "display", 0, model.captureEnabled && model.captureTarget == .display),
                                      ("One Window\u{2026}", "macwindow", 1, model.isWindowTarget),
                                      (model.regionMenuTitle, "rectangle.dashed", 3, model.isRegionTarget),
                                      ("No Screen", "eye.slash", 2, !model.captureEnabled)] {
            let it = cap.addItem(withTitle: title, action: #selector(pickCapture(_:)), keyEquivalent: "")
            it.target = self
            it.tag = tag
            it.image = NSImage(systemSymbolName: sym, accessibilityDescription: title)
            it.state = on ? .on : .off
        }
        let glowIt = cap.addItem(withTitle: "Show Observation Glow", action: #selector(toggleObservationGlow), keyEquivalent: ""); glowIt.target = self; glowIt.state = ObservationGlowSettings.shared.enabled ? .on : .off
        capItem.submenu = cap
        menu.addItem(capItem)

        let provItem = NSMenuItem(title: "Provider", action: nil, keyEquivalent: "")
        let prov = NSMenu()
        for p in Provider.allCases {
            let it = prov.addItem(withTitle: p.title, action: #selector(pickProvider(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = p.rawValue
            it.state = p == model.provider ? .on : .off
        }
        provItem.submenu = prov
        menu.addItem(provItem)

        if panel.detached {
            menu.addItem(.separator())
            menu.addItem(withTitle: "Reattach to Menu Bar", action: #selector(reattach), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit FloatingChat", action: #selector(quit), keyEquivalent: "q").target = self
        return menu
    }

    @objc private func pickChat(_ sender: NSMenuItem) {
        guard let s = sender.representedObject as? String, let id = UUID(uuidString: s) else { return }
        model.switchTo(id)
        panel.present()
    }

    @objc private func pickCapture(_ sender: NSMenuItem) {
        switch sender.tag {
        case 0: model.chooseFullScreen()
        case 1: model.chooseOneWindow()
        case 3: model.chooseRegion()
        default: model.chooseNoScreen()
        }
    }

    @objc private func pickProvider(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let p = Provider(rawValue: raw), p != model.provider else { return }
        model.select(p, model: model.modelByProvider[p] ?? p.defaultModel)
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
    }

    /// Menu-bar icon: a little robot with a propeller hat and lift lines (template, 18pt).
    /// Drawn in a 24-unit grid, y-down.
    static func robotIcon() -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            let t = NSAffineTransform(); t.scale(by: 0.75); t.concat()
            NSColor.black.set()
            let s = NSBezierPath(roundedRect: NSRect(x: 7, y: 8, width: 10, height: 8.5), xRadius: 2.5, yRadius: 2.5)
            for (a, b) in [((12, 8), (12, 5.2)), ((7, 4.4), (17, 4.4)), ((9, 19.6), (15, 19.6)), ((10.5, 21.8), (13.5, 21.8))] as [((Double, Double), (Double, Double))] {
                s.move(to: NSPoint(x: a.0, y: a.1)); s.line(to: NSPoint(x: b.0, y: b.1))
            }
            s.lineWidth = 1.6; s.lineCapStyle = .round; s.lineJoinStyle = .round; s.stroke()
            for (x, y, r) in [(12.0, 4.4, 1.0), (10.2, 12.2, 1.05), (13.8, 12.2, 1.05)] {
                NSBezierPath(ovalIn: NSRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)).fill()
            }
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "FloatingChat"
        return img
    }

    @objc private func statusClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            model.refreshWindows(force: true)
            let menu = buildMenu()
            statusItem.menu = menu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
        } else {
            panel.toggle()
        }
    }

    func applicationWillTerminate(_ notification: Notification) { Dictation.shared.stop(); model.shutdown() }
    func applicationDidResignActive(_ notification: Notification) { Dictation.shared.stop() }

    @objc private func reattach() { panel.reattach(); panel.present() }

    @objc private func newChat() { model.newChatInCurrentProject(); panel.present() }
    @objc private func quit() { NSApp.terminate(nil) }
}

// MARK: - Test hook (only when `defaults write com.floatingchat.app testHooks -bool YES`)

import os

extension AppDelegate {
    fileprivate func installTestHook() {
        guard UserDefaults.standard.bool(forKey: "testHooks") else { return }
        let tl = Logger(subsystem: "com.floatingchat", category: "test")
        model.testSink = { tl.info("\($0, privacy: .public)") }
        DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.floatingchat.test"), object: nil, queue: .main) { [weak self] n in
            let info = (n.userInfo as? [String: Any])?.compactMapValues { $0 as? String } ?? [:]
            MainActor.assumeIsolated { self?.handleTest(info, tl) }
        }
        panel.testLog = { tl.info("\($0, privacy: .public)") }
        tl.info("TEST_HOOK ready")
    }

    fileprivate func handleTest(_ i: [String: String], _ tl: Logger) {
        let m = model
        switch i["cmd"] ?? "" {
        case "send": m.send(i["prompt"] ?? "")
        case "stop": m.stop()
        case "attach": m.addAttachments((i["path"] ?? "").components(separatedBy: "|").filter { !$0.isEmpty }.map { URL(fileURLWithPath: $0) })
        case "extract":
            let (a, notice) = Attachment.make(URL(fileURLWithPath: i["path"] ?? ""))
            if let a { tl.info("TEST_EXTRACT kind=\(String(describing: a.kind), privacy: .public) text=\((AttachmentPrep.extractText(a) ?? "<nil>").replacingOccurrences(of: "\n", with: " / ").prefix(200), privacy: .public)") }
            else { tl.info("TEST_EXTRACT rejected: \(notice, privacy: .public)") }
        case "setDraft": m.draftToRestore = (i["text"] ?? "").replacingOccurrences(of: "\\n", with: "\n")
        case "newChat":
            let p = i["project"] ?? "none"
            m.newChat(projectID: UUID(uuidString: p))
            tl.info("TEST_CHAT new id=\(m.currentChatID.uuidString, privacy: .public) project=\(p, privacy: .public)")
        case "listChats":
            m.commit()
            for c in m.chats.sorted(by: { $0.updatedAt > $1.updatedAt }) {
                tl.info("TEST_CHAT id=\(c.id.uuidString, privacy: .public) cur=\(c.id == m.currentChatID) project=\(c.projectID?.uuidString ?? "none", privacy: .public) provider=\(c.provider.rawValue, privacy: .public) model=\(c.model, privacy: .public) session=\(c.sessionID ?? "none", privacy: .public) msgs=\(c.messages.count) title=\(c.title, privacy: .public)")
            }
            for p in m.projects { tl.info("TEST_PROJECT id=\(p.id.uuidString, privacy: .public) name=\(p.name, privacy: .public) folder=\(p.folder?.path ?? "none", privacy: .public)") }
        case "switchChat":
            if let id = UUID(uuidString: i["id"] ?? "") { m.switchTo(id); tl.info("TEST_CHAT switched cur=\(m.currentChatID.uuidString, privacy: .public) msgs=\(m.messages.count) session=\(m.sessionID ?? "none", privacy: .public)") }
        case "newProject":
            let p = m.createProject(name: i["name"] ?? "", folder: i["folder"].map { URL(fileURLWithPath: $0) })
            tl.info("TEST_PROJECT created id=\(p.id.uuidString, privacy: .public) name=\(p.name, privacy: .public)")
        case "deleteChat": if let id = UUID(uuidString: i["id"] ?? "") { m.deleteChat(id) }
        case "deleteProject": if let id = UUID(uuidString: i["id"] ?? "") { m.deleteProject(id, deleteChats: i["chats"] == "delete") }
        case "renameChat": if let id = UUID(uuidString: i["id"] ?? "") { m.rename(id, to: i["title"] ?? "") }
        case "sidebar": m.setExpanded(true); m.sidebarOpen = (i["open"] ?? "1") == "1"
        case "picker": m.chooseOneWindow()
        case "regionPicker": m.chooseRegion()
        case "regionCancel": RegionPicker.shared.cancel()
        case "setRegion":
            let did = CGMainDisplayID()
            let r = CGRect(x: Double(i["x"] ?? "") ?? 0, y: Double(i["y"] ?? "") ?? 0, width: Double(i["w"] ?? "") ?? 400, height: Double(i["h"] ?? "") ?? 300)
            m.captureEnabled = true; m.captureTarget = .region(displayID: did, rect: r)
            tl.info("TEST_REGION set display=\(did) rect=\(NSStringFromRect(r), privacy: .public)")
        case "captureTest":
            Task { @MainActor in
                do {
                    let panelNo = self.panel.windowNumber > 0 ? [self.panel.windowNumber] : []
                    let r = try await Capture.snapshot(m.captureTarget, excludingWindowNumbers: panelNo)
                    var px = "?"
                    if let src = CGImageSourceCreateWithURL(r.url as CFURL, nil), let pr = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
                        px = "\(pr[kCGImagePropertyPixelWidth] ?? "?")x\(pr[kCGImagePropertyPixelHeight] ?? "?")"
                    }
                    ObservationGlow.shared.flash(m.captureTarget, fellBack: r.fellBackToDisplay)
                    tl.info("TEST_CAPTURE path=\(r.url.path, privacy: .public) px=\(px, privacy: .public) fellBack=\(r.fellBackToDisplay) scale=\(Capture.backingScale(of: CGMainDisplayID()))")
                } catch { tl.error("TEST_ERROR capture \(error.localizedDescription, privacy: .public)") }
            }
        case "flash": ObservationGlow.shared.flash(m.captureTarget)
        case "seedLong":
            m.newChat()
            let n = Int(i["n"] ?? "") ?? 60
            let md = "Here is **bold**, *italic*, and `inline code`.\n\n- item one\n- item two with $x^2+y^2=z^2$\n\n$$\\int_0^\\infty e^{-x^2}\\,dx=\\frac{\\sqrt{\\pi}}{2}$$\n\n```swift\nfunc hello() { print(\"hello world, a fairly long line of code to overflow the card width horizontally\") }\n```\n\nSome closing paragraph text that wraps over a couple of lines so the row has realistic height in the transcript."
            for k in 0..<n {
                m.messages.append(ChatMessage(role: .user, text: "Question number \(k)?"))
                m.messages.append(ChatMessage(role: .assistant, text: "### Answer \(k)\n" + md))
            }
            tl.info("TEST_SEED msgs=\(m.messages.count)")
        case "autoscroll":
            let secs = Double(i["secs"] ?? "") ?? 5
            func findScroll(_ v: NSView) -> NSScrollView? {
                var best: NSScrollView?
                if let sv = v as? NSScrollView, sv.documentView.map({ $0.frame.height > sv.frame.height * 1.5 }) == true { best = sv }
                for c in v.subviews { if let f = findScroll(c), (best == nil || (f.documentView?.frame.height ?? 0) > (best?.documentView?.frame.height ?? 0)) { best = f } }
                return best
            }
            guard let sv = panel.contentView.flatMap(findScroll) else { tl.error("TEST_ERROR no scrollview"); break }
            let start = Date(); var dir: CGFloat = -1; var n = 0
            Timer.scheduledTimer(withTimeInterval: 1.0 / 120, repeats: true) { t in
                MainActor.assumeIsolated {
                    if Date().timeIntervalSince(start) > secs { t.invalidate(); tl.info("TEST_SCROLL done ticks=\(n)"); return }
                    let clip = sv.contentView, doc = sv.documentView!
                    var y = clip.bounds.origin.y + dir * 14
                    let maxY = doc.frame.height - clip.bounds.height
                    if y < 0 { y = 0; dir = 1 } else if y > maxY { y = maxY; dir = -1 }
                    clip.scroll(to: NSPoint(x: 0, y: y)); sv.reflectScrolledClipView(clip); n += 1
                }
            }
        case "show": panel.present()
        case "hide": panel.hide()
        case "close": m.onClose?()
        case "detach":
            let x = Double(i["x"] ?? "") ?? 40, y = Double(i["y"] ?? "") ?? 400
            panel.debugDrop(topLeft: NSPoint(x: x, y: y))
        case "fling":
            panel.testLog = { tl.info("\($0, privacy: .public)") }
            panel.debugFling(topLeft: NSPoint(x: Double(i["x"] ?? "") ?? 400, y: Double(i["y"] ?? "") ?? 500),
                             velocity: CGVector(dx: Double(i["vx"] ?? "") ?? 0, dy: Double(i["vy"] ?? "") ?? 0))
        case "dragsim":
            let pts = (i["points"] ?? "").split(separator: ";").compactMap { seg -> (x: Double, y: Double, t: Double)? in
                let v = seg.split(separator: ",").compactMap { Double($0) }
                return v.count == 3 ? (v[0], v[1], v[2]) : nil
            }
            panel.testLog = { tl.info("\($0, privacy: .public)") }
            panel.debugDragSim(pts)
        case "hoverTab": panel.testLog = { tl.info("\($0, privacy: .public)") }; panel.debugHoverTab()
        case "tabClick": panel.testLog = { tl.info("\($0, privacy: .public)") }; panel.debugClickTab()
        case "bounce":   // leave, then re-enter after `ms`
            panel.debugMouseAway()
            DispatchQueue.main.asyncAfter(deadline: .now() + (Double(i["ms"] ?? "") ?? 200) / 1000) { MainActor.assumeIsolated { self.panel.debugMouseInside() } }
        case "leavePanel": panel.debugMouseAway()
        case "enterPanel": panel.debugMouseInside()
        case "realMouse": panel.debugMouse = nil
        case "clickPanel": panel.testLog = { tl.info("\($0, privacy: .public)") }; panel.debugClickPanel()
        case "probe":
            panel.testLog = { tl.info("\($0, privacy: .public)") }
            for (x, y) in [(200.0, 14.0), (20.0, 14.0), (330.0, 14.0), (200.0, 200.0), (200.0, 430.0), (30.0, 430.0)] { panel.debugProbe(dx: x, dy: y) }
        case "tabHover": panel.debugTabHover((i["on"] ?? "1") == "1")
        case "tabBadge": panel.setTabBadge((i["on"] ?? "1") == "1")
        case "peekState": tl.info("TEST_TUCK state \(self.panel.debugState, privacy: .public)")
        case "tuck": panel.testLog = { tl.info("\($0, privacy: .public)") }; panel.tuck()
        case "untuck": panel.testLog = { tl.info("\($0, privacy: .public)") }; panel.untuck()
        case "reattach": panel.reattach(); panel.present()
        case "dictation":
            if (i["on"] ?? "1") == "1" { Dictation.shared.start { [weak m] t in m?.draftToRestore = t } } else { Dictation.shared.stop() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { tl.info("TEST_DICTATION active=\(Dictation.shared.isActive) \(Dictation.shared.debugEngine, privacy: .public) notice=\(Dictation.shared.notice ?? "none", privacy: .public)") }
            }
        case "yellow": m.onYellow?()
        case "green": m.onToggleZoom?()
        case "expand": m.setExpanded(true)
        case "collapse": m.setExpanded(false)
        case "setProvider":
            if let p = Provider(rawValue: i["provider"] ?? "") { m.select(p, model: i["model"] ?? m.modelByProvider[p] ?? p.defaultModel) }
        case "setTarget":
            let t = i["target"] ?? ""
            if t == "none" { m.captureEnabled = false }
            else if t == "display" { m.captureEnabled = true; m.captureTarget = .display }
            else if t.hasPrefix("window:") {
                let sub = String(t.dropFirst(7)).lowercased()
                Task { @MainActor in
                    let list = (try? await Capture.listWindows()) ?? []
                    if let w = list.first(where: { $0.label.lowercased().contains(sub) }) {
                        m.captureEnabled = true; m.captureTarget = w.target
                        tl.info("TEST_TARGET set \(w.label, privacy: .public) id=\(w.id)")
                    } else { tl.error("TEST_ERROR no window matching \(sub, privacy: .public)") }
                }
            }
        case "effort": if let e = i["level"] { m.effort = e }
        case "usagePopover": m.usagePopover = (i["open"] ?? "1") == "1"
        case "usageFake":   // screenshot aid: pct=NN, optional provider
            var s = UsageSnapshot(primary: UsageWindow(usedPercent: Double(i["pct"] ?? "40"), resetsAt: Date().addingTimeInterval(8040)),
                                  secondary: UsageWindow(usedPercent: 12, resetsAt: Date().addingTimeInterval(3 * 86400)), plan: "plus")
            s.updatedAt = Date().addingTimeInterval(-720)
            m.usage.set(s, m.provider)
        case "usageReload": m.usage.refreshCodex()
        case "state":
            tl.info("TEST_STATE frame=\(NSStringFromRect(self.panel.frame), privacy: .public) isExpanded=\(m.isExpanded) zoomed=\(m.panelZoomed) visible=\(self.panel.isVisible) provider=\(m.provider.rawValue, privacy: .public) model=\(m.model, privacy: .public) effort=\(m.effort, privacy: .public) usage=\(String(describing: m.usage.snapshots[m.provider]), privacy: .public) target=\(String(describing: m.captureEnabled ? m.captureTarget : nil), privacy: .public) messages=\(m.messages.count) session=\(m.sessionID ?? "none", privacy: .public) windowID=\(self.panel.windowNumber) detached=\(self.panel.detached) tucked=\(self.panel.tucked) arrowX=\(self.panel.arrowX) status=\(NSStringFromRect(self.statusItem.button?.window?.frame ?? .zero), privacy: .public) tabID=\(self.panel.tabWindowNumber) tabFrame=\(NSStringFromRect(self.panel.tabFrame), privacy: .public) dictation=\(Dictation.shared.isActive)/\(Dictation.shared.debugEngine, privacy: .public) notices=\(m.messages.filter { $0.role == .notice }.map(\.text).joined(separator: " | "), privacy: .public)")
        default: tl.error("TEST_ERROR unknown cmd")
        }
    }
}
