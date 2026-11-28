import Foundation
import os

struct Project: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var folder: URL?
}

struct Chat: Codable, Identifiable {
    var id = UUID()
    var title = ""
    var projectID: UUID?
    var provider: CLIProvider
    var model: String
    var sessionID: String?
    var messages: [ChatMessage] = []
    var createdAt = Date()
    var updatedAt = Date()
}

/// Plain JSON persistence: projects.json + chats/<id>.json under Application Support/FloatingChat.
/// Writes are debounced; `flush()` writes everything pending immediately (used on quit).
@MainActor
final class ChatStore {
    private let root: URL
    private var chatsDir: URL { root.appendingPathComponent("chats", isDirectory: true) }
    private var pendingChats: [UUID: Chat] = [:]
    private var pendingProjects: [Project]?
    private var timer: Task<Void, Never>?
    private let log = Logger(subsystem: "com.floatingchat", category: "store")

    private let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]; return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }()

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        root = base.appendingPathComponent("FloatingChat", isDirectory: true)
        try? FileManager.default.createDirectory(at: chatsDir, withIntermediateDirectories: true)
    }

    func loadProjects() -> [Project] {
        guard let d = try? Data(contentsOf: root.appendingPathComponent("projects.json")) else { return [] }
        return (try? decoder.decode([Project].self, from: d)) ?? []
    }

    func loadChats() -> [Chat] {
        let files = (try? FileManager.default.contentsOfDirectory(at: chatsDir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { url in
            do { return try decoder.decode(Chat.self, from: Data(contentsOf: url)) }
            catch { log.error("skip \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)"); return nil }
        }
    }

    func save(_ chat: Chat) { pendingChats[chat.id] = chat; schedule() }
    func save(projects: [Project]) { pendingProjects = projects; schedule() }

    func delete(chatID: UUID) {
        pendingChats[chatID] = nil
        try? FileManager.default.removeItem(at: chatsDir.appendingPathComponent("\(chatID.uuidString).json"))
    }

    private func schedule() {
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            if !Task.isCancelled { self?.flush() }
        }
    }

    func flush() {
        timer?.cancel(); timer = nil
        if let p = pendingProjects {
            do { try encoder.encode(p).write(to: root.appendingPathComponent("projects.json"), options: .atomic) }
            catch { log.error("save projects: \(error.localizedDescription, privacy: .public)") }
            pendingProjects = nil
        }
        for (id, chat) in pendingChats {
            do { try encoder.encode(chat).write(to: chatsDir.appendingPathComponent("\(id.uuidString).json"), options: .atomic) }
            catch { log.error("save chat: \(error.localizedDescription, privacy: .public)") }
        }
        pendingChats = [:]
    }
}
