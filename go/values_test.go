package swiftmmkv_test

import (
	"bytes"
	"math"
	"slices"
	"strings"
	"testing"
	"time"

	swiftmmkv "github.com/mhayes853/swift-mmkv/go"
)

func TestAllValueTypesAndZeroVsMissing(t *testing.T) {
	store := openTestStore(t)

	// Missing keys always return (zero, false).
	if v, ok := store.Bool("missing"); ok || v {
		t.Fatalf("missing bool = (%v, %v)", v, ok)
	}
	if v, ok := store.Int64("missing"); ok || v != 0 {
		t.Fatalf("missing int64 = (%v, %v)", v, ok)
	}
	if v, ok := store.String("missing"); ok || v != "" {
		t.Fatalf("missing string = (%q, %v)", v, ok)
	}
	if v, ok := store.Bytes("missing"); ok || v != nil {
		t.Fatalf("missing bytes = (%v, %v)", v, ok)
	}
	if v, ok := store.Strings("missing"); ok || v != nil {
		t.Fatalf("missing strings = (%v, %v)", v, ok)
	}
	if v, ok := store.ValueSize("missing"); ok || v != 0 {
		t.Fatalf("missing size = (%v, %v)", v, ok)
	}

	// Stored zero/empty values are distinct from missing.
	if !store.SetBool("b0", false) || !store.SetBool("b1", true) {
		t.Fatal("SetBool failed")
	}
	if v, ok := store.Bool("b0"); !ok || v != false {
		t.Fatalf("b0 = (%v, %v)", v, ok)
	}
	if v, ok := store.Bool("b1"); !ok || v != true {
		t.Fatalf("b1 = (%v, %v)", v, ok)
	}

	if !store.SetInt("i0", 0) || !store.SetInt("i1", -42) {
		t.Fatal("SetInt failed")
	}
	if v, ok := store.Int("i0"); !ok || v != 0 {
		t.Fatalf("i0 = (%v, %v)", v, ok)
	}
	if v, ok := store.Int("i1"); !ok || v != -42 {
		t.Fatalf("i1 = (%v, %v)", v, ok)
	}

	if !store.SetUint("u0", 0) || !store.SetUint("u1", 123456) {
		t.Fatal("SetUint failed")
	}
	if v, ok := store.Uint("u0"); !ok || v != 0 {
		t.Fatalf("u0 = (%v, %v)", v, ok)
	}
	if v, ok := store.Uint("u1"); !ok || v != 123456 {
		t.Fatalf("u1 = (%v, %v)", v, ok)
	}

	if !store.SetInt32("i32", math.MinInt32) || !store.SetUint32("u32", math.MaxUint32) {
		t.Fatal("SetInt32/Uint32 failed")
	}
	if v, ok := store.Int32("i32"); !ok || v != math.MinInt32 {
		t.Fatalf("i32 = (%v, %v)", v, ok)
	}
	if v, ok := store.Uint32("u32"); !ok || v != math.MaxUint32 {
		t.Fatalf("u32 = (%v, %v)", v, ok)
	}

	if !store.SetInt64("i64", math.MinInt64) || !store.SetUint64("u64", math.MaxUint64) {
		t.Fatal("SetInt64/Uint64 failed")
	}
	if v, ok := store.Int64("i64"); !ok || v != math.MinInt64 {
		t.Fatalf("i64 = (%v, %v)", v, ok)
	}
	if v, ok := store.Uint64("u64"); !ok || v != math.MaxUint64 {
		t.Fatalf("u64 = (%v, %v)", v, ok)
	}

	if !store.SetFloat32("f32", 1.5) || !store.SetFloat64("f64", math.Pi) {
		t.Fatal("SetFloat32/Float64 failed")
	}
	if v, ok := store.Float32("f32"); !ok || v != 1.5 {
		t.Fatalf("f32 = (%v, %v)", v, ok)
	}
	if v, ok := store.Float64("f64"); !ok || v != math.Pi {
		t.Fatalf("f64 = (%v, %v)", v, ok)
	}

	// Empty, UTF-8, and large strings (exceeding initial 256-byte read buffer).
	largeStr := strings.Repeat("hello-日本語-", 200)
	if !store.SetString("s0", "") || !store.SetString("s1", largeStr) {
		t.Fatal("SetString failed")
	}
	if v, ok := store.String("s0"); !ok || v != "" {
		t.Fatalf("s0 = (%q, %v)", v, ok)
	}
	if v, ok := store.String("s1"); !ok || v != largeStr {
		t.Fatalf("s1 mismatch (len=%d, ok=%v)", len(v), ok)
	}
	if n, ok := store.ValueSize("s1"); !ok || n != len(largeStr) {
		t.Fatalf("ValueSize(s1) = (%d, %v), want (%d, true)", n, ok, len(largeStr))
	}

	// Empty and large bytes (with NULs inside).
	largeBytes := make([]byte, 2048)
	for i := range largeBytes {
		largeBytes[i] = byte(i % 256)
	}
	if !store.SetBytes("bytes0", []byte{}) || !store.SetBytes("bytes1", largeBytes) {
		t.Fatal("SetBytes failed")
	}
	if v, ok := store.Bytes("bytes0"); !ok || len(v) != 0 {
		t.Fatalf("bytes0 = (%v, %v)", v, ok)
	}
	if v, ok := store.Bytes("bytes1"); !ok || !bytes.Equal(v, largeBytes) {
		t.Fatalf("bytes1 mismatch")
	}
	if n, ok := store.ValueSize("bytes1"); !ok || n != len(largeBytes) {
		t.Fatalf("ValueSize(bytes1) = (%d, %v), want (%d, true)", n, ok, len(largeBytes))
	}

	// Empty and large string slices.
	manyStrings := make([]string, 100)
	for i := range manyStrings {
		manyStrings[i] = strings.Repeat("item", i%10+1)
	}
	if !store.SetStrings("ss0", []string{}) || !store.SetStrings("ss1", manyStrings) {
		t.Fatal("SetStrings failed")
	}
	if v, ok := store.Strings("ss0"); !ok || len(v) != 0 {
		t.Fatalf("ss0 = (%v, %v)", v, ok)
	}
	if v, ok := store.Strings("ss1"); !ok || !slices.Equal(v, manyStrings) {
		t.Fatalf("ss1 mismatch")
	}

	// Number (JS-compatible integer stored as float64).
	if !store.SetNumber("num", 42) {
		t.Fatal("SetNumber failed")
	}
	if v, ok := store.Number("num"); !ok || v != 42 {
		t.Fatalf("num = (%d, %v)", v, ok)
	}
	if f, ok := store.Float64("num"); !ok || f != 42.0 {
		t.Fatalf("num as float64 = (%v, %v)", f, ok)
	}
	// Beyond ±2^53 is rejected.
	if store.SetNumber("bigNum", (1<<53)+1) {
		t.Fatal("SetNumber should reject values beyond 2^53")
	}
	// Fractional float reads as missing from Number.
	store.SetFloat64("frac", 3.5)
	if _, ok := store.Number("frac"); ok {
		t.Fatal("Number should return false for fractional float")
	}

	// Write refusals return false, never panic.
	if store.SetString("", "empty-key") {
		t.Fatal("empty key should return false")
	}
	if store.SetString("bad\x00key", "v") {
		t.Fatal("NUL key should return false")
	}
	if store.SetString("k", "bad\x00val") {
		t.Fatal("NUL string value should return false")
	}
	if store.SetStrings("k", []string{"ok", "bad\x00elem"}) {
		t.Fatal("NUL element in SetStrings should return false")
	}
}

func TestExpiry(t *testing.T) {
	dir := t.TempDir()
	store, err := swiftmmkv.Open(swiftmmkv.Config{
		Directory:     dir,
		Mode:          swiftmmkv.ModeSingleProcess,
		DefaultExpiry: swiftmmkv.ExpireAfter(1 * time.Second),
	})
	if err != nil {
		t.Fatalf("Open: %v", err)
	}
	defer store.Close()

	if store.ExpiryEnabled() {
		t.Fatal("expiry should not be enabled before an expiring write")
	}

	if !store.SetString("short", "bye") {
		t.Fatal("SetString with default expiry failed")
	}
	if !store.SetString("pinned", "stay", swiftmmkv.ExpireNever()) {
		t.Fatal("SetString with ExpireNever failed")
	}
	if !store.SetString("at", "soon", swiftmmkv.ExpireAt(time.Now().Add(1*time.Second))) {
		t.Fatal("SetString with ExpireAt failed")
	}

	if !store.ExpiryEnabled() {
		t.Fatal("expected ExpiryEnabled after expiring write")
	}

	// Wait past the 1s rounded-up second boundary.
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if !store.Contains("short") && !store.Contains("at") {
			break
		}
		time.Sleep(100 * time.Millisecond)
	}
	if store.Contains("short") {
		t.Fatal("short key did not expire")
	}
	if store.Contains("at") {
		t.Fatal("at key did not expire")
	}
	if v, ok := store.String("pinned"); !ok || v != "stay" {
		t.Fatalf("pinned = (%q, %v), want (\"stay\", true)", v, ok)
	}

	if err := store.DisableExpiry(); err != nil {
		t.Fatalf("DisableExpiry: %v", err)
	}
	if store.ExpiryEnabled() {
		t.Fatal("expected ExpiryEnabled to be false after DisableExpiry")
	}
	if v, ok := store.String("pinned"); !ok || v != "stay" {
		t.Fatalf("pinned after DisableExpiry = (%q, %v)", v, ok)
	}
}
