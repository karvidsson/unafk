package main

import (
	"fmt"
	"math"
	"os/exec"
	"sync"
	"time"
)

const (
	androidShift = 0x1
	androidAlt   = 0x2
	androidCtrl  = 0x1000
	androidMeta  = 0x10000
)

// Modifiers the client reports in each key event's meta state, with the
// Linux key that stands for each.
var modKeys = [4]struct{ bit, key int }{
	{androidShift, 42}, {androidAlt, 56}, {androidCtrl, 29}, {androidMeta, 125},
}

// injector turns one viewer window's normalised pointer and key messages into
// input. The pointer is placed with Hyprland's cursor move (absolute, in
// layout coordinates); buttons, wheel and keys go through the uinput devices.
// Each window shows one display, but there is one pointer, so the button and
// position state is shared by all of them (see pointer).
type injector struct {
	display uint32 // the screen this window's pointer positions refer to
}

// pointer is the single pointer as the viewers have left it. Sharing it is
// what lets a drag cross from one window to another: the press arrives from
// the window where it started, and the movement may then arrive from that
// window (positions beyond its edge) or from the window the pointer is now
// over (ordinary positions), depending on the headset.
var pointer struct {
	mu       sync.Mutex
	held     [3]bool
	heldBy   uint32 // display whose window pressed the button
	x, y     float64
	placed   bool
	inside   uint32 // display whose window last reported a position within itself
	insideAt time.Time
	wheel    [2]float64     // hi-res wheel remainder: vertical, horizontal
	keys     map[int]bool   // evdev keys held down
	keysBy   map[int]uint32 // which window pressed each key
	synth    [4]bool        // modifiers pressed only because of a meta state
}

func anyHeld() bool { return pointer.held[0] || pointer.held[1] || pointer.held[2] }

// place turns a window's position into a point on the desktop and reports
// whether to use it. Call with pointer.mu held.
func (in *injector) place(nx, ny float64) bool {
	// Looked up every time: the arrangement changes when screens are added.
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
		// Dragging past this window's edge continues onto whatever is there,
		// but not off the desktop.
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

func clamp(v float64) float64 { return math.Min(math.Max(v, 0), 1) }

// warp puts the pointer where place left it. Call with pointer.mu held.
func warp() {
	x, y := int(math.Round(pointer.x)), int(math.Round(pointer.y))
	dispatch(fmt.Sprintf("hl.dsp.cursor.move({ x = %d, y = %d })", x, y), fmt.Sprintf("movecursor %d %d", x, y))
	pointer.placed = true
}

func (in *injector) move(nx, ny float64) {
	pointer.mu.Lock()
	defer pointer.mu.Unlock()
	if in.place(nx, ny) {
		warp()
	}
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
	if in.place(nx, ny) {
		warp()
	}
	if down {
		pointer.heldBy = in.display
	}
	pointer.held[b] = down
	mouse.emit([3]int{evKey, [3]int{btnLeft, btnRight, btnMiddle}[b], b2i(down)})
}

// scroll takes the same pixel deltas the Mac host does (positive dy scrolls
// up) and sends them as high-resolution wheel steps, 120 to a notch.
func (in *injector) scroll(dx, dy float64) {
	pointer.mu.Lock()
	defer pointer.mu.Unlock()
	const perPixel = 3.0 // about 40 pixels to a notch
	var evs [][3]int
	for i, v := range [2]float64{dy, -dx} {
		pointer.wheel[i] += v * perPixel
		hi := int(pointer.wheel[i])
		if hi == 0 {
			continue
		}
		pointer.wheel[i] -= float64(hi)
		code, lo := relWheelHiRes, relWheel
		if i == 1 {
			code, lo = relHWheelHiRes, relHWheel
		}
		evs = append(evs, [3]int{evRel, code, hi})
		// Whole-notch events for programs that ignore the hi-res ones.
		if n := hi / 120; n != 0 {
			evs = append(evs, [3]int{evRel, lo, n})
		}
	}
	if len(evs) > 0 {
		mouse.emit(evs...)
	}
}

func (in *injector) key(androidCode int, down bool, meta int) {
	code, ok := keymap[androidCode]
	if !ok {
		return
	}
	pointer.mu.Lock()
	defer pointer.mu.Unlock()
	if pointer.keys == nil {
		pointer.keys, pointer.keysBy = map[int]bool{}, map[int]uint32{}
	}
	// Bring modifiers in line with the meta state first, unless this key is
	// itself a modifier (then its own down/up says it all).
	switch code {
	case 42, 54, 56, 100, 29, 97, 125, 126: // shift, alt, ctrl, super
	default:
		for i, m := range modKeys {
			want := meta&m.bit != 0
			if want && !pointer.synth[i] && !pointer.keys[m.key] {
				kbd.emit([3]int{evKey, m.key, 1})
				pointer.synth[i] = true
			} else if !want && pointer.synth[i] {
				kbd.emit([3]int{evKey, m.key, 0})
				pointer.synth[i] = false
			}
		}
	}
	pointer.keys[code] = down
	pointer.keysBy[code] = in.display
	kbd.emit([3]int{evKey, code, b2i(down)})
}

// text types characters that have no key of their own, such as those from an
// on-screen keyboard, through the Wayland virtual-keyboard protocol.
func (in *injector) text(s string) {
	if s == "" {
		return
	}
	exec.Command("wtype", "--", s).Run()
}

// releaseAll lifts anything this window still holds when it disconnects, so
// the computer is not left with a stuck button or key.
func (in *injector) releaseAll() {
	pointer.mu.Lock()
	defer pointer.mu.Unlock()
	if pointer.heldBy == in.display {
		for b, h := range pointer.held {
			if h {
				mouse.emit([3]int{evKey, [3]int{btnLeft, btnRight, btnMiddle}[b], 0})
				pointer.held[b] = false
			}
		}
	}
	for k, d := range pointer.keys {
		if d && pointer.keysBy[k] == in.display {
			kbd.emit([3]int{evKey, k, 0})
			pointer.keys[k] = false
		}
	}
	for i, s := range pointer.synth {
		if s {
			kbd.emit([3]int{evKey, modKeys[i].key, 0})
			pointer.synth[i] = false
		}
	}
}

func b2i(b bool) int {
	if b {
		return 1
	}
	return 0
}
