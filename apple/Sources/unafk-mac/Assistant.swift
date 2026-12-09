import AppKit
import CoreVideo
import Foundation
import Network
import UnafkKit

/// What a coding assistant on this Mac may do through the app. It starts at
/// off every time the app opens.
enum AssistantAccess: String, CaseIterable {
    case off, see, control

    var label: String {
        switch self {
        case .off: return "Off"
        case .see: return "See the screen"
        case .control: return "See and control"
        }
    }
}

enum AssistantLink {
    /// Where the running app says how to reach it. The file exists only
    /// while access is on, and only this user can read it.
    static var file: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/unafk-client/assistant.json")
    }

    /// The widest picture an assistant is given. Positions it sends back are
    /// pixels in that picture.
    static let maxWidth = 1280

    static let controlTools: Set<String> = ["connect", "disconnect", "click", "move", "drag", "scroll", "type", "key"]
}

/// Listens on loopback for `unafk-mac mcp`, which speaks MCP to the
/// assistant. One line in, one line out, with a secret from the link file.
final class AssistantServer {
    private var listener: NWListener?
    private var token = ""
    private let queue = DispatchQueue(label: "unafk.assistant")
    /// One request at a time, so two assistants cannot interleave clicks.
    private let work = DispatchQueue(label: "unafk.assistant.work")
    private unowned let model: AppModel

    init(model: AppModel) { self.model = model }

    func apply(_ access: AssistantAccess) {
        stop()
        guard access != .off else { return }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return }
        token = bytes.map { String(format: "%02x", $0) }.joined()
        let p = NWParameters.tcp
        // Loopback only: nothing off this Mac can reach it, even with the secret.
        p.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        p.acceptLocalOnly = true
        guard let l = try? NWListener(using: p) else { return }
        let secret = token
        l.newConnectionHandler = { [weak self] c in self?.serve(c) }
        l.stateUpdateHandler = { [weak l] state in
            if case .ready = state, let port = l?.port?.rawValue { AssistantServer.write(port: port, token: secret) }
        }
        l.start(queue: queue)
        listener = l
    }

    func stop() {
        listener?.cancel()
        listener = nil
        token = ""
        try? FileManager.default.removeItem(at: AssistantLink.file)
    }

    private static func write(port: UInt16, token: String) {
        let url = AssistantLink.file
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONSerialization.data(withJSONObject: ["port": Int(port), "token": token]) else { return }
        FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
    }

    private func serve(_ c: NWConnection) {
        guard case .hostPort(let host, _) = c.endpoint, "\(host)".hasPrefix("127.0.0.1") else { return c.cancel() }
        c.start(queue: queue)
        read(c, Data())
    }

    private func read(_ c: NWConnection, _ sofar: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self else { return c.cancel() }
            var buf = sofar
            if let data { buf.append(data) }
            if let nl = buf.firstIndex(of: 10) {
                let line = buf.subdata(in: buf.startIndex..<nl)
                self.work.async { self.answer(c, line) }
            } else if done || error != nil || buf.count > 1 << 20 {
                c.cancel()
            } else {
                self.read(c, buf)
            }
        }
    }

    private func answer(_ c: NWConnection, _ line: Data) {
        var reply: [String: Any] = ["ok": false, "text": "Bad request."]
        if let d = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
           let t = d["token"] as? String, !token.isEmpty, t == token, let tool = d["tool"] as? String {
            reply = model.assistantCall(tool, d["args"] as? [String: Any] ?? [:])
        }
        var out = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{\"ok\":false}".utf8)
        out.append(10)
        c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
    }
}

extension AppModel {
    private func onMain<T>(_ f: () -> T) -> T { DispatchQueue.main.sync(execute: f) }
    private func pause(_ ms: Int) { Thread.sleep(forTimeInterval: Double(ms) / 1000) }

    /// Runs one tool for an assistant. Called off the main thread.
    func assistantCall(_ tool: String, _ a: [String: Any]) -> [String: Any] {
        func fail(_ text: String) -> [String: Any] { ["ok": false, "text": text] }
        func ok(_ text: String) -> [String: Any] { ["ok": true, "text": text] }
        let access = onMain { assistantAccess }
        guard access != .off else { return fail("Assistant access is off in unafk.") }
        if AssistantLink.controlTools.contains(tool), access != .control {
            return fail("unafk lets assistants see the screen only. The user can change that under Assistants in unafk.")
        }
        func num(_ k: String) -> Double? { (a[k] as? NSNumber)?.doubleValue }

        // The session and the picture size, for the tools that need a screen.
        let s = onMain { session }
        let frame = latestFrame()
        func spot(_ kx: String, _ ky: String) -> (Double, Double)? {
            guard let x = num(kx), let y = num(ky), let frame else { return nil }
            let (w, h) = Snapshot.fitted(CVPixelBufferGetWidth(frame), CVPixelBufferGetHeight(frame), maxWidth: AssistantLink.maxWidth)
            let fx = x / Double(w), fy = y / Double(h)
            guard fx >= 0, fx <= 1, fy >= 0, fy <= 1 else { return nil }
            return (fx, fy)
        }
        let noScreen = "No computer is on screen in unafk. Use status to see the computers, then connect."
        func note(_ text: String) { DispatchQueue.main.async { self.assistantNote = text } }

        switch tool {
        case "status":
            return ok(onMain { assistantStatus() })

        case "connect":
            guard let want = (a["computer"] as? String)?.lowercased(), !want.isEmpty else { return fail("connect needs a computer name.") }
            let found = onMain { computers.first { $0.name.lowercased() == want && $0.answers == true } }
            guard let c = found else { return fail("No computer called \(want) runs the host. Use status to see the names.") }
            let display = UInt32(num("screen") ?? 0)
            onMain { connect(c.address, display: display) }
            for _ in 0..<60 {
                pause(250)
                let (live, inSession, status) = onMain { (self.live, self.inSession, self.status) }
                if live, latestFrame() != nil { note("Assistant connected to \(c.name)"); return ok("Connected to \(c.name). " + onMain { assistantStatus() }) }
                if !inSession { break }
                if !status.isEmpty, onMain({ self.connected == nil }) { return fail("Could not connect: \(status)") }
            }
            return fail("No picture from \(c.name) yet.")

        case "disconnect":
            onMain { disconnect() }
            return ok("Disconnected.")

        case "screenshot":
            guard s != nil else { return fail(noScreen) }
            // A frame from after the last action, if one comes; a still
            // screen sends none, and then the newest is what it looks like.
            pause(250)
            guard let pb = latestFrame(), let shot = Snapshot.jpeg(pb, maxWidth: AssistantLink.maxWidth) else { return fail("No picture yet.") }
            return ["ok": true, "image": shot.data.base64EncodedString(), "mime": "image/jpeg",
                    "text": "\(shot.w)×\(shot.h). Positions for click, move, drag and scroll are pixels in this picture."]

        case "move", "click":
            guard let s else { return fail(noScreen) }
            guard let (x, y) = spot("x", "y") else { return fail("\(tool) needs x and y inside the last screenshot.") }
            s.move(x: x, y: y)
            if tool == "move" { note("Assistant moved the pointer"); return ok("Moved.") }
            let name = (a["button"] as? String ?? "left").lowercased()
            guard let b = ["left": 0, "right": 1, "middle": 2][name] else { return fail("button is left, right or middle.") }
            pause(40)
            for _ in 0..<((a["double"] as? Bool ?? false) ? 2 : 1) {
                s.button(b, down: true, x: x, y: y)
                pause(40)
                s.button(b, down: false, x: x, y: y)
                pause(60)
            }
            note("Assistant clicked")
            return ok("Clicked. Take a screenshot to see the result.")

        case "drag":
            guard let s else { return fail(noScreen) }
            guard let (x1, y1) = spot("x1", "y1"), let (x2, y2) = spot("x2", "y2") else { return fail("drag needs x1, y1, x2, y2 inside the last screenshot.") }
            s.move(x: x1, y: y1)
            pause(40)
            s.button(0, down: true, x: x1, y: y1)
            for i in 1...12 {
                pause(20)
                let f = Double(i) / 12
                s.move(x: x1 + (x2 - x1) * f, y: y1 + (y2 - y1) * f)
            }
            pause(40)
            s.button(0, down: false, x: x2, y: y2)
            note("Assistant dragged")
            return ok("Dragged.")

        case "scroll":
            guard let s else { return fail(noScreen) }
            if let (x, y) = spot("x", "y") { s.move(x: x, y: y); pause(40) }
            s.scroll(dx: num("dx") ?? 0, dy: num("dy") ?? 0)
            note("Assistant scrolled")
            return ok("Scrolled.")

        case "type":
            guard let s else { return fail(noScreen) }
            guard let text = a["text"] as? String, !text.isEmpty else { return fail("type needs text.") }
            var chunk = ""
            for ch in text {
                chunk.append(ch)
                if chunk.count >= 20 { s.text(chunk); chunk = ""; pause(30) }
            }
            if !chunk.isEmpty { s.text(chunk) }
            pause(30)
            note("Assistant typed")
            return ok("Typed \(text.count) characters.")

        case "key":
            guard let s else { return fail(noScreen) }
            guard let keys = a["keys"] as? String, let presses = Keys.combo(keys) else {
                return fail("Unknown key or shortcut. Examples: enter, esc, tab, cmd+space, ctrl+alt+t, f5.")
            }
            for p in presses {
                s.key(p.code, down: p.down, meta: p.meta)
                pause(25)
            }
            note("Assistant pressed \(keys)")
            return ok("Pressed \(keys).")

        default:
            return fail("Unknown tool.")
        }
    }

    /// What an assistant is told about the app: main thread only.
    private func assistantStatus() -> String {
        var lines = ["Assistant access: \(assistantAccess == .control ? "see and control" : "see only")."]
        if live, let pb = latestFrame() {
            let (w, h) = Snapshot.fitted(CVPixelBufferGetWidth(pb), CVPixelBufferGetHeight(pb), maxWidth: AssistantLink.maxWidth)
            let os = computers.first { $0.address == connected }?.os ?? ""
            lines.append("On screen: \(sessionName)\(os.isEmpty ? "" : " (\(os))")\(displayName.isEmpty ? "" : ", screen \(displayName)"). Screenshots are \(w)×\(h).")
        } else {
            lines.append("No computer is on screen.")
        }
        let ready = computers.filter { $0.answers == true }
        lines.append("Computers that can be opened: " + (ready.isEmpty ? "none" : ready.map { "\($0.name) (\($0.os))" }.joined(separator: ", ")) + ".")
        return lines.joined(separator: "\n")
    }

    // MARK: Setting up an assistant

    static var assistantCommand: [String] { [Bundle.main.executablePath ?? "unafk-mac", "mcp"] }

    static var assistantConfig: String {
        let d: [String: Any] = ["mcpServers": ["unafk": ["command": assistantCommand[0], "args": ["mcp"]]]]
        let data = (try? JSONSerialization.data(withJSONObject: d, options: [.prettyPrinted, .withoutEscapingSlashes])) ?? Data()
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// Adds unafk to Claude Code or Codex with that tool's own command, so
    /// its settings are never read or written here.
    func addAssistant(_ cli: String) {
        let home = NSHomeDirectory()
        let places = ["\(home)/.claude/local/\(cli)", "\(home)/.local/bin/\(cli)", "/opt/homebrew/bin/\(cli)", "/usr/local/bin/\(cli)", "\(home)/.npm-global/bin/\(cli)"]
        guard let path = places.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            assistantNote = "Could not find \(cli) on this Mac. Copy the setup instead."
            return
        }
        let args = cli == "claude" ? ["mcp", "add", "--scope", "user", "unafk", "--"] + AppModel.assistantCommand
            : ["mcp", "add", "unafk", "--"] + AppModel.assistantCommand
        DispatchQueue.global().async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
            p.currentDirectoryURL = URL(fileURLWithPath: home)
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
            p.environment = env
            let out = Pipe()
            p.standardOutput = out
            p.standardError = out
            p.standardInput = FileHandle.nullDevice
            var text = "Could not run \(cli)."
            if (try? p.run()) != nil {
                let said = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                p.waitUntilExit()
                let name = cli == "claude" ? "Claude Code" : "Codex"
                text = p.terminationStatus == 0 ? "Added to \(name). Start a new session there to use it."
                    : said.contains("already exists") ? "\(name) already has unafk."
                    : "\(name) said no: " + (said.split(separator: "\n").first.map(String.init) ?? "no reason given")
            }
            DispatchQueue.main.async { self.assistantNote = text }
        }
    }
}
