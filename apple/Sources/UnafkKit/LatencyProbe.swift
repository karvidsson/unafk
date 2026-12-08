import CoreVideo
import Foundation

/// Measures the whole loop from input to picture without help from the host:
/// it moves the computer's pointer to a spot and times how long it takes for
/// the picture at that spot to change.
///
/// The result covers the network both ways, the host injecting the event, the
/// screen being captured and encoded, and (for `decoded_ms`) this client's
/// framing and decoding. It needs the pointer to be in the picture, and it
/// really moves the pointer on the computer.
public final class LatencyProbe {
    public struct Sample {
        /// Input sent → the changed frame's last byte arrived.
        public var arrivedMs: Double
        /// Input sent → that frame was decoded and could be shown.
        public var decodedMs: Double
    }

    private weak var session: StreamSession?
    private let q = DispatchQueue(label: "unafk.probe")
    private let lock = NSLock()
    private var latest: CVPixelBuffer?
    private var baseline: [UInt8]?
    private var target = (x: 0.0, y: 0.0)
    private var sentNs: UInt64 = 0
    private var armed = false
    private var round = 0
    private var samples = [Sample]()
    private var misses = 0
    private var remaining = 0
    private var done: (([Sample], Int) -> Void)?

    private let spots = [(x: 0.35, y: 0.5), (x: 0.65, y: 0.5)]
    private let settle = 0.4   // seconds between samples, for the picture to come to rest
    private let timeout = 1.5

    public init(session: StreamSession) {
        self.session = session
        session.probe = self
    }

    /// Takes `count` samples and reports them with the number of tries that
    /// saw no change in time.
    public func run(count: Int, completion: @escaping ([Sample], Int) -> Void) {
        q.async { [self] in
            guard remaining == 0 else { return }
            samples = []
            misses = 0
            remaining = count
            done = completion
            session?.move(x: spots[0].x, y: spots[0].y)
            q.asyncAfter(deadline: .now() + settle + 0.3) { self.next() }
        }
    }

    private func next() {
        guard let session, remaining > 0 else {
            finish()
            return
        }
        round += 1
        let mine = round
        let spot = spots[round % 2]
        lock.lock()
        target = spot
        baseline = latest.map { patch($0, spot) }
        guard baseline != nil else {
            lock.unlock()
            misses += 1
            remaining -= 1
            q.asyncAfter(deadline: .now() + settle) { self.next() }
            return
        }
        sentNs = nowNs()
        armed = true
        lock.unlock()
        session.move(x: spot.x, y: spot.y)
        q.asyncAfter(deadline: .now() + timeout) { [self] in
            lock.lock()
            let late = armed && round == mine
            if late { armed = false }
            lock.unlock()
            if late {
                misses += 1
                session.log.event("probe", ["miss": true])
                remaining -= 1
                next()
            }
        }
    }

    /// Called by the session for every decoded frame.
    func frame(_ pb: CVPixelBuffer, _ t: FrameTiming) {
        lock.lock()
        latest = pb
        guard armed, t.arrivedNs > sentNs, let base = baseline, changed(base, patch(pb, target)) else {
            lock.unlock()
            return
        }
        armed = false
        let s = Sample(arrivedMs: ms(sentNs, t.arrivedNs), decodedMs: ms(sentNs, t.decodedNs))
        lock.unlock()
        q.async { [self] in
            samples.append(s)
            session?.log.event("probe", ["arrived_ms": s.arrivedMs, "decoded_ms": s.decodedMs])
            remaining -= 1
            q.asyncAfter(deadline: .now() + settle) { self.next() }
        }
    }

    private func finish() {
        var a = Series(), d = Series()
        for s in samples { a.add(s.arrivedMs); d.add(s.decodedMs) }
        var min: [String: Any] = [:]
        if !samples.isEmpty { min = ["arrived_min": a.v.min()!, "decoded_min": d.v.min()!] }
        session?.log.event("probe_summary", ["samples": samples.count, "misses": misses,
                                             "arrived_ms": a.full, "decoded_ms": d.full].merging(min) { x, _ in x })
        let cb = done
        done = nil
        cb?(samples, misses)
    }

    /// A square of pixels where the pointer will be drawn. The pointer's tip
    /// is its top left corner, so the square reaches mostly right and down.
    private func patch(_ pb: CVPixelBuffer, _ at: (x: Double, y: Double)) -> [UInt8] {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return [] }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), stride = CVPixelBufferGetBytesPerRow(pb)
        let size = min(max(24, h / 30), w, h)
        let x0 = min(max(0, Int(at.x * Double(w)) - size / 4), w - size)
        let y0 = min(max(0, Int(at.y * Double(h)) - size / 4), h - size)
        var out = [UInt8](repeating: 0, count: size * size * 4)
        out.withUnsafeMutableBytes { dst in
            for row in 0..<size {
                memcpy(dst.baseAddress! + row * size * 4, base + (y0 + row) * stride + x0 * 4, size * 4)
            }
        }
        return out
    }

    /// True when enough pixels differ clearly: a pointer arriving, not the
    /// encoder refining a still picture.
    private func changed(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count, !a.isEmpty else { return false }
        var n = 0
        var i = 0
        while i < a.count {
            if abs(Int(a[i]) - Int(b[i])) > 40 || abs(Int(a[i + 1]) - Int(b[i + 1])) > 40 || abs(Int(a[i + 2]) - Int(b[i + 2])) > 40 { n += 1 }
            i += 4
        }
        return n >= max(8, a.count / 4 / 100)
    }
}
