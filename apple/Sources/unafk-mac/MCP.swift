import Foundation
import Network

/// `unafk-mac mcp`: an MCP server on standard input and output. It holds no
/// session of its own; every tool call is handed to the running unafk app,
/// which acts on the computer the user has on screen. That way the user sees
/// what an assistant does, and can stop it by turning access off.
enum MCP {
    static let off = "unafk's assistant access is off, or unafk isn't open. Ask the user to open unafk on this Mac and choose See the screen or See and control under Assistants, then try again."

    static let instructions = """
    unafk shows the screen of another computer the user owns, in the unafk app on this Mac. These tools act through that app, on the computer the user has on screen, and the user watches what happens. Start with status. Take a screenshot before you click, and again after, since windows move. Positions are pixels in the last screenshot. Use type for text and key for shortcuts; on a Mac the main modifier is cmd, on Linux and Windows it is ctrl or super. A screenshot can show private things: do not copy passwords or keys out of it.
    """

    private static func tool(_ name: String, _ about: String, _ props: [String: Any] = [:], required: [String] = [], reads: Bool = false) -> [String: Any] {
        ["name": name, "description": about,
         "inputSchema": ["type": "object", "properties": props, "required": required] as [String: Any],
         "annotations": ["readOnlyHint": reads, "destructiveHint": !reads, "openWorldHint": true]]
    }

    private static let x: [String: Any] = ["type": "number", "description": "Pixels from the left of the last screenshot."]
    private static let y: [String: Any] = ["type": "number", "description": "Pixels from the top of the last screenshot."]

    static let tools: [[String: Any]] = [
        tool("status", "What unafk has on screen, what assistants may do, and the user's computers that can be opened.", reads: true),
        tool("screenshot", "The screen of the computer the user has open in unafk, as a picture.", reads: true),
        tool("connect", "Open one of the user's computers in unafk. Needs See and control.",
             ["computer": ["type": "string", "description": "The computer's name, as status lists it."],
              "screen": ["type": "number", "description": "Screen id; leave out for the main screen."]], required: ["computer"]),
        tool("disconnect", "Close the computer that is on screen in unafk."),
        tool("click", "Click at a position.",
             ["x": x, "y": y, "button": ["type": "string", "enum": ["left", "right", "middle"]],
              "double": ["type": "boolean", "description": "Double-click."]], required: ["x", "y"]),
        tool("move", "Move the pointer without clicking, for hover menus and tooltips.", ["x": x, "y": y], required: ["x", "y"]),
        tool("drag", "Press at one position, move to another and release.",
             ["x1": x, "y1": y, "x2": x, "y2": y], required: ["x1", "y1", "x2", "y2"]),
        tool("scroll", "Scroll at a position, or where the pointer is.",
             ["x": x, "y": y, "dx": ["type": "number", "description": "Sideways."],
              "dy": ["type": "number", "description": "Positive scrolls up, negative down. About 100 is a few lines."]]),
        tool("type", "Type text as it is, where the keyboard focus is.", ["text": ["type": "string"]], required: ["text"]),
        tool("key", "Press a key or a shortcut: enter, esc, tab, backspace, up, f5, cmd+space, ctrl+c, ctrl+alt+t.",
             ["keys": ["type": "string"]], required: ["keys"]),
    ]

    static func run() -> Never {
        while let line = readLine(strippingNewline: true) {
            guard let d = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  let method = d["method"] as? String else { continue }
            guard let id = d["id"] else { continue } // a notification: nothing to answer
            let p = d["params"] as? [String: Any] ?? [:]
            switch method {
            case "initialize":
                reply(id, ["protocolVersion": p["protocolVersion"] as? String ?? "2025-06-18",
                           "capabilities": ["tools": [String: Any]()],
                           "serverInfo": ["name": "unafk", "version": appVersion],
                           "instructions": instructions])
            case "ping":
                reply(id, [String: Any]())
            case "tools/list":
                reply(id, ["tools": tools])
            case "tools/call":
                reply(id, call(p["name"] as? String ?? "", p["arguments"] as? [String: Any] ?? [:]))
            default:
                send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"]])
            }
        }
        exit(0)
    }

    private static func send(_ d: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: d) else { return }
        data.append(10)
        FileHandle.standardOutput.write(data)
    }

    private static func reply(_ id: Any, _ result: [String: Any]) { send(["jsonrpc": "2.0", "id": id, "result": result]) }

    private static func call(_ name: String, _ args: [String: Any]) -> [String: Any] {
        guard tools.contains(where: { $0["name"] as? String == name }) else {
            return ["content": [["type": "text", "text": "Unknown tool."]], "isError": true]
        }
        guard let r = ask(name, args) else { return ["content": [["type": "text", "text": off]], "isError": true] }
        var content = [[String: Any]]()
        if let image = r["image"] as? String { content.append(["type": "image", "data": image, "mimeType": r["mime"] as? String ?? "image/jpeg"]) }
        content.append(["type": "text", "text": r["text"] as? String ?? ""])
        return ["content": content, "isError": !(r["ok"] as? Bool ?? false)]
    }

    /// Hands one call to the running app. Nil when the app is not there or
    /// access is off. The link file is read every time: it changes whenever
    /// access is turned on again.
    private static func ask(_ tool: String, _ args: [String: Any]) -> [String: Any]? {
        guard let data = try? Data(contentsOf: AssistantLink.file),
              let link = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let port = link["port"] as? Int, let token = link["token"] as? String,
              let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)),
              var body = try? JSONSerialization.data(withJSONObject: ["token": token, "tool": tool, "args": args]) else { return nil }
        body.append(10)
        let c = NWConnection(host: "127.0.0.1", port: nwPort, using: .tcp)
        let done = DispatchSemaphore(value: 0)
        var got = Data()
        var result: [String: Any]?
        func finish() { done.signal() }
        func read() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, complete, error in
                if let data { got.append(data) }
                if let nl = got.firstIndex(of: 10) {
                    result = (try? JSONSerialization.jsonObject(with: got.subdata(in: got.startIndex..<nl))) as? [String: Any]
                    finish()
                } else if complete || error != nil {
                    finish()
                } else {
                    read()
                }
            }
        }
        c.stateUpdateHandler = { state in
            switch state {
            case .ready:
                c.send(content: body, completion: .contentProcessed { _ in })
                read()
            case .failed, .waiting: finish()
            default: break
            }
        }
        c.start(queue: DispatchQueue(label: "unafk.mcp"))
        _ = done.wait(timeout: .now() + 40)
        c.cancel()
        return result
    }
}
