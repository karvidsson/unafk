import Foundation
import Network

/// The short requests a host answers with one JSON line and then closes.
public enum HostCommand {
    public struct Reply {
        public var line: Data
        /// Time to open the connection: about one network round trip.
        public var connectMs: Double
        /// Time until the answer was here.
        public var totalMs: Double
    }

    public struct Failure: Error, LocalizedError {
        public var errorDescription: String?
    }

    public static func send(host: String, line: String, timeout: TimeInterval = 8,
                            completion: @escaping (Result<Reply, Error>) -> Void) {
        let q = DispatchQueue(label: "unafk.command")
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let c = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: unafkPort)!,
                             using: NWParameters(tls: nil, tcp: tcp))
        let t0 = nowNs()
        var connectMs = 0.0
        var buf = Data()
        var finished = false
        func finish(_ r: Result<Reply, Error>) {
            if finished { return }
            finished = true
            c.cancel()
            completion(r)
        }
        func read() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, complete, error in
                if let data { buf.append(data) }
                if let nl = buf.firstIndex(of: 0x0A) {
                    finish(.success(Reply(line: buf[buf.startIndex..<nl], connectMs: connectMs, totalMs: ms(t0, nowNs()))))
                } else if complete || error != nil {
                    finish(.failure(Failure(errorDescription: "No answer from \(host).")))
                } else {
                    read()
                }
            }
        }
        c.stateUpdateHandler = { st in
            switch st {
            case .ready:
                connectMs = ms(t0, nowNs())
                c.send(content: (line + "\n").data(using: .utf8), completion: .contentProcessed { _ in })
                read()
            case .failed(let e), .waiting(let e):
                finish(.failure(Failure(errorDescription: "Could not reach \(host): \(e.localizedDescription)")))
            default: break
            }
        }
        q.asyncAfter(deadline: .now() + timeout) {
            finish(.failure(Failure(errorDescription: "\(host) did not answer in time.")))
        }
        c.start(queue: q)
    }

    /// Sends a display request ("displays", "add", "remove", "main") and
    /// reports the display list that comes back.
    public static func displays(host: String, line: String = "{\"cmd\":\"displays\"}", timeout: TimeInterval = 8,
                                completion: @escaping (Result<([HostDisplay], Reply), Error>) -> Void) {
        send(host: host, line: line, timeout: timeout) { r in
            switch r {
            case .failure(let e): completion(.failure(e))
            case .success(let reply):
                if let l = try? JSONDecoder().decode(DisplayList.self, from: reply.line) {
                    completion(.success((l.displays, reply)))
                } else if let h = try? JSONDecoder().decode(StreamHeader.self, from: reply.line), let e = h.error {
                    completion(.failure(Failure(errorDescription: e == "paused" ? "The host is paused on that computer." : e)))
                } else {
                    completion(.failure(Failure(errorDescription: "\(host) sent something that is not an unafk answer.")))
                }
            }
        }
    }
}
