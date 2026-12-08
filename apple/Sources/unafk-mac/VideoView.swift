import AVFoundation
import AppKit
import UnafkKit

/// Shows the stream and turns the Mac's mouse and keyboard into input for the
/// computer at the other end.
final class VideoView: NSView {
    weak var session: StreamSession?

    private let picture = CALayer()
    private var size = CGSize(width: 16, height: 9)
    private let lock = NSLock()
    private var waiting: (CVPixelBuffer, FrameTiming)?
    private var scheduled = false
    private var held = Set<UInt16>()
    private var last = CGPoint(x: 0.5, y: 0.5)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        picture.contentsGravity = .resizeAspect
        picture.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(picture)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        picture.frame = bounds
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    /// Called from the decoder's thread. Only the newest frame is kept: a
    /// remote desktop should show the present, not work through a backlog.
    func show(_ pb: CVPixelBuffer, _ t: FrameTiming) {
        lock.lock()
        if waiting != nil { session?.metrics.skipped() }
        waiting = (pb, t)
        let go = !scheduled
        scheduled = true
        lock.unlock()
        guard go else { return }
        DispatchQueue.main.async { [self] in
            lock.lock()
            let f = waiting
            waiting = nil
            scheduled = false
            lock.unlock()
            // A frame decoded just before disconnecting must not come back
            // after the picture was cleared.
            guard let (pb, t) = f, session != nil else { return }
            size = CGSize(width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb))
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            picture.contents = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue()
            CATransaction.commit()
            session?.metrics.shown(decodedNs: t.decodedNs, atNs: nowNs())
        }
    }

    func clear() {
        picture.contents = nil
        releaseKeys()
    }

    // MARK: Mouse

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Where the pointer is within the picture, 0–1. Outside the picture the
    /// values go beyond that range, which hosts accept during a drag.
    private func spot(_ e: NSEvent) -> CGPoint {
        let r = AVMakeRect(aspectRatio: size, insideRect: bounds)
        let p = convert(e.locationInWindow, from: nil)
        guard r.width > 0, r.height > 0 else { return last }
        last = CGPoint(x: (p.x - r.minX) / r.width, y: 1 - (p.y - r.minY) / r.height)
        return last
    }

    private func move(_ e: NSEvent) {
        let p = spot(e)
        session?.move(x: p.x, y: p.y)
    }

    private func button(_ b: Int, _ down: Bool, _ e: NSEvent) {
        if down { window?.makeFirstResponder(self) }
        let p = spot(e)
        session?.button(b, down: down, x: p.x, y: p.y)
    }

    override func mouseMoved(with e: NSEvent) {
        let p = spot(e)
        if p.x >= 0, p.x <= 1, p.y >= 0, p.y <= 1 { session?.move(x: p.x, y: p.y) }
    }
    override func mouseDragged(with e: NSEvent) { move(e) }
    override func rightMouseDragged(with e: NSEvent) { move(e) }
    override func otherMouseDragged(with e: NSEvent) { move(e) }
    override func mouseDown(with e: NSEvent) { button(0, true, e) }
    override func mouseUp(with e: NSEvent) { button(0, false, e) }
    override func rightMouseDown(with e: NSEvent) { button(1, true, e) }
    override func rightMouseUp(with e: NSEvent) { button(1, false, e) }
    override func otherMouseDown(with e: NSEvent) { button(2, true, e) }
    override func otherMouseUp(with e: NSEvent) { button(2, false, e) }

    override func scrollWheel(with e: NSEvent) {
        let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 10
        if e.scrollingDeltaX != 0 || e.scrollingDeltaY != 0 {
            session?.scroll(dx: e.scrollingDeltaX * k, dy: e.scrollingDeltaY * k)
        }
    }

    // MARK: Keyboard

    /// True while typing belongs to the other computer: connected, and this
    /// view was clicked last.
    var takesKeys: Bool { session != nil && window?.isKeyWindow == true && window?.firstResponder === self }

    /// Handles a key event from the app's event monitor. The monitor is used
    /// rather than keyDown/keyUp because AppKit does not deliver key releases
    /// while ⌘ is held, and would act on ⌘ shortcuts itself.
    func key(_ e: NSEvent) {
        guard let session, let code = Keymap.android(e.keyCode) else { return }
        var down = e.type == .keyDown
        if e.type == .flagsChanged {
            guard let flag = Keymap.modifier(e.keyCode) else { return }
            down = e.modifierFlags.contains(flag)
        }
        if down { held.insert(e.keyCode) } else { held.remove(e.keyCode) }
        session.key(code, down: down, meta: Keymap.meta(e.modifierFlags))
    }

    /// Lifts every key still held, so the computer is not left with a stuck
    /// modifier when this window loses the keyboard.
    func releaseKeys() {
        for k in held { if let code = Keymap.android(k) { session?.key(code, down: false, meta: 0) } }
        held.removeAll()
    }

    override func resignFirstResponder() -> Bool {
        releaseKeys()
        return true
    }
}
