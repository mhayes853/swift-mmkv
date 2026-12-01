package raw_test

import (
	"runtime"
	"testing"

	"github.com/mhayes853/swift-mmkv/go/internal/raw"
)

func TestStoreWithExclusiveLockRePanicsOnCallerSide(t *testing.T) {
	cfg := raw.ConfigurationCreateTemporary()
	defer raw.ConfigurationDestroy(cfg)
	store, status := raw.StoreOpen(cfg)
	if status != raw.StatusOK {
		t.Fatalf("StoreOpen status = %d", status)
	}
	defer func() {
		raw.StoreClose(store)
		raw.StoreDestroy(store)
	}()

	var recovered any
	func() {
		defer func() { recovered = recover() }()
		raw.StoreWithExclusiveLock(store, func(s raw.Store) {
			raw.StoreSetInt64(s, "k", 7, raw.ExpiryDefault)
			panic("raw-lock-panic")
		})
	}()
	if recovered != "raw-lock-panic" {
		t.Fatalf("recovered = %v, want raw-lock-panic", recovered)
	}
	if v, ok := raw.StoreGetInt64(store, "k"); !ok || v != 7 {
		t.Fatalf("StoreGetInt64 = (%d, %v), want (7, true)", v, ok)
	}
}

func TestUnlockExclusiveReturnsFalseWithoutLock(t *testing.T) {
	cfg := raw.ConfigurationCreateTemporary()
	defer raw.ConfigurationDestroy(cfg)
	store, status := raw.StoreOpen(cfg)
	if status != raw.StatusOK {
		t.Fatalf("StoreOpen status = %d", status)
	}
	defer func() {
		raw.StoreClose(store)
		raw.StoreDestroy(store)
	}()

	runtime.LockOSThread()
	defer runtime.UnlockOSThread()

	if raw.StoreUnlockExclusive(store) {
		t.Fatal("StoreUnlockExclusive should return false when thread holds no lock")
	}
	if !raw.StoreLockExclusive(store) {
		t.Fatal("StoreLockExclusive should return true")
	}
	if !raw.StoreUnlockExclusive(store) {
		t.Fatal("StoreUnlockExclusive should return true after lock")
	}
	if raw.StoreUnlockExclusive(store) {
		t.Fatal("second StoreUnlockExclusive should return false")
	}
}
