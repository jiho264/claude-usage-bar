import Cocoa

// Claude usage menu bar widget.
// Polls the usage API every 30 s with the token of the account logged in to Claude Code (Keychain) and
// shows it in the menu bar as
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
    var lastManual = Date.distantPast
    var timer: Timer?
    var blinkTimer: Timer?
    var colonOn = true
    /// The colons after "5h" and "7d" blink like a clock only while the last API answer is at most this old.
    let freshLimit: TimeInterval = 35   // 30 s polling plus the request
    var isFresh: Bool { apiProblem == nil && Date().timeIntervalSince(lastAPIOK) <= freshLimit }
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
        usage = Self.loadCache()   // shown dimmed until the first fetch succeeds
        redraw()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer!, forMode: .common)
        blinkTimer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.blink() }
        RunLoop.main.add(blinkTimer!, forMode: .common)   // keeps blinking while the menu is open
        // After sleep the token may have expired and the hourly LaunchAgent did not run: check right after waking.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { self?.nextAPI = .distantPast; self?.refresh() }  // wait for the network
        }
    }

    var renewing = false
    var lastRenew = Date.distantPast
    var renewTries = 0   // renews since the last good answer: each one doubles the wait, up to an hour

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

    /// "Refresh now": skips the regular API interval and the renew cooldown, but not a 429 block,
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

    var lastAPIOK = Date.distantPast   // last successful API answer
    var apiProblem: String?            // why the last attempt failed
    /// No API answer for over a minute (or none yet) dims the widget.
    /// 65 s = "over a minute", with a little room for the request; two missed 30 s polls reach it.
    var apiOld: Bool { Date().timeIntervalSince(lastAPIOK) > 65 }
    var nextAPI = Date.distantPast
    let apiInterval: TimeInterval = 28   // every 30 s on the 5 s tick. A 429 block (kept on disk) protects the API
    var lastAPICall = Date.distantPast

    /// Opening the menu: fetch fresh numbers now (at most once per 15 s) instead of showing up to a minute old ones.
    func menuWillOpen(_ menu: NSMenu) {
        if Date().timeIntervalSince(lastAPICall) >= 15 { nextAPI = .distantPast }
        refresh()
    }

    /// Runs on every 5 s tick: redraws (time left moves on) and calls the API when it is due.
    @objc func refresh() {
        redraw()
        guard !inFlight, Date() >= pausedUntil, Date() >= nextAPI else { return }
        inFlight = true
        lastAPICall = Date()
        Task { @MainActor in
            defer { inFlight = false; nextAPI = max(nextAPI, lastAPICall.addingTimeInterval(apiInterval)); redraw() }
            do {
                let u = try await fetcher.fetch()
                usage = u; Self.saveCache(u)
                lastAPIOK = Date(); apiProblem = nil; renewTries = 0
            } catch FetchError.noToken {
                apiProblem = "Not logged in to Claude Code (Keychain)"
            } catch FetchError.http(401, _) {
                // Expired login: ask Claude Code to renew it, waiting 5, 10, 20, 40, then 60 minutes between tries.
                let wait = min(300 * pow(2, Double(max(renewTries - 1, 0))), 3600)
                if !renewing && Date().timeIntervalSince(lastRenew) >= wait { renewTries += 1; renewLogin() }
                apiProblem = renewing ? "Login expired, renewing…" : "Login expired: if this stays, run claude auth login"
            } catch FetchError.http(429, let retry) {
                // Honour Retry-After, else 5 minutes; the block survives a restart.
                pausedUntil = Date().addingTimeInterval(max(retry ?? 300, 60))
                apiProblem = "Rate limited until \(Self.clock(pausedUntil))"
            } catch FetchError.http(let code, _) {
                apiProblem = "HTTP \(code)"
            } catch {
                apiProblem = "Network error"
            }
        }
    }

    func blink() {
        let on = isFresh ? !colonOn : true    // stale: steady colons
        if on != colonOn { colonOn = on; drawIcon() }
    }

    /// Menu bar image only (also redrawn by the blink).
    func drawIcon() {
        let stale = apiOld
        let c1 = Self.column("5h", usage?.fiveHour, usage?.fiveHourResetsAt, stale: stale, colon: colonOn)
        let c2 = Self.column("7d", usage?.sevenDay, usage?.sevenDayResetsAt, stale: stale, colon: colonOn)
        let img = Self.render([c1, c2])
        item.length = img.size.width
        item.button?.image = img
    }

    func redraw() {
        drawIcon()
        bars.usage = usage
        bars.stale = apiOld
        bars.needsDisplay = true
        let last = lastAPIOK == .distantPast ? "never" : Self.clock(lastAPIOK)
        if apiProblem != nil || (apiOld && usage != nil) { status.title = "⚠︎ \(apiProblem ?? "Waiting for the API"), last update \(last)" }
        else if lastAPIOK == .distantPast { status.title = "Loading…" }
        else { status.title = "Updated \(last)" }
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

    static func render(_ cols: [(NSAttributedString, NSAttributedString)]) -> NSImage {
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
