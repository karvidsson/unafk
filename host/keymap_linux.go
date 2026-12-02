package main

// keymap translates Android KeyEvent key codes to Linux evdev key codes.
// Both describe physical key positions, so the computer's own keyboard layout
// decides which character a key produces.
var keymap = map[int]int{
	// letters: Android A=29 … Z=54
	29: 30, 30: 48, 31: 46, 32: 32, 33: 18, 34: 33, 35: 34, 36: 35, 37: 23, 38: 36,
	39: 37, 40: 38, 41: 50, 42: 49, 43: 24, 44: 25, 45: 16, 46: 19, 47: 31,
	48: 20, 49: 22, 50: 47, 51: 17, 52: 45, 53: 21, 54: 44,
	// digits: Android 0=7 … 9=16
	7: 11, 8: 2, 9: 3, 10: 4, 11: 5, 12: 6, 13: 7, 14: 8, 15: 9, 16: 10,
	// punctuation
	55: 51, 56: 52, 68: 41, 69: 12, 70: 13, 71: 26, 72: 27, 73: 43, 74: 39, 75: 40, 76: 53,
	// editing and navigation
	66: 28, 160: 96, 67: 14, 112: 111, 61: 15, 62: 57, 111: 1, 124: 110,
	19: 103, 20: 108, 21: 105, 22: 106,
	122: 102, 123: 107, 92: 104, 93: 109,
	// modifiers: shift, alt, ctrl, meta (super), caps lock
	59: 42, 60: 54, 57: 56, 58: 100, 113: 29, 114: 97, 117: 125, 118: 126, 115: 58,
	// F1–F12
	131: 59, 132: 60, 133: 61, 134: 62, 135: 63, 136: 64,
	137: 65, 138: 66, 139: 67, 140: 68, 141: 87, 142: 88,
	// media and system
	24: 115, 25: 114, 164: 113, 85: 164, 120: 99,
}
