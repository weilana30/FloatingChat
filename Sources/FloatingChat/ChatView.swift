import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor
struct ChatView: View {
    @Bindable var model: ChatModel
    @State private var draft = ""
    @FocusState private var focused: Bool
    @State private var flash = false
    @State private var pulse = false
    @State private var fieldWidth: CGFloat = 200
    @State private var hoverUsage = false
    @State private var dropTargeted = false
    @State private var following = true
    @State private var scrollPending = false
    @State private var wheelMonitor: Any?
    /// Latest distance from the bottom lives in a plain reference so scroll ticks never invalidate the view tree;
    /// only the coarse `farFromBottom` flag is @State (flips rarely).
    @State private var scrollState = ScrollState()
    @State private var farFromBottom = false
    private var showJump: Bool { !following && farFromBottom }

    /// Height of the input text (1...8 lines), measured with the same font and the field's width.
    private var totalInputHeight: CGFloat { fieldHeight + 42 + 22 + (model.attachments.isEmpty ? 0 : 30) + (dictation.notice != nil ? 28 : 0) }
    private func reportHeight() { model.inputHeight = totalInputHeight; model.onInputHeightChange?(totalInputHeight) }

    private var fieldHeight: CGFloat {
        let font = NSFont.systemFont(ofSize: 13)
        let line: CGFloat = 16.5
        let t = draft.isEmpty ? "x" : (draft.hasSuffix("\n") ? draft + "x" : draft)
        let r = (t as NSString).boundingRect(with: NSSize(width: max(40, fieldWidth - 2), height: .greatestFiniteMagnitude),
                                              options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        let lines = min(8, max(1, Int((r.height / 16).rounded())))
        return lines == 1 ? 26 : CGFloat(lines) * line + 10
    }
    private let dictation = Dictation.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    private var spring: Animation { reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.85) }
    private var canSend: Bool { model.isSending || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.captureEnabled || !model.attachments.isEmpty }

    private var chatColumn: some View {
        VStack(spacing: 0) {
            if !model.isExpanded {
                HStack(spacing: 0) { TrafficLights(model: model); Spacer(minLength: 0) }
                    .padding(.horizontal, 14).padding(.top, 6).frame(height: 22)
                    .transition(.opacity)
            }
            if model.isExpanded {
                header.transition(.opacity)
                transcript
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            inputRow
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    var body: some View {
        HStack(spacing: 0) {
            if model.isExpanded && model.sidebarOpen {
                SidebarView(model: model)
                    .frame(width: FloatingPanel.sidebarWidth)
                    .frame(maxHeight: .infinity)
                    .background(.regularMaterial)
                    .overlay(alignment: .trailing) { Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 0.5) }
                    .transition(reduceMotion ? .opacity : .move(edge: .leading).combined(with: .opacity))
            }
            chatColumn.frame(minWidth: 300)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
        .ignoresSafeArea()
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5).allowsHitTesting(false).ignoresSafeArea())
        .animation(spring, value: model.isExpanded)
        .animation(spring, value: model.sidebarOpen)
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in handleDrop(providers) }
        .overlay {
            if dropTargeted {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 2)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.accentColor.opacity(0.08)))
                    Label("Drop files to attach", systemImage: "paperclip").font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(Capsule().fill(.regularMaterial))
                }
                .ignoresSafeArea().allowsHitTesting(false).transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: dropTargeted)
        .animation(spring, value: model.attachments.count)
        .onChange(of: model.focusTick) { focused = true }
        .onAppear { focused = true }
        .onChange(of: draft) { model.hasDraft = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        .onChange(of: model.draftToRestore) {
            if let d = model.draftToRestore { draft = d; model.draftToRestore = nil }
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }
        let m = model
        for p in fileProviders {
            p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                var url: URL?
                if let d = item as? Data { url = URL(dataRepresentation: d, relativeTo: nil) }
                else if let u = item as? URL { url = u }
                guard let url else { return }
                DispatchQueue.main.async { m.addAttachments([url]) }
            }
        }
        return true
    }

    private func closeSidebar() { model.sidebarOpen = false; model.focusTick += 1 }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 4) {
            TrafficLights(model: model).padding(.trailing, 4)
            iconButton("sidebar.left", help: "Chats and projects") { model.sidebarOpen.toggle() }
            HStack(spacing: 5) {
                Image(systemName: model.currentProject == nil ? "tray" : "folder").font(.system(size: 10))
                Text(model.currentProject?.name ?? "General").lineLimit(1)
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(.tertiary)
                Text(model.currentTitle).lineLimit(1).truncationMode(.tail).foregroundStyle(.primary.opacity(0.85))
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            iconButton("square.and.pencil", help: "New chat (\u{2318}N)") { model.newChatInCurrentProject() }
        }
        .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 0)
        .frame(height: 36)
    }

    // MARK: Input

    private var inputRow: some View {
        VStack(spacing: 0) {
            if let n = dictation.notice {
                HStack(spacing: 8) {
                    Image(systemName: "mic.slash").font(.system(size: 11))
                    Text(n).font(.system(size: 11)).lineLimit(2)
                    if let u = dictation.noticeURL { Button("Open Settings") { NSWorkspace.shared.open(u) }.controlSize(.small) }
                    Spacer(minLength: 0)
                    Button { dictation.notice = nil } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) }
                        .buttonStyle(.plain)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14).padding(.top, 6)
            }
            inputPill
            slimRow
        }
        .onAppear { reportHeight() }
        .onChange(of: totalInputHeight) { reportHeight() }
    }

    private var micButton: some View {
        Button(action: toggleDictation) {
            Image(systemName: dictation.isActive ? "mic.fill" : "mic")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(dictation.isActive ? Color.red : Color.secondary)
                .frame(width: 26, height: 26)
                .opacity(dictation.isActive && !reduceMotion && pulse ? 0.35 : 1)
        }
        .buttonStyle(Pressable())
        .help(dictation.isActive ? "Stop dictation (\u{2318}D)" : "Dictate (\u{2318}D)")
        .onChange(of: dictation.isActive) {
            if dictation.isActive && !reduceMotion {
                withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { pulse = true }
            } else { withAnimation(.default) { pulse = false } }
        }
        .onChange(of: model.dictationTick) { toggleDictation() }
    }

    private func toggleDictation() {
        if dictation.isActive { dictation.stop(); return }
        let sep = draft.isEmpty || draft.hasSuffix(" ") || draft.hasSuffix("\n") ? "" : " "
        let base = draft + sep
        let m = model
        dictation.start { t in m.draftToRestore = base + t }
    }

    private var inputPill: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !model.attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(model.attachments) { a in AttachmentChip(attachment: a) { model.removeAttachment(a.id) } }
                    }
                    .padding(.horizontal, 4)
                }
                .frame(height: 26)
            }
            pillRow
        }
        .padding(.horizontal, 7).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(scheme == .dark ? Color.white.opacity(0.09) : Color.white.opacity(0.9)))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(scheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.14), lineWidth: 0.5))
        .padding(.horizontal, 8).padding(.top, 6)
    }

    private var pillRow: some View {
        HStack(alignment: .bottom, spacing: 4) {
            plusMenu
            TextField("Ask anything", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .lineLimit(1...8)
                .background(GeometryReader { g in Color.clear.preference(key: FieldWidthKey.self, value: g.size.width) })
                .onPreferenceChange(FieldWidthKey.self) { fieldWidth = $0 }
                .focused($focused)
                .frame(height: fieldHeight)
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.shift) {
                        // Insert at the caret via the active field editor.
                        NSApp.sendAction(#selector(NSTextView.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil)
                        return .handled
                    }
                    submit(); return .handled
                }
                .onKeyPress(.escape, phases: .down) { _ in
                    if model.sidebarOpen { closeSidebar() } else if model.panelZoomed { } else if model.isExpanded { model.setExpanded(false) } else { model.onHide?() }
                    return .handled
                }
            micButton
            Button(action: { model.isSending ? model.stop() : submit() }) {
                Image(systemName: model.isSending ? "stop.circle.fill" : "arrow.up.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(canSend ? Color.accentColor : Color.secondary.opacity(0.5))
                    .frame(width: 26, height: 26)
                    .overlay(Circle().strokeBorder(Color.white.opacity(canSend ? 0.85 : 0.35), lineWidth: 1.5).frame(width: 24, height: 24))
            }
            .buttonStyle(Pressable())
            .disabled(!canSend)
            .help(model.isSending ? "Stop" : "Send")
        }
    }

    /// Slim text-control row under the bar: expand chevron at the left; model, effort and usage ring at the right.
    private var slimRow: some View {
        HStack(spacing: 2) {
            Spacer(minLength: 4)
            modelMenu
            effortMenu
            usageRing
        }
        .padding(.horizontal, 14).padding(.bottom, 4).frame(height: 22)
    }

    private func rowLabel(_ s: String, secondary: Bool = false) -> some View {
        Text(s).font(.system(size: 11)).lineLimit(1)
            .foregroundStyle(secondary ? Color.secondary : Color.primary.opacity(0.75))
            .padding(.horizontal, 5).frame(height: 18).contentShape(Rectangle())
    }

    private var modelMenu: some View {
        Menu {
            ForEach(Provider.allCases) { p in
                Section(p.title) {
                    ForEach(model.models(for: p), id: \.self) { m in
                        Button {
                            model.select(p, model: m)
                            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                        } label: {
                            if p == model.provider && m == model.model { Label(displayModelName(m), systemImage: "checkmark") } else { Text(displayModelName(m)) }
                        }
                    }
                    Button("Custom\u{2026}") { promptCustomModel(p) }
                }
            }
        } label: { rowLabel(displayModelName(model.model)) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Model (\(model.provider.title))")
    }

    private var effortMenu: some View {
        Menu {
            ForEach(model.provider.effortLevels, id: \.self) { e in
                Button { model.effort = e } label: {
                    if e == model.effort { Label(effortLabel(e), systemImage: "checkmark") } else { Text(effortLabel(e)) }
                }
            }
        } label: { rowLabel(effortLabel(model.effort), secondary: true) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Effort level")
    }

    private var usageRing: some View {
        let snap = model.usage.snapshots[model.provider]
        return UsageRing(snapshot: snap)
            .contentShape(Rectangle())
            .onHover { inside in
                hoverUsage = inside
                DispatchQueue.main.asyncAfter(deadline: .now() + (inside ? 0.25 : 0.2)) {
                    if hoverUsage == inside { model.usagePopover = inside }
                }
            }
            .onTapGesture { model.usagePopover.toggle() }
            .popover(isPresented: $model.usagePopover, arrowEdge: .bottom) { UsageCard(provider: model.provider, snapshot: snap) }
            .help("Usage remaining")
    }

    private var plusMenu: some View {
        Menu {
            Menu {
                Button { model.chooseFullScreen() } label: {
                    Label("Full Screen", systemImage: model.captureEnabled && model.captureTarget == .display ? "checkmark" : "display")
                }
                Button { model.chooseOneWindow() } label: {
                    Label(model.isWindowTarget ? "One Window\u{2026} (\(model.targetShortName))" : "One Window\u{2026}",
                          systemImage: model.isWindowTarget ? "checkmark" : "macwindow")
                }
                Button { model.chooseRegion() } label: {
                    Label(model.regionMenuTitle,
                          systemImage: model.isRegionTarget ? "checkmark" : "rectangle.dashed")
                }
                Button { model.chooseNoScreen() } label: {
                    Label("No Screen", systemImage: !model.captureEnabled ? "checkmark" : "eye.slash")
                }
                Divider()
                Button { ObservationGlow.shared.toggleEnabled() } label: { Label("Show Observation Glow", systemImage: ObservationGlowSettings.shared.enabled ? "checkmark" : "sparkles") }
            } label: { Label("Screen Context", systemImage: "display") }
            Button { model.uploadFilesInteractive() } label: { Label("Upload Files\u{2026}", systemImage: "paperclip") }
        } label: {
            Image(systemName: "plus").font(.system(size: 14, weight: .medium))
                .foregroundStyle(model.captureEnabled ? Color.accentColor : Color.secondary)
                .frame(width: 20, height: 26)
                .background(Capsule().fill(Color.primary.opacity(flash ? 0.25 : 0)))
                .scaleEffect(flash ? 1.12 : 1)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .frame(width: 22, height: 26)
        .help("Screen: \(model.targetShortName). Click for screen context and file upload.")
        .onChange(of: model.captureFlashTick) {
            withAnimation(.easeOut(duration: 0.075)) { flash = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.075) { withAnimation(.easeIn(duration: 0.075)) { flash = false } }
        }
        .padding(.trailing, 24)
        .overlay(alignment: .trailing) { screenGlyph }
    }

    private var screenGlyph: some View {
        let on = model.captureEnabled
        return Button { withAnimation(.easeOut(duration: 0.15)) { model.toggleCapture() } } label: {
            Image(systemName: model.targetSymbol).font(.system(size: 9))
                .foregroundStyle(on ? Color.accentColor : Color.secondary.opacity(0.6))
                .overlay {
                    if !on {
                        Capsule().fill(Color.secondary.opacity(0.9)).frame(width: 13, height: 1.2)
                            .rotationEffect(.degrees(-45)).transition(.opacity)
                    }
                }
                .scaleEffect(on ? 1 : 0.9)
                .frame(width: 20, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(Pressable())
        .help(on ? "Sharing \(model.storedTargetName) \u{2014} click to turn off" : "Screen sharing off \u{2014} click to turn on")
        .padding(.trailing, -5)
    }

    private func submit() {
        let t = draft
        guard canSend, !model.isSending else { return }
        dictation.stop()
        draft = ""
        model.send(t)
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary).frame(width: 26, height: 26)
        }
        .buttonStyle(Pressable()).help(help)
    }


    private func promptCustomModel(_ p: Provider) {
        let alert = NSAlert()
        alert.messageText = "Custom \(p.title) model"
        alert.informativeText = "Enter any model id the \(p.rawValue) CLI accepts."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = p.defaultModel
        alert.accessoryView = field
        alert.addButton(withTitle: "Use Model")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn { model.addCustomModel(field.stringValue, for: p) }
    }

    // MARK: Transcript

    private func scrollToEnd(_ proxy: ScrollViewProxy, animated: Bool) {
        if animated && !reduceMotion { withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo("end", anchor: .bottom) } }
        else { proxy.scrollTo("end", anchor: .bottom) }
    }

    /// Coalesces follow-scrolls to ~15/s.
    private func followScroll(_ proxy: ScrollViewProxy, jump: CGFloat) {
        guard following, !scrollPending else { return }
        scrollPending = true
        scrollToEnd(proxy, animated: jump < 80)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 66_000_000)
            scrollPending = false
            if following { scrollToEnd(proxy, animated: false) }
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(model.messages) { m in
                        MessageRow(message: m, canRetry: !model.isSending, onRetry: { model.retry(m.id) })
                            .equatable()
                            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 10).padding(.vertical, 10)
                .animation(spring, value: model.messages.count)
                .background(ScrollObserver(
                    onGrow: { grew in DispatchQueue.main.async { if following { followScroll(proxy, jump: grew) } } },
                    onDistance: { d in
                        scrollState.distance = d
                        let far = d > 40
                        if far != scrollState.far { scrollState.far = far; DispatchQueue.main.async { farFromBottom = far } }
                    }))
            }
            .overlay { if model.messages.isEmpty { Text("Ask anything").font(.system(size: 13)).foregroundStyle(.tertiary) } }
            .overlay(alignment: .bottom) {
                Button {
                    following = true
                    scrollToEnd(proxy, animated: true)
                } label: {
                    Image(systemName: "arrow.down").font(.system(size: 11, weight: .semibold))
                        .frame(width: 28, height: 28)
                        .background(.regularMaterial, in: Circle())
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.15), radius: 4, y: 1)
                }
                .buttonStyle(.plain)
                .help("Jump to latest")
                .padding(.bottom, 10)
                .opacity(showJump ? 1 : 0)
                .allowsHitTesting(showJump)
                .animation(.easeOut(duration: 0.18), value: showJump)
            }
            .onChange(of: model.messages.last?.text) { followScroll(proxy, jump: 0) }
            .onChange(of: model.messages.last?.thinking) { followScroll(proxy, jump: 0) }
            .onChange(of: model.messages.count) { followScroll(proxy, jump: 0) }
            .onChange(of: model.isSending) {
                if model.isSending { following = true; scrollToEnd(proxy, animated: true) }
            }
            .onChange(of: model.currentChatID) {
                following = true
                DispatchQueue.main.async { scrollToEnd(proxy, animated: false) }
            }
            .onChange(of: model.isExpanded) {
                following = true
                DispatchQueue.main.async { scrollToEnd(proxy, animated: false) }
            }
            .onAppear {
                DispatchQueue.main.async { scrollToEnd(proxy, animated: false) }
                guard wheelMonitor == nil else { return }
                // Only real user scrolling (wheel/trackpad) can change follow state; content growth never does.
                wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { e in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        let d = scrollState.distance
                        if d > 40 { if following { following = false } } else if d < 6 { if !following { following = true } }
                    }
                    return e
                }
            }
            .onDisappear { if let m = wheelMonitor { NSEvent.removeMonitor(m); wheelMonitor = nil } }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.03)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5).allowsHitTesting(false))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 6).padding(.top, 6)
    }
}


/// Last measured web-content height per message, so lazily re-created rows keep their size (no scroll jumps).
final class HeightCache { static let shared = HeightCache(); private var h: [UUID: CGFloat] = [:]
    subscript(id: UUID) -> CGFloat? { get { h[id] } set { h[id] = newValue } } }

private final class ScrollState { var distance: CGFloat = 0; var far = false }

/// Observes the enclosing NSScrollView: reports distance from the bottom on every scroll/resize and growth of the document.
private struct ScrollObserver: NSViewRepresentable {
    var onGrow: (CGFloat) -> Void
    var onDistance: (CGFloat) -> Void

    func makeNSView(context: Context) -> NSView { let v = NSView(); context.coordinator.attach(v); return v }
    func updateNSView(_ v: NSView, context: Context) { context.coordinator.parent = self; context.coordinator.attach(v) }
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor final class Coordinator {
        var parent: ScrollObserver
        weak var scroll: NSScrollView?
        var lastDocH: CGFloat = 0
        var tokens: [NSObjectProtocol] = []
        init(_ p: ScrollObserver) { parent = p }
        deinit { tokens.forEach(NotificationCenter.default.removeObserver) }

        func attach(_ v: NSView) {
            guard scroll == nil else { return }
            DispatchQueue.main.async { [weak self, weak v] in
                guard let self, self.scroll == nil, let sv = v?.enclosingScrollView, let doc = sv.documentView else { return }
                self.scroll = sv
                sv.contentView.postsBoundsChangedNotifications = true
                doc.postsFrameChangedNotifications = true
                self.lastDocH = doc.frame.height
                let nc = NotificationCenter.default
                self.tokens.append(nc.addObserver(forName: NSView.boundsDidChangeNotification, object: sv.contentView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.report() }
                })
                self.tokens.append(nc.addObserver(forName: NSView.frameDidChangeNotification, object: doc, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, let d = self.scroll?.documentView else { return }
                        let grew = d.frame.height - self.lastDocH
                        self.lastDocH = d.frame.height
                        if grew > 0 { self.parent.onGrow(grew) }
                        self.report()
                    }
                })
                self.report()
            }
        }
        func report() {
            guard let sv = scroll, let doc = sv.documentView else { return }
            let d = doc.frame.height - sv.contentView.bounds.maxY
            parent.onDistance(doc.isFlipped ? d : sv.contentView.bounds.minY)
        }
    }
}

private struct FieldWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 200
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private struct MessageRow: View, Equatable {
    static func == (a: MessageRow, b: MessageRow) -> Bool { a.message == b.message && a.canRetry == b.canRetry }
    let message: ChatMessage
    var canRetry = true
    var onRetry: () -> Void = {}

    var body: some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 48)
                VStack(alignment: .trailing, spacing: 6) {
                    let chip = message.screenLabel
                    let hasText = !message.text.isEmpty
                    if hasText || chip != nil || (message.attachments?.isEmpty ?? true) {
                        VStack(alignment: .trailing, spacing: 5) {
                            if let chip = chip ?? (hasText ? nil : "Screen") {
                                Label(chip, systemImage: "display").font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.9))
                                    .padding(.horizontal, 9).padding(.vertical, 4)
                                    .background(Capsule().fill(Color.white.opacity(hasText ? 0.2 : 0)))
                            }
                            if hasText {
                                Text(message.text).font(.system(size: 14.5)).foregroundStyle(.white).textSelection(.enabled)
                            }
                        }
                        .padding(.horizontal, hasText ? 13 : 12).padding(.vertical, hasText ? 8 : 7)
                        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.accentColor.opacity(hasText ? 1 : 0.85)))
                    }
                    if let names = message.attachments, !names.isEmpty {
                        HStack(spacing: 4) { ForEach(Array(names.enumerated()), id: \.offset) { _, n in SentAttachmentChip(name: n) } }
                    }
                }
            }
        case .assistant:
            AssistantRow(message: message, canRetry: canRetry, onRetry: onRetry)
        case .notice, .error:
            let isError = message.role == .error
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Label { Text(message.text).textSelection(.enabled) }
                        icon: { Image(systemName: isError ? "exclamationmark.triangle" : "info.circle") }
                        .font(.system(size: 11))
                        .foregroundStyle(isError ? Color.red.opacity(0.85) : Color.secondary)
                    if message.showSettingsButton {
                        Button("Open Privacy Settings") { Capture.openPrivacySettings() }
                            .controlSize(.small)
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isError ? Color.red.opacity(0.08) : Color.primary.opacity(0.05)))
                Spacer(minLength: 24)
            }
        }
    }
}

private func copyToPasteboard(_ s: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s, forType: .string)
}

private struct AssistantRow: View {
    let message: ChatMessage
    let canRetry: Bool
    let onRetry: () -> Void
    @State private var hover = false
    @State private var copied = false
    @State private var webHeight: CGFloat
    @State private var vote = 0   // 1 up, -1 down; local UI state only
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(message: ChatMessage, canRetry: Bool, onRetry: @escaping () -> Void) {
        self.message = message; self.canRetry = canRetry; self.onRetry = onRetry
        _webHeight = State(initialValue: HeightCache.shared[message.id] ?? 18)
    }

    private var showActions: Bool { !message.isStreaming && !message.text.isEmpty }

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                if message.isStreaming && message.text.isEmpty && (message.thinking ?? "").isEmpty {
                    ThinkingView().transition(reduceMotion ? .opacity : .asymmetric(insertion: .opacity, removal: .scale(scale: 1.5).combined(with: .opacity)))
                }
                else {
                    if let th = message.thinking, !th.isEmpty {
                        ThinkingSection(message: message)
                    }
                    if !message.text.isEmpty || !message.isStreaming {
                    MessageWebView(text: message.text, height: $webHeight, cacheKey: message.id)
                        .frame(height: max(webHeight, 18))
                    }
                }
            }
            .padding(.horizontal, 11).padding(.vertical, 9)
            .animation(.easeOut(duration: 0.25), value: message.text.isEmpty)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .controlBackgroundColor).opacity(0.78)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .overlay(alignment: .bottomTrailing) {
                if showActions {
                    HStack(spacing: 2) {
                        action(copied ? "checkmark" : "doc.on.doc", "Copy") {
                            copyToPasteboard(message.text); copied = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                        }
                        action("arrow.clockwise", "Retry with a fresh screenshot") { onRetry() }.disabled(!canRetry)
                        action(vote == 1 ? "hand.thumbsup.fill" : "hand.thumbsup", "Good response") { vote = vote == 1 ? 0 : 1 }
                        action(vote == -1 ? "hand.thumbsdown.fill" : "hand.thumbsdown", "Bad response") { vote = vote == -1 ? 0 : -1 }
                    }
                    .padding(.horizontal, 2)
                    .background(Capsule().fill(.regularMaterial))
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                    .padding(5)
                    .opacity(hover ? 1 : 0)
                    .animation(.easeInOut(duration: 0.15), value: hover)
                }
            }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }

    private func action(_ symbol: String, _ help: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 24, height: 22)
        }
        .buttonStyle(Pressable()).help(help)
    }
}

/// Hover scale 1.06 + highlight, press 0.94.
private struct Pressable: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { PressBody(configuration: configuration) }
    struct PressBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hover = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        var body: some View {
            configuration.label
                .background(Capsule().fill(Color.primary.opacity(hover ? 0.08 : 0)))
                .scaleEffect(configuration.isPressed ? 0.94 : hover ? 1.06 : 1)
                .animation(reduceMotion ? .easeOut(duration: 0.1) : .spring(response: 0.25, dampingFraction: 0.8), value: hover)
                .animation(reduceMotion ? .easeOut(duration: 0.1) : .spring(response: 0.25, dampingFraction: 0.8), value: configuration.isPressed)
                .onHover { hover = $0 }
        }
    }
}


// MARK: - Sidebar

@MainActor private struct SidebarView: View {
    @Bindable var model: ChatModel
    @State private var query = ""
    @State private var collapsed: Set<String> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Section: Identifiable {
        let key: String
        let project: Project?
        let chats: [Chat]
        var id: String { key }
    }

    private var sections: [Section] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let visible = model.chats
            .filter { !$0.messages.isEmpty || $0.id == model.currentChatID }
            .filter { q.isEmpty || ($0.title.isEmpty ? "New Chat" : $0.title).localizedCaseInsensitiveContains(q) }
            .sorted { $0.updatedAt > $1.updatedAt }
        var out = model.projects.map { p in Section(key: p.id.uuidString, project: p, chats: visible.filter { $0.projectID == p.id }) }
        out.append(Section(key: "general", project: nil, chats: visible.filter { c in c.projectID == nil || !model.projects.contains { $0.id == c.projectID } }))
        return q.isEmpty ? out.filter { $0.project != nil || !$0.chats.isEmpty } : out.filter { !$0.chats.isEmpty }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(.secondary)
                    TextField("Search", text: $query).textFieldStyle(.plain).font(.system(size: 12))
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(.tertiary) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.07)))
                SidebarButton(symbol: "square.and.pencil", title: "New Chat") {
                    model.newChatInCurrentProject(); model.sidebarOpen = false
                }
            }
            .padding(8)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(sections) { sec in sectionView(sec) }
                    if sections.isEmpty {
                        Text(query.isEmpty ? "No chats yet" : "No results").font(.system(size: 11)).foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity).padding(.top, 20)
                    }
                }
                .padding(.horizontal, 6).padding(.bottom, 6)
            }

            Divider().opacity(0.5)
            SidebarButton(symbol: "folder.badge.plus", title: "New Project\u{2026}") { model.newProjectInteractive() }
                .padding(8)
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 10, x: 2, y: 0)
    }

    @ViewBuilder private func sectionView(_ sec: Section) -> some View {
        let open = !collapsed.contains(sec.key) || !query.isEmpty
        SectionHeader(project: sec.project, open: open,
                      toggle: {
                          withAnimation(reduceMotion ? .easeInOut(duration: 0.12) : .spring(response: 0.28, dampingFraction: 0.85)) {
                              if collapsed.contains(sec.key) { collapsed.remove(sec.key) } else { collapsed.insert(sec.key) }
                          }
                      },
                      newChat: { model.newChat(projectID: sec.project?.id); model.sidebarOpen = false },
                      model: model)
        if open {
            ForEach(sec.chats) { c in
                ChatRow(chat: c, isCurrent: c.id == model.currentChatID, model: model)
                    .transition(.opacity)
            }
            if sec.chats.isEmpty { Text("No chats").font(.system(size: 11)).foregroundStyle(.tertiary).padding(.leading, 30).padding(.vertical, 3) }
        }
    }
}

@MainActor private struct SidebarButton: View {
    let symbol: String, title: String, action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 12)).frame(width: 16)
                Text(title).font(.system(size: 12))
                Spacer()
            }
            .padding(.horizontal, 8).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(hover ? 0.1 : 0.0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(.primary.opacity(0.85))
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.1), value: hover)
    }
}

@MainActor private struct SectionHeader: View {
    let project: Project?
    let open: Bool
    let toggle: () -> Void
    let newChat: () -> Void
    let model: ChatModel
    @State private var hover = false

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(.tertiary)
                .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 10)
            Image(systemName: project == nil ? "tray" : "folder").font(.system(size: 11)).foregroundStyle(.secondary)
            Text(project?.name ?? "General").font(.system(size: 12, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 2)
            Button(action: newChat) { Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).frame(width: 18, height: 18) }
                .buttonStyle(.plain).help("New chat in \(project?.name ?? "General")")
                .opacity(hover ? 1 : 0)
        }
        .padding(.horizontal, 6).frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(hover ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.1), value: hover)
        .padding(.top, 4)
        .help(project?.folder?.path ?? "")
        .contextMenu {
            if let p = project {
                Button("Rename\u{2026}") { model.promptRenameProject(p.id) }
                Button("Change Folder\u{2026}") { model.changeFolderInteractive(p.id) }
                Divider()
                Button("Delete\u{2026}", role: .destructive) { model.confirmDeleteProject(p.id) }
            } else {
                Text("Chats without a project")
            }
        }
    }
}

@MainActor private struct ChatRow: View {
    let chat: Chat
    let isCurrent: Bool
    let model: ChatModel
    @State private var hover = false

    private var title: String { chat.title.isEmpty ? "New Chat" : chat.title }
    private var timeText: String {
        guard !chat.messages.isEmpty else { return "" }
        if Date().timeIntervalSince(chat.updatedAt) < 60 { return "now" }
        let f = RelativeDateTimeFormatter(); f.unitsStyle = .abbreviated
        return f.localizedString(for: chat.updatedAt, relativeTo: Date())
    }

    var body: some View {
        HStack(spacing: 4) {
            Text(title).font(.system(size: 12)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            if hover {
                Menu {
                    menuItems
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        .frame(width: 20, height: 20).contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            } else {
                Text(timeText).font(.system(size: 10)).foregroundStyle(.tertiary)
            }
        }
        .padding(.leading, 26).padding(.trailing, 6).frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(isCurrent ? Color.accentColor.opacity(0.2) : Color.primary.opacity(hover ? 0.07 : 0)))
        .contentShape(Rectangle())
        .onTapGesture { model.switchTo(chat.id); model.sidebarOpen = false }
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.1), value: hover)
        .contextMenu { menuItems }
    }

    @ViewBuilder private var menuItems: some View {
        Button("Rename\u{2026}") { model.promptRenameChat(chat.id) }
        Menu("Move to Project") {
            Button { model.moveChat(chat.id, toProject: nil) } label: {
                Label("General", systemImage: chat.projectID == nil ? "checkmark" : "tray")
            }
            ForEach(model.projects) { p in
                Button { model.moveChat(chat.id, toProject: p.id) } label: {
                    Label(p.name, systemImage: chat.projectID == p.id ? "checkmark" : "folder")
                }
            }
        }
        Divider()
        Button("Delete\u{2026}", role: .destructive) { model.confirmDeleteChat(chat.id) }
    }
}


/// Apple-style window controls: close / collapse / zoom. Glyphs appear on group hover; grey when the panel isn't key.
@MainActor struct TrafficLights: View {
    let model: ChatModel
    @State private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            dot(Color(red: 1, green: 0.373, blue: 0.341), "xmark", "Close") {
                if NSEvent.modifierFlags.contains(.option) { NSApp.terminate(nil) } else { model.onClose?() }
            }
            dot(Color(red: 0.996, green: 0.737, blue: 0.18), model.isExpanded ? "minus" : "plus",
                model.isExpanded ? "Collapse" : "Expand") { model.onYellow?() }
            dot(Color(red: 0.157, green: 0.784, blue: 0.251),
                model.panelZoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                model.panelZoomed ? "Exit Full Screen" : "Enter Full Screen") { model.onToggleZoom?() }
        }
        .onHover { hover = $0 }
    }

    private func dot(_ color: Color, _ glyph: String, _ tip: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Circle().fill(model.panelIsKey ? color : Color.primary.opacity(0.2))
                Circle().strokeBorder(Color.black.opacity(0.18), lineWidth: 0.5)
                if hover {
                    Image(systemName: glyph).font(.system(size: 7, weight: .bold)).foregroundStyle(Color.black.opacity(0.55))
                }
            }
            .frame(width: 12, height: 12).contentShape(Circle())
        }
        .buttonStyle(DotPress())
        .help(tip)
    }

    private struct DotPress: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.brightness(configuration.isPressed ? -0.15 : 0)
        }
    }
}

/// Collapsible "Thinking" block: expanded while reasoning streams, collapses once the answer starts.
private struct ThinkingSection: View {
    let message: ChatMessage
    @State private var expanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(message: ChatMessage) {
        self.message = message
        _expanded = State(initialValue: message.isStreaming && message.text.isEmpty)
    }

    private var active: Bool { message.isStreaming && message.text.isEmpty }

    private var title: String {
        if active { return "Thinking\u{2026}" }
        if let s = message.thinkingSeconds { return "Thought for \(max(1, Int(s.rounded())))s" }
        return "Thought"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { withAnimation(.easeOut(duration: 0.2)) { expanded.toggle() } } label: {
                HStack(spacing: 5) {
                    Image(systemName: "brain").font(.system(size: 10.5))
                    header
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded, let t = message.thinking {
                ScrollView {
                    ThinkingMarkdownText(text: t)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .defaultScrollAnchor(active ? .bottom : .top)
                .frame(maxHeight: 112)
                .fixedSize(horizontal: false, vertical: true)
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08),
                                             .init(color: .black, location: 0.92), .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
                .transition(.opacity)
            }
        }
        .onChange(of: active) { if !active { withAnimation(.easeOut(duration: 0.2)) { expanded = false } } }
    }

    @ViewBuilder private var header: some View {
        let label = Text(title).font(.system(size: 11.5, weight: .medium))
        if active && !reduceMotion {
            TimelineView(.animation(minimumInterval: 1 / 30)) { ctx in
                let t = ctx.date.timeIntervalSinceReferenceDate
                label.overlay {
                    GeometryReader { g in
                        let x = (CGFloat((t * 0.55).truncatingRemainder(dividingBy: 1)) * 2 - 0.5) * g.size.width
                        LinearGradient(colors: [.clear, Color.primary.opacity(0.9), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: g.size.width * 0.5).offset(x: x - g.size.width * 0.25)
                    }
                    .mask(label)
                }
            }
        } else { label }
    }
}

/// Renders reasoning text as inline markdown, re-parsing only when the text changes.
private struct ThinkingMarkdownText: View {
    let text: String
    @State private var parsed: AttributedString?
    @State private var parsedFrom = ""

    private static func parse(_ s: String) -> AttributedString? {
        try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
    }

    var body: some View {
        Group {
            if let a = (parsedFrom == text ? parsed : Self.parse(text)) { Text(a) } else { Text(text) }
        }
        .font(.system(size: 11)).foregroundStyle(.secondary)
        .onChange(of: text) { parsedFrom = text; parsed = Self.parse(text) }
        .onAppear { parsedFrom = text; parsed = Self.parse(text) }
    }
}
