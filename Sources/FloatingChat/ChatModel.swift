import Foundation
import Observation
import AppKit
import os

typealias Provider = CLIProvider

extension CLIProvider: Identifiable {
    public var id: String { rawValue }
    var title: String { self == .claude ? "Claude" : "Codex" }
    var glyph: String { self == .claude ? "sparkle" : "chevron.left.forwardslash.chevron.right" }
    var builtInModels: [String] {
        switch self {
        case .claude:
            return ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5", "claude-fable-5-2", "opus", "sonnet", "haiku"]
        case .codex:
            return ["gpt-6.1-terra", "gpt-6.1-sol", "gpt-6-astra", "gpt-6-sol", "gpt-6-luna", "gpt-5.6-sol", "gpt-5.6-terra", "gpt-5.6-luna"]
        }
    }
    var defaultModel: String { self == .claude ? "sonnet" : "gpt-6-luna" }
    var effortLevels: [String] { self == .claude ? ["low", "medium", "high", "xhigh", "max"] : ["minimal", "low", "medium", "high", "xhigh"] }
}

func effortLabel(_ e: String) -> String { e == "xhigh" ? "Extra High" : e.capitalized }

/// "claude-opus-5-5" -> "Opus 5.5", "sonnet" -> "Sonnet"; other ids (gpt-...) are shown as-is.
func displayModelName(_ id: String) -> String {
    guard id.hasPrefix("claude-") || ["opus", "sonnet", "haiku", "fable"].contains(id) else { return id }
    let parts = id.replacingOccurrences(of: "claude-", with: "").split(separator: "-").map(String.init)
    guard let first = parts.first, parts.dropFirst().allSatisfy({ Int($0) != nil }) else { return id }
    return ([first.capitalized] + (parts.count > 1 ? [parts.dropFirst().joined(separator: ".")] : [])).joined(separator: " ")
}

struct ChatMessage: Identifiable, Equatable, Codable {
    enum Role: String, Codable { case user, assistant, notice, error }
    // Transient fields (imageURL: temp screenshot, isStreaming) are not persisted.
    enum CodingKeys: String, CodingKey { case id, role, text, showSettingsButton, attachments, thinking, thinkingSeconds, screenLabel }
    let id: UUID
    let role: Role
    var text: String
    var imageURL: URL?
    var isStreaming = false
    var showSettingsButton = false
    /// Display names of files attached to a user message (contents are never stored).
    var attachments: [String]?
    /// Set when a screenshot was attached on send: chip label ("Screen", app name, or "Region"). Old chats decode without it.
    var screenLabel: String?
    /// Streamed reasoning / thinking text (optional; old chats decode without it).
    var thinking: String?
    var thinkingSeconds: Double?
    var thinkingStart: Date?   // transient
    init(id: UUID = UUID(), role: Role, text: String, imageURL: URL? = nil, isStreaming: Bool = false, showSettingsButton: Bool = false, attachments: [String]? = nil) {
        self.id = id; self.role = role; self.text = text; self.imageURL = imageURL
        self.isStreaming = isStreaming; self.showSettingsButton = showSettingsButton; self.attachments = attachments
    }
}

private let log = Logger(subsystem: "com.floatingchat", category: "model")

@Observable @MainActor
final class ChatModel {
    var messages: [ChatMessage] = []
    var provider: Provider {
        didSet {
            defaults.set(provider.rawValue, forKey: "provider")
            if provider != oldValue { log.info("provider changed to \(self.provider.rawValue, privacy: .public); session reset"); sessionID = nil }
        }
    }
    var modelByProvider: [Provider: String]
    var customModels: [Provider: [String]]
    var effortByProvider: [Provider: String]
    var usagePopover = false
    @ObservationIgnored let usage = UsageStore()
    var isExpanded: Bool
    var isSending = false
    var captureEnabled: Bool { didSet { defaults.set(captureEnabled, forKey: "capture.enabled") } }
    var captureTarget: CaptureTarget { didSet { saveTarget() } }
    var availableWindows: [CaptureWindowInfo] = []
    var windowsError: String?
    var captureFlashTick = 0
    var dictationTick = 0
    @ObservationIgnored var recentAttachURLs: [String: Date] = [:]
    var attachments: [Attachment] = []   // draft attachments, cleared on send
    var panelDetached = false            // mirrored from FloatingPanel (for the + menu)
    @ObservationIgnored var hasDraft = false
    @ObservationIgnored var onClose: (() -> Void)?
    @ObservationIgnored var onToggleZoom: (() -> Void)?
    @ObservationIgnored var onYellow: (() -> Void)?
    var panelZoomed = false              // mirrored from FloatingPanel (green button fills the screen)
    var panelIsKey = false               // mirrored from FloatingPanel (traffic lights tint)
    @ObservationIgnored var onReattach: (() -> Void)?
    @ObservationIgnored var inputHeight: CGFloat = 44
    @ObservationIgnored var onInputHeightChange: ((CGFloat) -> Void)?
    var focusTick = 0                    // bump to focus the input field
    var draftToRestore: String?          // ChatView consumes this to refill the input
    /// Session id of the current conversation (CLIRunner sets it; cleared on newChat).
    var sessionID: String?

    // Chats & projects
    var chats: [Chat] = []
    var projects: [Project] = []
    var currentChatID = UUID()
    var sidebarOpen = false { didSet { if sidebarOpen != oldValue { onSidebarChange?(sidebarOpen) } } }
    @ObservationIgnored var onSidebarChange: ((Bool) -> Void)?
    @ObservationIgnored let store = ChatStore()

    // Wiring (not observed).
    @ObservationIgnored var onExpandedChange: ((Bool) -> Void)?   // set by FloatingPanel
    @ObservationIgnored var onHide: (() -> Void)?
    @ObservationIgnored var isPanelVisible: (() -> Bool)?          // set by FloatingPanel
    @ObservationIgnored var onReplyReady: ((Bool) -> Void)?        // set by App (status-item badge)
    @ObservationIgnored var stopHandler: (() -> Void)?
    @ObservationIgnored var panelWindowNumber: (() -> Int?)?      // set by FloatingPanel
    @ObservationIgnored var testSink: ((String) -> Void)?          // test hook only
    @ObservationIgnored var lastImagePath: String?
    @ObservationIgnored var lastFellBack = false
    @ObservationIgnored var lastCWD = ""
    @ObservationIgnored private var runner: CLIRunner?
    @ObservationIgnored private var turnTask: Task<Void, Never>?
    @ObservationIgnored private var activeTurn: UUID?
    @ObservationIgnored private var screenshots: [URL] = []
    @ObservationIgnored private var lastWindowRefresh = Date.distantPast
    @ObservationIgnored private let defaults = UserDefaults.standard

    init() {
        let d = UserDefaults.standard
        provider = Provider(rawValue: d.string(forKey: "provider") ?? "") ?? .claude
        isExpanded = true  // always launch in full mode (min size; panel resets its size)
        d.removeObject(forKey: "panel.expanded")
        captureEnabled = d.object(forKey: "capture.enabled") as? Bool ?? true
        if let data = d.data(forKey: "capture.target"), let t = try? JSONDecoder().decode(CaptureTarget.self, from: data) {
            captureTarget = t
        } else { captureTarget = .display }
        modelByProvider = Dictionary(uniqueKeysWithValues: Provider.allCases.map {
            ($0, d.string(forKey: "model.\($0.rawValue)") ?? $0.defaultModel)
        })
        effortByProvider = Dictionary(uniqueKeysWithValues: Provider.allCases.map { p in
            (p, d.string(forKey: "effort.\(p.rawValue)").flatMap { p.effortLevels.contains($0) ? $0 : nil } ?? "medium")
        })
        customModels = Dictionary(uniqueKeysWithValues: Provider.allCases.map {
            ($0, d.stringArray(forKey: "custom.\($0.rawValue)") ?? [])
        })
        projects = store.loadProjects()
        chats = store.loadChats().filter { !$0.messages.isEmpty }
        if let s = d.string(forKey: "chat.current"), let id = UUID(uuidString: s), let c = chats.first(where: { $0.id == id }) ?? chats.max(by: { $0.updatedAt < $1.updatedAt }) {
            restore(c)
        } else if let c = chats.max(by: { $0.updatedAt < $1.updatedAt }) {
            restore(c)
        } else {
            let c = Chat(provider: provider, model: model)
            chats = [c]; currentChatID = c.id
        }
        // Remove screenshots left over from a previous run.
        try? FileManager.default.removeItem(at: Self.screenshotDir)
        stopHandler = { [weak self] in self?.runner?.cancel() }
    }

    static var screenshotDir: URL { FileManager.default.temporaryDirectory.appendingPathComponent("FloatingChat", isDirectory: true) }

    func models(for p: Provider) -> [String] {
        p.builtInModels + (customModels[p] ?? []).filter { !p.builtInModels.contains($0) }
    }

    var model: String {
        get { modelByProvider[provider] ?? provider.defaultModel }
        set { modelByProvider[provider] = newValue; defaults.set(newValue, forKey: "model.\(provider.rawValue)") }
    }

    var effort: String {
        get { effortByProvider[provider] ?? "medium" }
        set { effortByProvider[provider] = newValue; defaults.set(newValue, forKey: "effort.\(provider.rawValue)") }
    }

    func select(_ p: Provider, model m: String) { provider = p; model = m }

    func addCustomModel(_ id: String, for p: Provider) {
        let m = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !m.isEmpty else { return }
        if !p.builtInModels.contains(m) && !(customModels[p] ?? []).contains(m) {
            customModels[p, default: []].append(m)
            defaults.set(customModels[p], forKey: "custom.\(p.rawValue)")
        }
        select(p, model: m)
    }

    func setExpanded(_ on: Bool) {
        guard on != isExpanded else { return }
        if !on && panelZoomed { return }   // collapsing while zoomed goes through the yellow button
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
        if !on { sidebarOpen = false }
        isExpanded = on
        onExpandedChange?(on)
    }

    // MARK: Chats

    private var currentIndex: Int? { chats.firstIndex { $0.id == currentChatID } }

    /// The current chat with live state merged in.
    var currentChat: Chat {
        var c = currentIndex.map { chats[$0] } ?? Chat(id: currentChatID, provider: provider, model: model)
        c.messages = messages; c.sessionID = sessionID; c.provider = provider; c.model = model
        return c
    }

    var currentProject: Project? { currentChat.projectID.flatMap { id in projects.first { $0.id == id } } }
    var currentTitle: String { let t = currentChat.title; return t.isEmpty ? "New Chat" : t }

    /// Copy live state into the chats array and schedule a save (empty chats are never written).
    func commit() {
        guard let i = currentIndex else { return }
        let was = chats[i].messages
        chats[i].messages = messages; chats[i].sessionID = sessionID
        chats[i].provider = provider; chats[i].model = model
        if was != messages { chats[i].updatedAt = Date() }
        if !messages.isEmpty { store.save(chats[i]) }
        defaults.set(currentChatID.uuidString, forKey: "chat.current")
    }

    private func restore(_ c: Chat) {
        currentChatID = c.id
        provider = c.provider
        model = c.model
        sessionID = c.sessionID
        messages = c.messages
        defaults.set(c.id.uuidString, forKey: "chat.current")
    }

    /// Drops the current chat if it never got a message.
    private func discardCurrentIfEmpty() {
        if messages.isEmpty, let i = currentIndex { chats.remove(at: i) }
    }

    func newChatInCurrentProject() { newChat(projectID: currentChat.projectID) }

    func newChat(projectID: UUID? = nil) {
        Dictation.shared.stop()
        stop()
        commit()
        if messages.isEmpty, let i = currentIndex {          // reuse the empty chat
            chats[i].projectID = projectID
            sessionID = nil
        } else {
            let c = Chat(projectID: projectID, provider: provider, model: model)
            chats.append(c)
            currentChatID = c.id
            messages = []; sessionID = nil
        }
        cleanupScreenshots()
        defaults.set(currentChatID.uuidString, forKey: "chat.current")
        focusTick += 1
    }

    func switchTo(_ id: UUID) {
        guard id != currentChatID, let c = chats.first(where: { $0.id == id }) else { return }
        Dictation.shared.stop()
        stop()
        commit()
        discardCurrentIfEmpty()
        restore(c)
        draftToRestore = ""
        focusTick += 1
        log.info("switched to chat \(id.uuidString, privacy: .public) session=\(c.sessionID ?? "none", privacy: .public)")
    }

    func rename(_ id: UUID, to title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let i = chats.firstIndex(where: { $0.id == id }) else { return }
        chats[i].title = t
        if id == currentChatID { commit() } else if !chats[i].messages.isEmpty { store.save(chats[i]) }
    }

    func deleteChat(_ id: UUID) {
        guard let i = chats.firstIndex(where: { $0.id == id }) else { return }
        let pid = chats[i].projectID
        if id == currentChatID {
            stop()
            chats.remove(at: i)
            store.delete(chatID: id)
            if let next = chats.filter({ !$0.messages.isEmpty }).max(by: { $0.updatedAt < $1.updatedAt }) { restore(next) }
            else {
                let c = Chat(projectID: pid, provider: provider, model: model)
                chats.append(c); currentChatID = c.id; messages = []; sessionID = nil
            }
        } else {
            chats.remove(at: i)
            store.delete(chatID: id)
        }
    }

    func moveChat(_ id: UUID, toProject pid: UUID?) {
        guard let i = chats.firstIndex(where: { $0.id == id }), chats[i].projectID != pid else { return }
        let oldDir = folder(for: chats[i].projectID), newDir = folder(for: pid)
        chats[i].projectID = pid
        // Claude sessions are stored per working directory, so a resume from another folder can't find them.
        if oldDir != newDir {
            chats[i].sessionID = nil
            if id == currentChatID { sessionID = nil }
        }
        if id == currentChatID { commit() } else if !chats[i].messages.isEmpty { store.save(chats[i]) }
    }

    // MARK: Projects

    @discardableResult
    func createProject(name: String, folder: URL?) -> Project {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = Project(name: n.isEmpty ? (folder?.lastPathComponent ?? "Project") : n, folder: folder)
        projects.append(p)
        store.save(projects: projects)
        return p
    }

    func renameProject(_ id: UUID, to name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, let i = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[i].name = n
        store.save(projects: projects)
    }

    func setFolder(_ id: UUID, _ url: URL?) {
        guard let i = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[i].folder = url
        store.save(projects: projects)
    }

    func deleteProject(_ id: UUID, deleteChats: Bool) {
        guard projects.contains(where: { $0.id == id }) else { return }
        let members = chats.filter { $0.projectID == id }.map(\.id)
        if deleteChats {
            for c in members { deleteChat(c) }
        } else {
            for c in members { moveChat(c, toProject: nil) }
        }
        for i in chats.indices where chats[i].projectID == id { chats[i].projectID = nil }   // e.g. empty current chat
        projects.removeAll { $0.id == id }
        store.save(projects: projects)
    }

    func folder(for projectID: UUID?) -> URL? {
        projectID.flatMap { id in projects.first { $0.id == id }?.folder }
    }

    // MARK: Interactive helpers (NSAlert / NSOpenPanel)

    private func askText(_ title: String, _ initial: String, ok: String = "Rename") -> String? {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = initial
        alert.accessoryView = field
        alert.addButton(withTitle: ok)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }

    private func pickFolder(_ message: String) -> URL? {
        let op = NSOpenPanel()
        op.canChooseDirectories = true; op.canChooseFiles = false; op.canCreateDirectories = true
        op.allowsMultipleSelection = false
        op.message = message
        op.prompt = "Choose"
        NSApp.activate(ignoringOtherApps: true)
        return op.runModal() == .OK ? op.url : nil
    }

    func promptRenameChat(_ id: UUID) {
        guard let c = chats.first(where: { $0.id == id }), let t = askText("Rename chat", c.title) else { return }
        rename(id, to: t)
    }

    func confirmDeleteChat(_ id: UUID) {
        guard let c = chats.first(where: { $0.id == id }) else { return }
        let a = NSAlert()
        a.messageText = "Delete \u{201C}\(c.title.isEmpty ? "New Chat" : c.title)\u{201D}?"
        a.informativeText = "This can\u{2019}t be undone."
        a.alertStyle = .warning
        a.addButton(withTitle: "Delete"); a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn { deleteChat(id) }
    }

    func newProjectInteractive() {
        guard let url = pickFolder("Choose a folder for the new project") else { return }
        let p = createProject(name: url.lastPathComponent, folder: url)
        newChat(projectID: p.id)
    }

    func promptRenameProject(_ id: UUID) {
        guard let p = projects.first(where: { $0.id == id }), let t = askText("Rename project", p.name) else { return }
        renameProject(id, to: t)
    }

    func changeFolderInteractive(_ id: UUID) {
        if let url = pickFolder("Choose a new folder for this project") { setFolder(id, url) }
    }

    func confirmDeleteProject(_ id: UUID) {
        guard let p = projects.first(where: { $0.id == id }) else { return }
        let n = chats.filter { $0.projectID == id && !$0.messages.isEmpty }.count
        let a = NSAlert()
        a.messageText = "Delete project \u{201C}\(p.name)\u{201D}?"
        a.informativeText = n == 0 ? "The project has no chats. Its folder on disk is not touched." : "What should happen to its \(n) chat\(n == 1 ? "" : "s")? The folder on disk is not touched."
        a.alertStyle = .warning
        if n > 0 { a.addButton(withTitle: "Move Chats to General") }
        a.addButton(withTitle: n > 0 ? "Delete Chats" : "Delete")
        a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        let r = a.runModal()
        if n > 0 {
            if r == .alertFirstButtonReturn { deleteProject(id, deleteChats: false) }
            else if r == .alertSecondButtonReturn { deleteProject(id, deleteChats: true) }
        } else if r == .alertFirstButtonReturn { deleteProject(id, deleteChats: false) }
    }

    /// Called on app quit.
    func shutdown() {
        Dictation.shared.stop()
        stop()
        commit()
        store.save(projects: projects)
        store.flush()
        cleanupScreenshots()
    }

    private func cleanupScreenshots() {
        screenshots.forEach(Capture.cleanup)
        screenshots = []
    }

    // MARK: Capture target

    private func saveTarget() {
        if let data = try? JSONEncoder().encode(captureTarget) { defaults.set(data, forKey: "capture.target") }
    }

    func isSelected(_ w: CaptureWindowInfo) -> Bool {
        if case .window(let id, let app, let title, let b) = captureTarget {
            return id == w.id || (b == w.bundleID && title == w.title && app == w.app)
        }
        return false
    }

    var targetShortName: String {
        if !captureEnabled { return "No Screen" }
        return storedTargetName
    }

    /// Name of the stored target, regardless of whether capture is on.
    var storedTargetName: String {
        if case .window(_, let app, _, _) = captureTarget { return app }
        if case .region(_, let r) = captureTarget { return "Region \(Int(r.width)) \u{00D7} \(Int(r.height))" }
        return "Full Screen"
    }

    var targetSymbol: String {
        if case .window = captureTarget { return "macwindow" }
        if case .region = captureTarget { return "rectangle.dashed" }
        return "display"
    }

    /// App icon of the picked window (nil for display / no screen / unknown app).
    var targetIcon: NSImage? {
        guard captureEnabled, case .window(_, _, _, let b) = captureTarget, let b else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: b).first?.icon
    }

    func chooseFullScreen() { captureEnabled = true; captureTarget = .display }
    /// Turns screen context off but keeps the stored target so it can be turned back on.
    func chooseNoScreen() { captureEnabled = false }
    /// Toggles screen sharing, keeping the selected window/region/display. Fresh install defaults to Full Screen.
    func toggleCapture() { captureEnabled.toggle() }

    var isWindowTarget: Bool { if captureEnabled, case .window = captureTarget { return true }; return false }
    var isRegionTarget: Bool { if captureEnabled, case .region = captureTarget { return true }; return false }
    /// "Select Region…" menu title, with a "(W × H)" suffix while a region is active.
    var regionMenuTitle: String {
        if case .region(_, let r) = captureTarget { return "Select Region\u{2026} (\(Int(r.width)) \u{00D7} \(Int(r.height)))" }
        return "Select Region\u{2026}"
    }

    /// Opens the region picker for a fresh draw; on a selection, replaces any old region. Cancel leaves everything unchanged.
    func chooseRegion() {
        Task { @MainActor in
            if let t = await RegionPicker.shared.pick() { captureEnabled = true; captureTarget = t }
        }
    }

    /// Opens the window picker; on a pick, targets that window. Cancel leaves everything unchanged.
    func chooseOneWindow() {
        Task { @MainActor in
            if let t = await WindowPicker.shared.pick() { captureEnabled = true; captureTarget = t }
        }
    }

    /// Refresh the window list (throttled unless `force`).
    func refreshWindows(force: Bool = false) {
        guard force || Date().timeIntervalSince(lastWindowRefresh) > 1 else { return }
        lastWindowRefresh = Date()
        guard Capture.hasPermission else {
            windowsError = "Screen Recording permission needed"
            availableWindows = []
            return
        }
        Task {
            do {
                let w = try await Capture.listWindows()
                availableWindows = w
                windowsError = nil
            } catch {
                windowsError = error.localizedDescription
                log.error("listWindows failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Re-resolve a stored window target (id may be stale after relaunch): id first, then bundleID+title.
    private func resolved(_ target: CaptureTarget) async -> CaptureTarget {
        guard case .window(let id, let app, let title, let b) = target,
              let list = try? await Capture.listWindows() else { return target }
        if list.contains(where: { $0.id == id }) { return target }
        if let m = list.first(where: { $0.bundleID == b && $0.title == title }) ?? list.first(where: { $0.bundleID == b && $0.app == app && title.isEmpty }) {
            captureTarget = m.target
            return m.target
        }
        return target
    }

    // MARK: Sending

    func send(_ text: String) {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // An empty prompt is fine when there is screen context or attachments to send.
        guard !prompt.isEmpty || captureEnabled || !attachments.isEmpty, !isSending else { return }
        Dictation.shared.stop()
        log.info("send: provider=\(self.provider.rawValue, privacy: .public) model=\(self.model, privacy: .public) capture=\(self.captureEnabled) session=\(self.sessionID ?? "none", privacy: .public)")

        if captureEnabled && !Capture.hasPermission {
            log.info("send blocked: no screen recording permission")
            Capture.requestPermission()
            setExpanded(true)
            messages.append(ChatMessage(role: .notice,
                text: "Screen Recording permission is needed to attach a screenshot. Grant it in System Settings, or choose No Screen in the capture menu to send text only.",
                showSettingsButton: true))
            draftToRestore = prompt
            return
        }

        lastImagePath = nil; lastFellBack = false
        let sentAttachments = attachments
        attachments = []
        let userMsg = ChatMessage(role: .user, text: prompt, attachments: sentAttachments.isEmpty ? nil : sentAttachments.map(\.name))
        messages.append(userMsg)
        if let i = currentIndex, chats[i].title.isEmpty {
            let one = (prompt.isEmpty ? (sentAttachments.first?.name ?? "Screen") : prompt).replacingOccurrences(of: "\n", with: " ")
            chats[i].title = one.count > 40 ? String(one.prefix(39)).trimmingCharacters(in: .whitespaces) + "\u{2026}" : one
        }
        commit()
        setExpanded(true)
        isSending = true
        let turn = UUID()
        activeTurn = turn

        turnTask = Task { [weak self] in
            guard let self else { return }
            var imageURL: URL?
            if self.captureEnabled {
                let target = await self.resolved(self.captureTarget)
                do {
                    let panelNo = self.panelWindowNumber?().map { [$0] } ?? []
                    let r = try await Capture.snapshot(target, excludingWindowNumbers: panelNo)
                    guard self.activeTurn == turn else { Capture.cleanup(r.url); return }
                    imageURL = r.url
                    self.lastImagePath = r.url.path; self.lastFellBack = r.fellBackToDisplay
                    self.screenshots.append(r.url)
                    let size = (try? FileManager.default.attributesOfItem(atPath: r.url.path)[.size] as? Int) ?? 0
                    log.info("capture ok: \(r.url.path, privacy: .public) bytes=\(size) fellBack=\(r.fellBackToDisplay)")
                    self.attach(r.url, to: userMsg.id)
                    var label = "Screen"
                    if !r.fellBackToDisplay {
                        if case .window(_, let app, _, _) = target, !app.isEmpty { label = app } else if target.isRegion { label = "Region" }
                    }
                    if let i = self.messages.firstIndex(where: { $0.id == userMsg.id }) { self.messages[i].screenLabel = label; self.commit() }
                    self.captureFlashTick += 1
                    ObservationGlow.shared.flash(target, fellBack: r.fellBackToDisplay)
                    if r.fellBackToDisplay {
                        self.insertNotice(target.isRegion ? "Region\u{2019}s display not found \u{2014} captured the screen" : "Window not found \u{2014} captured the screen", before: userMsg.id, after: true)
                    }
                } catch {
                    guard self.activeTurn == turn else { return }
                    log.error("capture failed: \(error.localizedDescription, privacy: .public)")
                    self.insertNotice("Couldn\u{2019}t capture the screen (\(error.localizedDescription)). Sent without a screenshot.", before: userMsg.id, after: true)
                }
            }
            guard self.activeTurn == turn, !Task.isCancelled else { return }
            var fullPrompt = prompt
            if prompt.isEmpty {
                fullPrompt = imageURL != nil
                    ? "Look at my screen and help with what\u{2019}s shown. If there\u{2019}s a question or task visible, answer or solve it."
                    : (sentAttachments.isEmpty ? "Look at my screen and help with what\u{2019}s shown." : "Please review the attached file(s).")
            }
            var extraImages: [URL] = []
            var extraDocs: [URL] = []
            var attachDir: URL?
            let native = self.provider == .claude
            if !sentAttachments.isEmpty {
                let dir = Self.screenshotDir
                let prepared = await Task.detached { AttachmentPrep.prepare(sentAttachments, dir: dir, nativePDF: native) }.value
                guard self.activeTurn == turn, !Task.isCancelled else { prepared.images.forEach(Capture.cleanup); prepared.turnDir.map(Capture.cleanup); return }
                fullPrompt += prepared.text.isEmpty ? "" : "\n" + prepared.text
                extraImages = prepared.images; extraDocs = prepared.documents; attachDir = prepared.turnDir
                if let t = prepared.turnDir { self.screenshots.append(t) }
                self.screenshots.append(contentsOf: prepared.images)
                for n in prepared.notices { self.insertNotice(n, before: userMsg.id, after: true) }
            }
            self.startCLI(turn: turn, prompt: fullPrompt, imageURL: imageURL, extraImages: extraImages, extraDocs: extraDocs, attachDir: attachDir)
        }
    }

    private func attach(_ url: URL, to id: UUID) {
        if let i = messages.firstIndex(where: { $0.id == id }) { messages[i].imageURL = url }
    }

    private func insertNotice(_ text: String, before id: UUID, after: Bool) {
        let n = ChatMessage(role: .notice, text: text)
        if let i = messages.firstIndex(where: { $0.id == id }) { messages.insert(n, at: after ? i + 1 : i) }
        else { messages.append(n) }
    }

    private func startCLI(turn: UUID, prompt: String, imageURL: URL?, extraImages: [URL] = [], extraDocs: [URL] = [], attachDir: URL? = nil) {
        let assistantID = beginAssistantMessage()
        let runner = CLIRunner()
        self.runner = runner
        var cwd = folder(for: currentChat.projectID)
        if let c = cwd, !FileManager.default.fileExists(atPath: c.path) { cwd = nil }
        let req = CLIRequest(provider: provider, model: model, prompt: prompt, imageURL: imageURL, extraImages: extraImages, extraDocuments: extraDocs, attachDir: attachDir, sessionID: sessionID, effort: effort, workingDirectory: cwd)
        lastCWD = (cwd ?? CLIRunner.workDirectory).path
        log.info("cli start: cwd=\(self.lastCWD, privacy: .public) \(req.provider.rawValue, privacy: .public) model=\(req.model, privacy: .public) image=\(imageURL != nil) resume=\(req.sessionID != nil)")
        let providerAtStart = provider
        runner.run(req) { [weak self] event in
            guard let self, self.activeTurn == turn else { return }
            switch event {
            case .session(let s):
                if self.provider == providerAtStart { self.sessionID = s }
                log.info("cli session: \(s, privacy: .public)")
            case .textDelta(let d):
                self.appendDelta(d, to: assistantID)
            case .thinkingDelta(let d):
                self.appendThinking(d, to: assistantID)
            case .usage(let u):
                self.usage.apply(u, for: providerAtStart)
            case .done:
                log.info("cli done")
                self.usage.turnFinished(providerAtStart)
                self.endTurn()
                self.finish(assistantID)
                let reply = self.messages.first(where: { $0.id == assistantID })?.text ?? ""
                self.commit()
                self.testSink?("TEST_REPLY cwd=\(self.lastCWD) chat=\(self.currentChatID.uuidString) provider=\(self.provider.rawValue) model=\(self.model) session=\(self.sessionID ?? "none") image=\(self.lastImagePath ?? "none") fellBack=\(self.lastFellBack) text=\(reply)")
                if !(self.isPanelVisible?() ?? true) { self.onReplyReady?(true) }
            case .error(let msg):
                log.error("cli error: \(msg, privacy: .public)")
                self.endTurn()
                self.failTurn(assistantID, msg)
                self.commit()
                self.testSink?("TEST_ERROR provider=\(self.provider.rawValue) model=\(self.model) \(msg)")
            }
        }
    }

    private func endTurn() { activeTurn = nil; runner = nil; turnTask = nil }

    /// Drops a duplicated error delta, then shows the error as its own inline message.
    private func failTurn(_ id: UUID, _ rawMsg: String) {
        var msg = rawMsg
        if rawMsg.hasPrefix("Could not find the") {
            let name = provider.rawValue
            msg = "\(name) CLI not found \u{2014} install it or check ~/.local/bin"
        }
        if let i = messages.firstIndex(where: { $0.id == id }) {
            let t = messages[i].text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty && (msg.contains(t) || t.contains(msg)) { messages[i].text = "" }
            if messages[i].text.isEmpty { messages.remove(at: i) }
        }
        finish(id)
        messages.append(ChatMessage(role: .error, text: msg))
    }

    /// Resend the user prompt preceding assistant message `id` (fresh capture), dropping the old reply.
    func retry(_ id: UUID) {
        guard !isSending, let i = messages.firstIndex(where: { $0.id == id }),
              let j = messages[..<i].lastIndex(where: { $0.role == .user }) else { return }
        let prompt = messages[j].text
        messages.removeSubrange(j...)
        commit()
        send(prompt)
    }

    func stop() {
        guard activeTurn != nil || isSending else { return }
        log.info("stop requested")
        activeTurn = nil
        turnTask?.cancel(); turnTask = nil
        stopHandler?()
        runner = nil
        for i in messages.indices where messages[i].isStreaming { messages[i].isStreaming = false }
        if let i = messages.lastIndex(where: { $0.role == .assistant }), messages[i].text.isEmpty, (messages[i].thinking ?? "").isEmpty { messages.remove(at: i) }
        isSending = false
        commit()
    }

    /// Adds an empty streaming assistant message and marks the model as sending.
    func beginAssistantMessage() -> UUID {
        let m = ChatMessage(role: .assistant, text: "", isStreaming: true)
        messages.append(m)
        isSending = true
        return m.id
    }

    func appendDelta(_ s: String, to id: UUID) {
        if let i = messages.firstIndex(where: { $0.id == id }) {
            if messages[i].text.isEmpty { closeThinking(i) }
            messages[i].text += s
        }
    }

    func appendThinking(_ s: String, to id: UUID) {
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
        if messages[i].thinkingStart == nil && messages[i].thinkingSeconds == nil { messages[i].thinkingStart = Date() }
        messages[i].thinking = (messages[i].thinking ?? "") + s
    }

    private func closeThinking(_ i: Int) {
        if let s = messages[i].thinkingStart, messages[i].thinkingSeconds == nil {
            messages[i].thinkingSeconds = Date().timeIntervalSince(s)
            messages[i].thinkingStart = nil
        }
    }

    func finish(_ id: UUID, error: String? = nil) {
        if let i = messages.firstIndex(where: { $0.id == id }) {
            closeThinking(i)
            messages[i].isStreaming = false
            if let error { messages[i].text += (messages[i].text.isEmpty ? "" : "\n\n") + "Error: " + error }
        }
        isSending = false
    }
}
