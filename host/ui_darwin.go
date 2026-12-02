package main

/*
#cgo LDFLAGS: -framework Cocoa -framework ServiceManagement -framework UserNotifications -framework Carbon -framework CoreText
#include <stdlib.h>
#include "ui_darwin.h"
*/
import "C"

import (
	"runtime"
	"unsafe"
)

func init() {
	// AppKit must run on the thread the process started on.
	runtime.LockOSThread()
}

func runUI() {
	id := C.CString("dev.questremote.host")
	defer C.free(unsafe.Pointer(id))
	C.uiRun(id)
}

func notify(title, body string) {
	t, b := C.CString(title), C.CString(body)
	defer C.free(unsafe.Pointer(t))
	defer C.free(unsafe.Pointer(b))
	C.uiNotify(t, b)
}

func screenName(id uint32) string {
	var buf [128]C.char
	C.uiScreenName(C.uint32_t(id), &buf[0], C.int(len(buf)))
	return C.GoString(&buf[0])
}

// goState hands the interface everything it shows, as JSON. The caller frees it.
//
//export goState
func goState() *C.char {
	return C.CString(string(uiState()))
}

// goAction carries out something the user chose in the interface.
//
//export goAction
func goAction(name, arg *C.char) {
	n, a := C.GoString(name), C.GoString(arg)
	go act(n, a)
}
