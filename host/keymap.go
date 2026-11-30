package main

// keymap translates Android KeyEvent key codes to macOS virtual key codes.
// Both describe physical key positions, so the Mac's own keyboard layout
// decides which character a key produces.
var keymap = map[int]int{
	// letters: Android A=29 … Z=54
	29: 0, 30: 11, 31: 8, 32: 2, 33: 14, 34: 3, 35: 5, 36: 4, 37: 34, 38: 38,
	39: 40, 40: 37, 41: 46, 42: 45, 43: 31, 44: 35, 45: 12, 46: 15, 47: 1,
	48: 17, 49: 32, 50: 9, 51: 13, 52: 7, 53: 16, 54: 6,
	// digits: Android 0=7 … 9=16
	7: 29, 8: 18, 9: 19, 10: 20, 11: 21, 12: 23, 13: 22, 14: 26, 15: 28, 16: 25,
	// punctuation
	55: 43, 56: 47, 68: 50, 69: 27, 70: 24, 71: 33, 72: 30, 73: 42, 74: 41, 75: 39, 76: 44,
	// editing and navigation
	66: 36, 67: 51, 112: 117, 61: 48, 62: 49, 111: 53,
	19: 126, 20: 125, 21: 123, 22: 124,
	122: 115, 123: 119, 92: 116, 93: 121,
	// modifiers: shift, alt (option), ctrl, meta (command), caps lock
	59: 56, 60: 60, 57: 58, 58: 61, 113: 59, 114: 62, 117: 55, 118: 54, 115: 57,
	// F1–F12
	131: 122, 132: 120, 133: 99, 134: 118, 135: 96, 136: 97,
	137: 98, 138: 100, 139: 101, 140: 109, 141: 103, 142: 111,
}
