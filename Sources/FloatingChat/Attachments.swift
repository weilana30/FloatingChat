import SwiftUI
import AppKit
import PDFKit
import ImageIO
import UniformTypeIdentifiers

/// A file the user attached to the draft (contents are read at send time).
struct Attachment: Identifiable, @unchecked Sendable {
    enum Kind { case image, pdf, text }
    let id = UUID()
    let url: URL
    let name: String
    let size: Int
    let kind: Kind
    let icon: NSImage
    let thumbnail: NSImage?

    var sizeLabel: String { ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file) }

    static let imageExts: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic"]
    static let maxTextBytes = 500_000
    static let maxImageBytes = 20_000_000
    static let maxPDFBytes = 50_000_000

    /// Classifies a file; nil means unsupported or too large.
    static func make(_ url: URL) -> Attachment? {
        let rv = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        guard rv?.isDirectory != true, let size = rv?.fileSize else { return nil }
        let ext = url.pathExtension.lowercased()
        let kind: Kind
        if imageExts.contains(ext) {
            guard size <= maxImageBytes else { return nil }
            kind = .image
        } else if ext == "pdf" {
            guard size <= maxPDFBytes else { return nil }
            kind = .pdf
        } else {
            guard size <= maxTextBytes, let d = try? Data(contentsOf: url), String(data: d, encoding: .utf8) != nil else { return nil }
            kind = .text
        }
        var thumb: NSImage?
        if kind == .image, let img = NSImage(contentsOf: url) {
            let t = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { r in
                let s = img.size
                guard s.width > 0, s.height > 0 else { return true }
                let k = max(r.width / s.width, r.height / s.height)
                let w = s.width * k, h = s.height * k
                img.draw(in: NSRect(x: (r.width - w) / 2, y: (r.height - h) / 2, width: w, height: h))
                return true
            }
            thumb = t
        }
        return Attachment(url: url, name: url.lastPathComponent, size: size, kind: kind,
                          icon: NSWorkspace.shared.icon(forFile: url.path), thumbnail: thumb)
    }
}

struct PreparedAttachments {
    var text = ""
    var images: [URL] = []
    var notices: [String] = []
}

enum AttachmentPrep {
    static let totalTextCap = 200_000
    static let pdfCap = 100_000

    static func unsupportedNotice(_ name: String) -> String { "Can\u{2019}t attach \(name) (unsupported or too large)" }

    /// Reads attachment contents: inlines text/PDF into `text`, copies images into `dir` (HEIC -> JPEG).
    static func prepare(_ atts: [Attachment], dir: URL) -> PreparedAttachments {
        var out = PreparedAttachments()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var used = 0
        for a in atts {
            switch a.kind {
            case .image:
                if let u = prepareImage(a, dir: dir) { out.images.append(u) } else { out.notices.append(unsupportedNotice(a.name)) }
            case .pdf, .text:
                var body: String?
                var note = ""
                if a.kind == .pdf {
                    if let s = PDFDocument(url: a.url)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                        body = s
                        if s.count > pdfCap { body = String(s.prefix(pdfCap)); note = "\n[PDF text truncated at \(pdfCap) characters]" }
                    }
                } else if let d = try? Data(contentsOf: a.url), d.count <= Attachment.maxTextBytes {
                    body = String(data: d, encoding: .utf8)
                }
                guard var b = body else { out.notices.append(unsupportedNotice(a.name)); continue }
                let remaining = totalTextCap - used
                if remaining <= 0 {
                    b = ""; note = "\n[omitted: attached text limit of \(totalTextCap) characters reached]"
                } else if b.count > remaining {
                    b = String(b.prefix(remaining)); note = "\n[truncated: attached text limit of \(totalTextCap) characters reached]"
                }
                used += b.count
                out.text += "\n\n--- Attached file: \(a.name) ---\n```\n\(b)\(note)\n```"
            }
        }
        return out
    }

    private static func prepareImage(_ a: Attachment, dir: URL) -> URL? {
        let ext = a.url.pathExtension.lowercased()
        if ext == "heic" {
            guard let src = CGImageSourceCreateWithURL(a.url as CFURL, nil), let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
            let dest = dir.appendingPathComponent("att-\(UUID().uuidString).jpg")
            guard let d = CGImageDestinationCreateWithURL(dest as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(d, cg, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
            return CGImageDestinationFinalize(d) ? dest : nil
        }
        let dest = dir.appendingPathComponent("att-\(UUID().uuidString).\(ext)")
        do { try FileManager.default.copyItem(at: a.url, to: dest); return dest } catch { return nil }
    }

    static func mediaType(_ url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        default: return "image/png"
        }
    }
}

extension ChatModel {
    /// Adds files to the draft's attachments; unsupported ones produce an inline notice and are not added.
    func addAttachments(_ urls: [URL]) {
        for u in urls {
            if attachments.contains(where: { $0.url == u }) { continue }
            if let a = Attachment.make(u) { attachments.append(a) }
            else { messages.append(ChatMessage(role: .notice, text: AttachmentPrep.unsupportedNotice(u.lastPathComponent))) }
        }
        focusTick += 1
    }

    func removeAttachment(_ id: UUID) { attachments.removeAll { $0.id == id } }

    func uploadFilesInteractive() {
        let op = NSOpenPanel()
        op.canChooseFiles = true; op.canChooseDirectories = false; op.allowsMultipleSelection = true
        op.prompt = "Attach"
        NSApp.activate(ignoringOtherApps: true)
        if op.runModal() == .OK { addAttachments(op.urls) }
    }
}

/// Removable chip shown above the text field.
struct AttachmentChip: View {
    let attachment: Attachment
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            Image(nsImage: attachment.thumbnail ?? attachment.icon)
                .resizable().scaledToFill().frame(width: 16, height: 16)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
            Text(attachment.name).font(.system(size: 11)).lineLimit(1).truncationMode(.middle).frame(maxWidth: 110)
            Text(attachment.sizeLabel).font(.system(size: 10)).foregroundStyle(.tertiary).lineLimit(1)
            Button(action: onRemove) {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary).frame(width: 14, height: 14)
            }
            .buttonStyle(.plain).help("Remove")
        }
        .padding(.leading, 6).padding(.trailing, 4).frame(height: 24)
        .background(Capsule().fill(Color.primary.opacity(0.08)))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
    }
}

/// Small read-only chip under a sent message.
struct SentAttachmentChip: View {
    let name: String
    var body: some View {
        HStack(spacing: 4) {
            Image(nsImage: NSWorkspace.shared.icon(for: UTType(filenameExtension: (name as NSString).pathExtension) ?? .data))
                .resizable().frame(width: 13, height: 13)
            Text(name).font(.system(size: 10.5)).lineLimit(1).truncationMode(.middle).frame(maxWidth: 140)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 7).frame(height: 20)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
    }
}
