package swiftmmkv_test

import (
	"context"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"testing"

	swiftmmkv "github.com/mhayes853/swift-mmkv/go"
)

type captureSlogHandler struct {
	mu      sync.Mutex
	records []slog.Record
}

func (h *captureSlogHandler) Enabled(context.Context, slog.Level) bool { return true }
func (h *captureSlogHandler) Handle(_ context.Context, r slog.Record) error {
	h.mu.Lock()
	h.records = append(h.records, r.Clone())
	h.mu.Unlock()
	return nil
}
func (h *captureSlogHandler) WithAttrs([]slog.Attr) slog.Handler { return h }
func (h *captureSlogHandler) WithGroup(string) slog.Handler      { return h }

func TestLoggingAndIntegrityFailures(t *testing.T) {
	origLevel := swiftmmkv.LogMinimumLevel()
	defer func() {
		swiftmmkv.SetLogMinimumLevel(origLevel)
		swiftmmkv.SetLogHandler(nil)
		swiftmmkv.SetLogger(nil)
	}()

	swiftmmkv.SetLogMinimumLevel(swiftmmkv.LogInfo)
	if got := swiftmmkv.LogMinimumLevel(); got != swiftmmkv.LogInfo {
		t.Fatalf("LogMinimumLevel = %v, want LogInfo", got)
	}

	// Custom slog.Logger receives MMKV logs.
	capture := &captureSlogHandler{}
	swiftmmkv.SetLogger(slog.New(capture))

	s1 := openTestStore(t)
	s1.SetString("logTrigger", "value")
	_ = s1.Close()

	capture.mu.Lock()
	slogCount := len(capture.records)
	capture.mu.Unlock()
	if slogCount == 0 {
		t.Fatal("expected slog.Logger to receive MMKV log records at LogInfo")
	}

	// Custom LogHandler receives LogMessage values.
	var customMu sync.Mutex
	var customMsgs []swiftmmkv.LogMessage
	swiftmmkv.SetLogHandler(func(msg swiftmmkv.LogMessage) {
		customMu.Lock()
		customMsgs = append(customMsgs, msg)
		customMu.Unlock()
	})

	s2 := openTestStore(t)
	s2.SetString("logTrigger2", "value")
	_ = s2.Close()

	customMu.Lock()
	customCount := len(customMsgs)
	customMu.Unlock()
	if customCount == 0 {
		t.Fatal("expected custom LogHandler to receive messages")
	}

	// Integrity failure callback triggers on checksum and file-length corruption.
	var failMu sync.Mutex
	var failures []swiftmmkv.IntegrityFailure
	cancelFail := swiftmmkv.SubscribeToIntegrityFailures(func(f swiftmmkv.IntegrityFailure) {
		failMu.Lock()
		failures = append(failures, f)
		failMu.Unlock()
	})
	defer cancelFail()

	makeCorruptedStore := func(id string, corrupt func(crc []byte)) {
		t.Helper()
		dir := t.TempDir()
		s, err := swiftmmkv.Open(swiftmmkv.Config{
			Directory: dir,
			Mode:      swiftmmkv.ModeSingleProcess,
			ID:        id,
		})
		if err != nil {
			t.Fatalf("open %s: %v", id, err)
		}
		s.SetString("a", "hello-world")
		s.Sync()
		_ = s.Close()

		crcPath := filepath.Join(dir, id+".crc")
		crcBytes, err := os.ReadFile(crcPath)
		if err != nil {
			t.Fatalf("read crc file: %v", err)
		}
		corrupt(crcBytes)
		if err := os.WriteFile(crcPath, crcBytes, 0o600); err != nil {
			t.Fatalf("write crc file: %v", err)
		}

		reopened, err := swiftmmkv.Open(swiftmmkv.Config{
			Directory: dir,
			Mode:      swiftmmkv.ModeSingleProcess,
			ID:        id,
			Recovery:  swiftmmkv.RecoveryDiscard,
		})
		if err != nil {
			t.Fatalf("reopen %s: %v", id, err)
		}
		defer reopened.Close()
		// MMKV loads and checks the file on first read/write.
		_ = reopened.Count()
	}

	makeCorruptedStore("corrupt-crc", func(b []byte) {
		for i := 0; i < 4; i++ {
			b[i] = 0xff
		}
		for i := 32; i < 40; i++ {
			b[i] = 0xff
		}
	})
	makeCorruptedStore("corrupt-len", func(b []byte) {
		for i := 28; i < 36; i++ {
			b[i] = 0xff
		}
	})

	failMu.Lock()
	gotFailures := append([]swiftmmkv.IntegrityFailure(nil), failures...)
	failMu.Unlock()

	var sawChecksum, sawFileLen bool
	for _, f := range gotFailures {
		if f.ID == "corrupt-crc" && f.Kind == swiftmmkv.IntegrityFailureChecksum {
			sawChecksum = true
		}
		if f.ID == "corrupt-len" && f.Kind == swiftmmkv.IntegrityFailureFileLength {
			sawFileLen = true
		}
	}
	if !sawChecksum || !sawFileLen {
		t.Fatalf("expected checksum and file-length failures, got %+v", gotFailures)
	}
}

func TestConcurrentGoroutines(t *testing.T) {
	store := openTestStore(t)

	var changeCount atomic.Int64
	cancel := store.Subscribe(func(b swiftmmkv.ChangeBatch) {
		changeCount.Add(int64(len(b.Keys)))
	})
	defer cancel()

	const workers = 8
	const iters = 100

	var wg sync.WaitGroup
	wg.Add(workers)
	for w := range workers {
		go func(id int) {
			defer wg.Done()
			for i := range iters {
				key := fmt.Sprintf("w%d.k%d", id, i%10)
				store.SetInt64(key, int64(i))
				_, _ = store.Int64(key)
				_, err := store.Exclusive(func() error {
					n, _ := store.Int64("counter")
					store.SetInt64("counter", n+1)
					return nil
				})
				if err != nil {
					t.Errorf("Exclusive failed: %v", err)
				}
			}
		}(w)
	}
	wg.Wait()

	got, ok := store.Int64("counter")
	if !ok || got != workers*iters {
		t.Fatalf("counter = (%d, %v), want (%d, true)", got, ok, workers*iters)
	}
	if changeCount.Load() == 0 {
		t.Fatal("expected change notifications under concurrency")
	}
}
