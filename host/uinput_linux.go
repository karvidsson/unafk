package main

import (
	"encoding/binary"
	"errors"
	"os"
	"sync"
	"syscall"
	"unsafe"
)

// Virtual keyboard and mouse through /dev/uinput. They work everywhere the
// kernel's input does, including the lock screen.

const (
	uiSetEvBit   = 0x40045564
	uiSetKeyBit  = 0x40045565
	uiSetRelBit  = 0x40045566
	uiDevSetup   = 0x405c5503
	uiDevCreate  = 0x5501
	uiDevDestroy = 0x5502

	evSyn = 0x00
	evKey = 0x01
	evRel = 0x02

	relHWheel      = 0x06
	relWheel       = 0x08
	relWheelHiRes  = 0x0b
	relHWheelHiRes = 0x0c

	btnLeft   = 0x110
	btnRight  = 0x111
	btnMiddle = 0x112
)

type uinputDev struct {
	mu sync.Mutex
	f  *os.File
}

var (
	kbd, mouse *uinputDev
	inputErr   error
)

func ioctl(f *os.File, req, arg uintptr) error {
	if _, _, e := syscall.Syscall(syscall.SYS_IOCTL, f.Fd(), req, arg); e != 0 {
		return e
	}
	return nil
}

func newUinput(name string, keys []int, rels []int) (*uinputDev, error) {
	f, err := os.OpenFile("/dev/uinput", os.O_WRONLY|syscall.O_NONBLOCK, 0)
	if err != nil {
		return nil, err
	}
	if len(keys) > 0 {
		ioctl(f, uiSetEvBit, evKey)
		for _, k := range keys {
			ioctl(f, uiSetKeyBit, uintptr(k))
		}
	}
	if len(rels) > 0 {
		ioctl(f, uiSetEvBit, evRel)
		for _, r := range rels {
			ioctl(f, uiSetRelBit, uintptr(r))
		}
	}
	// struct uinput_setup { struct input_id { u16 bustype, vendor, product, version }; char name[80]; u32 ff_effects_max; }
	var setup [92]byte
	binary.LittleEndian.PutUint16(setup[0:], 0x06) // BUS_VIRTUAL
	binary.LittleEndian.PutUint16(setup[2:], 0x5152)
	binary.LittleEndian.PutUint16(setup[4:], 0x0001)
	binary.LittleEndian.PutUint16(setup[6:], 1)
	copy(setup[8:87], name)
	if err := ioctl(f, uiDevSetup, uintptr(unsafe.Pointer(&setup[0]))); err != nil {
		f.Close()
		return nil, err
	}
	if err := ioctl(f, uiDevCreate, 0); err != nil {
		f.Close()
		return nil, err
	}
	return &uinputDev{f: f}, nil
}

// emit writes events followed by a SYN_REPORT.
func (d *uinputDev) emit(evs ...[3]int) {
	if d == nil {
		return
	}
	d.mu.Lock()
	defer d.mu.Unlock()
	buf := make([]byte, 0, 24*(len(evs)+1))
	for _, e := range append(evs, [3]int{evSyn, 0, 0}) {
		var b [24]byte // struct input_event on 64-bit: timeval(16), type, code, value
		binary.LittleEndian.PutUint16(b[16:], uint16(e[0]))
		binary.LittleEndian.PutUint16(b[18:], uint16(e[1]))
		binary.LittleEndian.PutUint32(b[20:], uint32(int32(e[2])))
		buf = append(buf, b[:]...)
	}
	d.f.Write(buf)
}

func openInput() error {
	keys := make([]int, 0, 256)
	for k := 1; k < 249; k++ {
		keys = append(keys, k)
	}
	var err1, err2 error
	kbd, err1 = newUinput("unafk keyboard", keys, nil)
	mouse, err2 = newUinput("unafk pointer", []int{btnLeft, btnRight, btnMiddle},
		[]int{0, 1, relWheel, relHWheel, relWheelHiRes, relHWheelHiRes}) // REL_X and REL_Y mark it a pointer
	inputErr = errors.Join(err1, err2)
	return inputErr
}

func inputReady() bool { return kbd != nil && mouse != nil }

func closeInput() {
	for _, d := range []*uinputDev{kbd, mouse} {
		if d != nil {
			ioctl(d.f, uiDevDestroy, 0)
			d.f.Close()
		}
	}
}
