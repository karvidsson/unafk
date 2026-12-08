import AVFoundation
import Foundation
import Network

/// Plays the computer's sound: 48 kHz stereo 16-bit PCM on its own connection.
public final class HostAudio {
    private let q = DispatchQueue(label: "unafk.audio")
    private var conn: NWConnection?
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    private var carry = Data()
    private var queued = 0 // frames scheduled and not yet played
    private let lock = NSLock()

    public init() {}

    public func start(host: String) {
        q.async { [self] in
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            guard (try? engine.start()) != nil else { return }
            player.play()
            let tcp = NWProtocolTCP.Options()
            tcp.noDelay = true
            let c = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: unafkPort)!,
                                 using: NWParameters(tls: nil, tcp: tcp))
            conn = c
            c.stateUpdateHandler = { [weak self] st in
                if case .ready = st {
                    c.send(content: "{\"audio\":true}\n".data(using: .utf8), completion: .contentProcessed { _ in })
                    self?.receive()
                }
            }
            c.start(queue: q)
        }
    }

    public func stop() {
        q.async { [self] in
            conn?.cancel()
            conn = nil
            player.stop()
            engine.stop()
        }
    }

    private func receive() {
        conn?.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, complete, error in
            guard let self, self.conn != nil else { return }
            if let data { self.play(data) }
            if complete || error != nil { return }
            self.receive()
        }
    }

    private func play(_ data: Data) {
        carry.append(data)
        let frames = carry.count / 4
        guard frames > 0 else { return }
        lock.lock()
        let backlog = queued
        lock.unlock()
        // More than a quarter of a second waiting means we are falling
        // behind: drop this piece instead of playing ever later.
        if backlog < 12000, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) {
            buf.frameLength = AVAudioFrameCount(frames)
            let l = buf.floatChannelData![0], r = buf.floatChannelData![1]
            carry.withUnsafeBytes { raw in
                let s = raw.bindMemory(to: Int16.self)
                for i in 0..<frames {
                    l[i] = Float(Int16(littleEndian: s[2 * i])) / 32768
                    r[i] = Float(Int16(littleEndian: s[2 * i + 1])) / 32768
                }
            }
            lock.lock(); queued += frames; lock.unlock()
            player.scheduleBuffer(buf) { [weak self] in
                guard let self else { return }
                self.lock.lock(); self.queued -= frames; self.lock.unlock()
            }
        }
        carry.removeFirst(frames * 4)
    }
}
