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
        redraw()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer!, forMode: .common)
    }

    @objc func refresh() {
        guard !inFlight, Date() >= pausedUntil else { redraw(); return }
        inFlight = true
        Task { @MainActor in
            defer { inFlight = false; redraw() }
            do {
                usage = try await fetcher.fetch()
                errorText = nil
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
        let l1 = Self.line("5h", usage?.fiveHour, usage?.fiveHourResetsAt, stale: stale)
        let l2 = Self.line("7d", usage?.sevenDay, usage?.sevenDayResetsAt, stale: stale)
        let img = Self.render(l1, l2)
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

    static let font = NSFont.monospacedSystemFont(ofSize: 9, weight: .medium)

    /// green below 80 %, yellow below 90 %, red from 90 %
    static func color(_ pct: Double) -> NSColor {
        pct < 80 ? .systemGreen : pct < 90 ? .systemYellow : .systemRed
    }

    /// "5h: 18% (↺1h15m)" with only the percentage colored
    static func line(_ name: String, _ pct: Double?, _ reset: Date?, stale: Bool) -> NSAttributedString {
        let alpha: CGFloat = stale ? 0.5 : 1
        let plain: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor.withAlphaComponent(alpha)]
        let out = NSMutableAttributedString(string: "\(name): ", attributes: plain)
        guard let pct else { out.append(NSAttributedString(string: "–%", attributes: plain)); return out }
        out.append(NSAttributedString(string: "\(Int(pct.rounded()))%",
                                      attributes: [.font: font, .foregroundColor: color(pct).withAlphaComponent(alpha)]))
        if let r = reset {
            let m = Int(max(r.timeIntervalSinceNow, 0) / 60)
            let t = m >= 1440 ? "\(m / 1440)d\(m % 1440 / 60)h"
                  : m >= 60 ? "\(m / 60)h\(m % 60)m" : "\(m)m"
            out.append(NSAttributedString(string: " (↺\(t))", attributes: plain))
        }
        return out
    }

    static func render(_ l1: NSAttributedString, _ l2: NSAttributedString) -> NSImage {
        let w = ceil(max(l1.size().width, l2.size().width)) + 4
        let img = NSImage(size: NSSize(width: w, height: 22), flipped: false) { _ in
            l1.draw(at: NSPoint(x: 2, y: 11))
            l2.draw(at: NSPoint(x: 2, y: 1))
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
