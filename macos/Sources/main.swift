import AppKit
import ServiceManagement

// MARK: - Model and formatting

struct Limit {
    var percent: Double
    var resetsAt: Date?
}

struct Usage {
    var session: Limit?   // five_hour
    var week: Limit?      // seven_day
}

enum Fmt {
    /// Session: "2h" from one hour up, "59m" below.
    static func session(_ s: TimeInterval) -> String {
        if s >= 3600 { return "\(Int(s / 3600))h" }
        return minutes(s)
    }

    /// Week: "3d" from one day up, "5h" from one hour up, "59m" below.
    static func week(_ s: TimeInterval) -> String {
        if s >= 86400 { return "\(Int(s / 86400))d" }
        if s >= 3600 { return "\(Int(s / 3600))h" }
        return minutes(s)
    }

    private static func minutes(_ s: TimeInterval) -> String {
        "\(min(59, max(0, Int(ceil(s / 60)))))m"
    }

    /// The number part of a line: "27", "0" once the window has reset, "–" without data.
    static func pctText(_ limit: Limit?, now: Date) -> String {
        guard let limit else { return "–" }
        if let reset = limit.resetsAt, reset <= now { return "0" }
        return "\(Int(limit.percent.rounded()))"
    }

    /// `width` right-aligns the number so the time column lines up between the two lines.
    static func line(_ tag: String, _ limit: Limit?, now: Date, width: Int = 0, remaining: (TimeInterval) -> String) -> String {
        let num = pctText(limit, now: now)
        let pct = String(repeating: " ", count: max(0, width - num.count)) + num + " %"
        guard let limit, let reset = limit.resetsAt else { return "\(tag): \(pct) –" }
        if reset <= now { return "\(tag): \(pct) –" } // window has reset; shown until fresh data arrives
        return "\(tag): \(pct) \(remaining(reset.timeIntervalSince(now)))"
    }

    /// Both lines, with the numbers padded to the same width.
    static func pair(_ usage: Usage, now: Date) -> (session: String, week: String) {
        let w = max(pctText(usage.session, now: now).count, pctText(usage.week, now: now).count)
        return (line("S", usage.session, now: now, width: w, remaining: session),
                line("W", usage.week, now: now, width: w, remaining: week))
    }

    static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}

// MARK: - Fetching (same endpoint Claude Code's /usage uses)

enum FetchError: Error, CustomStringConvertible {
    case noToken, http(Int), rateLimited(retryAfter: TimeInterval?), badResponse(String), network(String)
    var description: String {
        switch self {
        case .noToken: return "no Claude Code login in Keychain"
        case .http(let c): return "HTTP \(c)"
        case .rateLimited: return "HTTP 429"
        case .badResponse(let m): return "unexpected response: \(m)"
        case .network(let m): return "network: \(m)"
        }
    }
}

enum Source {
    /// Read the Claude Code OAuth token on demand. Never stored or logged.
    static func token() -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = json["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String else { return nil }
        return token
    }

    static func parse(_ data: Data) -> Result<Usage, FetchError> {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failure(.badResponse("not JSON"))
        }
        func limit(_ key: String) -> Limit? {
            guard let o = root[key] as? [String: Any], let u = (o["utilization"] as? NSNumber)?.doubleValue else { return nil }
            return Limit(percent: u, resetsAt: (o["resets_at"] as? String).flatMap(Fmt.parseDate))
        }
        let usage = Usage(session: limit("five_hour"), week: limit("seven_day"))
        if usage.session == nil && usage.week == nil {
            return .failure(.badResponse("keys: \(root.keys.sorted().joined(separator: ","))"))
        }
        return .success(usage)
    }

    static func fetch(_ done: @escaping (Result<Usage, FetchError>) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            guard let token = token() else { return done(.failure(.noToken)) }
            var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!, timeoutInterval: 15)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
            req.setValue("usage-widget/1.0", forHTTPHeaderField: "User-Agent")
            URLSession.shared.dataTask(with: req) { data, resp, err in
                if let err { return done(.failure(.network(err.localizedDescription))) }
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 429 {
                    let ra = ((resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After")).flatMap(Double.init)
                    return done(.failure(.rateLimited(retryAfter: ra)))
                }
                guard code == 200, let data else { return done(.failure(.http(code))) }
                done(parse(data))
            }.resume()
        }
    }
}

// MARK: - Local source: rate_limits that Claude Code hands to the status-line hook (no network)

enum Local {
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/usage-widget/rate_limits.json")

    static func parse(_ data: Data) -> (usage: Usage, at: Date)? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let t = (root["t"] as? NSNumber)?.doubleValue,
              let rl = root["rate_limits"] as? [String: Any] else { return nil }
        // Claude Code drops a window once it has reset, so a missing window means 0 %.
        func limit(_ key: String) -> Limit {
            guard let o = rl[key] as? [String: Any], let p = (o["used_percentage"] as? NSNumber)?.doubleValue else {
                return Limit(percent: 0, resetsAt: nil)
            }
            return Limit(percent: p, resetsAt: (o["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) })
        }
        return (Usage(session: limit("five_hour"), week: limit("seven_day")), Date(timeIntervalSince1970: t))
    }

    static func read() -> (usage: Usage, at: Date)? {
        (try? Data(contentsOf: url)).flatMap(parse)
    }
}

// MARK: - Log (errors only, never the token): ~/Library/Logs/UsageWidget.log

enum Log {
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/UsageWidget.log")

    static func write(_ msg: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(msg)\n"
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 100_000 {
            try? FileManager.default.removeItem(at: url)
        }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }
}

// MARK: - Last good values, so a restart or a rate limit never leaves the widget empty

enum Cache {
    static let key = "lastUsage"

    static func save(_ u: Usage) {
        func enc(_ l: Limit?) -> [String: Double]? {
            guard let l else { return nil }
            var d = ["p": l.percent]
            if let r = l.resetsAt { d["r"] = r.timeIntervalSince1970 }
            return d
        }
        var out: [String: Any] = [:]
        if let s = enc(u.session) { out["s"] = s }
        if let w = enc(u.week) { out["w"] = w }
        UserDefaults.standard.set(out, forKey: key)
    }

    static func load() -> Usage? {
        guard let d = UserDefaults.standard.dictionary(forKey: key) else { return nil }
        func dec(_ k: String) -> Limit? {
            guard let o = d[k] as? [String: Double], let p = o["p"] else { return nil }
            return Limit(percent: p, resetsAt: o["r"].map { Date(timeIntervalSince1970: $0) })
        }
        let u = Usage(session: dec("s"), week: dec("w"))
        return u.session == nil && u.week == nil ? nil : u
    }
}

// MARK: - Command line modes

let args = CommandLine.arguments

if args.contains("--selftest") {
    var failed = 0
    func check(_ name: String, _ got: String, _ want: String) {
        if got != want { failed += 1; print("FAIL \(name): got '\(got)' want '\(want)'") }
    }
    let h = 3600.0, d = 86400.0
    check("s 2h", Fmt.session(2 * h + 600), "2h")
    check("s 1h", Fmt.session(h), "1h")
    check("s 59m", Fmt.session(59 * 60), "59m")
    check("s 59m59s", Fmt.session(h - 1), "59m")
    check("s 1m", Fmt.session(20), "1m")
    check("s 0", Fmt.session(0), "0m")
    check("s past", Fmt.session(-50), "0m")
    check("w 3d", Fmt.week(3 * d + 5 * h), "3d")
    check("w 1d", Fmt.week(d), "1d")
    check("w 23h", Fmt.week(d - 1), "23h")
    check("w 1h", Fmt.week(h), "1h")
    check("w 59m", Fmt.week(h - 1), "59m")
    let now = Date()
    check("line", Fmt.line("S", Limit(percent: 12.6, resetsAt: now.addingTimeInterval(2 * h + 30)), now: now, remaining: Fmt.session), "S: 13 % 2h")
    check("line reset passed", Fmt.line("S", Limit(percent: 40, resetsAt: now.addingTimeInterval(-5)), now: now, remaining: Fmt.session), "S: 0 % –")
    let localSample = #"{"t": 1796372710.39, "rate_limits": {"five_hour": {"used_percentage": 27, "resets_at": 1796382600}, "seven_day": {"used_percentage": 5, "resets_at": 1796932800}}}"#
    if let l = Local.parse(Data(localSample.utf8)) {
        check("local s", "\(l.usage.session?.percent ?? -1)", "27.0")
        check("local w", "\(l.usage.week?.percent ?? -1)", "5.0")
    } else { failed += 1; print("FAIL local parse") }
    let localNoSession = #"{"t": 1, "rate_limits": {"seven_day": {"used_percentage": 5, "resets_at": 1796932800}}}"#
    check("local missing window = 0 %", "\(Local.parse(Data(localNoSession.utf8))?.usage.session?.percent ?? -1)", "0.0")
    let aligned = Fmt.pair(Usage(session: Limit(percent: 27, resetsAt: now.addingTimeInterval(2 * h + 30)),
                                 week: Limit(percent: 5, resetsAt: now.addingTimeInterval(6 * d + 30))), now: now)
    check("align s", aligned.session, "S: 27 % 2h")
    check("align w", aligned.week, "W:  5 % 6d")
    let alignedNil = Fmt.pair(Usage(session: nil, week: Limit(percent: 100, resetsAt: nil)), now: now)
    check("align nil s", alignedNil.session, "S:   – % –")
    check("align nil w", alignedNil.week, "W: 100 % –")
    check("line nil", Fmt.line("W", nil, now: now, remaining: Fmt.week), "W: – % –")
    check("date frac", String(Fmt.parseDate("2025-11-04T04:59:59.943648+00:00") != nil), "true")
    check("date plain", String(Fmt.parseDate("2025-11-04T04:59:59Z") != nil), "true")
    let sample = #"{"five_hour":{"utilization":6.0,"resets_at":"2025-11-04T04:59:59.943648+00:00"},"seven_day":{"utilization":35.0,"resets_at":null},"other":null}"#
    if case .success(let u) = Source.parse(Data(sample.utf8)) {
        check("parse s", "\(u.session?.percent ?? -1)", "6.0")
        check("parse w nil reset", String(u.week?.resetsAt == nil), "true")
    } else { failed += 1; print("FAIL parse") }
    print(failed == 0 ? "selftest ok" : "selftest FAILED (\(failed))")
    exit(failed == 0 ? 0 : 1)
}

if args.contains("--probe") {
    // One live fetch, prints the two lines. Triggers the Keychain prompt on first run.
    let sem = DispatchSemaphore(value: 0)
    Source.fetch { result in
        switch result {
        case .success(let u):
            let now = Date()
            print(Fmt.line("S", u.session, now: now, remaining: Fmt.session))
            print(Fmt.line("W", u.week, now: now, remaining: Fmt.week))
        case .failure(let e): print("error: \(e)")
        }
        sem.signal()
    }
    sem.wait()
    exit(0)
}

if let i = args.firstIndex(of: "--login") {
    // --login on | off | status: manage "launch at login" for this app bundle.
    let mode = i + 1 < args.count ? args[i + 1] : "status"
    let svc = SMAppService.mainApp
    do {
        if mode == "on" { try svc.register() } else if mode == "off" { try svc.unregister() }
    } catch { print("error: \(error)"); exit(1) }
    print("launch at login: \(svc.status == .enabled ? "on" : "off") (status \(svc.status.rawValue))")
    exit(0)
}

// MARK: - Window

final class Panel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Labels never take clicks, so every click lands here: drag moves the window, right-click opens the menu.
final class Label: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class Host: NSView {
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    override var mouseDownCanMoveWindow: Bool { true }
}

final class Controller: NSObject, NSWindowDelegate {
    let demo = args.contains("--demo")
    let panel: Panel
    let stack = NSStackView()
    let sessionLabel = Controller.makeLabel()
    let weekLabel = Controller.makeLabel()
    var usage = Usage()
    var stale = false
    var failures = 0
    var banUntil = Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: "banUntil")) // survives restarts
    var lastAttempt = Date.distantPast
    var dataAt = Date.distantPast // when the numbers on screen were measured
    var nextFetch = Date.distantPast
    let originKey = "windowOrigin"
    static let pollInterval: TimeInterval = 300 // the endpoint rate-limits hard: 30 s polling earned a 1 h ban
    var activity: NSObjectProtocol?

    static func makeLabel() -> Label {
        let l = Label(labelWithString: "")
        l.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        l.textColor = .labelColor
        let s = NSShadow()
        s.shadowColor = NSColor.black.withAlphaComponent(0.35)
        s.shadowBlurRadius = 2
        s.shadowOffset = .zero
        l.shadow = s
        return l
    }

    override init() {
        panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 100, height: 40),
                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()

        panel.isFloatingPanel = true
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.delegate = self

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 1
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 11, bottom: 6, right: 11)
        stack.addArrangedSubview(sessionLabel)
        stack.addArrangedSubview(weekLabel)

        let host = Host()
        stack.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            stack.topAnchor.constraint(equalTo: host.topAnchor),
            stack.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])

        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .clear
            glass.cornerRadius = 11
            glass.contentView = host
            panel.contentView = glass
        } else {
            let fx = NSVisualEffectView()
            fx.material = .hudWindow
            fx.blendingMode = .behindWindow
            fx.state = .active
            fx.wantsLayer = true
            fx.layer?.cornerRadius = 11
            fx.layer?.masksToBounds = true
            host.translatesAutoresizingMaskIntoConstraints = false
            fx.addSubview(host)
            NSLayoutConstraint.activate([
                host.leadingAnchor.constraint(equalTo: fx.leadingAnchor),
                host.trailingAnchor.constraint(equalTo: fx.trailingAnchor),
                host.topAnchor.constraint(equalTo: fx.topAnchor),
                host.bottomAnchor.constraint(equalTo: fx.bottomAnchor),
            ])
            panel.contentView = fx
        }
        panel.contentView?.menu = buildMenu()
    }

    func buildMenu() -> NSMenu {
        let m = NSMenu()
        let refresh = NSMenuItem(title: "Refresh now", action: #selector(refreshNow), keyEquivalent: "")
        refresh.target = self
        let login = NSMenuItem(title: "Launch at login", action: #selector(toggleLogin(_:)), keyEquivalent: "")
        login.target = self
        let quit = NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        m.addItem(refresh); m.addItem(login); m.addItem(.separator()); m.addItem(quit)
        m.delegate = self
        return m
    }

    func start() {
        nextFetch = max(Date(), banUntil)
        if let cached = Cache.load() { usage = cached; stale = true } // shown dimmed until the first fetch succeeds
        // Opt out of App Nap so the timers keep firing while the widget sits unattended.
        Log.write("started")
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Keep usage numbers fresh")
        render()
        if let o = UserDefaults.standard.string(forKey: originKey) {
            let p = NSPointFromString(o)
            if NSScreen.screens.contains(where: { $0.visibleFrame.contains(NSPoint(x: p.x + 5, y: p.y + 5)) }) {
                panel.setFrameOrigin(p)
            } else { placeDefault() }
        } else { placeDefault() }
        panel.orderFrontRegardless()

        Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.tick() }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, Date() >= self.banUntil else { return }
            self.nextFetch = Date().addingTimeInterval(5)
        }
        tick()
    }

    func placeDefault() {
        // Primary display (the one with the menu bar), top-right. Fixed width guess: the text width varies.
        let f = NSScreen.screens[0].visibleFrame
        panel.setFrameOrigin(NSPoint(x: f.maxX - 110 - 16, y: f.maxY - panel.frame.height - 16))
    }

    func tick() {
        if demo {
            let now = Date()
            usage = Usage(session: Limit(percent: 13, resetsAt: now.addingTimeInterval(2 * 3600 + 1800)),
                          week: Limit(percent: 20, resetsAt: now.addingTimeInterval(3 * 86400 + 7200)))
        } else if let local = Local.read(), local.at > dataAt {
            usage = local.usage; dataAt = local.at; stale = false
            Cache.save(local.usage)
        } else if Date() >= nextFetch, Date().timeIntervalSince(dataAt) >= Controller.pollInterval {
            // Only ask the endpoint when the local data is older than one poll interval.
            nextFetch = Date().addingTimeInterval(20) // guard against double fetch while in flight
            lastAttempt = Date()
            Source.fetch { [weak self] result in
                DispatchQueue.main.async { self?.handle(result) }
            }
        }
        render()
    }

    func handle(_ result: Result<Usage, FetchError>) {
        switch result {
        case .success(let u):
            if failures > 0 { Log.write("fetch ok again after \(failures) failure(s)") }
            usage = u; stale = false; failures = 0; dataAt = Date()
            Cache.save(u)
            nextFetch = Date().addingTimeInterval(Controller.pollInterval)
        case .failure(let e):
            stale = true; failures += 1
            // Keep the last values, dimmed. Back off, longer after rate limiting.
            var wait = min(120.0, 30.0 * Double(failures)) // errors other than 429: retry quickly, requests are cheap
            if case .rateLimited(let ra) = e {
                wait = max(wait, 300, ra ?? 0)
                banUntil = Date().addingTimeInterval(wait)
                UserDefaults.standard.set(banUntil.timeIntervalSince1970, forKey: "banUntil")
            }
            nextFetch = Date().addingTimeInterval(wait)
            Log.write("fetch failed (#\(failures)): \(e); next try in \(Int(wait)) s")
        }
        render()
    }

    func render() {
        let now = Date()
        let text = Fmt.pair(usage, now: now)
        sessionLabel.stringValue = text.session
        weekLabel.stringValue = text.week
        let alpha: CGFloat = stale ? 0.45 : 1
        sessionLabel.alphaValue = alpha
        weekLabel.alphaValue = alpha
        stack.layoutSubtreeIfNeeded()
        let size = stack.fittingSize
        guard size != panel.frame.size else { return }
        // Keep the top-left corner fixed when the text width changes.
        var f = panel.frame
        f.origin.y += f.height - size.height
        f.size = size
        panel.setFrame(f, display: true)
    }

    func windowDidMove(_ notification: Notification) {
        UserDefaults.standard.set(NSStringFromPoint(panel.frame.origin), forKey: originKey)
    }

    @objc func refreshNow() {
        // Manual refresh is allowed at most once a minute and never during a rate-limit wait.
        guard Date() >= banUntil, Date().timeIntervalSince(lastAttempt) > 60 else { return }
        nextFetch = .distantPast
        tick()
    }

    @objc func toggleLogin(_ item: NSMenuItem) {
        let svc = SMAppService.mainApp
        do {
            if svc.status == .enabled { try svc.unregister() } else { try svc.register() }
        } catch {
            FileHandle.standardError.write(Data("launch at login failed: \(error)\n".utf8))
        }
    }
}

extension Controller: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.items.first { $0.action == #selector(toggleLogin(_:)) }?.state =
            SMAppService.mainApp.status == .enabled ? .on : .off
    }
}

// MARK: - Run

let app = NSApplication.shared
app.setActivationPolicy(.accessory) // no Dock icon, no menu bar
let controller = Controller()
controller.start()
app.run()
