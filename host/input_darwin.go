package main

/*
#cgo LDFLAGS: -framework CoreGraphics -framework ApplicationServices
#include <ApplicationServices/ApplicationServices.h>

static void postMouse(int type, int button, double x, double y, int clicks, unsigned long long flags) {
	CGEventRef e = CGEventCreateMouseEvent(NULL, (CGEventType)type, CGPointMake(x, y), (CGMouseButton)button);
	if (!e) return;
	if (clicks > 0) CGEventSetIntegerValueField(e, kCGMouseEventClickState, clicks);
	CGEventSetFlags(e, (CGEventFlags)flags);
	CGEventPost(kCGHIDEventTap, e);
	CFRelease(e);
}

static void postScroll(int dy, int dx) {
	CGEventRef e = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 2, dy, dx);
	if (!e) return;
	CGEventPost(kCGHIDEventTap, e);
	CFRelease(e);
}

static void postKey(int vk, int down, unsigned long long flags) {
	CGEventRef e = CGEventCreateKeyboardEvent(NULL, (CGKeyCode)vk, down);
	if (!e) return;
	CGEventSetFlags(e, (CGEventFlags)flags);
	CGEventPost(kCGHIDEventTap, e);
	CFRelease(e);
}

// Types text that has no single key, such as characters from an on-screen keyboard.
static void postText(const UniChar *chars, int n) {
	CGEventRef down = CGEventCreateKeyboardEvent(NULL, 0, true);
	CGEventRef up = CGEventCreateKeyboardEvent(NULL, 0, false);
	if (down && up) {
		CGEventSetFlags(down, 0);
		CGEventSetFlags(up, 0);
		CGEventKeyboardSetUnicodeString(down, n, chars);
		CGEventKeyboardSetUnicodeString(up, n, chars);
		CGEventPost(kCGHIDEventTap, down);
		CGEventPost(kCGHIDEventTap, up);
	}
	if (down) CFRelease(down);
	if (up) CFRelease(up);
}

static int axTrusted(void) { return AXIsProcessTrusted(); }
static int screenAccess(void) { return CGPreflightScreenCaptureAccess(); }
static int requestScreenAccess(void) { return CGRequestScreenCaptureAccess(); }
static int requestAX(void) {
	const void *k[] = { kAXTrustedCheckOptionPrompt };
	const void *v[] = { kCFBooleanTrue };
	CFDictionaryRef o = CFDictionaryCreate(NULL, k, v, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	int r = AXIsProcessTrustedWithOptions(o);
	CFRelease(o);
	return r;
}
*/
import "C"

import (
	"sync"
	"time"
	"unicode/utf16"
	"unsafe"
)

// CoreGraphics event types and flags (CGEventTypes.h).
const (
	evLeftDown   = 1
	evLeftUp     = 2
	evRightDown  = 3
	evRightUp    = 4
	evMoved      = 5
	evLeftDrag   = 6
	evRightDrag  = 7
	evOtherDown  = 25
	evOtherUp    = 26
	evOtherDrag  = 27
	flagShift    = 0x20000
	flagControl  = 0x40000
	flagAlt      = 0x80000
	flagCommand  = 0x100000
	doubleClick  = 400 * time.Millisecond
	androidShift = 0x1
	androidAlt   = 0x2
	androidCtrl  = 0x1000
	androidMeta  = 0x10000
)

func canControl() bool   { return C.axTrusted() != 0 }
func canSeeScreen() bool { return C.screenAccess() != 0 }
func askForPermissions() { C.requestScreenAccess(); C.requestAX() }

// injector turns one viewer window's normalised pointer and key messages into
// macOS events. Each window shows one display, but the Mac has one pointer, so
// the button and position state is shared by all of them (see pointer).
type injector struct {
	display uint32 // the screen this window's pointer positions refer to
}

// pointer is the Mac's single pointer as the viewers have left it. It tracks
// button state because macOS wants "dragged" rather than "moved" while a
// button is held, and a click count for double-clicks.
//
// Sharing it is what lets a drag cross from one window to another: the press
// arrives from the window where it started, and the movement may then arrive
// from that window (positions beyond its edge) or from the window the pointer
// is now over (ordinary positions), depending on the headset.
var pointer struct {
	mu        sync.Mutex
	held      [3]bool
	heldBy    uint32 // display whose window pressed the button
	flags     uint64
	lastClick time.Time
	clicks    int
	x, y      float64
	inside    uint32 // display whose window last reported a position within itself
	insideAt  time.Time
}

func anyHeld() bool { return pointer.held[0] || pointer.held[1] || pointer.held[2] }

// place turns a window's position into a point on the desktop and reports
// whether to use it. Call with pointer.mu held.
func (in *injector) place(nx, ny float64) bool {
	// Looked up every time: the arrangement changes when screens are added
	// or the main one is switched.
	all := displays()
	var d display
	found := false
	for _, c := range all {
		if c.ID == in.display {
			d, found = c, true
		}
	}
	if !found {
		return false
	}
	within := nx >= 0 && nx <= 1 && ny >= 0 && ny <= 1
	if within {
		pointer.inside, pointer.insideAt = in.display, time.Now()
	} else if !anyHeld() {
		nx, ny = clamp(nx), clamp(ny)
	} else if pointer.inside != in.display && time.Since(pointer.insideAt) < 300*time.Millisecond {
		// Mid-drag, and another window is reporting the pointer inside itself:
		// that one knows better where it is.
		return false
	}
	// Stay just inside the far edges so the pointer cannot land on a neighbour.
	x, y := d.x+nx*(d.pw-1), d.y+ny*(d.ph-1)
	if !within {
		// Dragging past this window's edge continues onto whatever the Mac has
		// there, but not off the desktop.
		minX, minY, maxX, maxY := d.x, d.y, d.x+d.pw-1, d.y+d.ph-1
		for _, c := range all {
			minX, minY = min(minX, c.x), min(minY, c.y)
			maxX, maxY = max(maxX, c.x+c.pw-1), max(maxY, c.y+c.ph-1)
		}
		x, y = min(max(x, minX), maxX), min(max(y, minY), maxY)
	}
	pointer.x, pointer.y = x, y
	return true
}

func clamp(v float64) float64 {
	if v < 0 {
		return 0
	}
	if v > 1 {
		return 1
	}
	return v
}

func (in *injector) move(nx, ny float64) {
	pointer.mu.Lock()
	defer pointer.mu.Unlock()
	if !in.place(nx, ny) {
		return
	}
	t, b := evMoved, 0
	switch {
	case pointer.held[0]:
		t, b = evLeftDrag, 0
	case pointer.held[1]:
		t, b = evRightDrag, 1
	case pointer.held[2]:
		t, b = evOtherDrag, 2
	}
	C.postMouse(C.int(t), C.int(b), C.double(pointer.x), C.double(pointer.y), 0, C.ulonglong(pointer.flags))
}

// button: 0 left, 1 right, 2 middle.
func (in *injector) button(b int, down bool, nx, ny float64) {
	if b < 0 || b > 2 {
		return
	}
	pointer.mu.Lock()
	defer pointer.mu.Unlock()
	// A release keeps the pointer where the drag left it if this window's
	// position is not to be trusted (see place).
	in.place(nx, ny)
	if down {
		if time.Since(pointer.lastClick) < doubleClick {
			pointer.clicks++
		} else {
			pointer.clicks = 1
		}
		pointer.lastClick = time.Now()
		pointer.heldBy = in.display
	}
	pointer.held[b] = down
	types := [3][2]int{{evLeftUp, evLeftDown}, {evRightUp, evRightDown}, {evOtherUp, evOtherDown}}
	t := types[b][0]
	if down {
		t = types[b][1]
	}
	C.postMouse(C.int(t), C.int(b), C.double(pointer.x), C.double(pointer.y), C.int(pointer.clicks), C.ulonglong(pointer.flags))
}

func (in *injector) scroll(dx, dy float64) {
	C.postScroll(C.int(dy), C.int(dx))
}

func (in *injector) key(androidCode int, down bool, meta int) {
	vk, ok := keymap[androidCode]
	if !ok {
		return
	}
	pointer.mu.Lock()
	defer pointer.mu.Unlock()
	var f uint64
	if meta&androidShift != 0 {
		f |= flagShift
	}
	if meta&androidAlt != 0 {
		f |= flagAlt
	}
	if meta&androidCtrl != 0 {
		f |= flagControl
	}
	if meta&androidMeta != 0 {
		f |= flagCommand
	}
	pointer.flags = f
	d := 0
	if down {
		d = 1
	}
	C.postKey(C.int(vk), C.int(d), C.ulonglong(f))
}

// text types a string one character at a time; macOS drops longer strings
// attached to a single event.
func (in *injector) text(s string) {
	pointer.mu.Lock()
	defer pointer.mu.Unlock()
	for _, r := range s {
		u := utf16.Encode([]rune{r})
		C.postText((*C.UniChar)(unsafe.Pointer(&u[0])), C.int(len(u)))
	}
}

// releaseAll lifts anything this window still holds when it disconnects, so
// the Mac is not left with a stuck button.
func (in *injector) releaseAll() {
	pointer.mu.Lock()
	defer pointer.mu.Unlock()
	if pointer.heldBy != in.display {
		return
	}
	ups := [3]int{evLeftUp, evRightUp, evOtherUp}
	for b, h := range pointer.held {
		if h {
			C.postMouse(C.int(ups[b]), C.int(b), C.double(pointer.x), C.double(pointer.y), 1, 0)
			pointer.held[b] = false
		}
	}
	pointer.flags = 0
}
