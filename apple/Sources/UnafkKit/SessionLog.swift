import Foundation

/// One session's log: a file of JSON lines, one event per line. Each line has
/// "ev" (what happened) and "t" (seconds since the session began).
///
/// Events: start, connected, header, first_frame, stats (every second),
/// probe, probe_summary, summary, end, error.
public final class SessionLog {
    public let url: URL?
    private let handle: FileHandle?
    private let echo: Bool
    private let t0 = nowNs()
    private let lock = NSLock()

    public static var directory: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/unafk-client", isDirectory: true)
    }

    /// - Parameters:
    ///   - path: where to write; nil picks a new file in `directory`.
    ///   - echo: also print every line to standard output.
    public init(host: String, path: String? = nil, echo: Bool = false) {
        self.echo = echo
        var u: URL
        if let path {
            u = URL(fileURLWithPath: path)
        } else {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyyMMdd-HHmmss"
            let safe = String(host.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" ? $0 : "_" })
            u = SessionLog.directory.appendingPathComponent("\(f.string(from: Date()))-\(safe).jsonl")
        }
        try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: u.path, contents: nil)
        handle = try? FileHandle(forWritingTo: u)
        url = handle == nil ? nil : u
    }

    public func event(_ ev: String, _ fields: [String: Any] = [:]) {
        let head = "{\"ev\":" + jsonLine(ev) + String(format: ",\"t\":%.3f", Double(nowNs() - t0) / 1e9)
        let line = (fields.isEmpty ? head + "}" : head + "," + jsonLine(fields).dropFirst()) + "\n"
        lock.lock()
        handle?.write(line.data(using: .utf8)!)
        if echo { FileHandle.standardOutput.write(line.data(using: .utf8)!) }
        lock.unlock()
    }

    public func close() {
        lock.lock()
        try? handle?.close()
        lock.unlock()
    }
}
