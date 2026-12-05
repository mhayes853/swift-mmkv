package swiftmmkv

import (
	"errors"
	"math"
	"runtime"
	"sync"

	"github.com/mhayes853/swift-mmkv/go/internal/raw"
)

const maxSafeInteger int64 = 1 << 53 // 9007199254740992

type storeFiles struct {
	dir string
	id  string
}

type lockKey struct {
	files storeFiles
	tid   uint64
}

var (
	heldLocksMu sync.Mutex
	heldLocks   = map[lockKey]int{}
)

// Store is an open MMKV key-value store.
//
// A Store is safe for concurrent use by multiple goroutines. Two Stores opened
// over the same files in one process share their contents and listeners;
// closing one closes both.
//
// Letting go of the last reference to a Store frees its handle when garbage
// collected, but does not close the store's files. Call Close explicitly when
// you are done with the store. A closed Store remains safe to call: reads
// report missing, writes return false, and error-returning operations return
// an *Error with StatusStoreIsClosed.
type Store struct {
	handle raw.Store
	files  storeFiles
}

func adjustHeldLock(key lockKey, delta int) {
	heldLocksMu.Lock()
	if next := heldLocks[key] + delta; next <= 0 {
		delete(heldLocks, key)
	} else {
		heldLocks[key] = next
	}
	heldLocksMu.Unlock()
}

func (s *Store) isLockedOnCurrentThread() bool {
	tid := raw.CurrentOSThreadID()
	heldLocksMu.Lock()
	depth := heldLocks[lockKey{files: s.files, tid: tid}]
	heldLocksMu.Unlock()
	return depth > 0
}

// Close releases the store's memory and files so that the store can be removed
// or restored over by its Directory. Closing twice is a no-op.
//
// Close waits for in-flight operations on other goroutines to finish. Calling
// Close from inside an Exclusive block on the same store's files returns
// ErrLocked without closing the store.
func (s *Store) Close() error {
	if s.isLockedOnCurrentThread() {
		return ErrLocked
	}
	raw.StoreClose(s.handle)
	runtime.KeepAlive(s)
	return nil
}

// Closed reports whether the store has been closed through this handle or
// another handle over the same files.
func (s *Store) Closed() bool {
	v := raw.StoreIsClosed(s.handle)
	runtime.KeepAlive(s)
	return v
}

// Suspend stops a multi-process store from acquiring its file lock until Resume
// is called. While suspended, reads report missing, writes return false, and
// error-returning methods return StatusStoreIsSuspended. Suspending a
// single-process store is a no-op.
//
// Calling Suspend from inside an Exclusive block on the same store's files
// returns ErrLocked without suspending the store.
func (s *Store) Suspend() error {
	if s.isLockedOnCurrentThread() {
		return ErrLocked
	}
	raw.StoreSuspend(s.handle)
	runtime.KeepAlive(s)
	return nil
}

// Resume allows a suspended store to acquire its file lock again and notifies
// listeners of an external change.
func (s *Store) Resume() {
	raw.StoreResume(s.handle)
	runtime.KeepAlive(s)
}

// Suspended reports whether the store is currently suspended. A closed store is not.
func (s *Store) Suspended() bool {
	v := raw.StoreIsSuspended(s.handle)
	runtime.KeepAlive(s)
	return v
}

// CheckForExternalChanges checks whether another process or another copy of MMKV
// modified the store, reloading it and notifying listeners if so.
func (s *Store) CheckForExternalChanges() {
	raw.StoreCheckForExternalChanges(s.handle)
	runtime.KeepAlive(s)
}

// Typed reads

// Bool reads a boolean value.
func (s *Store) Bool(key string) (bool, bool) {
	v, ok := raw.StoreGetBool(s.handle, key)
	runtime.KeepAlive(s)
	return v, ok
}

// Int reads a 64-bit signed integer as a Go int.
func (s *Store) Int(key string) (int, bool) {
	v, ok := raw.StoreGetInt64(s.handle, key)
	runtime.KeepAlive(s)
	if !ok || v < math.MinInt || v > math.MaxInt {
		return 0, false
	}
	return int(v), true
}

// Uint reads a 64-bit unsigned integer as a Go uint.
func (s *Store) Uint(key string) (uint, bool) {
	v, ok := raw.StoreGetUint64(s.handle, key)
	runtime.KeepAlive(s)
	if !ok || v > math.MaxUint {
		return 0, false
	}
	return uint(v), true
}

// Int32 reads a 32-bit signed integer.
func (s *Store) Int32(key string) (int32, bool) {
	v, ok := raw.StoreGetInt32(s.handle, key)
	runtime.KeepAlive(s)
	return v, ok
}

// Uint32 reads a 32-bit unsigned integer.
func (s *Store) Uint32(key string) (uint32, bool) {
	v, ok := raw.StoreGetUint32(s.handle, key)
	runtime.KeepAlive(s)
	return v, ok
}

// Int64 reads a 64-bit signed integer.
func (s *Store) Int64(key string) (int64, bool) {
	v, ok := raw.StoreGetInt64(s.handle, key)
	runtime.KeepAlive(s)
	return v, ok
}

// Uint64 reads a 64-bit unsigned integer.
func (s *Store) Uint64(key string) (uint64, bool) {
	v, ok := raw.StoreGetUint64(s.handle, key)
	runtime.KeepAlive(s)
	return v, ok
}

// Float32 reads a 32-bit floating-point number.
func (s *Store) Float32(key string) (float32, bool) {
	v, ok := raw.StoreGetFloat(s.handle, key)
	runtime.KeepAlive(s)
	return v, ok
}

// Float64 reads a 64-bit floating-point number.
func (s *Store) Float64(key string) (float64, bool) {
	v, ok := raw.StoreGetDouble(s.handle, key)
	runtime.KeepAlive(s)
	return v, ok
}

// String reads a UTF-8 string.
func (s *Store) String(key string) (string, bool) {
	v, ok := raw.StoreGetString(s.handle, key)
	runtime.KeepAlive(s)
	return v, ok
}

// Bytes reads a byte slice. The returned slice is a fresh copy owned by the caller.
func (s *Store) Bytes(key string) ([]byte, bool) {
	v, ok := raw.StoreGetBytes(s.handle, key)
	runtime.KeepAlive(s)
	return v, ok
}

// Strings reads a slice of strings.
func (s *Store) Strings(key string) ([]string, bool) {
	v, ok := raw.StoreGetStrings(s.handle, key)
	runtime.KeepAlive(s)
	return v, ok
}

// Number reads an exact integer stored as a 64-bit float (JavaScript/react-native-mmkv
// compatible). Returns (0, false) if missing, non-finite, fractional, or outside ±2^53.
func (s *Store) Number(key string) (int64, bool) {
	f, ok := s.Float64(key)
	if !ok || math.IsNaN(f) || math.IsInf(f, 0) || math.Trunc(f) != f {
		return 0, false
	}
	if f < -float64(maxSafeInteger) || f > float64(maxSafeInteger) {
		return 0, false
	}
	return int64(f), true
}

// ValueSize returns the byte length of the string or bytes stored under key
// without reading the value.
func (s *Store) ValueSize(key string) (int, bool) {
	n, ok := raw.StoreValueSize(s.handle, key)
	runtime.KeepAlive(s)
	if !ok {
		return 0, false
	}
	return int(n), true
}

// Typed writes

// SetBool stores a boolean value and reports whether the store accepted it.
func (s *Store) SetBool(key string, value bool, opts ...WriteOption) bool {
	ok := raw.StoreSetBool(s.handle, key, value, resolveWriteOptions(opts))
	runtime.KeepAlive(s)
	return ok
}

// SetInt stores a Go int as a 64-bit signed integer and reports whether the store accepted it.
func (s *Store) SetInt(key string, value int, opts ...WriteOption) bool {
	ok := raw.StoreSetInt64(s.handle, key, int64(value), resolveWriteOptions(opts))
	runtime.KeepAlive(s)
	return ok
}

// SetUint stores a Go uint as a 64-bit unsigned integer and reports whether the store accepted it.
func (s *Store) SetUint(key string, value uint, opts ...WriteOption) bool {
	ok := raw.StoreSetUint64(s.handle, key, uint64(value), resolveWriteOptions(opts))
	runtime.KeepAlive(s)
	return ok
}

// SetInt32 stores a 32-bit signed integer and reports whether the store accepted it.
func (s *Store) SetInt32(key string, value int32, opts ...WriteOption) bool {
	ok := raw.StoreSetInt32(s.handle, key, value, resolveWriteOptions(opts))
	runtime.KeepAlive(s)
	return ok
}

// SetUint32 stores a 32-bit unsigned integer and reports whether the store accepted it.
func (s *Store) SetUint32(key string, value uint32, opts ...WriteOption) bool {
	ok := raw.StoreSetUint32(s.handle, key, value, resolveWriteOptions(opts))
	runtime.KeepAlive(s)
	return ok
}

// SetInt64 stores a 64-bit signed integer and reports whether the store accepted it.
func (s *Store) SetInt64(key string, value int64, opts ...WriteOption) bool {
	ok := raw.StoreSetInt64(s.handle, key, value, resolveWriteOptions(opts))
	runtime.KeepAlive(s)
	return ok
}

// SetUint64 stores a 64-bit unsigned integer and reports whether the store accepted it.
func (s *Store) SetUint64(key string, value uint64, opts ...WriteOption) bool {
	ok := raw.StoreSetUint64(s.handle, key, value, resolveWriteOptions(opts))
	runtime.KeepAlive(s)
	return ok
}

// SetFloat32 stores a 32-bit floating-point number and reports whether the store accepted it.
func (s *Store) SetFloat32(key string, value float32, opts ...WriteOption) bool {
	ok := raw.StoreSetFloat(s.handle, key, value, resolveWriteOptions(opts))
	runtime.KeepAlive(s)
	return ok
}

// SetFloat64 stores a 64-bit floating-point number and reports whether the store accepted it.
func (s *Store) SetFloat64(key string, value float64, opts ...WriteOption) bool {
	ok := raw.StoreSetDouble(s.handle, key, value, resolveWriteOptions(opts))
	runtime.KeepAlive(s)
	return ok
}

// SetString stores a UTF-8 string and reports whether the store accepted it.
func (s *Store) SetString(key string, value string, opts ...WriteOption) bool {
	ok := raw.StoreSetString(s.handle, key, value, resolveWriteOptions(opts))
	runtime.KeepAlive(s)
	return ok
}

// SetBytes stores a byte slice and reports whether the store accepted it.
func (s *Store) SetBytes(key string, value []byte, opts ...WriteOption) bool {
	ok := raw.StoreSetBytes(s.handle, key, value, resolveWriteOptions(opts))
	runtime.KeepAlive(s)
	return ok
}

// SetStrings stores a slice of strings and reports whether the store accepted it.
func (s *Store) SetStrings(key string, value []string, opts ...WriteOption) bool {
	ok := raw.StoreSetStrings(s.handle, key, value, resolveWriteOptions(opts))
	runtime.KeepAlive(s)
	return ok
}

// SetNumber stores an exact integer as a 64-bit float (JavaScript/react-native-mmkv
// compatible). Returns false without writing if value is outside ±2^53.
func (s *Store) SetNumber(key string, value int64, opts ...WriteOption) bool {
	if value < -maxSafeInteger || value > maxSafeInteger {
		return false
	}
	return s.SetFloat64(key, float64(value), opts...)
}

// Keys, removal & import

// Contains reports whether key has a non-expired value in the store.
func (s *Store) Contains(key string) bool {
	ok := raw.StoreContains(s.handle, key)
	runtime.KeepAlive(s)
	return ok
}

// Count returns the number of non-expired keys in the store.
func (s *Store) Count() int {
	n := raw.StoreCount(s.handle)
	runtime.KeepAlive(s)
	return int(n)
}

// Keys returns all non-expired keys in the store in no particular order.
func (s *Store) Keys() []string {
	keys := raw.StoreKeys(s.handle)
	runtime.KeepAlive(s)
	return keys
}

// KeysUnder returns prefix (if present) and every key under it.
// A key is under prefix when it begins with prefix followed by the separator
// (default "."; customize with WithSeparator).
func (s *Store) KeysUnder(prefix string, opts ...PrefixOption) []string {
	keys := raw.StoreKeysUnder(s.handle, prefix, resolvePrefixOptions(opts))
	runtime.KeepAlive(s)
	return keys
}

// Remove deletes key and its value, reporting whether a value was removed.
func (s *Store) Remove(key string) bool {
	ok := raw.StoreRemove(s.handle, key)
	runtime.KeepAlive(s)
	return ok
}

// RemoveMany deletes all listed keys in one operation.
func (s *Store) RemoveMany(keys []string) {
	raw.StoreRemoveMany(s.handle, keys)
	runtime.KeepAlive(s)
}

// RemoveUnder deletes prefix and every key under it in one operation.
func (s *Store) RemoveUnder(prefix string, opts ...PrefixOption) {
	raw.StoreRemoveUnder(s.handle, prefix, resolvePrefixOptions(opts))
	runtime.KeepAlive(s)
}

// RemoveAll deletes every key and shrinks the store's file back to its initial size.
func (s *Store) RemoveAll() {
	raw.StoreRemoveAll(s.handle, false)
	runtime.KeepAlive(s)
}

// RemoveAllKeepingCapacity deletes every key while keeping the store's file at
// its current size.
func (s *Store) RemoveAllKeepingCapacity() {
	raw.StoreRemoveAll(s.handle, true)
	runtime.KeepAlive(s)
}

// ImportAll copies every key and value from source into s, replacing existing
// keys, and returns the number of keys copied.
func (s *Store) ImportAll(source *Store) int {
	if source == nil {
		return 0
	}
	n := raw.StoreImportAll(s.handle, source.handle)
	runtime.KeepAlive(s)
	runtime.KeepAlive(source)
	return int(n)
}

// Exclusive access

// Exclusive runs fn while holding exclusive access to the store.
//
// Nothing else can read or write the store until fn returns: not another
// goroutine, and for a multi-process store not another process or another copy
// of MMKV in this process. Listeners receive one coalesced batch of changed
// keys once the outermost Exclusive call returns.
//
// Exclusive pins the current goroutine to its OS thread for the duration of fn
// via runtime.LockOSThread and supports nested (recursive) calls. If the store
// is suspended or closed, Exclusive returns (false, nil) without calling fn.
//
// Do not call Close or Suspend on the store from inside fn (they return
// ErrLocked), and do not call runtime.UnlockOSThread inside fn.
func (s *Store) Exclusive(fn func() error) (locked bool, err error) {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()

	if !raw.StoreLockExclusive(s.handle) {
		runtime.KeepAlive(s)
		return false, nil
	}
	locked = true

	key := lockKey{files: s.files, tid: raw.CurrentOSThreadID()}
	adjustHeldLock(key, +1)

	defer func() {
		// Decrement lock depth before unlocking so listeners notified during
		// unlock are not treated as running inside the locked block.
		adjustHeldLock(key, -1)

		unlocked := raw.StoreUnlockExclusive(s.handle)
		runtime.KeepAlive(s)
		if !unlocked {
			// The original OS thread still holds the lock.
			adjustHeldLock(key, +1)
			err = errors.Join(err, ErrLockThreadMismatch)
		}
	}()

	if fn != nil {
		err = fn()
	}
	return locked, err
}

// Maintenance & backup

// ByteSize returns the size of the store's file in bytes.
func (s *Store) ByteSize() int {
	n := raw.StoreByteSize(s.handle)
	runtime.KeepAlive(s)
	return int(n)
}

// UsedByteSize returns the number of bytes in the store's file holding live data.
func (s *Store) UsedByteSize() int {
	n := raw.StoreUsedByteSize(s.handle)
	runtime.KeepAlive(s)
	return int(n)
}

// Trim rewrites the store's file without space left behind by removed and
// overwritten values.
func (s *Store) Trim() {
	raw.StoreTrim(s.handle)
	runtime.KeepAlive(s)
}

// ReleaseMemory drops the store's in-memory cache and file mapping without
// losing data. The next read or write reloads the file.
func (s *Store) ReleaseMemory() {
	raw.StoreReleaseMemory(s.handle)
	runtime.KeepAlive(s)
}

// Sync blocks until the store's contents are flushed to disk.
func (s *Store) Sync() {
	raw.StoreSync(s.handle)
	runtime.KeepAlive(s)
}

// ExpiryEnabled reports whether the store's file format currently records
// per-key expiration timestamps.
func (s *Store) ExpiryEnabled() bool {
	v := raw.StoreIsExpiryEnabled(s.handle)
	runtime.KeepAlive(s)
	return v
}

// DisableExpiry rewrites the store's file in the non-expiring format compatible
// with react-native-mmkv, dropping expired keys and keeping all other keys
// indefinitely.
func (s *Store) DisableExpiry() error {
	status := raw.StoreDisableExpiry(s.handle)
	runtime.KeepAlive(s)
	return statusError(status)
}

// Rekey re-encrypts the store with enc, or decrypts it when enc is NoEncryption.
func (s *Store) Rekey(enc Encryption) error {
	status := raw.StoreRekey(s.handle, enc.kind, enc.key)
	runtime.KeepAlive(s)
	return statusError(status)
}

// BackUp copies the store's files into backupDir, replacing any existing copy there.
func (s *Store) BackUp(backupDir string) error {
	status := raw.StoreBackUp(s.handle, backupDir)
	runtime.KeepAlive(s)
	return statusError(status)
}

// Restore replaces the store's contents with its copy in backupDir and reports
// whether backupDir held a copy of the store.
func (s *Store) Restore(backupDir string) (restored bool, err error) {
	restored, status := raw.StoreRestore(s.handle, backupDir)
	runtime.KeepAlive(s)
	return restored, statusError(status)
}
