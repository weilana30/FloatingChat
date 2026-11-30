import SwiftUI
import AppKit
import PDFKit
import ImageIO
import UniformTypeIdentifiers

/// A file the user attached to the draft (contents are read at send time).
struct Attachment: Identifiable, @unchecked Sendable {
    /// `other` = no local text extraction; the model gets the file path only.
    enum Kind { case image, pdf, text, office, rich, other }
    let id = UUID()
    let url: URL
    let name: String
    let size: Int
    let kind: Kind
    let icon: NSImage
    let thumbnail: NSImage?

    var sizeLabel: String { ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file) }
    /// Short type badge for the chip (nil for images, which show a thumbnail).
    var badge: String? { kind == .image ? nil : String(url.pathExtension.uppercased().prefix(4)) }

    static let imageExts: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tif", "tiff", "bmp"]
    static let officeExts: Set<String> = ["docx", "pptx", "xlsx"]
    static let richExts: Set<String> = ["rtf", "rtfd", "doc", "odt", "pages", "wordml", "webarchive"]
    static let mediaExts: Set<String> = ["mp4", "mov", "m4v", "avi", "mkv", "webm", "mp3", "wav", "m4a", "aac", "flac", "ogg", "aiff", "wmv"]
    static let textExts: Set<String> = ["txt", "md", "markdown", "csv", "tsv", "json", "jsonl", "xml", "html", "htm", "yaml", "yml", "toml", "ini", "cfg", "conf", "log",
        "swift", "py", "js", "ts", "tsx", "jsx", "c", "h", "cpp", "hpp", "cc", "m", "mm", "java", "kt", "go", "rs", "rb", "php", "sh", "zsh", "bash", "sql", "css", "scss",
        "r", "tex", "bib", "srt", "vtt", "env", "gitignore", "lua", "pl", "scala", "cs", "dart", "ipynb", "rst", "org", "diff", "patch"]
    static let maxTextBytes = 2_000_000
    static let maxFileBytes = 50_000_000

    /// Classifies a file; on failure returns a user-facing notice.
    static func make(_ url: URL) -> (Attachment?, String) {
        let name = url.lastPathComponent
        let rv = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        let ext = url.pathExtension.lowercased()
        // .rtfd is a directory bundle.
        if rv?.isDirectory == true && ext != "rtfd" { return (nil, unsupported(name)) }
        guard let size = rv?.fileSize ?? (ext == "rtfd" ? 0 : nil) else { return (nil, unsupported(name)) }
        if mediaExts.contains(ext) { return (nil, unsupported(name)) }
        guard size <= maxFileBytes else { return (nil, "Can\u{2019}t attach \(name) (too large)") }
        let kind: Kind
        if imageExts.contains(ext) { kind = .image }
        else if ext == "pdf" { kind = .pdf }
        else if officeExts.contains(ext) { kind = .office }
        else if richExts.contains(ext) { kind = .rich }
        else if textExts.contains(ext) {
            if size > maxTextBytes { return (nil, "Can\u{2019}t attach \(name) (too large)") }
            kind = .text
        } else if size <= maxTextBytes, let d = try? Data(contentsOf: url), !d.contains(0), String(data: d, encoding: .utf8) != nil {
            kind = .text
        } else {
            kind = .other   // e.g. .key, .numbers, .zip: sent by path so the model can try its own tools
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
        let a = Attachment(url: url, name: name, size: size, kind: kind,
                           icon: NSWorkspace.shared.icon(forFile: url.path), thumbnail: thumb)
        return (a, kind == .other ? "\(name) will be sent as a file path (can\u{2019}t read this type locally)" : "")
    }

    static func unsupported(_ name: String) -> String { "Can\u{2019}t attach \(name) (unsupported type)" }
}

struct PreparedAttachments {
    var text = ""
    var images: [URL] = []
    var documents: [URL] = []   // PDFs sent natively (Claude only)
    var notices: [String] = []
    var turnDir: URL?           // per-turn folder holding copies of every attachment
}

enum AttachmentPrep {
    static let totalTextCap = 200_000
    static let maxNativePDFBytes = 30_000_000
    static let maxNativePDFPages = 100

    static func unsupportedNotice(_ name: String) -> String { Attachment.unsupported(name) }

    /// Extracts plain text from a document attachment (nil if unreadable).
    static func extractText(_ a: Attachment) -> String? {
        let ext = a.url.pathExtension.lowercased()
        switch a.kind {
        case .image, .other: return nil
        case .pdf: return PDFDocument(url: a.url)?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        case .text:
            guard let d = try? Data(contentsOf: a.url), d.count <= Attachment.maxTextBytes else { return nil }
            return String(data: d, encoding: .utf8)
        case .office:
            switch ext {
            case "docx": return OOXML.docx(a.url)
            case "pptx": return OOXML.pptx(a.url)
            default: return OOXML.xlsx(a.url)
            }
        case .rich:
            guard let s = try? NSAttributedString(url: a.url, options: [:], documentAttributes: nil) else { return nil }
            return s.string.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Copies every attachment into a per-turn folder under `dir` (so the CLI can open the originals by path),
    /// inlines locally extracted text into `text`, prepares images, and (for Claude) passes PDFs as native document blocks.
    static func prepare(_ atts: [Attachment], dir: URL, nativePDF: Bool) -> PreparedAttachments {
        var out = PreparedAttachments()
        let turnDir = dir.appendingPathComponent("attachments", isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: turnDir, withIntermediateDirectories: true)
        out.turnDir = turnDir
        var paths: [String] = []
        var used = 0
        for a in atts {
            // Original copy, readable by the CLI (name collisions get a numeric prefix).
            var dest = turnDir.appendingPathComponent(a.name)
            if FileManager.default.fileExists(atPath: dest.path) { dest = turnDir.appendingPathComponent("\(paths.count)-\(a.name)") }
            if (try? FileManager.default.copyItem(at: a.url, to: dest)) != nil { paths.append(dest.path) }

            if a.kind == .image {
                if let u = prepareImage(a, dir: turnDir) { out.images.append(u) } else { out.notices.append(unsupportedNotice(a.name)) }
                continue
            }
            if a.kind == .other {
                out.notices.append("\(a.name) sent as file path")
                continue
            }
            var fallbackNote = ""
            if a.kind == .pdf && nativePDF {
                let pages = PDFDocument(url: a.url)?.pageCount ?? Int.max
                if a.size <= maxNativePDFBytes && pages <= maxNativePDFPages { out.documents.append(dest); continue }
                fallbackNote = "\n[PDF too large to attach natively (limit \(maxNativePDFPages) pages / 30 MB); text extracted only]"
            }
            guard let body = extractText(a), !body.isEmpty else {
                out.notices.append("Couldn\u{2019}t extract text from \(a.name); sent as file path")
                continue
            }
            var b = body, note = fallbackNote
            let remaining = totalTextCap - used
            if remaining <= 0 {
                b = ""; note += "\n[omitted: attached text limit of \(totalTextCap) characters reached]"
            } else if b.count > remaining {
                b = String(b.prefix(remaining)); note += "\n[truncated: attached text limit of \(totalTextCap) characters reached]"
            }
            used += b.count
            out.text += "\n\n--- Attached file: \(a.name) ---\n```\n\(b)\(note)\n```"
        }
        if !paths.isEmpty {
            out.text = "\n\nAttached files (readable at these paths):\n" + paths.map { "- \($0)" }.joined(separator: "\n") + out.text
        }
        return out
    }

    /// Returns a URL for an API-ready image: jpeg/png/gif/webp as-is (unless too big), others converted to JPEG.
    private static func prepareImage(_ a: Attachment, dir: URL) -> URL? {
        let ext = a.url.pathExtension.lowercased()
        let native: Set<String> = ["png", "jpg", "jpeg", "gif", "webp"]
        guard let src = CGImageSourceCreateWithURL(a.url as CFURL, nil) else { return nil }
        var needsConvert = !native.contains(ext)
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let w = (props?[kCGImagePropertyPixelWidth] as? Int) ?? 0, h = (props?[kCGImagePropertyPixelHeight] as? Int) ?? 0
        let longest = max(w, h)
        if longest > 8000 || a.size > 5_000_000 { needsConvert = true }
        if !needsConvert {
            let dest = dir.appendingPathComponent("att-\(UUID().uuidString).\(ext)")
            do { try FileManager.default.copyItem(at: a.url, to: dest); return dest } catch { return nil }
        }
        let maxDim = longest > 8000 ? 8000 : (longest > 4000 ? 4000 : max(longest, 1))
        var quality = 0.9
        for _ in 0..<3 {
            let o: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                      kCGImageSourceThumbnailMaxPixelSize: maxDim]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, o as CFDictionary) else { return nil }
            let dest = dir.appendingPathComponent("att-\(UUID().uuidString).jpg")
            guard let d = CGImageDestinationCreateWithURL(dest as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(d, cg, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(d) else { return nil }
            if ((try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) <= 5_000_000 { return dest }
            try? FileManager.default.removeItem(at: dest)
            quality -= 0.25
        }
        return nil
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

// MARK: - Office Open XML text extraction (local, via /usr/bin/unzip + XMLParser)

enum OOXML {
    private static func run(_ args: [String]) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? d : nil
    }
    static func entries(_ url: URL) -> [String] {
        guard let d = run(["-Z1", url.path]), let s = String(data: d, encoding: .utf8) else { return [] }
        return s.split(separator: "\n").map(String.init)
    }
    static func read(_ url: URL, _ entry: String) -> Data? { run(["-p", url.path, entry]) }

    private static func numbered(_ names: [String], prefix: String) -> [String] {
        names.filter { $0.hasPrefix(prefix) && $0.hasSuffix(".xml") && !$0.contains("_rels") }
            .sorted { (Int($0.filter(\.isNumber)) ?? 0) < (Int($1.filter(\.isNumber)) ?? 0) }
    }

    /// Paragraph text: collects `textTag` content, newline at the end of each `<p>`, tab/br as whitespace.
    private final class ParaParser: NSObject, XMLParserDelegate {
        let textTag: String
        var out = ""; var inText = false
        init(textTag: String) { self.textTag = textTag }
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
            let n = e.components(separatedBy: ":").last ?? e
            if n == textTag { inText = true } else if n == "tab" { out += "\t" } else if n == "br" { out += "\n" }
        }
        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
            let n = e.components(separatedBy: ":").last ?? e
            if n == textTag { inText = false } else if n == "p" { out += "\n" }
        }
        func parser(_ p: XMLParser, foundCharacters s: String) { if inText { out += s } }
    }
    private static func paragraphs(_ d: Data, tag: String) -> String {
        let h = ParaParser(textTag: tag); let p = XMLParser(data: d); p.delegate = h; p.parse()
        return h.out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func docx(_ url: URL) -> String? {
        let names = entries(url)
        guard names.contains("word/document.xml") else { return nil }
        var parts: [String] = []
        for h in numbered(names, prefix: "word/header") { if let d = read(url, h) { parts.append(paragraphs(d, tag: "t")) } }
        if let d = read(url, "word/document.xml") { parts.append(paragraphs(d, tag: "t")) }
        for f in ["word/footnotes.xml", "word/endnotes.xml"] where names.contains(f) {
            if let d = read(url, f) { let t = paragraphs(d, tag: "t"); if !t.isEmpty { parts.append("[Notes]\n" + t) } }
        }
        for h in numbered(names, prefix: "word/footer") { if let d = read(url, h) { parts.append(paragraphs(d, tag: "t")) } }
        let s = parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
        return s.isEmpty ? nil : s
    }

    static func pptx(_ url: URL) -> String? {
        let names = entries(url)
        let slides = numbered(names, prefix: "ppt/slides/slide")
        guard !slides.isEmpty else { return nil }
        var out: [String] = []
        for (i, s) in slides.enumerated() {
            let num = Int(s.filter(\.isNumber)) ?? (i + 1)
            var block = "Slide \(i + 1):\n" + (read(url, s).map { paragraphs($0, tag: "t") } ?? "")
            let notes = "ppt/notesSlides/notesSlide\(num).xml"
            if names.contains(notes), let d = read(url, notes) {
                let t = paragraphs(d, tag: "t")
                if !t.isEmpty { block += "\nNotes: " + t }
            }
            out.append(block)
        }
        return out.joined(separator: "\n\n")
    }

    private final class StringsParser: NSObject, XMLParserDelegate {
        var items: [String] = []; var cur = ""; var inT = false
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
            if e == "si" { cur = "" } else if e == "t" { inT = true }
        }
        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
            if e == "t" { inT = false } else if e == "si" { items.append(cur) }
        }
        func parser(_ p: XMLParser, foundCharacters s: String) { if inT { cur += s } }
    }
    private final class SheetParser: NSObject, XMLParserDelegate {
        let shared: [String]
        var rows: [String] = []; var cells: [String] = []
        var type = ""; var col = 0; var inV = false; var inT = false; var text = ""
        init(shared: [String]) { self.shared = shared }
        private func colIndex(_ ref: String) -> Int {
            var n = 0
            for c in ref.uppercased() { guard let a = c.asciiValue, a >= 65, a <= 90 else { break }; n = n * 26 + Int(a - 64) }
            return max(n - 1, 0)
        }
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
            switch e {
            case "row": cells = []
            case "c": type = a["t"] ?? ""; col = colIndex(a["r"] ?? ""); text = ""
            case "v": inV = true
            case "t": inT = true
            default: break
            }
        }
        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
            switch e {
            case "v": inV = false
            case "t": inT = false
            case "c":
                var val = text
                if type == "s", let i = Int(text.trimmingCharacters(in: .whitespaces)), i < shared.count { val = shared[i] }
                while cells.count < col { cells.append("") }
                cells.append(val.contains(",") || val.contains("\n") || val.contains("\"") ? "\"" + val.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : val)
            case "row":
                while let l = cells.last, l.isEmpty { cells.removeLast() }
                if !cells.isEmpty { rows.append(cells.joined(separator: ",")) }
            default: break
            }
        }
        func parser(_ p: XMLParser, foundCharacters s: String) { if inV || inT { text += s } }
    }
    private final class SheetNamesParser: NSObject, XMLParserDelegate {
        var names: [String] = []
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
            if e == "sheet", let n = a["name"] { names.append(n) }
        }
    }

    static func xlsx(_ url: URL) -> String? {
        let names = entries(url)
        let sheets = numbered(names, prefix: "xl/worksheets/sheet")
        guard !sheets.isEmpty else { return nil }
        var shared: [String] = []
        if let d = read(url, "xl/sharedStrings.xml") { let h = StringsParser(); let p = XMLParser(data: d); p.delegate = h; p.parse(); shared = h.items }
        var sheetNames: [String] = []
        if let d = read(url, "xl/workbook.xml") { let h = SheetNamesParser(); let p = XMLParser(data: d); p.delegate = h; p.parse(); sheetNames = h.names }
        var out: [String] = []
        for (i, s) in sheets.enumerated() {
            guard let d = read(url, s) else { continue }
            let h = SheetParser(shared: shared); let p = XMLParser(data: d); p.delegate = h; p.parse()
            let title = i < sheetNames.count ? sheetNames[i] : "Sheet\(i + 1)"
            out.append("Sheet: \(title)\n" + h.rows.joined(separator: "\n"))
        }
        return out.joined(separator: "\n\n")
    }
}

extension ChatModel {
    /// Adds files to the draft's attachments; unsupported ones produce one inline notice and are not added.
    /// Each file is processed once: URLs seen in the last few seconds (e.g. a drop delivered twice) are ignored.
    func addAttachments(_ urls: [URL]) {
        let now = Date()
        recentAttachURLs = recentAttachURLs.filter { now.timeIntervalSince($0.value) < 3 }
        for u in urls {
            let key = u.standardizedFileURL.resolvingSymlinksInPath().path
            if recentAttachURLs[key] != nil { continue }
            recentAttachURLs[key] = now
            if attachments.contains(where: { $0.url.standardizedFileURL.path == u.standardizedFileURL.path }) { continue }
            let (a, notice) = Attachment.make(u)
            if let a { attachments.append(a) }
            else { messages.append(ChatMessage(role: .notice, text: notice)) }
        }
        focusTick += 1
    }

    /// If the general pasteboard holds files (or an image with no text), attach them and return true;
    /// otherwise return false so the caller does a normal text paste.
    @discardableResult
    func attachFromPasteboard() -> Bool {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            addAttachments(urls); return true
        }
        guard pb.string(forType: .string) == nil,
              let img = NSImage(pasteboard: pb), let tiff = img.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return false }
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FloatingChatPaste", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("Pasted Image \(df.string(from: Date())).png")
        guard (try? png.write(to: url)) != nil else { return false }
        addAttachments([url]); return true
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
            if let b = attachment.badge {
                Text(b).font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color.primary.opacity(0.1)))
            }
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
