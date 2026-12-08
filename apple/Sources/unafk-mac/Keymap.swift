import AppKit

/// Hosts expect Android key codes (see host/keymap_darwin.go, which this
/// table is the other direction of). Both describe key positions, so the
/// computer's own layout decides which character a key produces.
enum Keymap {
    // Android key code : macOS virtual key code
    private static let androidToMac: [Int: UInt16] = [
        29: 0, 30: 11, 31: 8, 32: 2, 33: 14, 34: 3, 35: 5, 36: 4, 37: 34, 38: 38,
        39: 40, 40: 37, 41: 46, 42: 45, 43: 31, 44: 35, 45: 12, 46: 15, 47: 1,
        48: 17, 49: 32, 50: 9, 51: 13, 52: 7, 53: 16, 54: 6,
        7: 29, 8: 18, 9: 19, 10: 20, 11: 21, 12: 23, 13: 22, 14: 26, 15: 28, 16: 25,
        55: 43, 56: 47, 68: 50, 69: 27, 70: 24, 71: 33, 72: 30, 73: 42, 74: 41, 75: 39, 76: 44,
        66: 36, 67: 51, 112: 117, 61: 48, 62: 49, 111: 53,
        19: 126, 20: 125, 21: 123, 22: 124,
        122: 115, 123: 119, 92: 116, 93: 121,
        59: 56, 60: 60, 57: 58, 58: 61, 113: 59, 114: 62, 117: 55, 118: 54, 115: 57,
        131: 122, 132: 120, 133: 99, 134: 118, 135: 96, 136: 97,
        137: 98, 138: 100, 139: 101, 140: 109, 141: 103, 142: 111,
    ]

    private static let macToAndroid: [UInt16: Int] = {
        var m = [UInt16: Int]()
        for (a, k) in androidToMac { m[k] = a }
        return m
    }()

    static func android(_ macKey: UInt16) -> Int? { macToAndroid[macKey] }

    /// Android meta state for the held modifiers.
    static func meta(_ f: NSEvent.ModifierFlags) -> Int {
        (f.contains(.shift) ? 0x1 : 0) | (f.contains(.option) ? 0x2 : 0)
            | (f.contains(.control) ? 0x1000 : 0) | (f.contains(.command) ? 0x10000 : 0)
    }

    /// The modifier flag a modifier key stands for, to tell press from release.
    static func modifier(_ macKey: UInt16) -> NSEvent.ModifierFlags? {
        switch macKey {
        case 56, 60: return .shift
        case 59, 62: return .control
        case 58, 61: return .option
        case 55, 54: return .command
        case 57: return .capsLock
        default: return nil
        }
    }
}
