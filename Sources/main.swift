import Cocoa

// Claude usage menu bar widget.
// Polls the usage of the account logged in to Claude Code (Keychain token) every 5 seconds and shows
// it in the menu bar as
//   two small lines: "5h: 18% (↺1h15m)" and "7d: 11% (↺4d11h)"

let pollInterval: TimeInterval = 5

struct Usage {
    var fiveHour: Double          // percent 0...100
    var fiveHourResetsAt: Date?
    var sevenDay: Double?
    var sevenDayResetsAt: Date?
}

enum FetchError: Error { case noToken, http(Int, TimeInterval?), badBody }

func parseDate(_ s: String?) -> Date? {
    guard let s else { return nil }
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = f.date(from: s) { return d }
    f.formatOptions = [.withInternetDateTime]
    return f.date(from: s)
}

final class Fetcher {
    private var token: String?
    private var expiresAt: Date?

    /// Reads the Claude Code OAuth credentials from the Keychain.
    private func loadToken() -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do { try p.run() } catch { return false }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = json["claudeAiOauth"] as? [String: Any],
              let t = oauth["accessToken"] as? String else { return false }
        token = t
        if let ms = oauth["expiresAt"] as? Double { expiresAt = Date(timeIntervalSince1970: ms / 1000) }
        return true
    }

    func fetch() async throws -> Usage {
        if token == nil || (expiresAt.map { $0 < Date().addingTimeInterval(30) } ?? false) {
            guard loadToken() else { throw FetchError.noToken }
        }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        req.setValue("Bearer \(token ?? "")", forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.timeoutInterval = 10
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { token = nil }   // Claude Code refreshes it; re-read next time
        if code != 200 {
            let retry = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
            throw FetchError.http(code, retry)
        }
        guard let j = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let five = j["five_hour"] as? [String: Any],
              let util = (five["utilization"] as? NSNumber)?.doubleValue else { throw FetchError.badBody }
        let seven = j["seven_day"] as? [String: Any]
        return Usage(fiveHour: util,
                     fiveHourResetsAt: parseDate(five["resets_at"] as? String),
                     sevenDay: (seven?["utilization"] as? NSNumber)?.doubleValue,
                     sevenDayResetsAt: parseDate(seven?["resets_at"] as? String))
    }
}

// MARK: - CLI test mode: `ClaudeUsageBar --once`
if CommandLine.arguments.contains("--once") {
    let sem = DispatchSemaphore(value: 0)
    Task {
        do { print(try await Fetcher().fetch()) } catch { print("error:", error) }
        sem.signal()
    }
    sem.wait()
    exit(0)
}

// MARK: - Menu bar app

final class App: NSObject, NSApplicationDelegate {
    let item = NSStatusBar.system.statusItem(withLength: 88)
    let fetcher = Fetcher()
    var usage: Usage?
    var errorText: String?
    var inFlight = false
    var pausedUntil = Date.distantPast
    var timer: Timer?
    let detail = NSMenuItem(title: "…", action: nil, keyEquivalent: "")
    let weekly = NSMenuItem(title: "", action: nil, keyEquivalent: "")

    func applicationDidFinishLaunching(_ n: Notification) {
        let menu = NSMenu()
        menu.addItem(detail)
        menu.addItem(weekly)
        menu.addItem(.separator())
        let r = NSMenuItem(title: "Refresh now", action: #selector(refresh), keyEquivalent: "r")
        r.target = self
        menu.addItem(r)
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        item.menu = menu
        if let c = Self.loadCache() { usage = c; errorText = "cached" }  // shown dimmed until the first fetch succeeds
        redraw()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer!, forMode: .common)
    }

    @objc func refresh() {
        // Preferred source: the file written by the Claude Code status line (no network, no rate limit).
        if let u = Self.readStatusline() {
            usage = u; errorText = nil; Self.saveCache(u); redraw(); return
        }
        // Fallback (no Claude Code session running): ask the API.
        guard !inFlight, Date() >= pausedUntil else { redraw(); return }
        inFlight = true
        Task { @MainActor in
            defer { inFlight = false; redraw() }
            do {
                usage = try await fetcher.fetch()
                errorText = nil
                Self.saveCache(usage!)
            } catch FetchError.noToken {
                errorText = "Not logged in to Claude Code (Keychain)"
            } catch FetchError.http(let code, let retry) {
                errorText = "HTTP \(code)"
                if code == 429 { pausedUntil = Date().addingTimeInterval(max(retry ?? 60, 30)) }
            } catch {
                errorText = "Network error"
            }
        }
    }

    func redraw() {
        let stale = errorText != nil
        let c1 = Self.column("5h", usage?.fiveHour, usage?.fiveHourResetsAt, stale: stale)
        let c2 = Self.column("7d", usage?.sevenDay, usage?.sevenDayResetsAt, stale: stale)
        let img = Self.render([c1, c2], stale: stale)
        item.length = img.size.width
        item.button?.image = img

        let f = DateFormatter(); f.dateFormat = "HH:mm"
        weekly.title = ""
        if let u = usage {
            var s = "5h: \(Int(u.fiveHour.rounded()))% used"
            if let r = u.fiveHourResetsAt {
                let left = max(r.timeIntervalSinceNow, 0)
                s += " · resets \(f.string(from: r)) (\(Int(left) / 3600)h \(Int(left) % 3600 / 60)m left)"
            }
            detail.title = s
            if let w = u.sevenDay {
                let wf = DateFormatter(); wf.dateFormat = "E HH:mm"
                weekly.title = "7d: \(Int(w.rounded()))% used" + (u.sevenDayResetsAt.map { " · resets \(wf.string(from: $0))" } ?? "")
            }
        } else {
            detail.title = errorText ?? "Loading…"
        }
        if let e = errorText, usage != nil { weekly.title = "⚠︎ \(e) (showing last value)" }
        weekly.isHidden = weekly.title.isEmpty
    }

    // Last good value, so a restart (or a 429 pause) does not blank the widget.
    static let cacheURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("claude-usage-bar.json")

    static func saveCache(_ u: Usage) {
        let d: [String: Any] = ["five": u.fiveHour, "fiveReset": u.fiveHourResetsAt?.timeIntervalSince1970 ?? 0,
                                "seven": u.sevenDay ?? -1, "sevenReset": u.sevenDayResetsAt?.timeIntervalSince1970 ?? 0]
        if let data = try? JSONSerialization.data(withJSONObject: d) { try? data.write(to: cacheURL) }
    }

    static func loadCache() -> Usage? {
        guard let data = try? Data(contentsOf: cacheURL),
              let d = try? JSONSerialization.jsonObject(with: data) as? [String: Double],
              let five = d["five"], let fr = d["fiveReset"], fr > Date().timeIntervalSince1970 else { return nil }
        let seven = d["seven"] ?? -1, sr = d["sevenReset"] ?? 0
        return Usage(fiveHour: five, fiveHourResetsAt: Date(timeIntervalSince1970: fr),
                     sevenDay: seven >= 0 ? seven : nil, sevenDayResetsAt: sr > 0 ? Date(timeIntervalSince1970: sr) : nil)
    }

    /// ~/.cache/claude-usage-bar/rate_limits.json, written by the status line script on every refresh.
    /// Ignored when older than 2 minutes (no session open) so the API fallback takes over.
    static func readStatusline() -> Usage? {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/claude-usage-bar/rate_limits.json")
        guard let data = try? Data(contentsOf: url),
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ts = (j["ts"] as? NSNumber)?.doubleValue, Date().timeIntervalSince1970 - ts < 120,
              let five = j["five_hour"] as? [String: Any],
              let p5 = (five["used_percentage"] as? NSNumber)?.doubleValue else { return nil }
        func date(_ o: Any?) -> Date? {
            guard var t = (o as? NSNumber)?.doubleValue, t > 0 else { return nil }
            if t > 1e12 { t /= 1000 }
            return Date(timeIntervalSince1970: t)
        }
        let seven = j["seven_day"] as? [String: Any]
        return Usage(fiveHour: p5, fiveHourResetsAt: date(five["resets_at"]),
                     sevenDay: (seven?["used_percentage"] as? NSNumber)?.doubleValue,
                     sevenDayResetsAt: date(seven?["resets_at"]))
    }

    static let bigFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)  // percentage
    static let nameFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)  // "5h:"
    static let smallFont = NSFont.monospacedSystemFont(ofSize: 7, weight: .medium)     // time left

    /// green below 80 %, yellow below 90 %, red from 90 %
    static func color(_ pct: Double) -> NSColor {
        pct < 80 ? .systemGreen : pct < 90 ? .systemYellow : .systemRed
    }

    /// One column: top "5h: 21%" (big, percentage colored), bottom "(↺1h08m)" (small)
    static func column(_ name: String, _ pct: Double?, _ reset: Date?, stale: Bool) -> (NSAttributedString, NSAttributedString) {
        let alpha: CGFloat = stale ? 0.5 : 1
        let label = NSColor.labelColor.withAlphaComponent(alpha)
        let top = NSMutableAttributedString(string: "\(name): ", attributes: [.font: nameFont, .foregroundColor: label])
        if let pct {
            top.append(NSAttributedString(string: "\(Int(pct.rounded()))%",
                attributes: [.font: bigFont, .foregroundColor: color(pct).withAlphaComponent(alpha)]))
        } else {
            top.append(NSAttributedString(string: "–%", attributes: [.font: bigFont, .foregroundColor: label]))
        }
        var t = "(↺–)"
        if let r = reset {
            let m = Int(max(r.timeIntervalSinceNow, 0) / 60)
            let d = m >= 1440 ? "\(m / 1440)d\(m % 1440 / 60)h"
                  : m >= 60 ? "\(m / 60)h" + String(format: "%02d", m % 60) + "m" : "\(m)m"
            t = "(↺\(d))"
        }
        let bottom = NSAttributedString(string: t, attributes: [.font: smallFont, .foregroundColor: label.withAlphaComponent(alpha * 0.85)])
        return (top, bottom)
    }

    static func render(_ cols: [(NSAttributedString, NSAttributedString)], stale: Bool) -> NSImage {
        let sepColor = NSColor.labelColor.withAlphaComponent(stale ? 0.25 : 0.45)
        let sepTop = NSAttributedString(string: "|", attributes: [.font: bigFont, .foregroundColor: sepColor])
        let sepBottom = NSAttributedString(string: "|", attributes: [.font: smallFont, .foregroundColor: sepColor])
        let gap: CGFloat = 5
        let widths = cols.map { ceil(max($0.0.size().width, $0.1.size().width)) }
        let sepW = ceil(sepTop.size().width)
        let total = widths.reduce(0, +) + CGFloat(cols.count - 1) * (sepW + gap * 2) + 4
        let img = NSImage(size: NSSize(width: total, height: 22), flipped: false) { _ in
            var x: CGFloat = 2
            for (n, c) in cols.enumerated() {
                c.0.draw(at: NSPoint(x: x, y: 9))
                c.1.draw(at: NSPoint(x: x, y: 1.2))
                x += widths[n]
                if n < cols.count - 1 {
                    x += gap
                    sepTop.draw(at: NSPoint(x: x, y: 9))
                    sepBottom.draw(at: NSPoint(x: x, y: 1.2))
                    x += sepW + gap
                }
            }
            return true
        }
        img.isTemplate = false
        return img
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = App()
app.delegate = delegate
app.run()
