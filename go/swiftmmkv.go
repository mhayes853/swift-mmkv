// Package swiftmmkv provides Go bindings for swift-mmkv, a wrapper around the
// C++ core of Tencent's MMKV memory-mapped key-value store.
//
// Stores written from Go can be read from Swift, Python, and react-native-mmkv
// without converting data.
package swiftmmkv

import (
	"path/filepath"
	"runtime"
	"strings"

	"github.com/mhayes853/swift-mmkv/go/internal/raw"
)

// DefaultStoreID is the default store identifier used when Config.ID is empty,
// matching swift-mmkv and react-native-mmkv.
const DefaultStoreID = "mmkv.default"

// Mode determines whether anything else may have a store's files open at the same time.
//
// Mode has no zero-value default because choosing the wrong mode loses writes;
// every Config must explicitly set ModeSingleProcess or ModeMultiProcess.
type Mode int32

const (
	// ModeSingleProcess is for a store that nothing else has open. Reads and writes
	// take no file lock.
	ModeSingleProcess Mode = iota + 1
	// ModeMultiProcess is for a store that another process, or another copy of MMKV
	// in this process, may have open. Every operation takes a file lock and picks up
	// changes from the other side.
	ModeMultiProcess
)

func (m Mode) toRaw() (raw.Mode, bool) {
	switch m {
	case ModeSingleProcess:
		return raw.ModeSingleProcess, true
	case ModeMultiProcess:
		return raw.ModeMultiProcess, true
	default:
		return -1, false
	}
}

// Recovery decides what happens when a store's file fails its integrity check.
type Recovery int32

const (
	// RecoveryDiscard discards the file's contents and starts empty (default).
	RecoveryDiscard Recovery = iota
	// RecoveryRecover keeps whichever key-value pairs can still be read.
	RecoveryRecover
)

func (r Recovery) toRaw() (raw.Recovery, bool) {
	switch r {
	case RecoveryDiscard:
		return raw.RecoveryDiscard, true
	case RecoveryRecover:
		return raw.RecoveryRecover, true
	default:
		return -1, false
	}
}

// FileProtection sets the Apple data protection class applied to a writable
// store's files each time it is opened. It has no effect on other platforms.
type FileProtection int32

const (
	// FileProtectionCompleteUntilFirstUserAuth makes files readable after the
	// device has been unlocked once since boot (default).
	FileProtectionCompleteUntilFirstUserAuth FileProtection = iota
	// FileProtectionNone makes files readable even before first unlock.
	FileProtectionNone
	// FileProtectionUnchanged leaves existing file protection attributes alone.
	FileProtectionUnchanged
)

func (p FileProtection) toRaw() (raw.FileProtection, bool) {
	switch p {
	case FileProtectionCompleteUntilFirstUserAuth:
		return raw.FileProtectionCompleteUntilFirstUserAuthentication, true
	case FileProtectionNone:
		return raw.FileProtectionNone, true
	case FileProtectionUnchanged:
		return raw.FileProtectionUnchanged, true
	default:
		return -1, false
	}
}

// Encryption configures the cipher and key for a store.
// Its zero value (NoEncryption) leaves the store unencrypted.
type Encryption struct {
	kind raw.Encryption
	key  []byte
}

// NoEncryption disables store encryption. It is the zero value of Encryption.
var NoEncryption Encryption

// AES128 encrypts a store with AES-128-CFB using a 1-to-16-byte key.
func AES128(key []byte) Encryption {
	cp := make([]byte, len(key))
	copy(cp, key)
	return Encryption{kind: raw.EncryptionAES128, key: cp}
}

// AES128String encrypts a store with AES-128-CFB using the UTF-8 bytes of key,
// matching how react-native-mmkv encodes string encryption keys.
func AES128String(key string) Encryption {
	return AES128([]byte(key))
}

// AES256 encrypts a store with AES-256-CFB using a 1-to-32-byte key.
func AES256(key []byte) Encryption {
	cp := make([]byte, len(key))
	copy(cp, key)
	return Encryption{kind: raw.EncryptionAES256, key: cp}
}

// AES256String encrypts a store with AES-256-CFB using the UTF-8 bytes of key,
// matching how react-native-mmkv encodes string encryption keys.
func AES256String(key string) Encryption {
	return AES256([]byte(key))
}

// Config describes which store to open and how to open it.
// Configuration is passed by value to Open; there is no global configuration.
type Config struct {
	// Directory is the filesystem directory holding the store's files.
	// It is created on Open if it does not exist.
	Directory string
	// Mode must be ModeSingleProcess or ModeMultiProcess.
	Mode Mode
	// ID names the store's files inside Directory. Empty defaults to DefaultStoreID.
	ID string
	// ReadOnly rejects all writes and removals when true.
	ReadOnly bool
	// Encryption configures the store's cipher. Zero value (NoEncryption) is unencrypted.
	Encryption Encryption
	// ExpectedCapacity is the initial file size in bytes. Zero uses one memory page.
	ExpectedCapacity int
	// Recovery controls behavior on integrity check failure. Defaults to RecoveryDiscard.
	Recovery Recovery
	// FileProtection controls Apple data protection. Defaults to FileProtectionCompleteUntilFirstUserAuth.
	FileProtection FileProtection
	// CompareBeforeSet skips writes when the key already holds an identical value.
	CompareBeforeSet bool
	// ItemSizeLimit sets the maximum key-value pair size in bytes. Zero means no limit.
	ItemSizeLimit int
	// DefaultExpiry sets the expiry applied to writes without an explicit Expiry.
	// Zero value keeps values until removed.
	DefaultExpiry Expiry
}

// Open opens a store with the given configuration.
//
// Opening the same files twice in one process returns two *Store handles over
// one underlying store; they share contents and listeners, and the first
// configuration wins.
func Open(cfg Config) (*Store, error) {
	if strings.IndexByte(cfg.Directory, 0) >= 0 || strings.IndexByte(cfg.ID, 0) >= 0 {
		return nil, statusError(raw.StatusInvalidArgument)
	}
	if cfg.ExpectedCapacity < 0 || cfg.ItemSizeLimit < 0 {
		return nil, statusError(raw.StatusInvalidArgument)
	}
	rawMode, ok := cfg.Mode.toRaw()
	if !ok {
		return nil, statusError(raw.StatusInvalidArgument)
	}
	rawRecovery, ok := cfg.Recovery.toRaw()
	if !ok {
		return nil, statusError(raw.StatusInvalidArgument)
	}
	rawProtection, ok := cfg.FileProtection.toRaw()
	if !ok {
		return nil, statusError(raw.StatusInvalidArgument)
	}

	cCfg := raw.ConfigurationCreate(cfg.Directory, rawMode)
	defer raw.ConfigurationDestroy(cCfg)

	id := cfg.ID
	if id != "" {
		raw.ConfigurationSetID(cCfg, id)
	} else {
		id = DefaultStoreID
	}
	raw.ConfigurationSetReadOnly(cCfg, cfg.ReadOnly)
	if cfg.Encryption.kind != raw.EncryptionNone {
		raw.ConfigurationSetEncryption(cCfg, cfg.Encryption.kind, cfg.Encryption.key)
	}
	if cfg.ExpectedCapacity > 0 {
		raw.ConfigurationSetExpectedCapacity(cCfg, uint(cfg.ExpectedCapacity))
	}
	raw.ConfigurationSetRecovery(cCfg, rawRecovery)
	raw.ConfigurationSetFileProtection(cCfg, rawProtection)
	raw.ConfigurationSetCompareBeforeSet(cCfg, cfg.CompareBeforeSet)
	if cfg.ItemSizeLimit > 0 {
		raw.ConfigurationSetItemSizeLimit(cCfg, uint(cfg.ItemSizeLimit))
	}
	if cfg.DefaultExpiry.raw != raw.ExpiryDefault {
		raw.ConfigurationSetDefaultExpiry(cCfg, cfg.DefaultExpiry.raw)
	}

	handle, status := raw.StoreOpen(cCfg)
	if status != raw.StatusOK {
		return nil, statusError(status)
	}

	return newStore(handle, canonicalDir(cfg.Directory), id), nil
}

// TemporaryConfig returns a Config for a single-process store in a new
// temporary directory.
func TemporaryConfig() (Config, error) {
	cCfg := raw.ConfigurationCreateTemporary()
	defer raw.ConfigurationDestroy(cCfg)
	dir := raw.ConfigurationDirectory(cCfg)
	return Config{
		Directory: dir,
		Mode:      ModeSingleProcess,
	}, nil
}

// OpenTemporary opens a single-process store in a new temporary directory.
func OpenTemporary() (*Store, error) {
	cCfg := raw.ConfigurationCreateTemporary()
	defer raw.ConfigurationDestroy(cCfg)
	dir := raw.ConfigurationDirectory(cCfg)
	handle, status := raw.StoreOpen(cCfg)
	if status != raw.StatusOK {
		return nil, statusError(status)
	}
	return newStore(handle, canonicalDir(dir), DefaultStoreID), nil
}

func canonicalDir(dir string) string {
	if abs, err := filepath.Abs(dir); err == nil {
		dir = abs
	}
	if resolved, err := filepath.EvalSymlinks(dir); err == nil {
		return resolved
	}
	return filepath.Clean(dir)
}

func newStore(handle raw.Store, dir, id string) *Store {
	s := &Store{
		handle: handle,
		files:  storeFiles{dir: dir, id: id},
	}
	runtime.AddCleanup(s, func(h raw.Store) {
		raw.StoreDestroy(h)
	}, handle)
	return s
}
