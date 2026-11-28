import SwiftUI
import Observation

// MARK: - Data

struct UsageWindow: Codable, Equatable {
    var usedPercent: Double?
    var resetsAt: Date?
    var status: String?
    /// True once the reset time has passed: the stored percentage no longer applies.
    var expired: Bool { resetsAt.map { $0 < Date() } ?? false }
    var effectivePercent: Double? { expired ? 0 : usedPercent }
    fileprivate func merged(_ n: UsageWindow?) -> UsageWindow {
        guard let n else { return self }
        return UsageWindow(usedPercent: n.usedPercent ?? (n.resetsAt == nil ? usedPercent : nil), resetsAt: n.resetsAt ?? resetsAt, status: n.status ?? status)
    }
}

struct UsageSnapshot: Codable, Equatable {
    var primary: UsageWindow?      // 5-hour window
    var secondary: UsageWindow?    // weekly window
    var plan: String?
    var status: String?            // Claude: allowed | allowed_warning | rejected
    var updatedAt = Date()

    var percent: Double? {
        let v = [primary?.effectivePercent, secondary?.effectivePercent].compactMap { $0 }
        return v.max()
    }
    /// Status with an elapsed reset treated as healthy again.
    var effectiveStatus: String? {
        guard let s = status else { return nil }
        let reset = [primary?.resetsAt, secondary?.resetsAt].compactMap { $0 }.max()
        return s != "allowed" && (reset.map { $0 < Date() } ?? false) ? "allowed" : s
    }

    /// Claude CLI `rate_limit_event.rate_limit_info`: {status, resetsAt, rateLimitType, utilization?, unifiedWindows?{five_hour,seven_day}}.
    /// Utilization is a 0...1 fraction (like the `anthropic-ratelimit-unified-*-utilization` headers); values above 1 are taken as percent.
    static func fromClaude(_ info: [String: Any]) -> UsageSnapshot? {
        func pct(_ v: Any?) -> Double? { (v as? Double).map { $0 <= 1 ? $0 * 100 : $0 } }
        func date(_ v: Any?) -> Date? { (v as? Double).map { Date(timeIntervalSince1970: $0) } }
        func win(_ d: [String: Any]?) -> UsageWindow? {
            d.map { UsageWindow(usedPercent: pct($0["utilization"]), resetsAt: date($0["resetsAt"]), status: $0["status"] as? String) }
        }
        var s = UsageSnapshot(status: info["status"] as? String)
        if let w = info["unifiedWindows"] as? [String: Any] {
            s.primary = win(w["five_hour"] as? [String: Any]); s.secondary = win(w["seven_day"] as? [String: Any])
        }
        let own = UsageWindow(usedPercent: pct(info["utilization"]), resetsAt: date(info["resetsAt"]), status: info["status"] as? String)
        switch info["rateLimitType"] as? String {
        case "five_hour": s.primary = s.primary ?? own
        case .some(let t) where t.hasPrefix("seven_day"): s.secondary = s.secondary ?? own
        default: break
        }
        return s.status == nil && s.primary == nil && s.secondary == nil ? nil : s
    }

    /// Newest `token_count` rate_limits in the newest Codex rollout files (~/.codex/sessions/Y/M/D/rollout-*.jsonl).
    static func latestCodex() -> UsageSnapshot? {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: NSHomeDirectory() + "/.codex/sessions")
        func sub(_ u: URL) -> [URL] { ((try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent > $1.lastPathComponent } }
        var files: [URL] = []
        outer: for y in sub(root) { for m in sub(y) { for d in sub(m) {
            files += sub(d).filter { $0.lastPathComponent.hasPrefix("rollout-") }
            if files.count >= 3 { break outer }
        } } }
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for f in files.prefix(3) {
            guard let h = try? FileHandle(forReadingFrom: f) else { continue }
            defer { try? h.close() }
            let size = (try? h.seekToEnd()) ?? 0
            try? h.seek(toOffset: size > 400_000 ? size - 400_000 : 0)
            let text = String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self)
            for line in text.split(separator: "\n").reversed() where line.contains("\"token_count\"") {
                guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      let p = o["payload"] as? [String: Any], p["type"] as? String == "token_count",
                      let rl = p["rate_limits"] as? [String: Any] else { continue }
                func win(_ d: Any?) -> UsageWindow? {
                    guard let d = d as? [String: Any] else { return nil }
                    return UsageWindow(usedPercent: d["used_percent"] as? Double, resetsAt: (d["resets_at"] as? Double).map { Date(timeIntervalSince1970: $0) })
                }
                guard let a = win(rl["primary"]) ?? win(rl["secondary"]) else { continue }
                return UsageSnapshot(primary: win(rl["primary"]) ?? a, secondary: win(rl["secondary"]), plan: rl["plan_type"] as? String,
                                     updatedAt: (o["timestamp"] as? String).flatMap { iso.date(from: $0) } ?? Date())
            }
        }
        return nil
    }
}

@Observable @MainActor
final class UsageStore {
    private(set) var snapshots: [CLIProvider: UsageSnapshot] = [:]
    @ObservationIgnored private let defaults = UserDefaults.standard

    init() {
        for p in CLIProvider.allCases {
            if let d = defaults.data(forKey: "usage.\(p.rawValue)"), let s = try? JSONDecoder().decode(UsageSnapshot.self, from: d) { snapshots[p] = s }
        }
        refreshCodex()
    }

    func apply(_ n: UsageSnapshot, for p: CLIProvider) {
        var s = snapshots[p] ?? UsageSnapshot()
        s.primary = s.primary?.merged(n.primary) ?? n.primary
        s.secondary = s.secondary?.merged(n.secondary) ?? n.secondary
        s.plan = n.plan ?? s.plan; s.status = n.status ?? s.status; s.updatedAt = n.updatedAt
        set(s, p)
    }

    func set(_ s: UsageSnapshot, _ p: CLIProvider) {
        snapshots[p] = s
        if let d = try? JSONEncoder().encode(s) { defaults.set(d, forKey: "usage.\(p.rawValue)") }
    }

    /// Claude only reports on warnings/changes, so a clean turn with no data means "allowed".
    func turnFinished(_ p: CLIProvider) {
        if p == .codex { Task { try? await Task.sleep(nanoseconds: 1_200_000_000); refreshCodex() } }
        else if snapshots[p] == nil || snapshots[p]?.effectiveStatus == "allowed" { var s = snapshots[p] ?? UsageSnapshot(); s.status = "allowed"; s.updatedAt = Date(); set(s, p) }
    }

    func refreshCodex() {
        Task.detached {
            if let s = UsageSnapshot.latestCodex() { await MainActor.run { self.set(s, .codex) } }
        }
    }
}

// MARK: - Look

func usageColor(_ pct: Double) -> Color { Color(hue: 0.36 * (1 - min(max(pct, 0), 100) / 100), saturation: 0.75, brightness: 0.88) }

private func statusColor(_ s: String?) -> Color {
    switch s { case "rejected": return .red; case "allowed_warning": return .orange; case "allowed": return usageColor(0); default: return .secondary }
}

private func countdown(_ d: Date) -> String {
    let m = max(0, Int(d.timeIntervalSinceNow / 60))
    if m >= 1440 { return "\(m / 1440)d \((m % 1440) / 60)h" }
    return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
}

private func ago(_ d: Date) -> String {
    let m = Int(-d.timeIntervalSinceNow / 60)
    return m < 1 ? "just now" : m < 60 ? "\(m)m ago" : m < 1440 ? "\(m / 60)h ago" : "\(m / 1440)d ago"
}

/// Small ring showing the share of the tightest limit that is used.
struct UsageRing: View {
    let snapshot: UsageSnapshot?
    var size: CGFloat = 15
    @State private var shown = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var target: Double {
        if let p = snapshot?.percent { return p / 100 }
        return snapshot?.status != nil ? 1 : 0
    }
    private var color: Color { snapshot?.percent.map(usageColor) ?? statusColor(snapshot?.effectiveStatus) }

    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.12), style: StrokeStyle(lineWidth: 2.5, dash: snapshot == nil ? [2, 2] : []))
            Circle().trim(from: 0, to: max(shown, snapshot?.percent == nil && snapshot?.status != nil ? 1 : 0))
                .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: color.opacity(0.5), radius: 1.5)
                .opacity(shown > 0.01 || snapshot?.percent == nil && snapshot?.status != nil ? 1 : 0)
        }
        .frame(width: size, height: size)
        .padding(.horizontal, 4).padding(.vertical, 2)
        .onAppear { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.9)) { shown = target } }
        .onChange(of: target) { withAnimation(reduceMotion ? nil : .spring(response: 0.8, dampingFraction: 0.7)) { shown = target } }
    }
}

struct UsageCard: View {
    let provider: CLIProvider
    let snapshot: UsageSnapshot?

    private var mood: (String, String) {
        if let p = snapshot?.percent {
            switch p { case ..<25: return ("\u{1F60E}", "Plenty of fuel"); case ..<50: return ("\u{1F642}", "Cruising along")
            case ..<75: return ("\u{1F605}", "Getting there"); case ..<90: return ("\u{1F62C}", "Running warm"); default: return ("\u{1F975}", "Nearly empty") }
        }
        switch snapshot?.effectiveStatus { case "rejected": return ("\u{1F6D1}", "Limited"); case "allowed_warning": return ("\u{1F62C}", "Approaching limit")
        case "allowed": return ("\u{1F642}", "OK"); default: return ("\u{1F914}", "No data yet") }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(mood.0).font(.system(size: 26))
                VStack(alignment: .leading, spacing: 1) {
                    Text(mood.1).font(.system(size: 13, weight: .semibold))
                    Text(provider.title + (snapshot?.plan.map { " \u{00B7} " + $0.capitalized } ?? "")).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            if let s = snapshot {
                if s.primary?.usedPercent != nil || s.secondary?.usedPercent != nil {
                    row("5-hour", s.primary, long: false)
                    row("Weekly", s.secondary, long: true)
                } else {
                    row("5-hour", s.primary, long: false, statusOnly: s.primary != nil)
                    row("Weekly", s.secondary, long: true, statusOnly: s.secondary != nil)
                    Text(provider == .claude ? "Exact % not reported by Claude CLI \u{2014} it only flags warnings and limits." : "No usage data yet.")
                        .font(.system(size: 10)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                }
                Text("as of \(ago(s.updatedAt))").font(.system(size: 10)).foregroundStyle(.tertiary)
            } else {
                Text("Usage appears after your first message.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .padding(14).frame(width: 250, alignment: .leading)
    }

    @ViewBuilder private func row(_ title: String, _ w: UsageWindow?, long: Bool, statusOnly: Bool = false) -> some View {
        if let w {
            let p = w.effectivePercent
            let c = p.map(usageColor) ?? statusColor(w.status ?? snapshot?.effectiveStatus)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(title).font(.system(size: 11, weight: .medium))
                    Spacer()
                    Text(p.map { "\(Int($0.rounded()))% used" } ?? (w.status ?? snapshot?.effectiveStatus ?? "").replacingOccurrences(of: "_", with: " ")).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Capsule().fill(Color.primary.opacity(0.1)).frame(height: 6)
                    .overlay(alignment: .leading) { GeometryReader { g in Capsule().fill(c.gradient).frame(width: g.size.width * (p ?? 100) / 100) } }
                if let r = w.resetsAt {
                    Text(r < Date() ? "reset \u{2014} refreshes on next message" : "resets in \(countdown(r))" + (long ? " \u{00B7} " + Self.dayFmt.string(from: r) : ""))
                        .font(.system(size: 10)).foregroundStyle(.tertiary)
                }
            }
        }
    }

    private static let dayFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "EEE h:mm a"; return f }()
}
