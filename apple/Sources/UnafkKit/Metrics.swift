import Foundation

/// What is known about one frame, in the order it happens.
public struct FrameTiming {
    public var index = 0
    public var bytes = 0
    public var key = false
    /// When the frame's last byte came off the network.
    public var arrivedNs: UInt64 = 0
    /// When the frame was known to be complete and went to the decoder. In an
    /// Annex B stream a frame only ends where the next one starts, so this can
    /// be a whole frame later than `arrivedNs`.
    public var submittedNs: UInt64 = 0
    public var decodedNs: UInt64 = 0
    /// Time since the previous frame arrived.
    public var gapMs: Double = 0
}

struct Series {
    var v = [Double]()
    mutating func add(_ x: Double) { v.append(x) }
    var avg: Double { v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count) }
    var max: Double { v.max() ?? 0 }
    func pct(_ p: Double) -> Double {
        if v.isEmpty { return 0 }
        let s = v.sorted()
        return s[Swift.min(s.count - 1, Int((Double(s.count) * p).rounded(.down)))]
    }
    var short: [String: Any] { ["avg": avg, "p95": pct(0.95), "max": max] }
    var full: [String: Any] { ["avg": avg, "p50": pct(0.5), "p95": pct(0.95), "p99": pct(0.99), "max": max, "n": v.count] }
}

/// Collects per-frame timings, writes a "stats" line every second and a
/// "summary" at the end.
///
/// Fields, all in milliseconds unless named otherwise:
/// - gap_ms: time between frames arriving. Its spread is the stream's jitter.
/// - wait_ms: how long a complete frame waited for the next one to start
///   before it could be decoded (the cost of Annex B framing).
/// - decode_ms: time in the decoder.
/// - show_ms: from decoded to handed to the screen (app only).
public final class Metrics {
    private let lock = NSLock()
    private let log: SessionLog
    private var timer: DispatchSourceTimer?
    private var startNs: UInt64 = 0
    private var firstFrame = false

    private struct Bucket {
        var frames = 0, keys = 0, bytes = 0, maxBytes = 0, errors = 0, shown = 0, skipped = 0
        var gap = Series(), wait = Series(), decode = Series(), show = Series()
    }
    private var cur = Bucket()
    private var all = Bucket()
    private var lastTick: UInt64 = 0

    /// Called on a background queue after each "stats" line.
    public var onStats: (([String: Any]) -> Void)?

    init(log: SessionLog) { self.log = log }

    func begin(at: UInt64) {
        startNs = at
        lastTick = nowNs()
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "unafk.metrics"))
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    func frame(_ f: FrameTiming) {
        lock.lock()
        let isFirst = !firstFrame
        firstFrame = true
        for k in [\Metrics.cur, \Metrics.all] {
            self[keyPath: k].frames += 1
            self[keyPath: k].keys += f.key ? 1 : 0
            self[keyPath: k].bytes += f.bytes
            self[keyPath: k].maxBytes = max(self[keyPath: k].maxBytes, f.bytes)
            if f.index > 0 { self[keyPath: k].gap.add(f.gapMs) }
            self[keyPath: k].wait.add(ms(f.arrivedNs, f.submittedNs))
            self[keyPath: k].decode.add(ms(f.submittedNs, f.decodedNs))
        }
        lock.unlock()
        if isFirst {
            log.event("first_frame", ["ms": ms(startNs, f.decodedNs), "bytes": f.bytes, "key": f.key])
        }
    }

    func decodeError() {
        lock.lock(); cur.errors += 1; all.errors += 1; lock.unlock()
    }

    /// The app reports each frame it put on screen, and each it dropped
    /// because a newer one was already waiting.
    public func shown(decodedNs: UInt64, atNs: UInt64) {
        lock.lock()
        cur.shown += 1; all.shown += 1
        cur.show.add(ms(decodedNs, atNs)); all.show.add(ms(decodedNs, atNs))
        lock.unlock()
    }

    public func skipped() {
        lock.lock(); cur.skipped += 1; all.skipped += 1; lock.unlock()
    }

    private func tick() {
        let now = nowNs()
        lock.lock()
        let b = cur
        cur = Bucket()
        let secs = max(0.001, Double(now - lastTick) / 1e9)
        lastTick = now
        lock.unlock()
        var d: [String: Any] = [
            "frames": b.frames, "fps": Double(b.frames) / secs, "kbps": Double(b.bytes) * 8 / 1000 / secs,
            "keys": b.keys, "bytes_max": b.maxBytes, "errors": b.errors,
            "gap_ms": b.gap.short, "wait_ms": b.wait.short, "decode_ms": b.decode.short,
        ]
        if b.shown + b.skipped > 0 {
            d["shown"] = b.shown
            d["skipped"] = b.skipped
            d["show_ms"] = b.show.short
        }
        log.event("stats", d)
        onStats?(d)
    }

    /// Stops the timer and writes the "summary" line. Returns what it wrote.
    @discardableResult
    func finish() -> [String: Any] {
        timer?.cancel()
        timer = nil
        lock.lock()
        let b = all
        lock.unlock()
        let secs = max(0.001, Double(nowNs() - startNs) / 1e9)
        var d: [String: Any] = [
            "seconds": secs, "frames": b.frames, "fps": Double(b.frames) / secs,
            "kbps": Double(b.bytes) * 8 / 1000 / secs, "keys": b.keys, "bytes_max": b.maxBytes,
            "errors": b.errors, "gap_ms": b.gap.full, "wait_ms": b.wait.full, "decode_ms": b.decode.full,
        ]
        if b.shown + b.skipped > 0 {
            d["shown"] = b.shown
            d["skipped"] = b.skipped
            d["show_ms"] = b.show.full
        }
        log.event("summary", d)
        return d
    }
}
