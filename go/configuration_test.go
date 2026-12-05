package swiftmmkv_test

import (
	"errors"
	"path/filepath"
	"runtime"
	"testing"
	"time"

	swiftmmkv "github.com/mhayes853/swift-mmkv/go"
)

func openTestStore(t *testing.T) *swiftmmkv.Store {
	t.Helper()
	store, err := swiftmmkv.Open(swiftmmkv.Config{
		Directory: t.TempDir(),
		Mode:      swiftmmkv.ModeSingleProcess,
	})
	if err != nil {
		t.Fatalf("Open: %v", err)
	}
	t.Cleanup(func() { _ = store.Close() })
	return store
}

func TestOpenConfiguration(t *testing.T) {
	dir := t.TempDir()

	// Missing Mode must fail with StatusInvalidArgument.
	if _, err := swiftmmkv.Open(swiftmmkv.Config{Directory: dir}); !errors.Is(err, swiftmmkv.StatusInvalidArgument) {
		t.Fatalf("missing mode: got %v, want StatusInvalidArgument", err)
	}

	// Invalid Recovery / FileProtection / negative sizes / NUL bytes fail with StatusInvalidArgument.
	if _, err := swiftmmkv.Open(swiftmmkv.Config{Directory: dir, Mode: swiftmmkv.ModeSingleProcess, Recovery: 99}); !errors.Is(err, swiftmmkv.StatusInvalidArgument) {
		t.Fatalf("invalid recovery: got %v, want StatusInvalidArgument", err)
	}
	if _, err := swiftmmkv.Open(swiftmmkv.Config{Directory: dir, Mode: swiftmmkv.ModeSingleProcess, FileProtection: 99}); !errors.Is(err, swiftmmkv.StatusInvalidArgument) {
		t.Fatalf("invalid file protection: got %v, want StatusInvalidArgument", err)
	}
	if _, err := swiftmmkv.Open(swiftmmkv.Config{Directory: dir, Mode: swiftmmkv.ModeSingleProcess, ItemSizeLimit: -1}); !errors.Is(err, swiftmmkv.StatusInvalidArgument) {
		t.Fatalf("negative item size limit: got %v, want StatusInvalidArgument", err)
	}
	if _, err := swiftmmkv.Open(swiftmmkv.Config{Directory: dir + "\x00bad", Mode: swiftmmkv.ModeSingleProcess}); !errors.Is(err, swiftmmkv.StatusInvalidArgument) {
		t.Fatalf("nul in dir: got %v, want StatusInvalidArgument", err)
	}

	// Empty directory fails with StatusOpenFailed.
	if _, err := swiftmmkv.Open(swiftmmkv.Config{Directory: "", Mode: swiftmmkv.ModeSingleProcess}); !errors.Is(err, swiftmmkv.StatusOpenFailed) {
		t.Fatalf("empty dir: got %v, want StatusOpenFailed", err)
	}

	// Encryption AES-128 & AES-256 and invalid key lengths.
	if _, err := swiftmmkv.Open(swiftmmkv.Config{
		Directory:  dir,
		Mode:       swiftmmkv.ModeSingleProcess,
		ID:         "badkey",
		Encryption: swiftmmkv.AES128(nil),
	}); !errors.Is(err, swiftmmkv.StatusInvalidEncryptionKey) {
		t.Fatalf("empty AES128 key: got %v, want StatusInvalidEncryptionKey", err)
	}
	if _, err := swiftmmkv.Open(swiftmmkv.Config{
		Directory:  dir,
		Mode:       swiftmmkv.ModeSingleProcess,
		ID:         "badkey2",
		Encryption: swiftmmkv.AES128String("0123456789abcdefX"),
	}); !errors.Is(err, swiftmmkv.StatusInvalidEncryptionKey) {
		t.Fatalf("too-long AES128 key: got %v, want StatusInvalidEncryptionKey", err)
	}

	encStore, err := swiftmmkv.Open(swiftmmkv.Config{
		Directory:        dir,
		Mode:             swiftmmkv.ModeSingleProcess,
		ID:               "encrypted",
		Encryption:       swiftmmkv.AES256String("secret-key-256"),
		ExpectedCapacity: 8192,
		Recovery:         swiftmmkv.RecoveryRecover,
		FileProtection:   swiftmmkv.FileProtectionUnchanged,
		CompareBeforeSet: true,
		ItemSizeLimit:    128,
		DefaultExpiry:    swiftmmkv.ExpireNever(),
	})
	if err != nil {
		t.Fatalf("open encrypted: %v", err)
	}
	if !encStore.SetString("k", "short") {
		t.Fatal("expected small write to succeed")
	}
	// Exceeds ItemSizeLimit (128 bytes).
	if encStore.SetBytes("big", make([]byte, 512)) {
		t.Fatal("expected write exceeding ItemSizeLimit to return false")
	}
	if err := encStore.Close(); err != nil {
		t.Fatalf("close encrypted: %v", err)
	}

	// Reopen read-only and verify reads work while writes are rejected.
	roStore, err := swiftmmkv.Open(swiftmmkv.Config{
		Directory:  dir,
		Mode:       swiftmmkv.ModeSingleProcess,
		ID:         "encrypted",
		Encryption: swiftmmkv.AES256String("secret-key-256"),
		ReadOnly:   true,
	})
	if err != nil {
		t.Fatalf("open read-only: %v", err)
	}
	defer roStore.Close()
	if v, ok := roStore.String("k"); !ok || v != "short" {
		t.Fatalf("reopened value = (%q, %v), want (\"short\", true)", v, ok)
	}
	if roStore.SetString("k", "mutated") {
		t.Fatal("read-only store accepted write")
	}
}

func TestTemporaryStoreAndConfig(t *testing.T) {
	store, err := swiftmmkv.OpenTemporary()
	if err != nil {
		t.Fatalf("OpenTemporary: %v", err)
	}
	defer store.Close()
	if !store.SetString("hello", "world") {
		t.Fatal("write to temporary store failed")
	}
	if v, ok := store.String("hello"); !ok || v != "world" {
		t.Fatalf("got (%q, %v), want (\"world\", true)", v, ok)
	}

	cfg, err := swiftmmkv.TemporaryConfig()
	if err != nil {
		t.Fatalf("TemporaryConfig: %v", err)
	}
	if cfg.Directory == "" || cfg.Mode != swiftmmkv.ModeSingleProcess {
		t.Fatalf("unexpected TemporaryConfig: %+v", cfg)
	}
	cfg.Mode = swiftmmkv.ModeMultiProcess
	mp, err := swiftmmkv.Open(cfg)
	if err != nil {
		t.Fatalf("Open(TemporaryConfig): %v", err)
	}
	defer mp.Close()
	if !mp.SetInt64("n", 99) {
		t.Fatal("write to temp multi-process store failed")
	}
}

func TestStoreLifetimeAndCloseSemantics(t *testing.T) {
	dir := t.TempDir()
	s1, err := swiftmmkv.Open(swiftmmkv.Config{Directory: dir, Mode: swiftmmkv.ModeSingleProcess, ID: "shared"})
	if err != nil {
		t.Fatalf("open s1: %v", err)
	}
	s2, err := swiftmmkv.Open(swiftmmkv.Config{Directory: dir, Mode: swiftmmkv.ModeSingleProcess, ID: "shared"})
	if err != nil {
		t.Fatalf("open s2: %v", err)
	}

	if !s1.SetString("k", "v") {
		t.Fatal("s1.SetString failed")
	}
	if v, ok := s2.String("k"); !ok || v != "v" {
		t.Fatalf("s2.String = (%q, %v), want (\"v\", true)", v, ok)
	}

	// Closing s1 closes s2 as well.
	if err := s1.Close(); err != nil {
		t.Fatalf("s1.Close: %v", err)
	}
	if !s1.Closed() || !s2.Closed() {
		t.Fatalf("expected both handles closed: s1=%v s2=%v", s1.Closed(), s2.Closed())
	}
	// Closing twice is harmless.
	if err := s1.Close(); err != nil {
		t.Fatalf("second s1.Close: %v", err)
	}

	// Closed store stays usable: reads find nothing, writes return false, status ops return StatusStoreIsClosed.
	if _, ok := s1.String("k"); ok {
		t.Fatal("closed store returned value")
	}
	if s1.SetString("k", "v2") {
		t.Fatal("closed store accepted write")
	}
	if s1.Count() != 0 || len(s1.Keys()) != 0 {
		t.Fatal("closed store should report empty keys/count")
	}
	if err := s1.BackUp(filepath.Join(dir, "bak")); !errors.Is(err, swiftmmkv.StatusStoreIsClosed) {
		t.Fatalf("closed store BackUp = %v, want StatusStoreIsClosed", err)
	}
	if err := s1.DisableExpiry(); !errors.Is(err, swiftmmkv.StatusStoreIsClosed) {
		t.Fatalf("closed store DisableExpiry = %v, want StatusStoreIsClosed", err)
	}
	if err := s1.Rekey(swiftmmkv.AES128String("k")); !errors.Is(err, swiftmmkv.StatusStoreIsClosed) {
		t.Fatalf("closed store Rekey = %v, want StatusStoreIsClosed", err)
	}

	// Reopening reads the persisted value.
	s3, err := swiftmmkv.Open(swiftmmkv.Config{Directory: dir, Mode: swiftmmkv.ModeSingleProcess, ID: "shared"})
	if err != nil {
		t.Fatalf("reopen: %v", err)
	}
	defer s3.Close()
	if v, ok := s3.String("k"); !ok || v != "v" {
		t.Fatalf("reopened value = (%q, %v), want (\"v\", true)", v, ok)
	}

	// Dropping a handle triggers cleanup without closing the underlying store.
	func() {
		tmp, err := swiftmmkv.Open(swiftmmkv.Config{Directory: dir, Mode: swiftmmkv.ModeSingleProcess, ID: "shared"})
		if err != nil {
			t.Fatalf("open tmp: %v", err)
		}
		_ = tmp.Count()
	}()
	runtime.GC()
	runtime.GC()
	time.Sleep(10 * time.Millisecond)
	if s3.Closed() {
		t.Fatal("GC of another handle closed the store")
	}
}
