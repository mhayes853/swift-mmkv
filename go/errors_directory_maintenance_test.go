package swiftmmkv_test

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	swiftmmkv "github.com/mhayes853/swift-mmkv/go"
)

func TestDirectoryBackupRestoreAndMaintenance(t *testing.T) {
	dirPath := t.TempDir()
	backupPath := t.TempDir()
	dir := swiftmmkv.Directory(dirPath)

	if dir.Contains("s1") {
		t.Fatal("empty dir should not contain s1")
	}

	s1, err := dir.Open(swiftmmkv.Config{Mode: swiftmmkv.ModeSingleProcess, ID: "s1"})
	if err != nil {
		t.Fatalf("dir.Open s1: %v", err)
	}
	s1.SetString("k", "v1")
	s1.Sync()

	if !dir.Contains("s1") || !dir.Valid("s1") {
		t.Fatal("expected s1 present and valid")
	}

	// Cannot remove open store -> StatusStoreIsOpen.
	if _, err := dir.Remove("s1"); !errors.Is(err, swiftmmkv.StatusStoreIsOpen) {
		t.Fatalf("Remove open store = %v, want StatusStoreIsOpen", err)
	}
	var mmkvErr *swiftmmkv.Error
	if _, err := dir.Remove("s1"); !errors.As(err, &mmkvErr) || mmkvErr.Status != swiftmmkv.StatusStoreIsOpen || mmkvErr.Code != int32(swiftmmkv.StatusStoreIsOpen) || mmkvErr.Message == "" {
		t.Fatalf("unexpected Error struct: %+v", mmkvErr)
	}

	// Maintenance: ByteSize, UsedByteSize, Trim, ReleaseMemory, Rekey.
	for i := range 200 {
		s1.SetString("bulk", strings.Repeat("x", 100+i))
	}
	if s1.ByteSize() <= 0 || s1.UsedByteSize() <= 0 {
		t.Fatalf("unexpected sizes: byte=%d used=%d", s1.ByteSize(), s1.UsedByteSize())
	}
	s1.Trim()
	s1.ReleaseMemory()
	if v, ok := s1.String("k"); !ok || v != "v1" {
		t.Fatalf("value after ReleaseMemory = (%q, %v)", v, ok)
	}

	if err := s1.Rekey(swiftmmkv.AES256String("rekey-secret")); err != nil {
		t.Fatalf("Rekey encrypt: %v", err)
	}
	if err := s1.Rekey(swiftmmkv.NoEncryption); err != nil {
		t.Fatalf("Rekey decrypt: %v", err)
	}

	// Store BackUp & Restore.
	if err := s1.BackUp(backupPath); err != nil {
		t.Fatalf("s1.BackUp: %v", err)
	}
	// Backing up into own directory fails with StatusBackupIsStoreDirectory.
	if err := s1.BackUp(dirPath); !errors.Is(err, swiftmmkv.StatusBackupIsStoreDirectory) {
		t.Fatalf("BackUp into same dir = %v, want StatusBackupIsStoreDirectory", err)
	}

	s1.SetString("k", "modified")
	restored, err := s1.Restore(backupPath)
	if err != nil || !restored {
		t.Fatalf("s1.Restore = (%v, %v)", restored, err)
	}
	if v, ok := s1.String("k"); !ok || v != "v1" {
		t.Fatalf("after restore k = (%q, %v), want (\"v1\", true)", v, ok)
	}

	// Restore from empty backup reports (false, nil).
	if restored, err := s1.Restore(t.TempDir()); err != nil || restored {
		t.Fatalf("Restore from empty dir = (%v, %v)", restored, err)
	}

	// Open a second store, close s2, leave s1 open -> RemoveAll reports StatusStoresAreOpen.
	s2, err := dir.Open(swiftmmkv.Config{Mode: swiftmmkv.ModeSingleProcess, ID: "s2"})
	if err != nil {
		t.Fatalf("open s2: %v", err)
	}
	s2.SetString("k", "v2")
	_ = s2.Close()

	// Directory BackUp / BackUpAll / Restore / RestoreAll.
	backup2 := t.TempDir()
	if ok, err := dir.BackUp("s2", backup2); err != nil || !ok {
		t.Fatalf("dir.BackUp s2 = (%v, %v)", ok, err)
	}
	if n, err := dir.BackUpAll(t.TempDir()); err != nil || n != 2 {
		t.Fatalf("dir.BackUpAll = (%d, %v), want (2, nil)", n, err)
	}

	if _, err := dir.RemoveAll(); !errors.Is(err, swiftmmkv.StatusStoresAreOpen) {
		t.Fatalf("dir.RemoveAll with 1 open = %v, want StatusStoresAreOpen", err)
	}
	if dir.Contains("s2") || !dir.Contains("s1") {
		t.Fatal("RemoveAll should remove closed s2 and leave open s1")
	}

	if ok, err := dir.Restore("s2", backup2); err != nil || !ok {
		t.Fatalf("dir.Restore s2 = (%v, %v)", ok, err)
	}
	if !dir.Contains("s2") {
		t.Fatal("s2 should exist after dir.Restore")
	}

	// Corrupt backup checksum -> StatusBackupInvalid.
	corruptBackup := t.TempDir()
	if err := s1.BackUp(corruptBackup); err != nil {
		t.Fatalf("backup for corruption test: %v", err)
	}
	crcFile := filepath.Join(corruptBackup, "s1.crc")
	content, err := os.ReadFile(crcFile)
	if err != nil {
		t.Fatalf("read backup crc file: %v", err)
	}
	for i := 0; i < 4; i++ {
		content[i] = 0xff
	}
	for i := 32; i < 40; i++ {
		content[i] = 0xff
	}
	if err := os.WriteFile(crcFile, content, 0o600); err != nil {
		t.Fatalf("corrupt backup crc file: %v", err)
	}
	if _, err := s1.Restore(corruptBackup); !errors.Is(err, swiftmmkv.StatusBackupInvalid) {
		t.Fatalf("Restore corrupt backup = %v, want StatusBackupInvalid", err)
	}

	_ = s1.Close()
	if n, err := dir.RestoreAll(backupPath); err != nil || n != 1 {
		t.Fatalf("dir.RestoreAll = (%d, %v), want (1, nil)", n, err)
	}
	if removed, err := dir.Remove("s1"); err != nil || !removed {
		t.Fatalf("dir.Remove closed s1 = (%v, %v)", removed, err)
	}
}

func TestReadOnlyAndSuspendedErrors(t *testing.T) {
	dir := t.TempDir()
	s, err := swiftmmkv.Open(swiftmmkv.Config{Directory: dir, Mode: swiftmmkv.ModeMultiProcess, ID: "mp"})
	if err != nil {
		t.Fatalf("open mp: %v", err)
	}
	s.SetString("k", "v", swiftmmkv.ExpireAfter(60))
	suspendedBackup := t.TempDir()
	if err := s.BackUp(suspendedBackup); err != nil {
		t.Fatalf("BackUp before Suspend: %v", err)
	}

	// Suspend multi-process store.
	if err := s.Suspend(); err != nil {
		t.Fatalf("Suspend: %v", err)
	}
	if !s.Suspended() {
		t.Fatal("expected Suspended() == true")
	}
	if _, ok := s.String("k"); ok {
		t.Fatal("suspended store should return missing")
	}
	if s.SetString("k", "v2") {
		t.Fatal("suspended store should reject writes")
	}
	if err := s.BackUp(suspendedBackup); !errors.Is(err, swiftmmkv.StatusStoreIsSuspended) {
		t.Fatalf("suspended BackUp = %v, want StatusStoreIsSuspended", err)
	}
	if _, err := s.Restore(suspendedBackup); !errors.Is(err, swiftmmkv.StatusStoreIsSuspended) {
		t.Fatalf("suspended Restore = %v, want StatusStoreIsSuspended", err)
	}
	if err := s.DisableExpiry(); !errors.Is(err, swiftmmkv.StatusStoreIsSuspended) {
		t.Fatalf("suspended DisableExpiry = %v, want StatusStoreIsSuspended", err)
	}
	s.Resume()
	if s.Suspended() {
		t.Fatal("expected Suspended() == false after Resume")
	}
	if v, ok := s.String("k"); !ok || v != "v" {
		t.Fatalf("after Resume k = (%q, %v)", v, ok)
	}
	_ = s.Close()

	// Read-only errors: RekeyFailed, RestoreFailed, DisableExpiryFailed.
	backupDir := t.TempDir()
	d := swiftmmkv.Directory(dir)
	if _, err := d.BackUp("mp", backupDir); err != nil {
		t.Fatalf("backup mp: %v", err)
	}
	ro, err := swiftmmkv.Open(swiftmmkv.Config{Directory: dir, Mode: swiftmmkv.ModeSingleProcess, ID: "mp", ReadOnly: true})
	if err != nil {
		t.Fatalf("open ro: %v", err)
	}
	defer ro.Close()
	if err := ro.Rekey(swiftmmkv.AES128String("key")); !errors.Is(err, swiftmmkv.StatusRekeyFailed) {
		t.Fatalf("ro Rekey = %v, want StatusRekeyFailed", err)
	}
	if _, err := ro.Restore(backupDir); !errors.Is(err, swiftmmkv.StatusRestoreFailed) {
		t.Fatalf("ro Restore = %v, want StatusRestoreFailed", err)
	}
	if err := ro.DisableExpiry(); !errors.Is(err, swiftmmkv.StatusDisableExpiryFailed) {
		t.Fatalf("ro DisableExpiry = %v, want StatusDisableExpiryFailed", err)
	}
}

func TestTemporaryDirectory(t *testing.T) {
	dir, err := swiftmmkv.TemporaryDirectory()
	if err != nil {
		t.Fatalf("TemporaryDirectory: %v", err)
	}
	s, err := dir.Open(swiftmmkv.Config{Mode: swiftmmkv.ModeSingleProcess, ID: "a"})
	if err != nil {
		t.Fatalf("dir.Open: %v", err)
	}
	defer s.Close()
	if !dir.Contains("a") {
		t.Fatal("TemporaryDirectory should contain opened store")
	}
}
