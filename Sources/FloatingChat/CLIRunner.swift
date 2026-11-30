import Foundation
import os

private let runLog = Logger(subsystem: "com.floatingchat", category: "model")

enum CLIProvider: String, CaseIterable, Codable {
    case claude, codex
}

struct CLIRequest {
    var provider: CLIProvider
    var model: String
    var prompt: String
    var imageURL: URL?
    var extraImages: [URL] = []   // attached images (already converted/copied)
    var extraDocuments: [URL] = []   // PDFs sent as native document blocks (Claude only)
    var attachDir: URL?              // per-turn folder with copies of attached files
    var sessionID: String?
    var effort: String = "medium"
    var workingDirectory: URL? = nil   // nil = scratch work dir
}

enum CLIEvent {
    case session(String)
    case textDelta(String)
    case thinkingDelta(String)
    case usage(UsageSnapshot)
    case done
    case error(String)
}

/// Runs one turn of `claude` or `codex` as a subprocess and streams events.
/// One runner instance == one in-flight turn at a time.
final class CLIRunner {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    // MARK: Binary resolution

    static func resolveBinary(_ name: String) -> URL? {
        let home = NSHomeDirectory()
        let dirs = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        for d in dirs {
            let p = "\(d)/\(name)"
            if FileManager.default.isExecutableFile(atPath: p) { return URL(fileURLWithPath: p) }
        }
        let sh = Process()
        sh.executableURL = URL(fileURLWithPath: "/bin/zsh")
        sh.arguments = ["-lc", "command -v \(name)"]
        let pipe = Pipe()
        sh.standardOutput = pipe
        sh.standardError = FileHandle.nullDevice
        sh.standardInput = FileHandle.nullDevice
        do { try sh.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        sh.waitUntilExit()
        let out = String(decoding: data, as: UTF8.self)
            .split(separator: "\n").last.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        if out.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: out) {
            return URL(fileURLWithPath: out)
        }
        return nil
    }

    static var workDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("FloatingChat/work", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: Run

    func run(_ req: CLIRequest, onEvent: @escaping @MainActor (CLIEvent) -> Void) {
        // An AsyncStream preserves event order across the hop to the main actor.
        let (stream, cont) = AsyncStream<CLIEvent>.makeStream()
        Task { @MainActor in for await e in stream { onEvent(e) } }
        let send: (CLIEvent) -> Void = { e in
            cont.yield(e)
            switch e { case .done, .error: cont.finish(); default: break }
        }

        let name = req.provider.rawValue
        guard let bin = CLIRunner.resolveBinary(name) else {
            send(.error("Could not find the `\(name)` CLI. Install it or put it in ~/.local/bin."))
            return
        }

        var args: [String]
        var stdinData: Data? = nil
        switch req.provider {
        case .claude:
            args = ["-p", "--model", req.model,
                    "--input-format", "stream-json", "--output-format", "stream-json",
                    "--verbose", "--include-partial-messages",
                    "--effort", req.effort]
            if let d = req.attachDir {
                // Read-only Read tool, limited to the per-turn attachment folder; dontAsk denies anything not pre-allowed (no prompts in -p).
                args += ["--tools", "Read", "--allowedTools", "Read", "--add-dir", d.path, "--permission-mode", "dontAsk"]
            } else {
                args += ["--tools", ""]
            }
            if let s = req.sessionID, !s.isEmpty { args += ["--resume", s] }
            var content: [[String: Any]] = []
            if let img = req.imageURL, let data = try? Data(contentsOf: img) {
                let isJPEG = ["jpg", "jpeg"].contains(img.pathExtension.lowercased())
                content.append(["type": "image",
                                "source": ["type": "base64",
                                           "media_type": isJPEG ? "image/jpeg" : "image/png",
                                           "data": data.base64EncodedString()]])
            }
            for img in req.extraImages {
                guard let data = try? Data(contentsOf: img) else { continue }
                content.append(["type": "image",
                                "source": ["type": "base64", "media_type": AttachmentPrep.mediaType(img), "data": data.base64EncodedString()]])
            }
            for doc in req.extraDocuments {
                guard let data = try? Data(contentsOf: doc) else { continue }
                content.append(["type": "document",
                                "source": ["type": "base64", "media_type": "application/pdf", "data": data.base64EncodedString()]])
            }
            content.append(["type": "text", "text": req.prompt])
            let msg: [String: Any] = ["type": "user",
                                      "message": ["role": "user", "content": content]]
            if var d = try? JSONSerialization.data(withJSONObject: msg) {
                d.append(0x0A)
                stdinData = d
            }
        case .codex:
            args = ["exec"]
            if let s = req.sessionID, !s.isEmpty { args += ["resume", s] }
            args += ["--json", "--skip-git-repo-check", "-m", req.model,
                     "-c", "sandbox_mode=\"read-only\"",
                     "-c", "model_reasoning_effort=\"\(req.effort)\"",
                     "-c", "model_reasoning_summary=\"auto\""]
            if let img = req.imageURL { args += ["-i", img.path] }
            for img in req.extraImages { args += ["-i", img.path] }
            // `--` so a prompt starting with "-" isn't parsed as a flag; placed after -i (which is variadic).
            args += ["--", req.prompt]
        }

        runLog.info("argv: \(name, privacy: .public) \(args.joined(separator: " ").prefix(400), privacy: .public)")
        let p = Process()
        p.executableURL = bin
        p.arguments = args
        p.currentDirectoryURL = req.workingDirectory ?? CLIRunner.workDirectory
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = NSHomeDirectory()
        // Don't leak a parent Claude Code / SDK session's routing or auth overrides into the child CLI.
        for k in env.keys where k.hasPrefix("CLAUDE") || k.hasPrefix("ANTHROPIC") || k == "AI_AGENT" || k == "BAGGAGE" {
            env.removeValue(forKey: k)
        }
        let binDir = bin.deletingLastPathComponent().path
        let basePath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        var parts = basePath.split(separator: ":").map(String.init)
        for d in [binDir, "/opt/homebrew/bin", "/usr/local/bin"] where !parts.contains(d) { parts.insert(d, at: 0) }
        env["PATH"] = parts.joined(separator: ":")
        env["NO_COLOR"] = "1"
        if req.provider == .claude { env["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] = "1" }  // tools are off; avoid memory-write pseudo tool calls in replies
        p.environment = env

        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        let inPipe: Pipe? = stdinData != nil ? Pipe() : nil
        p.standardInput = inPipe ?? FileHandle.nullDevice

        let parser = LineParser(provider: req.provider, send: send)
        let errTail = TailBuffer(limit: 2048)

        outPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            parser.feed(d)
        }
        errPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            errTail.append(d)
        }

        p.terminationHandler = { [weak self] proc in
            // Drain whatever is left in the pipes.
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            if let rest = try? outPipe.fileHandleForReading.readToEnd(), !rest.isEmpty { parser.feed(rest) }
            if let rest = try? errPipe.fileHandleForReading.readToEnd(), !rest.isEmpty { errTail.append(rest) }
            parser.flush()
            self?.lock.lock()
            let wasCancelled = self?.cancelled ?? false
            self?.process = nil
            self?.lock.unlock()
            if parser.finished { return }
            if wasCancelled { send(.done); return }
            if proc.terminationStatus != 0 {
                let tail = errTail.string.trimmingCharacters(in: .whitespacesAndNewlines)
                send(.error(tail.isEmpty ? "\(name) exited with status \(proc.terminationStatus)" : tail))
            } else {
                send(.done)
            }
        }

        lock.lock(); cancelled = false; process = p; lock.unlock()
        do {
            try p.run()
        } catch {
            lock.lock(); process = nil; lock.unlock()
            send(.error("Failed to launch \(name): \(error.localizedDescription)"))
            return
        }
        if let inPipe, let data = stdinData {
            DispatchQueue.global().async {
                try? inPipe.fileHandleForWriting.write(contentsOf: data)
                try? inPipe.fileHandleForWriting.close()
            }
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let p = process
        lock.unlock()
        guard let p, p.isRunning else { return }
        p.interrupt()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { [weak p] in
            if let p, p.isRunning { p.terminate() }
        }
    }
}

// MARK: - Helpers

private final class TailBuffer {
    private var data = Data()
    private let limit: Int
    private let lock = NSLock()
    init(limit: Int) { self.limit = limit }
    func append(_ d: Data) {
        lock.lock(); defer { lock.unlock() }
        data.append(d)
        if data.count > limit { data = data.suffix(limit) }
    }
    var string: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
}

/// Splits stdout into lines and interprets each JSON line per provider.
private final class LineParser {
    let provider: CLIProvider
    let send: (CLIEvent) -> Void
    private var buffer = Data()
    private let lock = NSLock()
    private var sawDelta = false
    private var sawThinkingDelta = false
    private var sawCodexThinking = false
    private(set) var finished = false

    init(provider: CLIProvider, send: @escaping (CLIEvent) -> Void) {
        self.provider = provider
        self.send = send
    }

    func feed(_ d: Data) {
        lock.lock(); defer { lock.unlock() }
        buffer.append(d)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer = Data(buffer[buffer.index(after: nl)...])
            handle(Data(line))
        }
    }

    func flush() {
        lock.lock(); defer { lock.unlock() }
        if !buffer.isEmpty { handle(buffer); buffer = Data() }
    }

    private func handle(_ line: Data) {
        guard !line.isEmpty,
              let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = obj["type"] as? String else { return }
        switch provider {
        case .claude: handleClaude(type, obj)
        case .codex: handleCodex(type, obj)
        }
    }

    private func finish(_ e: CLIEvent) {
        if finished { return }
        finished = true
        send(e)
    }

    private func handleClaude(_ type: String, _ obj: [String: Any]) {
        switch type {
        case "system":
            if obj["subtype"] as? String == "init", let sid = obj["session_id"] as? String { send(.session(sid)) }
        case "stream_event":
            if let ev = obj["event"] as? [String: Any],
               ev["type"] as? String == "content_block_delta",
               let delta = ev["delta"] as? [String: Any],
               let dt = delta["type"] as? String {
                if dt == "text_delta", let t = delta["text"] as? String, !t.isEmpty {
                    sawDelta = true
                    send(.textDelta(t))
                } else if dt == "thinking_delta", let t = delta["thinking"] as? String, !t.isEmpty {
                    sawThinkingDelta = true
                    send(.thinkingDelta(t))
                }
            }
        case "assistant":
            if !sawDelta, let msg = obj["message"] as? [String: Any],
               let content = msg["content"] as? [[String: Any]] {
                for c in content where c["type"] as? String == "text" {
                    if let t = c["text"] as? String, !t.isEmpty { send(.textDelta(t)) }
                }
            }
            if !sawThinkingDelta, let msg = obj["message"] as? [String: Any],
               let content = msg["content"] as? [[String: Any]] {
                for c in content where c["type"] as? String == "thinking" {
                    if let t = c["thinking"] as? String, !t.isEmpty { send(.thinkingDelta(t)) }
                }
            }
        case "rate_limit_event":
            if let info = obj["rate_limit_info"] as? [String: Any], let u = UsageSnapshot.fromClaude(info) { send(.usage(u)) }
        case "result":
            if obj["is_error"] as? Bool == true {
                var m = obj["result"] as? String ?? ""
                if m.isEmpty, let errs = obj["errors"] as? [String] { m = errs.joined(separator: "\n") }
                finish(.error(m.isEmpty ? "Claude returned an error." : m))
            } else {
                finish(.done)
            }
        default: break
        }
    }

    private func handleCodex(_ type: String, _ obj: [String: Any]) {
        switch type {
        case "thread.started":
            if let tid = obj["thread_id"] as? String { send(.session(tid)) }
        case "item.completed":
            if let item = obj["item"] as? [String: Any], item["type"] as? String == "reasoning",
               let t = item["text"] as? String, !t.isEmpty {
                // Reasoning summaries arrive as whole items; show each as it lands.
                send(.thinkingDelta(sawCodexThinking ? "\n\n" + t : t))
                sawCodexThinking = true
            }
            if let item = obj["item"] as? [String: Any], item["type"] as? String == "agent_message",
               let t = item["text"] as? String, !t.isEmpty {
                // Multiple agent messages in one turn: separate with a blank line.
                send(.textDelta(sawDelta ? "\n\n" + t : t))
                sawDelta = true
            }
        case "turn.completed":
            finish(.done)
        case "turn.failed":
            let m = (obj["error"] as? [String: Any])?["message"] as? String ?? "Codex turn failed."
            finish(.error(m))
        case "error":
            // Top-level error events can be transient (reconnects); turn.failed is authoritative.
            break
        default: break
        }
    }
}
