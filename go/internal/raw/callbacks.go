package raw

/*
#include <stdint.h>
#include "swiftmmkv.h"
*/
import "C"

import (
	"log/slog"
	"runtime/cgo"
	"sync/atomic"
	"unsafe"
)

type panicHandlerBox struct {
	fn func(any)
}

var callbackPanicHandler atomic.Pointer[panicHandlerBox]

// SetCallbackPanicHandler sets the handler invoked when a C-invoked Go callback panics.
// Passing nil restores the default handler, which logs via slog.Error.
func SetCallbackPanicHandler(fn func(any)) {
	if fn == nil {
		callbackPanicHandler.Store(nil)
		return
	}
	callbackPanicHandler.Store(&panicHandlerBox{fn: fn})
}

func handleCallbackPanic(r any) {
	if box := callbackPanicHandler.Load(); box != nil && box.fn != nil {
		defer func() {
			if r2 := recover(); r2 != nil {
				slog.Error("swiftmmkv: panic in callback panic handler", "panic", r2, "original", r)
			}
		}()
		box.fn(r)
		return
	}
	slog.Error("swiftmmkv: panic recovered in callback", "panic", r)
}

func callSafe(fn func()) {
	defer func() {
		if r := recover(); r != nil {
			handleCallbackPanic(r)
		}
	}()
	fn()
}

type lockedCallbackState struct {
	fn       LockedCallback
	panicked bool
	panicVal any
}

type releasable interface {
	runRelease()
}

type callbackBox[F any] struct {
	fn      F
	release ContextRelease
}

func (b *callbackBox[F]) runRelease() {
	if b.release != nil {
		b.release()
	}
}

//export swiftmmkvGoLockedCallback
func swiftmmkvGoLockedCallback(handle C.uintptr_t, store *C.swiftmmkv_store) {
	state := cgo.Handle(handle).Value().(*lockedCallbackState)
	defer func() {
		if r := recover(); r != nil {
			state.panicked = true
			state.panicVal = r
		}
	}()
	state.fn(Store{ptr: store})
}

//export swiftmmkvGoChangeCallback
func swiftmmkvGoChangeCallback(handle C.uintptr_t, cbatch *C.swiftmmkv_change_batch) {
	state := cgo.Handle(handle).Value().(*callbackBox[ChangeCallback])
	if state.fn == nil {
		return
	}
	// Copy keys and fields out of C memory before invoking user code, as the C batch
	// and its strings are valid only until this callback returns.
	count := int(cbatch.key_count)
	keys := make([]string, count)
	if count > 0 && cbatch.keys != nil {
		for i, ck := range unsafe.Slice(cbatch.keys, count) {
			keys[i] = C.GoString(ck)
		}
	}
	batch := ChangeBatch{
		Keys:       keys,
		IsExternal: bool(cbatch.is_external),
	}
	callSafe(func() { state.fn(batch) })
}

//export swiftmmkvGoLogCallback
func swiftmmkvGoLogCallback(
	handle C.uintptr_t,
	level C.swiftmmkv_log_level,
	text *C.char,
	file *C.char,
	function *C.char,
	line C.int32_t,
) {
	state := cgo.Handle(handle).Value().(*callbackBox[LogCallback])
	if state.fn == nil {
		return
	}
	goText, goFile, goFunc := C.GoString(text), C.GoString(file), C.GoString(function)
	callSafe(func() { state.fn(LogLevel(level), goText, goFile, goFunc, int32(line)) })
}

//export swiftmmkvGoIntegrityFailureCallback
func swiftmmkvGoIntegrityFailureCallback(
	handle C.uintptr_t,
	id *C.char,
	kind C.swiftmmkv_integrity_failure_kind,
) {
	state := cgo.Handle(handle).Value().(*callbackBox[IntegrityFailureCallback])
	if state.fn == nil {
		return
	}
	goID := C.GoString(id)
	callSafe(func() { state.fn(goID, IntegrityFailureKind(kind)) })
}

//export swiftmmkvGoContextRelease
func swiftmmkvGoContextRelease(handle C.uintptr_t) {
	h := cgo.Handle(handle)
	val := h.Value()
	h.Delete()
	if rel, ok := val.(releasable); ok {
		callSafe(rel.runRelease)
	}
}
