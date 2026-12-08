import Foundation

/// Key names for scripts, as the Android key codes hosts expect.
public enum Keys {
    public static let shift = 0x1, alt = 0x2, ctrl = 0x1000, meta = 0x10000

    /// Modifier names → (Android key code, Android meta bit).
    static let modifiers: [String: (Int, Int)] = [
        "shift": (59, shift), "alt": (57, alt), "option": (57, alt), "opt": (57, alt),
        "ctrl": (113, ctrl), "control": (113, ctrl),
        "cmd": (117, meta), "command": (117, meta), "meta": (117, meta), "super": (117, meta), "win": (117, meta),
    ]

    static let named: [String: Int] = [
        "enter": 66, "return": 66, "esc": 111, "escape": 111, "tab": 61, "space": 62,
        "backspace": 67, "delete": 112, "del": 112,
        "up": 19, "down": 20, "left": 21, "right": 22,
        "home": 122, "end": 123, "pageup": 92, "pagedown": 93,
        "minus": 69, "-": 69, "equals": 70, "=": 70, "comma": 55, ",": 55, "period": 56, ".": 56,
        "slash": 76, "/": 76, "backslash": 73, "\\": 73, "semicolon": 74, ";": 74,
        "quote": 75, "'": 75, "grave": 68, "`": 68, "[": 71, "]": 72,
    ]

    /// The Android key code for a key name: a letter, a digit, f1–f12, or a
    /// name such as "enter".
    public static func code(_ name: String) -> Int? {
        let n = name.lowercased()
        if let c = named[n] { return c }
        if n.count == 1, let u = n.unicodeScalars.first {
            if u.value >= 97, u.value <= 122 { return 29 + Int(u.value - 97) }
            if u.value >= 48, u.value <= 57 { return 7 + Int(u.value - 48) }
        }
        if n.hasPrefix("f"), let k = Int(n.dropFirst()), k >= 1, k <= 12 { return 130 + k }
        return nil
    }

    /// One step of pressing a key combination.
    public struct Press: Equatable {
        public var code: Int
        public var down: Bool
        public var meta: Int
        public init(code: Int, down: Bool, meta: Int) {
            self.code = code
            self.down = down
            self.meta = meta
        }
    }

    /// Turns "cmd+shift+p" into the presses and releases that make it, in
    /// order. Nil if a name is not known. A lone modifier ("cmd") is a tap of
    /// that key.
    public static func combo(_ s: String) -> [Press]? {
        let parts = s.split(separator: "+", omittingEmptySubsequences: false).map { String($0).lowercased() }
        guard !parts.isEmpty, !parts.contains("") || s == "+" else { return nil }
        var mods = [(Int, Int)]()
        var key: Int?
        for (i, p) in parts.enumerated() {
            if let m = modifiers[p] {
                mods.append(m)
            } else if i == parts.count - 1, let c = code(p) {
                key = c
            } else {
                return nil
            }
        }
        var out = [Press]()
        var state = 0
        for (c, bit) in mods {
            state |= bit
            out.append(Press(code: c, down: true, meta: state))
        }
        if let key {
            out.append(Press(code: key, down: true, meta: state))
            out.append(Press(code: key, down: false, meta: state))
        }
        for (c, bit) in mods.reversed() {
            state &= ~bit
            out.append(Press(code: c, down: false, meta: state))
        }
        return out
    }
}
