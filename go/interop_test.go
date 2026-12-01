package swiftmmkv_test

import (
	"bytes"
	"math"
	"os"
	"slices"
	"testing"

	swiftmmkv "github.com/mhayes853/swift-mmkv/go"
)

// TestSwiftInterop reads the stores written by Tests/SwiftMMKVTests/BindingInteropTests.swift
// and writes matching stores for Swift to read back.
//
// Skipped unless SWIFTMMKV_INTEROP_DIRECTORY is set.
func TestSwiftInterop(t *testing.T) {
	dir := os.Getenv("SWIFTMMKV_INTEROP_DIRECTORY")
	if dir == "" {
		t.Skip("SWIFTMMKV_INTEROP_DIRECTORY is not set")
	}

	const encryptionKey = "interop-secret"

	openStore := func(id string, encrypted bool) *swiftmmkv.Store {
		t.Helper()
		cfg := swiftmmkv.Config{
			Directory: dir,
			Mode:      swiftmmkv.ModeSingleProcess,
			ID:        id,
		}
		if encrypted {
			cfg.ID += "-encrypted"
			cfg.Encryption = swiftmmkv.AES256String(encryptionKey)
		}
		s, err := swiftmmkv.Open(cfg)
		if err != nil {
			t.Fatalf("open %q (encrypted=%v): %v", cfg.ID, encrypted, err)
		}
		t.Cleanup(func() { _ = s.Close() })
		return s
	}

	// 1. Read stores written by Swift.
	for _, encrypted := range []bool{false, true} {
		store := openStore("written-by-swift", encrypted)

		if v, ok := store.Bool("bool"); !ok || !v {
			t.Fatalf("encrypted=%v bool = (%v, %v), want (true, true)", encrypted, v, ok)
		}
		if v, ok := store.Int32("int32"); !ok || v != math.MinInt32 {
			t.Fatalf("encrypted=%v int32 = (%v, %v), want (%d, true)", encrypted, v, ok, math.MinInt32)
		}
		if v, ok := store.Uint32("uint32"); !ok || v != math.MaxUint32 {
			t.Fatalf("encrypted=%v uint32 = (%v, %v), want (%d, true)", encrypted, v, ok, uint32(math.MaxUint32))
		}
		if v, ok := store.Int64("int64"); !ok || v != math.MinInt64 {
			t.Fatalf("encrypted=%v int64 = (%v, %v), want (%d, true)", encrypted, v, ok, int64(math.MinInt64))
		}
		if v, ok := store.Uint64("uint64"); !ok || v != math.MaxUint64 {
			t.Fatalf("encrypted=%v uint64 = (%v, %v), want (%d, true)", encrypted, v, ok, uint64(math.MaxUint64))
		}
		if v, ok := store.Float32("float"); !ok || v != 1.5 {
			t.Fatalf("encrypted=%v float = (%v, %v), want (1.5, true)", encrypted, v, ok)
		}
		if v, ok := store.Float64("double"); !ok || v != math.Pi {
			t.Fatalf("encrypted=%v double = (%v, %v), want (%v, true)", encrypted, v, ok, math.Pi)
		}
		if v, ok := store.String("string"); !ok || v != "blob ✓ 日本語" {
			t.Fatalf("encrypted=%v string = (%q, %v)", encrypted, v, ok)
		}
		if v, ok := store.String("empty"); !ok || v != "" {
			t.Fatalf("encrypted=%v empty = (%q, %v)", encrypted, v, ok)
		}
		if v, ok := store.Bytes("bytes"); !ok || !bytes.Equal(v, []byte{0, 1, 2, 254, 255}) {
			t.Fatalf("encrypted=%v bytes = (%v, %v)", encrypted, v, ok)
		}
		if v, ok := store.Strings("strings"); !ok || !slices.Equal(v, []string{"a", "", "ç"}) {
			t.Fatalf("encrypted=%v strings = (%v, %v)", encrypted, v, ok)
		}
		if v, ok := store.Number("number"); !ok || v != 42 {
			t.Fatalf("encrypted=%v number = (%v, %v)", encrypted, v, ok)
		}
		if n := store.Count(); n != 12 {
			t.Fatalf("encrypted=%v count = %d, want 12", encrypted, n)
		}
	}

	// 2. Write stores for Swift to read back.
	for _, encrypted := range []bool{false, true} {
		store := openStore("written-by-go", encrypted)
		store.RemoveAll()

		checks := []bool{
			store.SetBool("bool", true),
			store.SetInt32("int32", math.MinInt32),
			store.SetUint32("uint32", math.MaxUint32),
			store.SetInt64("int64", math.MinInt64),
			store.SetUint64("uint64", math.MaxUint64),
			store.SetFloat32("float", 1.5),
			store.SetFloat64("double", math.Pi),
			store.SetString("string", "blob ✓ 日本語"),
			store.SetString("empty", ""),
			store.SetBytes("bytes", []byte{0, 1, 2, 254, 255}),
			store.SetStrings("strings", []string{"a", "", "ç"}),
			store.SetNumber("number", 42),
		}
		for i, ok := range checks {
			if !ok {
				t.Fatalf("encrypted=%v write #%d failed", encrypted, i)
			}
		}
		if n := store.Count(); n != 12 {
			t.Fatalf("encrypted=%v count = %d, want 12", encrypted, n)
		}
		if err := store.Close(); err != nil {
			t.Fatalf("close written-by-go: %v", err)
		}
	}
}
