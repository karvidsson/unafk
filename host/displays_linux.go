package main

import (
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// hypr sends one request to Hyprland's control socket (what hyprctl does)
// and returns the answer.
func hypr(req string) (string, error) {
	sock := filepath.Join(os.Getenv("XDG_RUNTIME_DIR"), "hypr", os.Getenv("HYPRLAND_INSTANCE_SIGNATURE"), ".socket.sock")
	c, err := net.DialTimeout("unix", sock, 2*time.Second)
	if err != nil {
		return "", err
	}
	defer c.Close()
	c.SetDeadline(time.Now().Add(5 * time.Second))
	if _, err := io.WriteString(c, req); err != nil {
		return "", err
	}
	out, err := io.ReadAll(c)
	return string(out), err
}

var (
	luaOnce sync.Once
	luaMode bool
)

// dispatch runs a Hyprland dispatcher. Newer Hyprland, configured in Lua,
// takes hl.dsp.… expressions; older versions take "dispatch name args".
func dispatch(lua, classic string) (string, error) {
	detectLua()
	if luaMode {
		return hypr("dispatch " + lua)
	}
	return hypr("dispatch " + classic)
}

func detectLua() {
	luaOnce.Do(func() {
		out, err := hypr("dispatch hl.dsp.no_op()")
		luaMode = err == nil && strings.TrimSpace(out) == "ok"
	})
}

// monitorRule sets the mode and placement Hyprland gives an output.
func monitorRule(name string, w, h int) {
	detectLua()
	if luaMode {
		hypr(fmt.Sprintf(`eval hl.monitor({ output = %q, mode = "%dx%d@60", position = "auto-right", scale = 1 })`, name, w, h))
	} else {
		hypr(fmt.Sprintf("keyword monitor %s,%dx%d@60,auto-right,1", name, w, h))
	}
}

// display is one screen, real or virtual. IDs are Hyprland's monitor ids plus
// one, because 0 means "the main display" in the protocol.
type display struct {
	ID      uint32 `json:"id"`
	Name    string `json:"name"`
	W       int    `json:"w"` // pixels, as captured
	H       int    `json:"h"`
	Main    bool   `json:"main"`
	Virtual bool   `json:"virtual"`
	// X and Y place the screen in the arrangement and PW, PH are its size,
	// all in Hyprland's layout coordinates (logical pixels), so that a viewer
	// can draw the arrangement. Pointer positions use the same coordinates.
	X  float64 `json:"x"`
	Y  float64 `json:"y"`
	PW float64 `json:"pw"`
	PH float64 `json:"ph"`
	// Seen is never set here: this host cannot move the desktop onto a
	// virtual screen (see gatherOn).
	Seen         bool   `json:"seen,omitempty"`
	name         string // Hyprland output name, e.g. DP-3
	x, y, pw, ph float64
}

const virtualPrefix = "UNAFK-"

var (
	mainMu   sync.Mutex
	mainName string // the output chosen as main; empty means the one at 0,0
)

func displays() []display {
	out, err := hypr("j/monitors")
	if err != nil {
		log.Printf("hyprctl monitors: %v", err)
		return nil
	}
	var mons []struct {
		ID        int
		Name      string
		Width     int
		Height    int
		X, Y      int
		Scale     float64
		Transform int
		Disabled  bool
	}
	if err := json.Unmarshal([]byte(out), &mons); err != nil {
		log.Printf("hyprctl monitors: %v", err)
		return nil
	}
	mainMu.Lock()
	want := mainName
	mainMu.Unlock()
	list := make([]display, 0, len(mons))
	real, virt, mainAt := 0, 0, -1
	for _, m := range mons {
		if m.Disabled || m.ID < 0 {
			continue
		}
		w, h := m.Width, m.Height
		if m.Transform%2 == 1 { // rotated 90° or 270°
			w, h = h, w
		}
		if m.Scale <= 0 {
			m.Scale = 1
		}
		d := display{
			ID: uint32(m.ID + 1), W: w, H: h, name: m.Name,
			Virtual: strings.HasPrefix(m.Name, virtualPrefix) || strings.HasPrefix(m.Name, "HEADLESS-"),
			x:       float64(m.X), y: float64(m.Y), pw: float64(w) / m.Scale, ph: float64(h) / m.Scale,
		}
		d.X, d.Y, d.PW, d.PH = d.x, d.y, d.pw, d.ph
		if d.Virtual {
			virt++
			d.Name = fmt.Sprintf("Remote %d", virt)
		} else {
			real++
			d.Name = m.Name // what Hyprland and its config call it, e.g. DP-3
		}
		if m.Name == want || (want == "" && mainAt < 0 && m.X == 0 && m.Y == 0) {
			mainAt = len(list)
		}
		list = append(list, d)
	}
	if mainAt < 0 && len(list) > 0 {
		mainAt = 0
	}
	if mainAt >= 0 {
		list[mainAt].Main = true
	}
	return list
}

// findDisplay returns the display with the given id, or the main display when
// id is 0 or no longer exists.
func findDisplay(id uint32) (display, bool) {
	all := displays()
	for _, d := range all {
		if d.ID == id {
			return d, true
		}
	}
	for _, d := range all {
		if d.Main {
			return d, id == 0
		}
	}
	return display{}, false
}

var (
	virtMu   sync.Mutex
	virtNext = 1
	virtMade = map[string]bool{}
)

// addVirtualDisplay creates a headless Hyprland output that exists only for
// the viewer, placed to the right of the others.
func addVirtualDisplay(w, h int) uint32 {
	virtMu.Lock()
	name := fmt.Sprintf("%s%d", virtualPrefix, virtNext)
	virtNext++
	virtMu.Unlock()
	monitorRule(name, w, h)
	if out, err := hypr("output create headless " + name); err != nil || strings.TrimSpace(out) != "ok" {
		log.Printf("output create %s: %q %v", name, out, err)
		return 0
	}
	virtMu.Lock()
	virtMade[name] = true
	virtMu.Unlock()
	for range 20 {
		for _, d := range displays() {
			if d.name == name {
				return d.ID
			}
		}
		time.Sleep(100 * time.Millisecond)
	}
	return 0
}

func removeVirtualDisplay(id uint32) bool {
	for _, d := range displays() {
		if d.ID == id && d.Virtual {
			out, err := hypr("output remove " + d.name)
			virtMu.Lock()
			delete(virtMade, d.name)
			virtMu.Unlock()
			return err == nil && strings.TrimSpace(out) == "ok"
		}
	}
	return false
}

func removeAllVirtual() {
	virtMu.Lock()
	defer virtMu.Unlock()
	for name := range virtMade {
		hypr("output remove " + name)
	}
}

// setMainDisplay makes a display the one that display 0 refers to and moves
// keyboard focus to it. Hyprland has no primary display of its own.
func setMainDisplay(id uint32) bool {
	for _, d := range displays() {
		if d.ID == id {
			mainMu.Lock()
			mainName = d.name
			mainMu.Unlock()
			dispatch(fmt.Sprintf("hl.dsp.focus({ monitor = %q })", d.name), "focusmonitor "+d.name)
			return true
		}
	}
	return false
}

// gatherOn and releaseFrom move the desktop onto a virtual screen and back on
// macOS. Hyprland keeps a workspace per output instead, so there is nothing
// to move: a viewer that asked for it sees no "seen" screen and carries on.
func gatherOn(id uint32) bool    { return false }
func releaseFrom(id uint32) bool { return false }
