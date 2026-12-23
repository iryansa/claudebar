// ClaudeBar: Touch Bar for Claude Code sessions in Terminal.app and Rex. Codex sessions show too (read-only).
// Shows only while the front tab runs Claude or Codex; other tabs keep the normal bar.
// Insights only read files; controls type keys into the front tab after checking its tty.
import AppKit
import Darwin

let HOME = NSHomeDirectory()
let SESS_DIR = HOME + "/.claude/sessions"
let SL_DIR = HOME + "/.claude/touchbar/sl"
let TERM_ID = "com.apple.Terminal"
let REX_ID = "com.superlogical.rex"
let REX_BIN = "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"
let BAR_WIDTH: CGFloat = 1000
let DEBUG = ProcessInfo.processInfo.environment["CLAUDEBAR_DEBUG"] != nil

// MARK: - Helpers

func readJSON(_ p: String) -> [String: Any]? {
    guard let d = FileManager.default.contents(atPath: p) else { return nil }
    return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
}
func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }

// Runs the rex CLI; never starts a Rex server, gives up after 1 s
@discardableResult
func rex(_ args: [String]) -> Data? {
    guard FileManager.default.isExecutableFile(atPath: REX_BIN) else { return nil }
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: REX_BIN)
    p.arguments = ["--autostart=false", "--timeout", "1s"] + args
    // Started from a Rex pane, these would limit rex to that pane's session
    var env = ProcessInfo.processInfo.environment
    env["REX_BLOCK"] = nil; env["REX_SESSION"] = nil
    p.environment = env
    p.standardOutput = out; p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let d = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return p.terminationStatus == 0 ? d : nil
}
func rexJSON(_ args: [String]) -> [String: Any]? {
    rex(args).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
}
func rexArg(_ o: [String: String]) -> String {
    String(data: (try? JSONSerialization.data(withJSONObject: o)) ?? Data(), encoding: .utf8) ?? "{}"
}

// Project logo for a folder from ~/.config/projects/projects.json (same file and rules as the
// Rex tab logos); "" when the file or a logo is missing
let PROJECTS_JSON = HOME + "/.config/projects/projects.json"
var projectsCache: (Date, [String: Any])?
func projectLogo(_ cwd: String) -> String {
    guard let m = (try? FileManager.default.attributesOfItem(atPath: PROJECTS_JSON))?[.modificationDate] as? Date else { return "" }
    if projectsCache?.0 != m { projectsCache = readJSON(PROJECTS_JSON).map { (m, $0) } }
    guard let j = projectsCache?.1, var root = j["root"] as? String else { return "" }
    if root.hasPrefix("~") { root = HOME + root.dropFirst() }
    while root.hasSuffix("/") { root.removeLast() }
    guard cwd.hasPrefix(root + "/") else { return "" }
    let parts = cwd.dropFirst(root.count + 1).split(separator: "/").map { $0.lowercased() }
    guard var key = parts.first else { return "" }
    if parts.count > 1, (j["containers"] as? [String] ?? []).contains(where: { $0.lowercased() == key }) { key = parts[1] }
    guard let p = (j["projects"] as? [String: Any])?[key] as? [String: Any], let logo = p["logo"] as? String, !logo.isEmpty else { return "" }
    var hex = logo.uppercased()
    for pre in ["U+", "0X"] where hex.hasPrefix(pre) { hex.removeFirst(pre.count) }
    guard (4...6).contains(hex.count), let cp = UInt32(hex, radix: 16), let u = Unicode.Scalar(cp) else { return logo }
    return String(Character(u))
}

// 42s, 3m, 1h05, 2d4h
func dur(_ secs: Double) -> String {
    let s = Int(max(0, secs))
    if s < 60 { return "\(s)s" }
    if s < 3600 { return "\(s / 60)m" }
    if s < 86400 { return String(format: "%dh%02d", s / 3600, (s % 3600) / 60) }
    return "\(s / 86400)d\((s % 86400) / 3600)h"
}
func clock(_ secs: Double) -> String {
    let s = Int(max(0, secs))
    return s < 3600 ? String(format: "%d:%02d", s / 60, s % 60)
                    : String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
}
func kfmt(_ n: Int) -> String { n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : "\(n)" }
func shq(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
func asq(_ s: String) -> String {
    s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
}
func tilde(_ p: String) -> String { p.hasPrefix(HOME) ? "~" + p.dropFirst(HOME.count) : p }

// Controlling tty of a pid, e.g. /dev/ttys003
func ttyOf(_ pid: pid_t) -> String? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.e_tdev != UInt32.max,
          let c = devname(dev_t(Int32(bitPattern: info.e_tdev)), mode_t(S_IFCHR)) else { return nil }
    let n = String(cString: c)
    return n == "??" ? nil : "/dev/" + n
}

// False when the process is suspended or in the background of its terminal
func inForeground(_ pid: pid_t) -> Bool {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size && info.e_tpgid == info.pbi_pgid
}

// Pids of every running `codex`: the ones in tabs and the background server they share
func codexPids() -> [pid_t] {
    var pids = [pid_t](repeating: 0, count: 8192), name = [CChar](repeating: 0, count: 64)
    let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
    return pids.prefix(Int(max(0, n))).filter { proc_name($0, &name, 64) > 0 && String(cString: name) == "codex" }
}
// Codex session files a process has open
func openRollouts(_ pid: pid_t) -> [String] {
    var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: 4096)
    let n = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * MemoryLayout<proc_fdinfo>.stride))
    return fds.prefix(Int(max(0, n)) / MemoryLayout<proc_fdinfo>.stride).compactMap { fd in
        var v = vnode_fdinfowithpath()
        let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
        guard fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE),
              proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &v, size) == size else { return nil }
        let p = withUnsafeBytes(of: &v.pvip.vip_path) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        return p.contains("/sessions/") && p.contains("/rollout-") && p.hasSuffix(".jsonl") ? p : nil
    }
}

@discardableResult
func osa(_ src: String) -> String? {
    var err: NSDictionary?
    let r = NSAppleScript(source: src)?.executeAndReturnError(&err)
    return err == nil ? r?.stringValue : nil
}

// Keyboard events go to the front app (checked to be Terminal before calling)
func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
    let src = CGEventSource(stateID: .hidSystemState)
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)
        e?.flags = flags
        e?.post(tap: .cghidEventTap)
    }
}
func typeText(_ s: String) {
    let src = CGEventSource(stateID: .hidSystemState)
    for var ch in s.utf16 {
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down)
            e?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &ch)
            e?.post(tap: .cghidEventTap)
        }
    }
}
// Ask at most once per launch; after that a tap without permission just beeps
var askedAccessibility = false
func askAccessibility() {
    guard !askedAccessibility else { NSSound.beep(); return }
    askedAccessibility = true
    let k = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
    _ = AXIsProcessTrustedWithOptions([k: true] as CFDictionary)
}

// Short label for a tool call, e.g. "Bash · git status"
func summarize(_ name: String, _ inp: [String: Any]) -> String {
    func s(_ k: String) -> String { (inp[k] as? String) ?? "" }
    var detail = ""
    switch name {
    case "Bash": detail = s("description").isEmpty ? s("command") : s("description")
    case "Read", "Edit", "Write", "NotebookEdit": detail = (s("file_path") as NSString).lastPathComponent
    case "Grep", "Glob": detail = s("pattern")
    case "Agent", "Task": detail = s("description")
    case "WebFetch": detail = URL(string: s("url"))?.host ?? ""
    case "WebSearch": detail = s("query")
    default: break
    }
    let n = name.hasPrefix("mcp__") ? (name.components(separatedBy: "__").last ?? name) : name
    let d = detail.split(separator: "\n").first.map(String.init) ?? ""
    return d.isEmpty ? n : "\(n) · \(d)"
}

// How well a Codex tab title ("⠋ fix login | api") fits a session: name length, then project. nil: not this one
func titleRank(_ title: String, _ name: String, _ cwd: String) -> (Int, Int)? {
    var rest = title, project = 0
    let last = title.components(separatedBy: " | ").last ?? ""
    let bare = String(last.drop { $0 == " " || ("\u{2800}"..."\u{28FF}").contains($0) })   // without the spinner
    if !bare.isEmpty, cwd.components(separatedBy: "/").contains(bare) { rest.removeLast(last.count); project = 1 }
    // Codex cuts names in the title to 48 characters
    return !name.isEmpty && rest.contains(name.prefix(45)) ? (name.count, project) : nil
}

// Same for a Codex tool call, e.g. "Shell · git status"
func summarizeCodex(_ p: [String: Any]) -> String {
    let name = p["name"] as? String ?? "tool"
    let a = (p["arguments"] as? String).flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
    guard let c = a?["cmd"] ?? a?["command"],
          let cmd = c as? String ?? (c as? [String])?.last, let line = cmd.split(separator: "\n").first else { return name }
    return "Shell · \(line)"
}

// MARK: - Model

struct Tab { let wid: Int; let windex: Int; let index: Int; var rexSession = "", rexWindow = "", rexBlock = "", title = "" }

struct Tail {                // facts from the end of a transcript
    var mode = ""            // permission mode
    var title = ""           // /rename title
    var aiTitle = ""
    var lastPrompt = ""
    var tool = ""            // newest tool call
    var toolOpen = false     // a tool call is still running
    var agents = 0           // subagents still running
    var turnOut = 0          // output tokens since the last prompt
    var turnOpen = false     // Codex: a turn is running
}

struct SL {                  // statusline snapshot
    var ctx: Double?; var ctxSize = 0; var model = ""; var effort = ""
    var cost: Double?; var added = 0; var removed = 0; var apiMs = 0.0; var durMs = 0.0
    var cacheExp: Double?; var transcript = ""
    var five: Double?; var fiveReset: Double?; var seven: Double?; var sevenReset: Double?
    var mtime = Date.distantPast
}

final class Session {
    let pid: pid_t, id: String
    var codex = false
    var name = "", cwd = "", status = "idle", waitingFor = ""
    var statusAt = Date()
    var tty: String?
    var tab: Tab?
    var sl = SL(), tail = Tail()
    var seenAt = Date.distantPast
    var tailSize: UInt64 = 0
    var screenMode: String?   // live mode read from the screen footer
    init(pid: pid_t, id: String) { self.pid = pid; self.id = id }

    var busy: Bool { status == "busy" }
    var waiting: Bool { status == "waiting" }
    var approve: Bool { waiting && waitingFor.hasPrefix("approve ") && waitingFor != "approve plan" }
    var unread: Bool { status == "idle" && statusAt > seenAt }
    var label: String { tail.title.isEmpty ? name : tail.title }
    // The transcript only records the mode when a message is sent, so prefer the screen
    var mode: String { screenMode ?? tail.mode }
}

// MARK: - Store (all reads)

final class Store {
    var sessions: [String: Session] = [:]
    var tabs: [String: Tab] = [:]          // tty -> tab
    var frontTTY: String?
    var usage = SL(), codexUsage = SL()
    private var codexTTYs = Set<String>()
    private var rolloutMeta: [String: (id: String, cwd: String)?] = [:]      // nil: not a session in a tab
    private var codexNames: [String: (Date, [String: String])] = [:]         // Codex home -> session names
    private let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private let tabsScript = NSAppleScript(source: """
        tell application "Terminal"
          set out to ""
          repeat with w in windows
            try
              set wid to id of w
              set wi to index of w
              set i to 0
              repeat with t in tabs of w
                set i to i + 1
                set out to out & wid & "|" & wi & "|" & i & "|" & (tty of t) & linefeed
              end repeat
            end try
          end repeat
          return out
        end tell
        """)!
    private let frontScript = NSAppleScript(source:
        "tell application \"Terminal\" to return tty of selected tab of front window")!

    var terminalRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: TERM_ID).isEmpty }
    var rexRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: REX_ID).isEmpty }
    var rexFront: Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == REX_ID }
    // Terminal or Rex is the front app
    var terminalFront: Bool { [TERM_ID, REX_ID].contains(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "") }
    var frontRex: (session: String, block: String)?   // Rex pane in front, when Rex is
    private var rexTTYs: [String: String] = [:]       // Rex block -> tty (fixed for the pane's life)
    var front: Session? {
        guard let t = frontTTY else { return nil }
        let on = sessions.values.filter { $0.tty == t }   // two when one is suspended
        return on.first { on.count == 1 || inForeground($0.pid) }
    }

    private func run(_ s: NSAppleScript) -> String? {
        var e: NSDictionary?
        let r = s.executeAndReturnError(&e)
        return e == nil ? r.stringValue : nil
    }

    // A failed query (Terminal busy, non-tab window in front) keeps the last answer instead of hiding the bar
    @discardableResult
    func pollFront() -> Bool {
        if rexFront {
            guard let f = rexFrontPane() else { return false }   // Rex busy: keep the last answer
            frontRex = f; frontTTY = rexTTY(f.block)            // nil: front pane isn't a terminal
            return frontTTY != nil
        }
        frontRex = nil
        guard terminalRunning else { frontTTY = nil; return false }
        guard let t = run(frontScript) else { return false }
        frontTTY = t
        return true
    }

    private let screenScript = NSAppleScript(source:
        "tell application \"Terminal\" to return contents of selected tab of front window")!

    // Live permission mode from the footer Claude draws under the input box (read-only)
    func pollScreenMode(_ s: Session) {
        let screen = frontRex.map { f in rex(["capture", "-b", f.block, "--trim"]).flatMap { String(data: $0, encoding: .utf8) } }
        guard let text = screen ?? run(screenScript) else { return }
        let footer = text.split(separator: "\n").suffix(8).map { $0.trimmingCharacters(in: .whitespaces) }
        let modes = [("manual mode", "default"), ("auto mode", "auto"), ("plan mode", "plan"), ("accept edits", "acceptEdits"),
                     ("bypass permissions", "bypassPermissions"), ("don't ask", "dontAsk")]
        for l in footer where l.contains("shift+tab to cycle") || l.hasPrefix("⏵⏵") || l.hasPrefix("⏸") {
            if let m = modes.first(where: { l.contains($0.0) }) { s.screenMode = m.1; return }
        }
        if footer.contains(where: { $0.contains("? for shortcuts") }) { s.screenMode = "default" }
    }

    func pollTabs() {
        var m = rexTabs()
        if terminalRunning, let out = run(tabsScript) {
            for line in out.split(separator: "\n") {
                let p = line.split(separator: "|").map(String.init)
                guard p.count == 4, let w = Int(p[0]), let wi = Int(p[1]), let ti = Int(p[2]) else { continue }
                m[p[3]] = Tab(wid: w, windex: wi, index: ti)
            }
        }
        // Titles take a slow call per tab, so only Codex tabs get one
        let codex = codexTTYs.filter { m[$0] != nil }, inRex = codex.filter { !m[$0]!.rexBlock.isEmpty }
        let blocks = inRex.map { m[$0]!.rexBlock }
        var titles = [String?](repeating: nil, count: blocks.count)
        titles.withUnsafeMutableBufferPointer { out in
            DispatchQueue.concurrentPerform(iterations: blocks.count) {
                out[$0] = rexJSON(["block", "call", "-b", blocks[$0], "title", "{}"])?["title"] as? String
            }
        }
        for (t, title) in zip(inRex, titles) { m[t]!.title = title ?? tabs[t]?.title ?? "" }
        for t in codex.subtracting(inRex) {
            m[t]!.title = osa("tell application \"Terminal\" to return custom title of tab \(m[t]!.index) of window id \(m[t]!.wid)") ?? tabs[t]?.title ?? ""
        }
        tabs = m
    }

    // MARK: Rex (read-only rex CLI calls)

    private func rexView(_ sid: String) -> [String: Any]? {
        rexJSON(["api", "call", "session.view", rexArg(["session_id": sid])])
    }

    // The tty of a Rex pane, from the process running in it
    private func rexTTY(_ block: String) -> String? {
        if let t = rexTTYs[block] { return t }
        guard let p = rexJSON(["block", "call", "-b", block, "process", "{}"]),
              let fg = p["foreground"] as? [String: Any], let pid = fg["pid"] as? Int,
              let t = ttyOf(pid_t(pid)) else { return nil }
        rexTTYs[block] = t
        return t
    }

    // Focused pane of the active tab in the session Rex shows in front (Rex saves that session as it changes)
    private func rexFrontPane() -> (session: String, block: String)? {
        guard let d = UserDefaults(suiteName: REX_ID)?.data(forKey: "Workspace.lastFocusedSession"),
              let sid = ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any])?["sessionID"] as? String,
              let v = rexView(sid), let aw = v["active_window_id"] as? String,
              let w = (v["windows"] as? [[String: Any]])?.first(where: { $0["window_id"] as? String == aw }),
              let b = w["focused_block_id"] as? String else { return nil }
        return (sid, b)
    }

    // tty -> tab for every Rex terminal pane; sorts after Terminal's tabs
    private func rexTabs() -> [String: Tab] {
        guard rexRunning else { rexTTYs = [:]; return [:] }   // panes get new ttys after a Rex restart
        guard let list = rexJSON(["api", "call", "session.list"])?["sessions"] as? [[String: Any]] else { return [:] }
        var m: [String: Tab] = [:], live = Set<String>()
        for (si, s) in list.enumerated() {
            guard let sid = s["session_id"] as? String, let ws = rexView(sid)?["windows"] as? [[String: Any]] else { continue }
            for (wi, w) in ws.enumerated() {
                for l in w["layers"] as? [[String: Any]] ?? [] {
                    for b in l["blocks"] as? [[String: Any]] ?? [] where b["creator_name"] as? String == "com.superlogical.terminal" {
                        guard let bid = b["block_id"] as? String else { continue }
                        live.insert(bid)
                        if let t = rexTTY(bid) { m[t] = Tab(wid: 1_000_000 + si, windex: 0, index: wi + 1, rexSession: sid, rexWindow: w["window_id"] as? String ?? "", rexBlock: bid) }
                    }
                }
            }
        }
        rexTTYs = rexTTYs.filter { live.contains($0.key) }
        return m
    }

    func load() {
        var live = Set<String>()
        for f in (try? FileManager.default.contentsOfDirectory(atPath: SESS_DIR)) ?? [] where f.hasSuffix(".json") {
            guard let j = readJSON(SESS_DIR + "/" + f) else {
                if let p = pid_t(f.dropLast(5)), kill(p, 0) == 0, let old = sessions.values.first(where: { $0.pid == p }) {
                    live.insert(old.id)
                }
                continue
            }
            guard let p = j["pid"] as? Int, let sid = j["sessionId"] as? String,
                  kill(pid_t(p), 0) == 0, (j["kind"] as? String ?? "interactive") == "interactive" else { continue }
            let isNew = sessions[sid] == nil
            let s = sessions[sid] ?? Session(pid: pid_t(p), id: sid)
            s.name = j["name"] as? String ?? "claude"
            s.cwd = j["cwd"] as? String ?? HOME
            s.status = j["status"] as? String ?? "idle"
            s.waitingFor = j["waitingFor"] as? String ?? ""
            if let ms = num(j["statusUpdatedAt"]) { s.statusAt = Date(timeIntervalSince1970: ms / 1000) }
            if isNew { s.seenAt = s.statusAt; s.tty = ttyOf(s.pid) }   // old turns don't count as unread
            s.tab = s.tty.flatMap { tabs[$0] }
            loadSL(s)
            loadTail(s)
            sessions[sid] = s
            live.insert(sid)
        }
        live.formUnion(loadCodex())
        sessions = sessions.filter { live.contains($0.key) }
        if let u = sessions.values.filter({ $0.codex }).map({ $0.sl }).max(by: { $0.mtime < $1.mtime }),
           u.mtime >= codexUsage.mtime { codexUsage = u }
        if let u = sessions.values.filter({ !$0.codex }).map({ $0.sl }).filter({ $0.five != nil }).max(by: { $0.mtime < $1.mtime }),
           u.mtime >= usage.mtime { usage = u }
    }

    // MARK: Codex (read-only)

    // A tab's Codex usually runs its session in a shared background server, and nothing on disk says
    // which tab it belongs to. The tab title has the session's name, so match on that.
    private func loadCodex() -> Set<String> {
        let pids = codexPids().map { ($0, ttyOf($0)) }
        let tabbed = pids.compactMap { p, t in t.map { (pid: p, tty: $0) } }
        codexTTYs = Set(tabbed.map { $0.tty })
        guard !tabbed.isEmpty else { return [] }
        let shared = pids.filter { $0.1 == nil }.flatMap { openRollouts($0.0) }
        var live = Set<String>()
        for (pid, tty) in tabbed {
            let title = tabs[tty]?.title ?? "", own = openRollouts(pid)
            let pool = (own.isEmpty ? shared : own).sorted().compactMap { path -> (path: String, id: String, cwd: String, name: String)? in
                guard let m = meta(path), !live.contains(m.id) else { return nil }
                return (path, m.id, m.cwd, codexName(path, m.id))
            }
            let was = sessions.values.first { $0.pid == pid && $0.codex }
            let named = pool.compactMap { r in titleRank(title, r.name, r.cwd).map { (r: r, rank: ($0.0, $0.1, r.id == was?.id ? 1 : 0)) } }
                .max { $0.rank < $1.rank }?.r
            // Titles are read every 2 s, so right after a rename the old session is still the right one
            let stale = title.isEmpty || codexNames.values.contains { Date().timeIntervalSince($0.0) < 3 }
            guard let r = named ?? (stale ? pool.first { $0.id == was?.id } : nil) ?? (own.isEmpty ? nil : pool.last) else { continue }
            let s = was?.id == r.id ? was! : Session(pid: pid, id: r.id)
            s.codex = true; s.tty = tty; s.tab = tabs[tty]; s.cwd = r.cwd
            s.name = r.name.isEmpty ? "codex" : r.name
            loadCodexTail(s, r.path)
            // Approvals are never written to the session file, only shown in the title
            let asks = title.contains("] Action Required")
            s.status = asks ? "waiting" : s.tail.turnOpen ? "busy" : "idle"
            s.waitingFor = asks && s.tail.toolOpen ? "needs you: " + s.tail.tool : ""
            if s !== was { s.seenAt = s.statusAt }
            sessions[r.id] = s
            live.insert(r.id)
        }
        return live
    }

    // Id and folder from a session file's first line; nil for subagents and `codex exec`
    private func meta(_ path: String) -> (id: String, cwd: String)? {
        if let m = rolloutMeta[path] { return m }
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        guard let d = try? fh.read(upToCount: 1_048_576), let end = d.firstIndex(of: UInt8(ascii: "\n")),
              let p = ((try? JSONSerialization.jsonObject(with: d[..<end])) as? [String: Any])?["payload"] as? [String: Any],
              let id = p["id"] as? String else { return nil }
        let skip = p["parent_thread_id"] is String || p["source"] as? String == "exec" || p["source"] is [String: Any]
        let m = skip ? nil : (id: id, cwd: p["cwd"] as? String ?? HOME)
        rolloutMeta[path] = m
        return m
    }

    // Session names are appended to session_index.jsonl in the Codex home; the last one wins
    private func codexName(_ path: String, _ id: String) -> String {
        guard let r = path.range(of: "/sessions/", options: .backwards) else { return "" }
        let index: String = path[..<r.lowerBound] + "/session_index.jsonl"
        guard let m = (try? FileManager.default.attributesOfItem(atPath: index))?[.modificationDate] as? Date else { return "" }
        if codexNames[index]?.0 != m {
            var names: [String: String] = [:]
            for l in (FileManager.default.contents(atPath: index) ?? Data()).split(separator: UInt8(ascii: "\n")) {
                guard let o = (try? JSONSerialization.jsonObject(with: l)) as? [String: Any], let i = o["id"] as? String else { continue }
                names[i] = (o["thread_name"] as? String ?? "").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            }
            codexNames[index] = (m, names)
        }
        return codexNames[index]?.1[id] ?? ""
    }

    private func loadCodexTail(_ s: Session, _ path: String) {
        guard let rows = newRows(s, path) else { return }
        func date(_ o: [String: Any]?) -> Date { (o?["timestamp"] as? String).flatMap { iso.date(from: $0) } ?? Date() }
        var t = s.tail, x = s.sl, open: [(id: String, sum: String)] = []
        t.turnOut = 0
        // No start or end in the part we read: a long turn is still running
        if !t.turnOpen { t.turnOpen = true; s.statusAt = date(rows.first) }
        for o in rows {
            let p = o["payload"] as? [String: Any] ?? [:]
            switch p["type"] as? String ?? o["type"] as? String ?? "" {
            case "task_started": t.turnOpen = true; s.statusAt = date(o); t.turnOut = 0; open = []
            case "task_complete", "turn_aborted": t.turnOpen = false; s.statusAt = date(o); open = []
            case "turn_context":
                x.model = p["model"] as? String ?? x.model
                x.effort = p["effort"] as? String ?? ""
                t.mode = p["approval_policy"] as? String ?? t.mode
            case "user_message": t.lastPrompt = p["message"] as? String ?? t.lastPrompt
            case "item_completed":
                guard let i = p["item"] as? [String: Any], i["type"] as? String == "UserMessage" else { break }
                t.lastPrompt = (i["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: " ")
            case "function_call", "custom_tool_call":
                open.append((p["call_id"] as? String ?? "", summarizeCodex(p)))
            case "function_call_output", "custom_tool_call_output":
                open.removeAll { $0.id == p["call_id"] as? String }
            case "token_count":
                let info = p["info"] as? [String: Any], last = info?["last_token_usage"] as? [String: Any]
                t.turnOut += Int(num(last?["output_tokens"]) ?? 0)
                if let used = num(last?["total_tokens"]), let size = num(info?["model_context_window"]), size > 12_000 {
                    x.ctxSize = Int(size)
                    x.ctx = min(100, max(0, used - 12_000) / (size - 12_000) * 100)   // same formula as Codex's own %
                }
                // Other ids are limits for one model, not the plan
                guard let rl = p["rate_limits"] as? [String: Any], rl["limit_id"] as? String ?? "codex" == "codex" else { break }
                x.mtime = date(o)
                for w in ["primary", "secondary"].compactMap({ rl[$0] as? [String: Any] }) {
                    switch num(w["window_minutes"]) {
                    case 300: x.five = num(w["used_percent"]); x.fiveReset = num(w["resets_at"])
                    case 10080: x.seven = num(w["used_percent"]); x.sevenReset = num(w["resets_at"])
                    default: break
                    }
                }
            default: break
            }
        }
        t.toolOpen = !open.isEmpty
        if let l = open.last { t.tool = l.sum }
        s.tail = t; s.sl = x
    }

    // MARK: Claude files

    // Newest rate limits from any saved statusline (used before a live one refreshes)
    func loadUsageFallback() {
        let fm = FileManager.default
        for f in (try? fm.contentsOfDirectory(atPath: SL_DIR)) ?? [] where f.hasSuffix(".json") {
            let p = SL_DIR + "/" + f
            guard let m = (try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date else { continue }
            if Date().timeIntervalSince(m) > 3 * 86400 { try? fm.removeItem(atPath: p); continue }   // prune old ones
            if m > usage.mtime, let s = parseSL(p, m), s.five != nil { usage = s }
        }
    }

    private func parseSL(_ p: String, _ m: Date) -> SL? {
        guard let j = readJSON(p) else { return nil }
        var x = SL(); x.mtime = m
        let cw = j["context_window"] as? [String: Any]
        x.ctx = num(cw?["used_percentage"]); x.ctxSize = Int(num(cw?["context_window_size"]) ?? 0)
        x.model = (j["model"] as? [String: Any])?["display_name"] as? String ?? ""
        x.effort = (j["effort"] as? [String: Any])?["level"] as? String ?? ""
        let c = j["cost"] as? [String: Any]
        x.cost = num(c?["total_cost_usd"])
        x.added = Int(num(c?["total_lines_added"]) ?? 0); x.removed = Int(num(c?["total_lines_removed"]) ?? 0)
        x.apiMs = num(c?["total_api_duration_ms"]) ?? 0; x.durMs = num(c?["total_duration_ms"]) ?? 0
        x.cacheExp = num((j["prompt_cache"] as? [String: Any])?["expires_at"])
        x.transcript = j["transcript_path"] as? String ?? ""
        let rl = j["rate_limits"] as? [String: Any]
        let f = rl?["five_hour"] as? [String: Any], w = rl?["seven_day"] as? [String: Any]
        x.five = num(f?["used_percentage"]); x.fiveReset = num(f?["resets_at"])
        x.seven = num(w?["used_percentage"]); x.sevenReset = num(w?["resets_at"])
        return x
    }

    private func loadSL(_ s: Session) {
        let p = SL_DIR + "/" + s.id + ".json"
        guard let m = (try? FileManager.default.attributesOfItem(atPath: p))?[.modificationDate] as? Date,
              m > s.sl.mtime, let x = parseSL(p, m) else { return }
        s.sl = x
    }

    private func loadTail(_ s: Session) {
        var path = s.sl.transcript
        if path.isEmpty {
            let slug = String(s.cwd.map { $0.isLetter || $0.isNumber ? $0 : "-" })
            path = HOME + "/.claude/projects/" + slug + "/" + s.id + ".jsonl"
        }
        guard let rows = newRows(s, path) else { return }
        var t = Tail()
        var open: [String] = [], openSum: [String: String] = [:], agents = Set<String>()
        var outByMsg: [String: Int] = [:]
        for o in rows {
            guard let type = o["type"] as? String, o["isSidechain"] as? Bool != true else { continue }
            switch type {
            case "permission-mode": t.mode = o["permissionMode"] as? String ?? t.mode
            case "custom-title": t.title = o["customTitle"] as? String ?? t.title
            case "ai-title": t.aiTitle = o["aiTitle"] as? String ?? t.aiTitle
            case "last-prompt": t.lastPrompt = o["lastPrompt"] as? String ?? t.lastPrompt
            case "user":
                let m = o["message"] as? [String: Any]
                var prompt = m?["content"] is String
                for b in m?["content"] as? [[String: Any]] ?? [] {
                    if b["type"] as? String == "tool_result", let id = b["tool_use_id"] as? String {
                        openSum[id] = nil; agents.remove(id)
                    } else if b["type"] as? String == "text" { prompt = true }
                }
                if prompt, o["isMeta"] as? Bool != true { outByMsg = [:] }
            case "assistant":
                let m = o["message"] as? [String: Any] ?? [:]
                if let id = m["id"] as? String, let u = m["usage"] as? [String: Any] {
                    outByMsg[id] = Int(num(u["output_tokens"]) ?? 0)
                }
                for b in m["content"] as? [[String: Any]] ?? [] where b["type"] as? String == "tool_use" {
                    let name = b["name"] as? String ?? "tool", id = b["id"] as? String ?? UUID().uuidString
                    let sum = summarize(name, b["input"] as? [String: Any] ?? [:])
                    open.append(id); openSum[id] = sum; t.tool = sum
                    if name == "Agent" || name == "Task" { agents.insert(id) }
                }
            default: break
            }
        }
        if let id = open.last(where: { openSum[$0] != nil }) { t.toolOpen = true; t.tool = openSum[id]! }
        t.agents = agents.count
        t.turnOut = outByMsg.values.reduce(0, +)
        s.tail = t
    }

    // Rows from the last 256 KB of a session file, or nil when it hasn't grown
    private func newRows(_ s: Session, _ path: String) -> [[String: Any]]? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        let size = (try? fh.seekToEnd()) ?? 0
        guard size != s.tailSize else { return nil }
        s.tailSize = size
        let start: UInt64 = size > 262_144 ? size - 262_144 : 0
        try? fh.seek(toOffset: start)
        guard let data = try? fh.readToEnd() else { return nil }
        var lines = data.split(separator: UInt8(ascii: "\n"))
        if start > 0, !lines.isEmpty { lines.removeFirst() }
        return lines.compactMap { (try? JSONSerialization.jsonObject(with: Data($0))) as? [String: Any] }
    }
}

// MARK: - Views

let C_BUSY = NSColor.systemBlue, C_WAIT = NSColor.systemOrange, C_DONE = NSColor.systemGreen
let C_IDLE = NSColor(white: 0.55, alpha: 1)
let C_CHIP = NSColor(white: 0.17, alpha: 1), C_CHIP_FRONT = NSColor(white: 0.29, alpha: 1)
func sev(_ p: Double) -> NSColor { p >= 80 ? .systemRed : p >= 50 ? .systemYellow : .systemGreen }
func textW(_ s: String, _ a: [NSAttributedString.Key: Any]) -> CGFloat { ceil((s as NSString).size(withAttributes: a).width) }
func fit(_ s: String, _ a: [NSAttributedString.Key: Any], _ w: CGFloat) -> String {
    if textW(s, a) <= w { return s }
    var t = s
    while !t.isEmpty, textW(t + "…", a) > w { t.removeLast() }
    return t + "…"
}

class TapView: NSView {
    var onTap: (() -> Void)?, onHold: (() -> Void)?
    var width: CGFloat = 60 { didSet { if width != oldValue { invalidateIntrinsicContentSize() } } }
    private var held = false
    override var intrinsicContentSize: NSSize { NSSize(width: width, height: 30) }
    override init(frame: NSRect) {
        super.init(frame: frame)
        let t = NSClickGestureRecognizer(target: self, action: #selector(tap)); t.allowedTouchTypes = .direct
        let h = NSPressGestureRecognizer(target: self, action: #selector(hold(_:))); h.allowedTouchTypes = .direct
        h.minimumPressDuration = 0.45
        addGestureRecognizer(t); addGestureRecognizer(h)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc func tap() { if held { held = false; return }; onTap?() }
    @objc func hold(_ g: NSGestureRecognizer) {
        if g.state == .began, let h = onHold { held = true; h() }
        if g.state == .ended || g.state == .cancelled { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.held = false } }
    }
}

// Rounded button: optional SF Symbol + text. `confirm` asks for a second tap within 2s.
final class Pill: TapView {
    var title: String { didSet { resize(); needsDisplay = true } }
    var symbol: String?
    var tint: NSColor { didSet { needsDisplay = true } }
    var fg = NSColor.white
    var confirm: (() -> Bool)?
    var action: () -> Void
    private var armedUntil = Date.distantPast
    static let font = NSFont.systemFont(ofSize: 12.5, weight: .medium)

    init(_ title: String, symbol: String? = nil, tint: NSColor = NSColor(white: 0.24, alpha: 1),
         action: @escaping () -> Void = {}) {
        self.title = title; self.symbol = symbol; self.tint = tint; self.action = action
        super.init(frame: .zero)
        resize()
        onTap = { [weak self] in self?.pressed() }
    }
    required init?(coder: NSCoder) { fatalError() }
    private var armed: Bool { Date() < armedUntil }
    private var shown: String { armed ? "again?" : title }
    private func resize() {
        let tw = shown.isEmpty ? 0 : textW(shown, [.font: Pill.font])
        width = 12 + (symbol != nil ? 17 : 0) + (symbol != nil && tw > 0 ? 4 : 0) + tw + 12
    }
    private func pressed() {
        if let c = confirm, c(), !armed {
            armedUntil = Date() + 2; resize(); needsDisplay = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.05) { self.resize(); self.needsDisplay = true }
            return
        }
        armedUntil = .distantPast; resize(); action()
    }
    override func draw(_ r: NSRect) {
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        (armed ? NSColor.systemRed : tint).setFill(); p.fill()
        var x: CGFloat = 12
        if let sym = symbol, let img = NSImage(systemSymbolName: sym, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold).applying(.init(paletteColors: [fg]))) {
            let sz = img.size
            img.draw(in: NSRect(x: x + (17 - sz.width) / 2, y: (30 - sz.height) / 2, width: sz.width, height: sz.height))
            x += 21
        }
        let a: [NSAttributedString.Key: Any] = [.font: Pill.font, .foregroundColor: fg]
        (shown as NSString).draw(at: NSPoint(x: x, y: 7.5), withAttributes: a)
    }
}

// One Claude session: context ring + status dot, name, and what it is doing
final class ChipView: TapView {
    var name = "", sub = "", color = C_IDLE, kind = 0, ctx: Double?, front = false, phase = 0
    static let nameA: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
                                                       .foregroundColor: NSColor.white]
    static let subFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)

    func set(name: String, sub: String, kind: Int, ctx: Double?, front: Bool) {   // kind: 0 idle 1 busy 2 wait 3 done
        let n = fit(name, ChipView.nameA, 150), s = fit(sub, [.font: ChipView.subFont], 175)
        guard n != self.name || s != self.sub || kind != self.kind || ctx != self.ctx || front != self.front else { return }
        self.name = n; self.sub = s; self.kind = kind; self.ctx = ctx; self.front = front
        color = [C_IDLE, C_BUSY, C_WAIT, C_DONE][kind]
        width = max(74, 27 + max(textW(n, ChipView.nameA), textW(s, [.font: ChipView.subFont])) + 9)
        needsDisplay = true
    }
    override func draw(_ r: NSRect) {
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: 7, yRadius: 7)
        (front ? C_CHIP_FRONT : C_CHIP).setFill(); p.fill()
        if front || kind == 2 { color.setStroke(); p.lineWidth = 1.5; p.stroke() }

        // context ring
        let c = NSPoint(x: 14, y: 15)
        let track = NSBezierPath(); track.appendArc(withCenter: c, radius: 8, startAngle: 0, endAngle: 360)
        track.lineWidth = 2; NSColor(white: 0.32, alpha: 1).setStroke(); track.stroke()
        if let v = ctx, v > 0 {
            let arc = NSBezierPath()
            arc.appendArc(withCenter: c, radius: 8, startAngle: 90, endAngle: 90 - 360 * CGFloat(min(v, 100)) / 100, clockwise: true)
            arc.lineWidth = 2; arc.lineCapStyle = .round; sev(v).setStroke(); arc.stroke()
        }
        // status mark
        switch kind {
        case 1:   // spinner
            let a = CGFloat(phase % 36) * -10
            let sp = NSBezierPath(); sp.appendArc(withCenter: c, radius: 4, startAngle: a, endAngle: a + 250)
            sp.lineWidth = 1.8; sp.lineCapStyle = .round; color.setStroke(); sp.stroke()
        case 2:   // pulsing dot
            let k = 0.55 + 0.45 * abs(sin(Double(phase) / 4))
            color.withAlphaComponent(k).setFill()
            NSBezierPath(ovalIn: NSRect(x: c.x - 4.5, y: c.y - 4.5, width: 9, height: 9)).fill()
        case 3:   // check
            color.setFill(); NSBezierPath(ovalIn: NSRect(x: c.x - 4.5, y: c.y - 4.5, width: 9, height: 9)).fill()
            let ck = NSBezierPath(); ck.move(to: NSPoint(x: c.x - 2.3, y: c.y)); ck.line(to: NSPoint(x: c.x - 0.6, y: c.y - 1.8))
            ck.line(to: NSPoint(x: c.x + 2.4, y: c.y + 2)); ck.lineWidth = 1.3; NSColor.black.setStroke(); ck.stroke()
        default:
            C_IDLE.setFill(); NSBezierPath(ovalIn: NSRect(x: c.x - 2.5, y: c.y - 2.5, width: 5, height: 5)).fill()
        }
        (name as NSString).draw(at: NSPoint(x: 27, y: 14.5), withAttributes: ChipView.nameA)
        let subC: NSColor = kind == 0 ? NSColor(white: 0.62, alpha: 1)
                          : kind == 1 ? NSColor(calibratedRed: 0.55, green: 0.76, blue: 1, alpha: 1) : color
        (sub as NSString).draw(at: NSPoint(x: 27, y: 3), withAttributes: [.font: ChipView.subFont, .foregroundColor: subC])
    }
}

// 5h and 7d usage: bar with a pace tick, % used, and reset time or "cap in …" warning
final class UsageView: TapView {
    var u = SL()
    static let lab: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9, weight: .medium),
                                                     .foregroundColor: NSColor(white: 0.6, alpha: 1)]
    override init(frame: NSRect) { super.init(frame: frame); width = 150 }
    required init?(coder: NSCoder) { fatalError() }
    func set(_ x: SL) { u = x; needsDisplay = true }

    private func row(_ y: CGFloat, _ name: String, _ used: Double?, _ reset: Double?, _ len: Double) {
        (name as NSString).draw(at: NSPoint(x: 3, y: y), withAttributes: UsageView.lab)
        guard let used else { return }
        let now = Date().timeIntervalSince1970, left = (reset ?? now) - now
        let elapsed = len - left
        var right = left > 0 ? dur(left) : "reset", warn = false
        if elapsed > 600, used > 0, used < 100 {
            let toCap = (100 - used) / (used / elapsed)
            if toCap < left { right = "cap " + dur(toCap); warn = true }
        }
        let col = warn ? NSColor.systemRed : sev(used)
        let bar = NSRect(x: 19, y: y + 3.5, width: 48, height: 4)
        NSColor(white: 0.28, alpha: 1).setFill(); NSBezierPath(roundedRect: bar, xRadius: 2, yRadius: 2).fill()
        col.setFill()
        NSBezierPath(roundedRect: NSRect(x: bar.minX, y: bar.minY, width: bar.width * CGFloat(min(used, 100)) / 100, height: 4),
                     xRadius: 2, yRadius: 2).fill()
        if elapsed > 0, elapsed < len {   // where usage "should" be at an even pace
            NSColor.white.setFill()
            NSRect(x: bar.minX + bar.width * CGFloat(elapsed / len) - 0.5, y: bar.minY - 1.5, width: 1, height: 7).fill()
        }
        ("\(Int(used))%" as NSString).draw(at: NSPoint(x: 71, y: y - 1.5),
            withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold), .foregroundColor: col])
        (right as NSString).draw(at: NSPoint(x: 104, y: y),
            withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: warn ? .bold : .regular),
                             .foregroundColor: warn ? NSColor.systemRed : NSColor(white: 0.6, alpha: 1)])
    }
    override func draw(_ r: NSRect) {
        NSColor(white: 0.12, alpha: 1).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7).fill()
        row(16, "5h", u.five, u.fiveReset, 5 * 3600)
        row(3.5, "7d", u.seven, u.sevenReset, 7 * 86400)
    }
}

// Swipeable row. Handles touches itself: drag scrolls (with momentum), tap or hold goes to the item.
final class Strip: NSView {
    let content = NSStackView()
    private var offset: CGFloat = 0, startX: CGFloat = 0, startOffset: CGFloat = 0, moved = false, held = false
    private var lastX: CGFloat = 0, lastT: TimeInterval = 0, velocity: CGFloat = 0
    private var downView: TapView?, holdTimer: Timer?, fling: Timer?
    private let fadeL = CAGradientLayer(), fadeR = CAGradientLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true; layer?.masksToBounds = true
        allowedTouchTypes = [.direct]
        content.orientation = .horizontal; content.spacing = 5
        addSubview(content)
        for (f, l2r) in [(fadeL, true), (fadeR, false)] {   // edge fades show there is more to swipe
            f.colors = l2r ? [NSColor.black.cgColor, NSColor.clear.cgColor] : [NSColor.clear.cgColor, NSColor.black.cgColor]
            f.startPoint = CGPoint(x: 0, y: 0.5); f.endPoint = CGPoint(x: 1, y: 0.5); f.zPosition = 10
            layer?.addSublayer(f)
        }
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 30) }
    override func hitTest(_ p: NSPoint) -> NSView? { frame.contains(p) ? self : nil }

    func setViews(_ v: [NSView]) {
        for case let t as TapView in v { t.gestureRecognizers.forEach { t.removeGestureRecognizer($0) } }
        content.setViews(v, in: .leading)
        layoutContent()
    }
    func layoutContent() {
        content.frame = NSRect(x: -offset, y: 0, width: content.fittingSize.width, height: 30)
        setOffset(offset)
    }
    override func layout() { super.layout(); layoutContent() }
    private var maxOffset: CGFloat { max(0, content.frame.width - bounds.width) }
    private func setOffset(_ o: CGFloat) {
        offset = max(0, min(o, maxOffset))
        content.setFrameOrigin(NSPoint(x: -offset, y: 0))
        CATransaction.begin(); CATransaction.setDisableActions(true)
        fadeL.frame = CGRect(x: 0, y: 0, width: 22, height: bounds.height)
        fadeR.frame = CGRect(x: bounds.width - 22, y: 0, width: 22, height: bounds.height)
        fadeL.isHidden = offset <= 1; fadeR.isHidden = offset >= maxOffset - 1
        CATransaction.commit()
    }
    private func item(at x: CGFloat) -> TapView? {
        let p = convert(NSPoint(x: x, y: 15), to: content)
        return content.arrangedSubviews.first { !$0.isHidden && $0.frame.contains(p) } as? TapView
    }

    override func touchesBegan(with e: NSEvent) {
        guard let t = e.touches(matching: .began, in: self).first else { return }
        fling?.invalidate()
        let x = t.location(in: self).x
        startX = x; lastX = x; lastT = e.timestamp; startOffset = offset; moved = false; held = false; velocity = 0
        downView = item(at: x)
        holdTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
            guard let self, !self.moved, let h = self.downView?.onHold else { return }
            self.held = true; h()
        }
    }
    override func touchesMoved(with e: NSEvent) {
        guard let t = e.touches(matching: .moved, in: self).first else { return }
        let x = t.location(in: self).x
        if !moved, abs(x - startX) > 6 { moved = true; holdTimer?.invalidate() }
        guard moved else { return }
        let dt = e.timestamp - lastT
        if dt > 0 { velocity = (lastX - x) / CGFloat(dt) }
        lastX = x; lastT = e.timestamp
        setOffset(startOffset + startX - x)
    }
    override func touchesEnded(with e: NSEvent) {
        holdTimer?.invalidate()
        if !moved, !held { downView?.onTap?() }
        else if moved, abs(velocity) > 150 {
            fling = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] tm in
                guard let self else { tm.invalidate(); return }
                self.velocity *= 0.93
                self.setOffset(self.offset + self.velocity / 60)
                if abs(self.velocity) < 20 || self.offset <= 0 || self.offset >= self.maxOffset { tm.invalidate() }
            }
        }
        downView = nil
    }
    override func touchesCancelled(with e: NSEvent) { holdTimer?.invalidate(); downView = nil }
}

// MARK: - Bar

final class Bar: NSObject, NSTouchBarDelegate {
    enum Mode: Equatable { case main, commands, new, details(String) }
    let store = Store()
    let touchBar = NSTouchBar()
    let root = NSStackView()
    let usageView = UsageView()
    let chipStrip = Strip()
    let ctrlStack = NSStackView()
    lazy var attention = Pill("", symbol: "bell.badge.fill", tint: C_WAIT) { [weak self] in self?.nextAttention() }
    var chips: [String: ChipView] = [:]
    var order: [String] = []
    var ctrlSig = ""
    var mode: Mode = .main { didSet { if mode != oldValue { rebuild() } } }
    var shown = false
    var hiddenFor: String?
    var tickN = 0, phase = 0
    var screenDue = false   // re-read the mode right after a mode tap
    var missCount = 0, invisibleCount = 0

    override init() {
        super.init()
        touchBar.delegate = self
        touchBar.defaultItemIdentifiers = [.init("claudebar.root")]
        root.orientation = .horizontal; root.spacing = 6
        root.translatesAutoresizingMaskIntoConstraints = false
        root.widthAnchor.constraint(equalToConstant: BAR_WIDTH).isActive = true
        root.heightAnchor.constraint(equalToConstant: 30).isActive = true
        ctrlStack.orientation = .horizontal; ctrlStack.spacing = 5
        usageView.onTap = { [weak self] in self?.nextAttention() }
        hideCloseBox()
        store.loadUsageFallback()
        rebuild()
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.animate() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                          object: nil, queue: .main) { [weak self] _ in self?.tick(force: true) }
    }

    func touchBar(_ tb: NSTouchBar, makeItemForIdentifier id: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        let item = NSCustomTouchBarItem(identifier: id)
        item.view = root
        return item
    }

    private func hideCloseBox() {
        typealias Fn = @convention(c) (Bool) -> Void
        if let h = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_LAZY),
           let f = dlsym(h, "DFRSystemModalShowsCloseBoxWhenFrontMost") { unsafeBitCast(f, to: Fn.self)(false) }
    }

    private func setShown(_ on: Bool) {
        guard on != shown else { return }
        shown = on
        let cls: AnyObject = NSTouchBar.self
        if on {
            // placement 1 = take the whole bar (hides the Control Strip)
            typealias Fn = @convention(c) (AnyClass, Selector, NSTouchBar, Int64, NSString?) -> Void
            let sel = NSSelectorFromString("presentSystemModalTouchBar:placement:systemTrayItemIdentifier:")
            if let m = class_getClassMethod(NSTouchBar.self, sel) {
                unsafeBitCast(method_getImplementation(m), to: Fn.self)(NSTouchBar.self, sel, touchBar, 1, nil)
            } else {
                _ = cls.perform(NSSelectorFromString("presentSystemModalTouchBar:systemTrayItemIdentifier:"), with: touchBar, with: nil)
            }
        }
        else { _ = cls.perform(NSSelectorFromString("dismissSystemModalTouchBar:"), with: touchBar) }
    }

    // MARK: refresh

    func tick(force: Bool = false) {
        tickN += 1
        let tf = store.terminalFront
        if tf {
            store.pollFront()
            if force || tickN % 4 == 0 || store.tabs[store.frontTTY ?? ""] == nil { store.pollTabs() }
        } else {
            hiddenFor = nil
        }
        store.load()
        let front = tf ? store.front : nil
        if let f = front {
            f.seenAt = Date()
            if !f.codex, screenDue || tickN % 2 == 0 { store.pollScreenMode(f); screenDue = false }
        }
        var want = front != nil && hiddenFor != store.frontTTY
        missCount = want ? 0 : missCount + 1
        if !want, tf, shown, hiddenFor == nil, missCount < 2 { want = true }   // one odd tick doesn't hide it
        if !want, mode != .main { mode = .main }
        setShown(want)
        // macOS can take the bar away (lock, sleep, another app); put it back
        let fnHeld = NSEvent.modifierFlags.contains(.function)   // fn shows the F-keys; leave them alone
        invisibleCount = shown && !touchBar.isVisible && !fnHeld ? invisibleCount + 1 : 0
        if invisibleCount >= 2 { invisibleCount = 0; shown = false; setShown(true) }
        if shown { update(front) }
        if DEBUG {
            print("app=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nil") front=\(tf) tty=\(store.frontTTY ?? "-") tabs=\(store.tabs.count) sessions=\(store.sessions.values.map { "\($0.name):\($0.status):\($0.tty ?? "-")" }) shown=\(shown) visible=\(touchBar.isVisible)")
            fflush(stdout)
        }
    }

    private func animate() {
        guard shown else { return }
        phase += 1
        for c in chips.values where c.kind == 1 || c.kind == 2 { c.phase = phase; c.needsDisplay = true }
    }

    // front tab first, then waiting on you, then finished unseen, then tab order
    private func rank(_ s: Session) -> Int { s.id == store.front?.id ? -1 : s.waiting ? 0 : s.unread ? 1 : 2 }
    private var sorted: [Session] {
        store.sessions.values.sorted { a, b in
            if rank(a) != rank(b) { return rank(a) < rank(b) }
            let pa = a.tab.map { $0.wid * 1000 + $0.index } ?? Int.max, pb = b.tab.map { $0.wid * 1000 + $0.index } ?? Int.max
            return pa != pb ? pa < pb : a.name < b.name
        }
    }

    private func subline(_ s: Session) -> (String, Int) {
        let now = Date()
        if s.waiting { return (s.waitingFor.isEmpty ? "needs you" : s.waitingFor, 2) }
        if s.busy {
            var t = s.tail.toolOpen ? s.tail.tool : "thinking"
            if s.tail.agents > 0 { t += " · \(s.tail.agents) agent" + (s.tail.agents > 1 ? "s" : "") }
            return ("\(clock(now.timeIntervalSince(s.statusAt))) \(t)", 1)
        }
        var t = (s.unread ? "done " : "idle ") + dur(now.timeIntervalSince(s.statusAt))
        if let e = s.sl.cacheExp {
            let left = e - now.timeIntervalSince1970
            t += left > 0 ? " · cache \(dur(left))" : " · cache cold"
        }
        return (t, s.unread ? 3 : 0)
    }

    private func update(_ front: Session?) {
        usageView.set(front?.codex == true ? store.codexUsage : store.usage)
        guard mode == .main else { if case .details(let id) = mode, store.sessions[id] == nil { mode = .main }; return }

        // chips
        let list = sorted
        var names: [String: Int] = [:]
        list.forEach { names[$0.label, default: 0] += 1 }
        for s in list {
            let c = chips[s.id] ?? {
                let v = ChipView(frame: .zero)
                v.onTap = { [weak self] in self?.chipTapped(s.id) }
                v.onHold = { [weak self] in self?.mode = .details(s.id) }
                chips[s.id] = v; return v
            }()
            var label = s.label
            if names[label, default: 0] > 1, let t = s.tty { label += " ·" + t.suffix(2) }
            let logo = projectLogo(s.cwd)
            if !logo.isEmpty { label = logo + " " + label }
            if s.codex { label = "›_ " + label }
            let (sub, kind) = subline(s)
            c.set(name: label, sub: sub, kind: kind, ctx: s.sl.ctx, front: s.id == front?.id)
        }
        let ids = list.map { $0.id }
        chips = chips.filter { ids.contains($0.key) }
        if ids != order { order = ids; chipStrip.setViews(ids.compactMap { chips[$0] }) }
        chipStrip.layoutContent()   // chip widths change as text changes

        // attention badge: other sessions waiting on you or finished unseen
        let others = list.filter { $0.id != front?.id }
        let w = others.filter { $0.waiting }.count, d = others.filter { $0.unread }.count
        attention.isHidden = w + d == 0
        attention.title = w > 0 ? "\(w)" + (d > 0 ? " +\(d)" : "") : "\(d)"
        attention.tint = w > 0 ? C_WAIT : C_DONE

        // controls for the front session
        guard let f = front else { return }
        let sig = "\(f.id)|\(f.approve)|\(f.status)|\(f.mode)"
        if sig != ctrlSig { ctrlSig = sig; buildControls(f) }
    }

    private func modeName(_ m: String) -> String {
        ["default": "manual", "acceptEdits": "accept edits", "plan": "plan", "auto": "auto",
         "bypassPermissions": "bypass", "dontAsk": "don't ask"][m] ?? (m.isEmpty ? "mode" : m)
    }

    private func buildControls(_ f: Session) {
        var v: [NSView] = []
        // The other buttons send Claude's keys and commands, so Codex only gets the Hide / Quit page
        if f.codex {
            ctrlStack.setViews([Pill("", symbol: "ellipsis") { [weak self] in self?.mode = .commands }], in: .leading)
            return
        }
        if f.approve {
            v.append(Pill("Allow", symbol: "checkmark", tint: NSColor.systemGreen.withAlphaComponent(0.85)) { [weak self] in
                self?.keys(f) { typeText("1") } })
            v.append(Pill("Deny", symbol: "xmark", tint: NSColor.systemRed.withAlphaComponent(0.8)) { [weak self] in
                self?.keys(f) { key(53) } })
        } else {
            // Esc: Stop while working, Esc while a menu/dialog is open, hidden when idle
            if f.busy || f.waiting {
                let esc = Pill(f.busy ? "Stop" : "Esc", symbol: f.busy ? "stop.fill" : "escape",
                               tint: f.busy ? NSColor.systemRed.withAlphaComponent(0.55) : NSColor(white: 0.24, alpha: 1)) { [weak self] in
                    self?.keys(f) { key(53) } }
                esc.confirm = { f.busy }   // interrupting a running turn needs a second tap
                v.append(esc)
            }
            let m = f.mode
            let mc: NSColor = m == "plan" ? .systemTeal : m == "auto" ? .systemPurple
                : m == "acceptEdits" ? .systemIndigo : m == "bypassPermissions" ? .systemRed : NSColor(white: 0.24, alpha: 1)
            v.append(Pill(modeName(m), symbol: "arrow.triangle.2.circlepath", tint: mc.withAlphaComponent(0.7)) { [weak self] in
                self?.keys(f) { key(48, .maskShift) }
                self?.screenDue = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.tick() }
            })
        }
        v.append(Pill("", symbol: "command") { [weak self] in self?.mode = .commands })
        v.append(Pill("", symbol: "plus") { [weak self] in self?.mode = .new })
        ctrlStack.setViews(v, in: .leading)
    }

    private func rebuild() {
        ctrlSig = ""
        let back = Pill("", symbol: "chevron.left") { [weak self] in self?.mode = .main }
        switch mode {
        case .main:
            root.setViews([usageView, attention, chipStrip, ctrlStack], in: .leading)
        case .commands:
            let st = Strip()
            let cmds = store.front?.codex == true ? [] : ["/compact", "/context", "/usage", "/model", "/rename ", "/clear", "/resume", "/rewind", "/exit"]
            st.setViews(cmds.map { c in Pill(c.trimmingCharacters(in: .whitespaces)) { [weak self] in self?.typeCommand(c) } })
            let hide = Pill("Hide", symbol: "eye.slash") { [weak self] in self?.hide() }
            // Quits ClaudeBar itself (not Claude), so it is labelled and needs a second tap
            let quit = Pill("Quit bar", symbol: "power", tint: NSColor.systemRed.withAlphaComponent(0.5)) { NSApp.terminate(nil) }
            quit.confirm = { true }
            root.setViews([back, st, hide, quit], in: .leading)
        case .new:
            let f = store.front
            let cwd = f?.cwd ?? HOME
            let st = Strip()
            st.setViews([
                Pill("New tab", symbol: "plus.rectangle", tint: NSColor.systemBlue.withAlphaComponent(0.6)) { [weak self] in self?.newTab("claude", cwd) },
                Pill("Continue", symbol: "arrow.uturn.forward") { [weak self] in self?.newTab("claude --continue", cwd) },
                Pill("Resume…", symbol: "clock.arrow.circlepath") { [weak self] in self?.newTab("claude --resume", cwd) },
                Pill("Fork this", symbol: "arrow.branch") { [weak self] in
                    if let f { self?.newTab("claude --resume \(f.id) --fork-session", cwd) } },
                Pill("New window", symbol: "macwindow.badge.plus") { [weak self] in self?.newWindow("claude", cwd) },
            ])
            let where_ = Pill(tilde(cwd), tint: NSColor(white: 0.12, alpha: 1))
            root.setViews([back, st, where_], in: .leading)
        case .details(let id):
            guard let s = store.sessions[id] else { mode = .main; return }
            let st = Strip()
            st.setViews(details(s).map { Pill($0, tint: NSColor(white: 0.15, alpha: 1)) })
            let copy = Pill("Resume cmd", symbol: "doc.on.doc") { [weak self] in self?.copyResume(s) }
            let open = Pill("", symbol: "folder") { NSWorkspace.shared.open(URL(fileURLWithPath: s.cwd)) }
            let go = Pill("", symbol: "arrow.right.square") { [weak self] in self?.jump(s); self?.mode = .main }
            root.setViews([back, st, copy, open, go], in: .leading)
        }
    }

    private func details(_ s: Session) -> [String] {
        var d: [String] = [s.label]
        if !s.tail.aiTitle.isEmpty, s.tail.aiTitle != s.label { d.append(s.tail.aiTitle) }
        let x = s.sl
        if !x.model.isEmpty { d.append(x.model + (x.effort.isEmpty ? "" : " · " + x.effort)) }
        if let c = x.ctx { d.append("ctx \(Int(c))%" + (x.ctxSize > 0 ? " of \(x.ctxSize >= 1_000_000 ? "1M" : "\(x.ctxSize / 1000)k")" : "")) }
        if let e = x.cacheExp { let l = e - Date().timeIntervalSince1970; d.append(l > 0 ? "cache warm \(dur(l))" : "cache cold") }
        if !s.mode.isEmpty { d.append("mode " + modeName(s.mode)) }
        if s.busy { d.append("turn \(clock(Date().timeIntervalSince(s.statusAt))) · \(kfmt(s.tail.turnOut)) tok") }
        if s.tail.agents > 0 { d.append("\(s.tail.agents) agents running") }
        if x.added + x.removed > 0 { d.append("+\(x.added) −\(x.removed) lines") }
        if x.durMs > 0 { d.append("api \(dur(x.apiMs / 1000)) of \(dur(x.durMs / 1000))") }
        if let c = x.cost { d.append(String(format: "≈$%.2f", c)) }
        if !s.tail.lastPrompt.isEmpty { d.append("“" + String(s.tail.lastPrompt.prefix(60)) + "”") }
        d.append(tilde(s.cwd))
        return d
    }

    // MARK: actions

    private func chipTapped(_ id: String) {
        guard let s = store.sessions[id] else { return }
        if id == store.front?.id { mode = .details(id) } else { jump(s) }
    }

    private func jump(_ s: Session) {
        guard let t = s.tab else { NSSound.beep(); return }
        if !t.rexBlock.isEmpty {
            // Put the tab's session on screen if it isn't (needs Rex's Remote Control setting), then its pane
            rex(["do", "session.select", "session_id=" + t.rexSession, "window_id=" + t.rexWindow])
            rex(["api", "call", "session.focus_block", rexArg(["session_id": t.rexSession, "block_id": t.rexBlock])])
            NSRunningApplication.runningApplications(withBundleIdentifier: REX_ID).first?.activate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.tick(force: true) }
            return
        }
        osa("""
            tell application "Terminal"
              set w to window id \(t.wid)
              if miniaturized of w then set miniaturized of w to false
              set selected tab of w to tab \(t.index) of w
              set index of w to 1
              activate
            end tell
            """)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.tick(force: true) }
    }

    private func nextAttention() {
        let fid = store.front?.id
        if let s = sorted.first(where: { $0.id != fid && ($0.waiting || $0.unread) }) { jump(s) }
    }

    // Runs `body` only if Terminal is in front and its selected tab is still this session
    private func keys(_ s: Session, _ body: () -> Void) {
        guard AXIsProcessTrusted() else { askAccessibility(); return }
        guard store.pollFront(), store.terminalFront, let t = store.frontTTY, t == s.tty else { NSSound.beep(); return }
        body()
    }

    private func typeCommand(_ c: String) {
        guard let f = store.front, !f.codex, !f.waiting else { NSSound.beep(); return }
        keys(f) { typeText(c) }   // no Return: you confirm on the keyboard
        mode = .main
    }

    private func newTab(_ cmd: String, _ cwd: String) {
        guard let f = store.front else { return }
        if rexNewTab(cmd, cwd) { return }
        let line = "cd \(shq(cwd)) && \(cmd)"
        keys(f) { key(17, .maskCommand) }   // ⌘T
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            osa("tell application \"Terminal\" to do script \"\(asq(line))\" in selected tab of front window")
        }
        mode = .main
    }

    // In Rex: a new tab in the front session runs `cmd` in your shell, which stays open after it
    private func rexNewTab(_ cmd: String, _ cwd: String) -> Bool {
        guard store.rexFront, let f = store.frontRex else { return false }
        let sh = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        rex(["run", "-s", f.session, "-c", cwd, "--shell=none", "--", sh, "-lic", "\(cmd); exec \(shq(sh)) -l"])
        mode = .main
        return true
    }

    private func newWindow(_ cmd: String, _ cwd: String) {
        if rexNewTab(cmd, cwd) { return }
        if store.rexFront { NSSound.beep(); return }   // don't open Terminal from Rex
        osa("tell application \"Terminal\"\ndo script \"\(asq("cd \(shq(cwd)) && \(cmd)"))\"\nactivate\nend tell")
        mode = .main
    }

    private func copyResume(_ s: Session) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("cd \(shq(s.cwd)) && \(s.codex ? "codex resume" : "claude --resume") \(s.id)", forType: .string)
        mode = .main
    }

    private func hide() { hiddenFor = store.frontTTY; mode = .main; setShown(false) }
}

// MARK: - First-run setup (statusline data)

// Saves the statusline JSON for ClaudeBar, then runs the user's original statusline (if any).
let TEE_SCRIPT = """
#!/bin/sh
# ClaudeBar: keep a copy of the statusline JSON, then run your original statusline (if any).
input=$(cat)
sid=$(printf '%s' "$input" | sed -n 's/.*"session_id"[[:space:]]*:[[:space:]]*"\\([^"]*\\)".*/\\1/p' | head -n 1)
d="$HOME/.claude/touchbar/sl"
if [ -n "$sid" ]; then mkdir -p "$d" && printf '%s' "$input" > "$d/.$sid.tmp" && mv -f "$d/.$sid.tmp" "$d/$sid.json"; fi
orig="$HOME/.claude/touchbar/original-statusline"
if [ -s "$orig" ]; then printf '%s' "$input" | sh -c "$(cat "$orig")"; fi

"""

// True when some session saved statusline data in the last 3 days
func hasStatuslineData() -> Bool {
    let fm = FileManager.default
    return ((try? fm.contentsOfDirectory(atPath: SL_DIR)) ?? []).contains { f in
        guard let m = (try? fm.attributesOfItem(atPath: SL_DIR + "/" + f))?[.modificationDate] as? Date else { return false }
        return Date().timeIntervalSince(m) < 3 * 86400
    }
}

func offerStatuslineSetup() {
    let settings = HOME + "/.claude/settings.json", dir = HOME + "/.claude/touchbar"
    let fm = FileManager.default
    let exists = fm.fileExists(atPath: settings)
    var j = readJSON(settings) ?? [:]
    let sl = j["statusLine"] as? [String: Any]
    let cmd = sl?["command"] as? String
    if hasStatuslineData() || cmd?.contains("statusline-tee.sh") == true
        || UserDefaults.standard.bool(forKey: "skipSetup") { return }

    NSApp.activate(ignoringOtherApps: true)
    let a = NSAlert()
    a.messageText = "Show usage and context on the Touch Bar?"
    a.informativeText = "ClaudeBar reads usage (5h/7d) and context % from Claude Code's statusline. "
        + "Set up adds a small wrapper as your statusline command (your current statusline still shows as before) "
        + "and a SessionStart hook that opens ClaudeBar whenever a Claude session starts. "
        + "settings.json is backed up to settings.json.claudebar-backup first."
    a.addButton(withTitle: "Set up"); a.addButton(withTitle: "Not now")
    guard a.runModal() == .alertFirstButtonReturn else { UserDefaults.standard.set(true, forKey: "skipSetup"); return }
    if exists, readJSON(settings) == nil {   // never overwrite a file we can't parse
        let e = NSAlert(); e.messageText = "Couldn't read ~/.claude/settings.json, so nothing was changed."; e.runModal(); return
    }
    try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let tee = dir + "/statusline-tee.sh"
    try? TEE_SCRIPT.write(toFile: tee, atomically: true, encoding: .utf8)
    try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tee)
    if let cmd { try? cmd.write(toFile: dir + "/original-statusline", atomically: true, encoding: .utf8) }
    if exists, !fm.fileExists(atPath: settings + ".claudebar-backup") { try? fm.copyItem(atPath: settings, toPath: settings + ".claudebar-backup") }
    var n = sl ?? [:]
    n["type"] = "command"; n["command"] = tee
    j["statusLine"] = n
    // Start ClaudeBar whenever a Claude session starts (added once)
    var hooks = j["hooks"] as? [String: Any] ?? [:]
    var start = hooks["SessionStart"] as? [[String: Any]] ?? []
    let has = start.contains { (($0["hooks"] as? [[String: Any]]) ?? []).contains { ($0["command"] as? String ?? "").contains("local.claudebar") } }
    if !has {
        start.append(["hooks": [["type": "command", "timeout": 10,
                                 "command": "pgrep -xq ClaudeBar || open -g -b local.claudebar >/dev/null 2>&1 || true"]]])
        hooks["SessionStart"] = start; j["hooks"] = hooks
    }
    if let d = try? JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted, .withoutEscapingSlashes]) {
        try? d.write(to: URL(fileURLWithPath: settings))
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    var bar: Bar?
    func applicationDidFinishLaunching(_ n: Notification) {
        let me = Bundle.main.bundleIdentifier ?? "local.claudebar"
        if NSRunningApplication.runningApplications(withBundleIdentifier: me).count > 1 { exit(0) }   // one copy only
        offerStatuslineSetup()
        if !AXIsProcessTrusted() { askAccessibility() }
        bar = Bar()
    }
}

// MARK: - README images (./build.sh screenshot)

// Draws the bar with demo sessions using the real views, so README images match the app
final class BarBackground: NSView {
    override func draw(_ r: NSRect) {
        NSColor.black.setFill(); NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
    }
}

func renderDemo(approve: Bool) -> Data {
    let now = Date().timeIntervalSince1970
    var u = SL()
    u.five = 42; u.fiveReset = now + 2 * 3600 + 600; u.seven = 31; u.sevenReset = now + 3 * 86400 + 4 * 3600
    let usage = UsageView(frame: .zero); usage.set(u)
    func chip(_ n: String, _ sub: String, _ kind: Int, _ ctx: Double, front: Bool = false) -> ChipView {
        let c = ChipView(frame: .zero); c.set(name: n, sub: sub, kind: kind, ctx: ctx, front: front); c.phase = 8; return c
    }
    // Example project logos (plain shapes, so any Mac draws them); "research" has none
    let chips = approve
        ? [chip("◆ docs", "approve Edit: README.md", 2, 62, front: true), chip("● api-refactor", "1:42 Bash · npm test", 1, 38),
           chip("▲ bugfix", "done 3m · cache 52m", 3, 21), chip("research", "idle 14m · cache 41m", 0, 84)]
        : [chip("● api-refactor", "1:42 Bash · npm test", 1, 38, front: true), chip("◆ docs", "approve Edit: README.md", 2, 62),
           chip("▲ bugfix", "done 3m · cache 52m", 3, 21), chip("research", "idle 14m · cache 41m", 0, 84)]
    let left: [NSView] = [usage, Pill("2", symbol: "bell.badge.fill", tint: C_WAIT)]
    let right: [NSView] = (approve
        ? [Pill("Allow", symbol: "checkmark", tint: NSColor.systemGreen.withAlphaComponent(0.85)),
           Pill("Deny", symbol: "xmark", tint: NSColor.systemRed.withAlphaComponent(0.8))]
        : [Pill("Stop", symbol: "stop.fill", tint: NSColor.systemRed.withAlphaComponent(0.55)),
           Pill("auto", symbol: "arrow.triangle.2.circlepath", tint: NSColor.systemPurple.withAlphaComponent(0.7))])
        + [Pill("", symbol: "command"), Pill("", symbol: "plus")]

    let pad: CGFloat = 8, gap: CGFloat = 6, h: CGFloat = 30
    let root = BarBackground(frame: NSRect(x: 0, y: 0, width: BAR_WIDTH + 2 * pad, height: h + 2 * pad))
    var x = pad
    for v in left { v.frame = NSRect(x: x, y: pad, width: v.intrinsicContentSize.width, height: h); root.addSubview(v); x += v.frame.width + gap }
    var rx = BAR_WIDTH + pad
    for v in right.reversed() {
        rx -= v.intrinsicContentSize.width
        v.frame = NSRect(x: rx, y: pad, width: v.intrinsicContentSize.width, height: h); root.addSubview(v); rx -= gap
    }
    let strip = NSView(frame: NSRect(x: x, y: pad, width: rx - x, height: h))   // chips that don't fit are cut, like the real strip
    strip.wantsLayer = true; strip.layer?.masksToBounds = true
    var cx: CGFloat = 0
    for c in chips { c.frame = NSRect(x: cx, y: 0, width: c.intrinsicContentSize.width, height: h); strip.addSubview(c); cx += c.frame.width + 5 }
    root.addSubview(strip)

    let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds)!
    root.cacheDisplay(in: root.bounds, to: rep)
    return rep.representation(using: .png, properties: [:])!
}

if let dir = ProcessInfo.processInfo.environment["CLAUDEBAR_RENDER"] {
    _ = NSApplication.shared
    try! renderDemo(approve: false).write(to: URL(fileURLWithPath: dir + "/touchbar.png"))
    try! renderDemo(approve: true).write(to: URL(fileURLWithPath: dir + "/touchbar-approve.png"))
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
