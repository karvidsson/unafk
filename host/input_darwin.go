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

// injector turns the client's normalised pointer and key messages into macOS
// events. It tracks button state because macOS wants "dragged" rather than
// "moved" while a button is held, and a click count for double-clicks.
type injector struct {
	mu        sync.Mutex
	held      [3]bool
	flags     uint64
	lastClick time.Time
	clicks    int
	x, y      float64
	display   uint32 // the screen this viewer's pointer positions refer to
}

func (in *injector) pos(nx, ny float64) (float64, float64) {
	// Looked up every time: the arrangement changes when screens are added
	// or the main one is switched.
	if d, ok := findDisplay(in.display); ok {
		// Stay just inside the far edges so the pointer cannot land on a neighbour.
		in.x, in.y = d.x+clamp(nx)*(d.pw-1), d.y+clamp(ny)*(d.ph-1)
	}
	return in.x, in.y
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
	in.mu.Lock()
	defer in.mu.Unlock()
	x, y := in.pos(nx, ny)
	t, b := evMoved, 0
	switch {
	case in.held[0]:
		t, b = evLeftDrag, 0
	case in.held[1]:
		t, b = evRightDrag, 1
	case in.held[2]:
		t, b = evOtherDrag, 2
	}
	C.postMouse(C.int(t), C.int(b), C.double(x), C.double(y), 0, C.ulonglong(in.flags))
}

// button: 0 left, 1 right, 2 middle.
func (in *injector) button(b int, down bool, nx, ny float64) {
	if b < 0 || b > 2 {
		return
	}
	in.mu.Lock()
	defer in.mu.Unlock()
	x, y := in.pos(nx, ny)
	if down {
		if time.Since(in.lastClick) < doubleClick {
			in.clicks++
		} else {
			in.clicks = 1
		}
		in.lastClick = time.Now()
	}
	in.held[b] = down
	types := [3][2]int{{evLeftUp, evLeftDown}, {evRightUp, evRightDown}, {evOtherUp, evOtherDown}}
	t := types[b][0]
	if down {
		t = types[b][1]
	}
	C.postMouse(C.int(t), C.int(b), C.double(x), C.double(y), C.int(in.clicks), C.ulonglong(in.flags))
}

func (in *injector) scroll(dx, dy float64) {
	C.postScroll(C.int(dy), C.int(dx))
}

func (in *injector) key(androidCode int, down bool, meta int) {
	vk, ok := keymap[androidCode]
	if !ok {
		return
	}
	in.mu.Lock()
	defer in.mu.Unlock()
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
	in.flags = f
	d := 0
	if down {
		d = 1
	}
	C.postKey(C.int(vk), C.int(d), C.ulonglong(f))
}

// text types a string one character at a time; macOS drops longer strings
// attached to a single event.
func (in *injector) text(s string) {
	in.mu.Lock()
	defer in.mu.Unlock()
	for _, r := range s {
		u := utf16.Encode([]rune{r})
		C.postText((*C.UniChar)(unsafe.Pointer(&u[0])), C.int(len(u)))
	}
}

// releaseAll lifts anything still held when a client disconnects, so the Mac
// is not left with a stuck button.
func (in *injector) releaseAll() {
	in.mu.Lock()
	defer in.mu.Unlock()
	ups := [3]int{evLeftUp, evRightUp, evOtherUp}
	for b, h := range in.held {
		if h {
			C.postMouse(C.int(ups[b]), C.int(b), C.double(in.x), C.double(in.y), 1, 0)
			in.held[b] = false
		}
	}
	in.flags = 0
}
