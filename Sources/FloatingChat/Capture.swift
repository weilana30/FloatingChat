import AppKit
import CoreGraphics
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// What to attach to a question.
enum CaptureTarget: Codable, Hashable {
    case display
    case window(id: CGWindowID, app: String, title: String, bundleID: String?)
    /// A rectangle on one display, in display points with a top-left origin (as ScreenCaptureKit expects).
    case region(displayID: CGDirectDisplayID, rect: CGRect)

    func hash(into h: inout Hasher) {
        switch self {
        case .display: h.combine(0)
        case .window(let id, _, _, _): h.combine(1); h.combine(id)
        case .region(let d, let r): h.combine(2); h.combine(d); h.combine(Double(r.minX)); h.combine(Double(r.minY)); h.combine(Double(r.width)); h.combine(Double(r.height))
        }
    }
}

extension CaptureTarget {
    var isRegion: Bool { if case .region = self { return true }; return false }
}

struct CaptureWindowInfo: Identifiable, Hashable {
    let id: CGWindowID
    let app: String
    let title: String
    let bundleID: String?

    /// App icon looked up from the running application (nil if unavailable).
    var icon: NSImage? {
        guard let bundleID else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.icon
    }

    var target: CaptureTarget { .window(id: id, app: app, title: title, bundleID: bundleID) }
    var label: String { title.isEmpty ? app : "\(app) \u{2014} \(title)" }
}

enum CaptureError: LocalizedError {
    case noPermission
    case noDisplay
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .noPermission: return "Screen Recording permission is not granted."
        case .noDisplay: return "No display available to capture."
        case .failed(let m): return "Screen capture failed: \(m)"
        }
    }
}

enum Capture {
    static let maxLongEdge: CGFloat = 1600
    static let pngByteLimit = 1_500_000

    // MARK: Permission

    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    static func requestPermission() { _ = CGRequestScreenCaptureAccess() }

    static func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Window listing

    private static func isOwn(_ w: SCWindow) -> Bool {
        guard let app = w.owningApplication else { return false }
        if app.processID == ProcessInfo.processInfo.processIdentifier { return true }
        if let id = Bundle.main.bundleIdentifier, !id.isEmpty, app.bundleIdentifier == id { return true }
        return false
    }

    private static func content() async throws -> SCShareableContent {
        guard hasPermission else { throw CaptureError.noPermission }
        do {
            return try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw CaptureError.failed(error.localizedDescription)
        }
    }

    static func listWindows() async throws -> [CaptureWindowInfo] {
        let c = try await content()
        return c.windows.compactMap { w -> CaptureWindowInfo? in
            guard w.isOnScreen, w.windowLayer == 0,
                  w.frame.width >= 50, w.frame.height >= 50,
                  !isOwn(w),
                  let app = w.owningApplication, !app.applicationName.isEmpty
            else { return nil }
            return CaptureWindowInfo(id: w.windowID, app: app.applicationName,
                                     title: w.title ?? "", bundleID: app.bundleIdentifier.isEmpty ? nil : app.bundleIdentifier)
        }
        .sorted { ($0.app.lowercased(), $0.title.lowercased()) < ($1.app.lowercased(), $1.title.lowercased()) }
    }

    // MARK: Snapshot

    @MainActor private static func mouseDisplayID() -> CGDirectDisplayID? {
        let p = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main
        return (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    static func snapshot(_ target: CaptureTarget, excludingWindowNumbers: [Int] = []) async throws -> (url: URL, fellBackToDisplay: Bool) {
        let c = try await content()
        var fellBack = false
        var filter: SCContentFilter?
        var pixelSize = CGSize.zero

        if case .window(let id, _, _, _) = target {
            if let w = c.windows.first(where: { $0.windowID == id }), w.isOnScreen {
                filter = SCContentFilter(desktopIndependentWindow: w)
                let scale = scaleFor(frame: w.frame, displays: c.displays)
                pixelSize = CGSize(width: w.frame.width * scale, height: w.frame.height * scale)
            } else {
                fellBack = true
            }
        }

        if case .region(let displayID, let rect) = target {
            if let display = c.displays.first(where: { $0.displayID == displayID }) {
                let bounds = CGRect(x: 0, y: 0, width: CGFloat(display.width), height: CGFloat(display.height))
                let r = rect.intersection(bounds).integral
                if r.width >= 1, r.height >= 1 {
                    let ownNumbers = Set(excludingWindowNumbers.map { CGWindowID($0) })
                    let exclude = c.windows.filter { ownNumbers.contains($0.windowID) || isOwn($0) }
                    let scale = await MainActor.run { backingScale(of: displayID) }
                    let px = CGSize(width: r.width * scale, height: r.height * scale)
                    let k = min(1, maxLongEdge / max(px.width, px.height))
                    let config = SCStreamConfiguration()
                    config.sourceRect = r
                    config.width = max(1, Int((px.width * k).rounded()))
                    config.height = max(1, Int((px.height * k).rounded()))
                    config.showsCursor = false
                    config.capturesAudio = false
                    do {
                        let image = try await SCScreenshotManager.captureImage(
                            contentFilter: SCContentFilter(display: display, excludingWindows: exclude), configuration: config)
                        return (try write(image), false)
                    } catch let e as CaptureError { throw e }
                    catch { throw CaptureError.failed(error.localizedDescription) }
                }
            }
            fellBack = true
        }

        if filter == nil {
            let wanted = await mouseDisplayID()
            guard let display = c.displays.first(where: { $0.displayID == wanted }) ?? c.displays.first else {
                throw CaptureError.noDisplay
            }
            let ownNumbers = Set(excludingWindowNumbers.map { CGWindowID($0) })
            let exclude = c.windows.filter { ownNumbers.contains($0.windowID) || isOwn($0) }
            filter = SCContentFilter(display: display, excludingWindows: exclude)
            let scale = await MainActor.run {
                NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display.displayID }?.backingScaleFactor ?? 2
            }
            pixelSize = CGSize(width: CGFloat(display.width) * scale, height: CGFloat(display.height) * scale)
        }

        guard let filter, pixelSize.width > 0, pixelSize.height > 0 else { throw CaptureError.failed("empty capture area") }

        let long = max(pixelSize.width, pixelSize.height)
        let k = min(1, maxLongEdge / long)
        let config = SCStreamConfiguration()
        config.width = max(1, Int((pixelSize.width * k).rounded()))
        config.height = max(1, Int((pixelSize.height * k).rounded()))
        config.showsCursor = false
        config.capturesAudio = false

        let image: CGImage
        do {
            image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            throw CaptureError.failed(error.localizedDescription)
        }
        return (try write(image), fellBack)
    }

    @MainActor static func backingScale(of displayID: CGDirectDisplayID) -> CGFloat {
        NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID }?.backingScaleFactor ?? 2
    }

    private static func scaleFor(frame: CGRect, displays: [SCDisplay]) -> CGFloat {
        // SCWindow.frame is in global top-left coords, same as SCDisplay.frame.
        let mid = CGPoint(x: frame.midX, y: frame.midY)
        let d = displays.first { $0.frame.contains(mid) } ?? displays.first
        guard let d, d.frame.width > 0 else { return 2 }
        return CGFloat(d.width) > 0 ? max(1, CGFloat(CGDisplayPixelsWide(d.displayID)) / d.frame.width) : 2
    }

    // MARK: Encoding

    private static func encode(_ image: CGImage, type: UTType, quality: Double?) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        var props: [CFString: Any] = [:]
        if let quality { props[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    private static func write(_ image: CGImage) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FloatingChat", isDirectory: true)
        do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        catch { throw CaptureError.failed(error.localizedDescription) }

        var data = encode(image, type: .png, quality: nil)
        var ext = "png"
        if data == nil || data!.count > pngByteLimit, let jpg = encode(image, type: .jpeg, quality: 0.85) {
            data = jpg
            ext = "jpg"
        }
        guard let data else { throw CaptureError.failed("image encoding failed") }
        let url = dir.appendingPathComponent("\(UUID().uuidString).\(ext)")
        do { try data.write(to: url, options: .atomic) } catch { throw CaptureError.failed(error.localizedDescription) }
        return url
    }

    static func cleanup(_ url: URL) { try? FileManager.default.removeItem(at: url) }
}
