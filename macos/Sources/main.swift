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
}

// MARK: - Probe: ask Claude Code itself (official client, no token handling, no usage endpoint)

enum FetchError: Error, CustomStringConvertible {
    case noClaude, failed(String), badResponse(String)
    var description: String {
        switch self {
        case .noClaude: return "Claude Code not found"
        case .failed(let m): return m
        case .badResponse(let m): return "unexpected response: \(m)"
        }
    }
}

/// A one-token headless Claude Code call (about 1,700 input tokens, a fraction of a cent) reports the current
/// five-hour and seven-day utilization in its `rate_limit_event`. Claude Code handles its own login and refreshes it.
enum Probe {
    static let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/usage-widget/probe")

    /// Apps started from Finder have no shell PATH, so look in the usual places, including the copies that the
    /// Claude desktop app and the VS Code extension bundle.
    static func findClaude() -> URL? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var candidates = [home.appendingPathComponent(".local/bin/claude"), home.appendingPathComponent(".claude/local/claude"),
                          URL(fileURLWithPath: "/opt/homebrew/bin/claude"), URL(fileURLWithPath: "/usr/local/bin/claude")]
        for entry in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
            candidates.append(URL(fileURLWithPath: String(entry)).appendingPathComponent("claude"))
        }
        if let hit = candidates.first(where: { fm.isExecutableFile(atPath: $0.path) }) { return hit }

        func bundled(in root: URL, newestFirst: Bool) -> URL? {
            guard let versions = try? fm.contentsOfDirectory(atPath: root.path) else { return nil }
            let ordered = versions.sorted { $0.compare($1, options: .numeric) == (newestFirst ? .orderedDescending : .orderedAscending) }
            for v in ordered {
                let base = root.appendingPathComponent(v)
                guard let walker = fm.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey]) else { continue }
                for case let f as URL in walker where f.lastPathComponent == "claude" && fm.isExecutableFile(atPath: f.path) {
                    if (try? f.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { return f }
                }
            }
            return nil
        }
        if let hit = bundled(in: home.appendingPathComponent("Library/Application Support/Claude/claude-code"), newestFirst: true) { return hit }
        let ext = home.appendingPathComponent(".vscode/extensions")
        if let names = try? fm.contentsOfDirectory(atPath: ext.path) {
            for n in names.sorted(by: { $0.compare($1, options: .numeric) == .orderedDescending }) where n.hasPrefix("anthropic.claude-code") {
                if let walker = fm.enumerator(at: ext.appendingPathComponent(n), includingPropertiesForKeys: nil) {
                    for case let f as URL in walker where f.lastPathComponent == "claude" && fm.isExecutableFile(atPath: f.path) { return f }
                }
            }
        }
        return nil
    }

    static let arguments = ["-p", ".", "--model", "haiku", "--output-format", "stream-json", "--verbose",
                            "--no-session-persistence", "--tools", "", "--system-prompt", "Reply with one character.",
                            "--disable-slash-commands", "--strict-mcp-config", "--setting-sources", "project,local"]

    static func parse(_ data: Data) -> Result<Usage, FetchError> {
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  o["type"] as? String == "rate_limit_event",
                  let info = o["rate_limit_info"] as? [String: Any],
                  let windows = info["unifiedWindows"] as? [String: Any] else { continue }
            func limit(_ key: String) -> Limit? {
                guard let w = windows[key] as? [String: Any], let u = (w["utilization"] as? NSNumber)?.doubleValue else { return nil }
                return Limit(percent: u * 100, resetsAt: (w["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) })
            }
            let usage = Usage(session: limit("five_hour"), week: limit("seven_day"))
            if usage.session != nil || usage.week != nil { return .success(usage) }
        }
        return .failure(.badResponse("no usage in the answer, is Claude Code signed in?"))
    }

    static func run(_ done: @escaping (Result<Usage, FetchError>) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            guard let bin = findClaude() else { return done(.failure(.noClaude)) }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let p = Process()
            p.executableURL = bin
            p.arguments = arguments
            p.currentDirectoryURL = dir
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            p.standardInput = FileHandle.nullDevice
            do { try p.run() } catch { return done(.failure(.failed("could not start Claude Code: \(error.localizedDescription)"))) }
            let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: killer)
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            killer.cancel()
            done(parse(data))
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

// MARK: - Log (errors only): ~/Library/Logs/UsageWidget.log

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

// MARK: - Last good values, so a restart never leaves the widget empty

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
    let event = [#"{"type":"system"}"#,
                 #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","unifiedWindows":{"five_hour":{"utilization":0.13,"resetsAt":1796519400,"status":"allowed"},"seven_day":{"utilization":0.36,"resetsAt":1796932800,"status":"allowed"}}}}"#,
                 #"{"type":"result"}"#].joined(separator: "\n")
    if case .success(let u) = Probe.parse(Data(event.utf8)) {
        check("probe s", String(Int(u.session?.percent.rounded() ?? -1)), "13")
        check("probe w", String(Int(u.week?.percent.rounded() ?? -1)), "36")
        check("probe reset", String(Int(u.week?.resetsAt?.timeIntervalSince1970 ?? 0)), "1796932800")
    } else { failed += 1; print("FAIL probe parse") }
    if case .success = Probe.parse(Data(#"{"type":"result","is_error":true}"#.utf8)) { failed += 1; print("FAIL probe parse accepted garbage") }
    do {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
        var p = Pacer()
        check("pacer starts with a heartbeat fetch", String(p.shouldFetch(now: at(0), dataAt: .distantPast, activity: nil)), "true")
        p.attempted(now: at(0)); p.succeeded()
        check("no activity, no fetch", String(p.shouldFetch(now: at(600), dataAt: at(0), activity: nil)), "false")
        check("activity inside interval waits", String(p.shouldFetch(now: at(200), dataAt: at(0), activity: at(150))), "false")
        check("activity after interval fetches", String(p.shouldFetch(now: at(310), dataAt: at(0), activity: at(300))), "true")
        check("fresh local data suppresses the fetch", String(p.shouldFetch(now: at(400), dataAt: at(395), activity: at(390))), "false")
        check("no heartbeat before 15 min", String(p.shouldFetch(now: at(899), dataAt: at(0), activity: nil)), "false")
        check("heartbeat after 15 min", String(p.shouldFetch(now: at(901), dataAt: at(0), activity: nil)), "true")
        p.attempted(now: at(2000))
        let wait = p.failed(now: at(2002))
        check("first failure waits a minute", String(Int(wait)), "60")
        check("failure blocks an immediate retry", String(p.shouldFetch(now: at(2030), dataAt: at(0), activity: at(2020))), "false")
        check("manual refresh limited to once a minute", String(p.canRefreshManually(now: at(2030))), "false")
        check("manual refresh allowed after a minute", String(p.canRefreshManually(now: at(2070))), "true")
        check("retry waits for the interval", String(p.shouldFetch(now: at(2100), dataAt: at(0), activity: at(2090))), "false")
        check("retry after the interval with activity", String(p.shouldFetch(now: at(2310), dataAt: at(0), activity: at(2300))), "true")
    }
    print(failed == 0 ? "selftest ok" : "selftest FAILED (\(failed))")
    exit(failed == 0 ? 0 : 1)
}

if args.contains("--probe") {
    // One live probe through Claude Code (a tiny real request), prints the two lines.
    let sem = DispatchSemaphore(value: 0)
    Probe.run { result in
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

// MARK: - Pacing: when to probe

/// Claude Code writes a transcript on every message, whichever app or editor runs it (desktop app, VS Code, terminal).
/// The newest write is the last time Claude was used, so usage only needs a fresh look after that.
enum Activity {
    static let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
    /// The probe's own working folder, in the way Claude Code names project folders. Never counts as activity.
    static let probeProject = String(Probe.dir.path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })

    static func newest() -> Date? {
        let fm = FileManager.default
        guard let projects = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return nil }
        var newest: Date?
        for project in projects where project.lastPathComponent != probeProject {
            let keys: [URLResourceKey] = [.contentModificationDateKey]
            guard let files = try? fm.contentsOfDirectory(at: project, includingPropertiesForKeys: keys) else { continue }
            for f in files where f.pathExtension == "jsonl" {
                if let d = (try? f.resourceValues(forKeys: Set(keys)))?.contentModificationDate, d > (newest ?? .distantPast) { newest = d }
            }
        }
        return newest
    }
}

/// Each probe is a small real request, so ask only after Claude was used (at most every 5 minutes), plus a slow
/// heartbeat (15 min) for usage elsewhere (phone, web). Failures back off for a minute, then two, up to ten.
struct Pacer {
    static let interval: TimeInterval = 300
    static let heartbeat: TimeInterval = 900

    var nextFetch = Date.distantPast // failure back-off and in-flight guard
    var lastAttempt = Date.distantPast
    var failures = 0

    /// `dataAt`: when the numbers on screen were measured. `activity` is only evaluated when everything else allows a probe.
    func shouldFetch(now: Date, dataAt: Date, activity: @autoclosure () -> Date?) -> Bool {
        if now < nextFetch { return false }
        let last = max(lastAttempt, dataAt)
        if now.timeIntervalSince(lastAttempt) >= Pacer.interval, let a = activity(), a > last.addingTimeInterval(10) { return true }
        return now.timeIntervalSince(last) >= Pacer.heartbeat
    }

    mutating func attempted(now: Date) {
        lastAttempt = now
        nextFetch = now.addingTimeInterval(90) // a probe takes a few seconds, up to 60 s at worst
    }

    mutating func succeeded() {
        failures = 0
        nextFetch = .distantPast
    }

    /// Returns how long to wait before the next try.
    mutating func failed(now: Date) -> TimeInterval {
        failures += 1
        let wait = min(600, 60 * Double(failures))
        nextFetch = now.addingTimeInterval(wait)
        return wait
    }

    func canRefreshManually(now: Date) -> Bool {
        now.timeIntervalSince(lastAttempt) > 60
    }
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
    var lastError: FetchError?
    var inFlight = false
    var dataAt = Date.distantPast // when the numbers on screen were measured
    let originKey = "windowOrigin"
    var pacer = Pacer()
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
        let status = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        status.isEnabled = false
        status.tag = 1
        let refresh = NSMenuItem(title: "Refresh now", action: #selector(refreshNow), keyEquivalent: "")
        refresh.target = self
        let login = NSMenuItem(title: "Launch at login", action: #selector(toggleLogin(_:)), keyEquivalent: "")
        login.target = self
        let quit = NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        m.addItem(status); m.addItem(.separator()); m.addItem(refresh); m.addItem(login); m.addItem(.separator()); m.addItem(quit)
        m.delegate = self
        return m
    }

    func start() {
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
            self?.pacer.nextFetch = Date().addingTimeInterval(5) // look again soon after wake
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
        } else if let local = Local.read(), local.at > dataAt, Date().timeIntervalSince(local.at) < 1800 { // an old file is not fresh data
            usage = local.usage; dataAt = local.at; stale = false
            Cache.save(local.usage)
        } else if !inFlight, pacer.shouldFetch(now: Date(), dataAt: dataAt, activity: Activity.newest()) {
            fetchNow()
        }
        render()
    }

    func fetchNow() {
        inFlight = true
        pacer.attempted(now: Date())
        Probe.run { [weak self] result in
            DispatchQueue.main.async { self?.handle(result) }
        }
    }

    func handle(_ result: Result<Usage, FetchError>) {
        inFlight = false
        switch result {
        case .success(let u):
            if pacer.failures > 0 { Log.write("probe ok again after \(pacer.failures) failure(s)") }
            usage = u; stale = false; lastError = nil; dataAt = Date()
            Cache.save(u)
            pacer.succeeded()
        case .failure(let e):
            stale = true; lastError = e
            let wait = pacer.failed(now: Date()) // keep last values, dimmed
            Log.write("probe failed (#\(pacer.failures)): \(e); next try in \(Int(wait)) s")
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
        guard !inFlight, pacer.canRefreshManually(now: Date()) else { return }
        fetchNow()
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
    func statusText(now: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        if demo { return "Demo numbers" }
        if case .noClaude? = lastError { return "Claude Code not found, install it or open the Claude app" }
        if lastError != nil { return "Couldn't read usage, trying again at \(f.string(from: pacer.nextFetch))" }
        if dataAt > .distantPast { return "Updated \(f.string(from: dataAt))" }
        return "Waiting for data"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.item(withTag: 1)?.title = statusText()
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
