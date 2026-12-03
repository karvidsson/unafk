package main

/*
#cgo CFLAGS: -fobjc-arc
#cgo LDFLAGS: -framework Foundation -framework CoreGraphics
#include "displays_darwin.h"
*/
import "C"

import "fmt"

// display is one screen of this Mac, real or virtual.
type display struct {
	ID      uint32 `json:"id"`
	Name    string `json:"name"`
	W       int    `json:"w"` // pixels
	H       int    `json:"h"`
	Main    bool   `json:"main"`
	Virtual bool   `json:"virtual"`
	// X and Y place the screen in the Mac's arrangement, in points; the
	// viewer uses them to show screens in the same order.
	X float64 `json:"x"`
	Y float64 `json:"y"`
	// PW and PH are the size in the same points, so that a viewer can draw
	// the arrangement. Mouse coordinates use points too.
	PW float64 `json:"pw"`
	PH float64 `json:"ph"`
	// Seen is set on a virtual screen that the Mac's own screens show (see gather).
	Seen bool `json:"seen,omitempty"`
	x, y, pw, ph float64
}

func displays() []display {
	var raw [32]C.QRDisplay
	n := int(C.qrListDisplays(&raw[0], 32))
	out := make([]display, 0, n)
	real, virt := 0, 0
	for _, r := range raw[:n] {
		d := display{
			ID: uint32(r.id), W: int(r.pw), H: int(r.ph), Main: r.main != 0, Virtual: r.virt != 0,
			X: float64(r.x), Y: float64(r.y), PW: float64(r.w), PH: float64(r.h), Seen: r.seen != 0,
			x: float64(r.x), y: float64(r.y), pw: float64(r.w), ph: float64(r.h),
		}
		if d.Virtual {
			virt++
			d.Name = fmt.Sprintf("Remote %d", virt)
		} else {
			real++
			// The name System Settings uses, when the menu bar side knows it.
			if d.Name = screenName(d.ID); d.Name == "" {
				d.Name = fmt.Sprintf("Display %d", real)
			}
		}
		out = append(out, d)
	}
	return out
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

func addVirtualDisplay(w, h int) uint32   { return uint32(C.qrAddVirtual(C.int(w), C.int(h))) }
func removeVirtualDisplay(id uint32) bool { return C.qrRemoveVirtual(C.uint32_t(id)) != 0 }
func setMainDisplay(id uint32) bool       { return C.qrSetMain(C.uint32_t(id)) != 0 }

// gatherOn moves the Mac's desktop and windows onto virtual screen id by
// making the real screens show it; releaseFrom gives them back.
func gatherOn(id uint32) bool    { return C.qrGather(C.uint32_t(id)) != 0 }
func releaseFrom(id uint32) bool { return C.qrRelease(C.uint32_t(id)) != 0 }
