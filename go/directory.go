package swiftmmkv

import "github.com/mhayes853/swift-mmkv/go/internal/raw"

// Directory names a directory of MMKV stores without touching the filesystem.
// Its methods inspect, remove, back up, and restore stores without opening them.
type Directory string

// TemporaryDirectory creates a new directory inside the system's temporary directory.
func TemporaryDirectory() (Directory, error) {
	cfg, err := TemporaryConfig()
	if err != nil {
		return "", err
	}
	return Directory(cfg.Directory), nil
}

// Open opens a store in this directory using cfg with cfg.Directory set to d.
func (d Directory) Open(cfg Config) (*Store, error) {
	cfg.Directory = string(d)
	return Open(cfg)
}

// Contains reports whether the directory holds a store with the given identifier.
func (d Directory) Contains(id string) bool {
	return raw.DirectoryContainsStore(string(d), id)
}

// Valid reports whether the store with the given identifier has files matching
// their checksum.
func (d Directory) Valid(id string) bool {
	return raw.DirectoryIsStoreValid(string(d), id)
}

// Remove deletes a store's files and reports whether any files were removed.
// Returns an *Error with StatusStoreIsOpen if the store is open in this process.
func (d Directory) Remove(id string) (removed bool, err error) {
	removed, status := raw.DirectoryRemoveStore(string(d), id)
	return removed, statusError(status)
}

// RemoveAll deletes every closed store in the directory and returns the number removed.
// Stores that are open in this process are left alone and reported with StatusStoresAreOpen.
func (d Directory) RemoveAll() (count int, err error) {
	n, status := raw.DirectoryRemoveAllStores(string(d))
	return int(n), statusError(status)
}

// BackUp copies a store's files into backupDir and reports whether the store existed.
func (d Directory) BackUp(id, backupDir string) (backedUp bool, err error) {
	backedUp, status := raw.DirectoryBackUpStore(string(d), id, backupDir)
	return backedUp, statusError(status)
}

// BackUpAll copies every store in the directory into backupDir and returns the number copied.
func (d Directory) BackUpAll(backupDir string) (count int, err error) {
	n, status := raw.DirectoryBackUpAllStores(string(d), backupDir)
	return int(n), statusError(status)
}

// Restore overwrites a store with its copy in backupDir and reports whether a copy existed.
func (d Directory) Restore(id, backupDir string) (restored bool, err error) {
	restored, status := raw.DirectoryRestoreStore(string(d), id, backupDir)
	return restored, statusError(status)
}

// RestoreAll overwrites every store in the directory with its copy in backupDir
// and returns the number restored.
func (d Directory) RestoreAll(backupDir string) (count int, err error) {
	n, status := raw.DirectoryRestoreAllStores(string(d), backupDir)
	return int(n), statusError(status)
}
