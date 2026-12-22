import Cocoa

// Claude usage menu bar widget.
// Polls the usage of the account logged in to Claude Code (Keychain token) every 5 seconds and shows
// it in the menu bar as
//   two columns: "5h:18%" over "1h 15m", and "7d:11%" over "4d 11h"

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
    /// When the access token read last expires; used to tell whether a renew changed anything.
    var tokenExpiry: Date? { expiresAt }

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

    /// The usage API answers 429 (Retry-After 0) to any other client name, so send the Claude Code one.
    /// The version comes from the `claude` symlink (~/.local/bin/claude -> .../versions/x.y.z), without running it.
    static var userAgent: String {
        let link = try? FileManager.default.destinationOfSymbolicLink(atPath: NSHomeDirectory() + "/.local/bin/claude")
        let v = link.map { ($0 as NSString).lastPathComponent } ?? ""
        return "claude-code/" + (v.first?.isNumber == true ? v : "2.1.0")
    }

    func fetch() async throws -> Usage {
        if token == nil || (expiresAt.map { $0 < Date().addingTimeInterval(30) } ?? false) {
            guard loadToken() else { throw FetchError.noToken }
        }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        req.setValue("Bearer \(token ?? "")", forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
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

/// Menu content: one independent bar per window. The bar fills left to right with the usage; a single
/// vertical marker moves right as the window's time passes. The marker is green while it is behind the
/// usage fill (time fraction <= usage fraction) and red once it is ahead of it.
final class BarsView: NSView {
    var usage: Usage?
    var stale = false
    override var isFlipped: Bool { true }

    init() { super.init(frame: NSRect(x: 0, y: 0, width: 250, height: 82)) }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirty: NSRect) {
        let a: CGFloat = stale ? 0.5 : 1
        let en = Locale(identifier: "en_US_POSIX")   // English weekday names whatever the system language
        let tf = DateFormatter(); tf.locale = en; tf.dateFormat = "HH:mm"
        let wf = DateFormatter(); wf.locale = en; wf.dateFormat = "E HH:mm"
        let rows: [(String, Double?, Date?, TimeInterval, DateFormatter)] = [
            ("5h", usage?.fiveHour, usage?.fiveHourResetsAt, 5 * 3600, tf),
            ("7d", usage?.sevenDay, usage?.sevenDayResetsAt, 7 * 86400, wf),
        ]
        for (i, row) in rows.enumerated() {
            let (name, pct, reset, total, fmt) = row
            let y = 8 + CGFloat(i) * 38
            let left = NSAttributedString(string: "\(name)  " + (pct.map { "\(Int($0.rounded()))%" } ?? "–%"),
                attributes: [.font: App.bigFont, .foregroundColor: (pct.map { App.color($0) } ?? .labelColor).withAlphaComponent(a)])
            left.draw(at: NSPoint(x: 14, y: y))
            let right = NSAttributedString(string: reset.map { "\(App.timeLeft($0)) left · \(fmt.string(from: $0))" } ?? "–",
                attributes: [.font: App.smallFont, .foregroundColor: NSColor.secondaryLabelColor.withAlphaComponent(a)])
            right.draw(at: NSPoint(x: bounds.width - 14 - right.size().width, y: y + 2))

            let bar = NSRect(x: 14, y: y + 19, width: bounds.width - 28, height: 8)
            NSColor.labelColor.withAlphaComponent(0.15 * a).setFill()
            NSBezierPath(roundedRect: bar, xRadius: 4, yRadius: 4).fill()
            let p = min(max((pct ?? 0) / 100, 0), 1)
            if let pct, p > 0 {
                var f = bar; f.size.width = max(bar.width * p, 8)
                App.color(pct).withAlphaComponent(a).setFill()
                NSBezierPath(roundedRect: f, xRadius: 4, yRadius: 4).fill()
            }
            if let reset {
                let t = min(max(1 - reset.timeIntervalSinceNow / total, 0), 1)
                let mx = bar.minX + bar.width * t
                let m = NSRect(x: mx - 1, y: bar.minY - 3, width: 2, height: bar.height + 6)
                NSColor.windowBackgroundColor.withAlphaComponent(a).setFill()
                NSBezierPath(roundedRect: m.insetBy(dx: -1, dy: -1), xRadius: 2, yRadius: 2).fill()
                (t <= p ? NSColor.systemGreen : NSColor.systemRed).withAlphaComponent(a).setFill()
                NSBezierPath(roundedRect: m, xRadius: 1, yRadius: 1).fill()
            }
        }
    }
}

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: 88)
    let fetcher = Fetcher()
    var usage: Usage?
    var errorText: String?
    var inFlight = false
    /// A 429 block outlives restarts: kept in a file (an epoch), so relaunching does not hammer the API again.
    static let cacheDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/claude-usage-bar")
    static let blockFile = cacheDir.appendingPathComponent("ratelimit_until")
    var pausedUntil: Date = {
        let s = try? String(contentsOf: App.blockFile, encoding: .utf8)
        return s.flatMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }.map { Date(timeIntervalSince1970: $0) } ?? .distantPast
    }() {
        didSet { try? "\(pausedUntil.timeIntervalSince1970)".write(to: Self.blockFile, atomically: true, encoding: .utf8) }
    }
    var terminalExpiry: Date?      // token expiry at the time a renew failed: no more renews until it changes (a re-login)
    var lastManual = Date.distantPast
    var timer: Timer?
    var blinkTimer: Timer?
    var colonOn = true
    /// The colons after "5h" and "7d" blink like a clock only while the last API answer is at most this old.
    let freshLimit: TimeInterval = 35   // 30 s polling plus the request
    var isFresh: Bool { errorText == nil && Date().timeIntervalSince(lastAPIOK) <= freshLimit }
    let bars = BarsView()
    let barsItem = NSMenuItem()
    let status = NSMenuItem(title: "", action: nil, keyEquivalent: "")  // error / loading line
    let loginNote = NSMenuItem(title: "", action: nil, keyEquivalent: "")  // "Sign-in ends by Dec 29" when it is close

    func applicationDidFinishLaunching(_ n: Notification) {
        let menu = NSMenu()
        barsItem.view = bars
        menu.addItem(barsItem)
        menu.addItem(status)
        menu.addItem(loginNote)
        menu.addItem(.separator())
        let r = NSMenuItem(title: "Refresh now", action: #selector(refreshNow), keyEquivalent: "r")
        r.target = self
        menu.addItem(r)
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        menu.delegate = self
        item.menu = menu
        if let c = Self.loadCache() { usage = c; errorText = "cached" }  // shown dimmed until the first fetch succeeds
        redraw()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer!, forMode: .common)
        blinkTimer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.blink() }
        RunLoop.main.add(blinkTimer!, forMode: .common)   // keeps blinking while the menu is open
        // After sleep the token may have expired and the 4-hour LaunchAgent did not run: check right after waking.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { self?.nextAPI = .distantPast; self?.refresh() }  // wait for the network
        }
    }

    var renewing = false
    var lastRenew = Date.distantPast

    /// The access token expired and only Claude Code can refresh it: run the installed keep-alive script, which
    /// asks Claude Code to renew it (`claude auth status` first, a minimal Haiku message only if that is not enough).
    /// The child gets a bare environment (HOME and PATH only), so nothing from the widget's environment leaks.
    func renewLogin() {
        let script = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/claude-usage-bar/keepalive.sh").path
        guard !renewing, FileManager.default.fileExists(atPath: script) else { return }
        renewing = true; lastRenew = Date()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = [script, "--force"]
        // USER is needed too: Claude Code finds its Keychain item by the account name.
        p.environment = ["HOME": NSHomeDirectory(), "USER": NSUserName(), "LOGNAME": NSUserName(), "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.renewing = false; self?.nextAPI = .distantPast; self?.refresh() }
        }
        do { try p.run() } catch { renewing = false }
    }

    /// "Refresh now": skips the regular API interval and the renew cooldown, but not a 429 block or a failed sign-in,
    /// and at most once per 30 s.
    @objc func refreshNow() {
        guard Date().timeIntervalSince(lastManual) >= 30 else { return }
        lastManual = Date()
        nextAPI = .distantPast; lastRenew = .distantPast
        refresh()
    }

    static func clock(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "HH:mm"
        return f.string(from: d)
    }

    /// The sign-in has a fixed end date that renewing the token does not move (`claude auth status` reports it;
    /// keepalive.sh stores it). Shown only in the last 7 days.
    static func loginNoteText() -> String? {
        guard let raw = try? String(contentsOf: cacheDir.appendingPathComponent("login_expires"), encoding: .utf8),
              let end = parseDate(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              end.timeIntervalSinceNow < 7 * 86400 else { return nil }
        if end <= Date() { return "⚠︎ Sign-in ended: run claude auth login" }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "MMM d"
        return "⚠︎ Sign-in ends by \(f.string(from: end)): run claude auth login before then"
    }

    var apiUsage: Usage?
    var lastAPIOK = Date.distantPast   // last successful API answer
    var apiProblem: String?            // why the last attempt failed
    /// The status line file alone can be hours old (an idle session keeps rewriting its last values with a fresh
    /// time stamp), so only an API answer counts as current: none for over a minute (or none yet) dims the widget.
    /// 65 s = "over a minute", with a little room for the request; two missed 30 s polls reach it.
    var apiOld: Bool { Date().timeIntervalSince(lastAPIOK) > 65 }
    var nextAPI = Date.distantPast
    let apiInterval: TimeInterval = 28   // every 30 s on the 5 s tick. The API is the accurate source (the status line value lags); a 429 block (kept on disk) protects it
    var lastAPICall = Date.distantPast

    /// Opening the menu: fetch fresh numbers now (at most once per 15 s) instead of showing up to a minute old ones.
    func menuWillOpen(_ menu: NSMenu) {
        if Date().timeIntervalSince(lastAPICall) >= 15 { nextAPI = .distantPast }
        refresh()
    }

    /// The newer of two readings of one window: a later reset time is a newer window; within the same window usage only grows.
    static func pick(_ a: (Double?, Date?), _ b: (Double?, Date?)) -> (Double?, Date?) {
        guard let ap = a.0 else { return b }
        guard let bp = b.0 else { return a }
        if let ad = a.1, let bd = b.1, abs(ad.timeIntervalSince(bd)) > 60 { return ad > bd ? a : b }
        return (max(ap, bp), a.1 ?? b.1)
    }

    static func merge(_ a: Usage?, _ b: Usage?) -> Usage? {
        guard let a else { return b }
        guard let b else { return a }
        let f = pick((a.fiveHour, a.fiveHourResetsAt), (b.fiveHour, b.fiveHourResetsAt))
        let w = pick((a.sevenDay, a.sevenDayResetsAt), (b.sevenDay, b.sevenDayResetsAt))
        return Usage(fiveHour: f.0 ?? a.fiveHour, fiveHourResetsAt: f.1, sevenDay: w.0, sevenDayResetsAt: w.1)
    }

    @objc func refresh() {
        // Status line file (no network) shows immediately; the API reading, at most once a minute, corrects it.
        let fileU = Self.readStatusline()
        if fileU != nil { errorText = nil }
        if let u = Self.merge(fileU, apiUsage) { usage = u; Self.saveCache(u) }
        redraw()
        guard !inFlight, Date() >= pausedUntil, Date() >= nextAPI else { return }
        inFlight = true
        lastAPICall = Date()
        Task { @MainActor in
            defer { inFlight = false; redraw() }
            do {
                apiUsage = try await fetcher.fetch()
                lastAPIOK = Date(); apiProblem = nil
                nextAPI = Date().addingTimeInterval(apiInterval)
                errorText = nil
                if let u = Self.merge(Self.readStatusline(), apiUsage) { usage = u; Self.saveCache(u) }
            } catch FetchError.noToken {
                nextAPI = Date().addingTimeInterval(apiInterval)
                apiProblem = "Not logged in to Claude Code (Keychain)"
                if Self.readStatusline() == nil { errorText = "Not logged in to Claude Code (Keychain)" }
            } catch FetchError.http(let code, let retry) {
                nextAPI = Date().addingTimeInterval(apiInterval)
                var message = "HTTP \(code)"
                if code == 401 {
                    // Expired login: ask Claude Code to renew it (5-minute cooldown). If it is still 401 right after a renew,
                    // the sign-in itself has ended: stop renewing until the Keychain token changes (a re-login).
                    let expiry = fetcher.tokenExpiry
                    if let t = terminalExpiry, t == expiry {
                        message = "Sign-in ended: run claude auth login"
                    } else if !renewing && Date().timeIntervalSince(lastRenew) < 300 {
                        terminalExpiry = expiry
                        message = "Sign-in ended: run claude auth login"
                    } else {
                        terminalExpiry = nil
                        renewLogin()
                        message = "Login expired, renewing…"
                    }
                }
                if code == 429 {
                    // Honour Retry-After, else 5 minutes; the block survives a restart.
                    pausedUntil = Date().addingTimeInterval(max(retry ?? 300, 60))
                    message = "Rate limited until \(Self.clock(pausedUntil))"
                }
                apiProblem = message
                if Self.readStatusline() == nil { errorText = message }
            } catch {
                nextAPI = Date().addingTimeInterval(apiInterval)
                apiProblem = "Network error"
                if Self.readStatusline() == nil { errorText = "Network error" }
            }
        }
    }

    func blink() {
        let on = isFresh ? !colonOn : true    // stale: steady colons
        if on != colonOn { colonOn = on; drawIcon() }
    }

    /// Menu bar image only (also redrawn by the blink).
    func drawIcon() {
        let stale = errorText != nil || apiOld
        let c1 = Self.column("5h", usage?.fiveHour, usage?.fiveHourResetsAt, stale: stale, colon: colonOn)
        let c2 = Self.column("7d", usage?.sevenDay, usage?.sevenDayResetsAt, stale: stale, colon: colonOn)
        let img = Self.render([c1, c2], stale: stale)
        item.length = img.size.width
        item.button?.image = img
    }

    func redraw() {
        let stale = errorText != nil || apiOld
        drawIcon()

        bars.usage = usage
        bars.stale = stale
        bars.needsDisplay = true
        if let e = errorText { status.title = usage != nil ? "⚠︎ \(e) (showing last value)" : e }
        else if usage == nil { status.title = "Loading…" }
        else if apiOld { status.title = "⚠︎ \(apiProblem ?? "Waiting for the API"), last update \(lastAPIOK == .distantPast ? "never" : Self.clock(lastAPIOK))" }
        else if lastAPIOK != .distantPast { status.title = "Updated \(Self.clock(lastAPIOK))" }
        else { status.title = "" }
        status.isHidden = status.title.isEmpty
        loginNote.title = Self.loginNoteText() ?? ""
        loginNote.isHidden = loginNote.title.isEmpty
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
    static let smallFont = NSFont.monospacedSystemFont(ofSize: 9, weight: .semibold)   // time left

    /// green below 80 %, yellow below 90 %, red from 90 %
    static func color(_ pct: Double) -> NSColor {
        pct < 80 ? .systemGreen : pct < 90 ? .systemYellow : .systemRed
    }

    /// "1h 15m" or, from 24 h up, "4d 11h"
    static func timeLeft(_ r: Date) -> String {
        let m = Int(max(r.timeIntervalSinceNow, 0) / 60)
        return m >= 1440 ? String(format: "%dd %02dh", m / 1440, m % 1440 / 60)
                         : String(format: "%dh %02dm", m / 60, m % 60)
    }

    /// One column: top "5h: 21%" (big, percentage colored), bottom "(1h08m)" (small)
    static func column(_ name: String, _ pct: Double?, _ reset: Date?, stale: Bool, colon: Bool) -> (NSAttributedString, NSAttributedString) {
        let alpha: CGFloat = stale ? 0.5 : 1
        let label = NSColor.labelColor.withAlphaComponent(alpha)
        let top = NSMutableAttributedString(string: "\(name):", attributes: [.font: nameFont, .foregroundColor: label])
        // Hidden by colour, not removed, so the width never changes while blinking.
        if !colon { top.addAttribute(.foregroundColor, value: NSColor.clear, range: NSRange(location: name.utf16.count, length: 1)) }
        if let pct {
            top.append(NSAttributedString(string: "\(Int(pct.rounded()))%",
                attributes: [.font: bigFont, .foregroundColor: color(pct).withAlphaComponent(alpha)]))
        } else {
            top.append(NSAttributedString(string: "–%", attributes: [.font: bigFont, .foregroundColor: label]))
        }
        let t = reset.map { timeLeft($0) } ?? "–"
        let bottom = NSAttributedString(string: t, attributes: [.font: smallFont, .foregroundColor: label])
        return (top, bottom)
    }

    static func render(_ cols: [(NSAttributedString, NSAttributedString)], stale: Bool) -> NSImage {
        let gap: CGFloat = 8   // plain space between the 5h and 7d columns, no separator
        let widths = cols.map { ceil(max($0.0.size().width, $0.1.size().width)) }
        let total = widths.reduce(0, +) + CGFloat(cols.count - 1) * gap + 4
        let img = NSImage(size: NSSize(width: total, height: 22), flipped: false) { _ in
            var x: CGFloat = 2
            for (n, c) in cols.enumerated() {
                c.0.draw(at: NSPoint(x: x, y: 10))
                c.1.draw(at: NSPoint(x: x + widths[n] - c.1.size().width, y: 0.5))  // time left: right-aligned in its column
                x += widths[n] + gap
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
