// Package raw mirrors Sources/CSwiftMMKV/include/swiftmmkv.h one-to-one over CGo.
package raw

/*
#cgo CFLAGS: -I${SRCDIR}/lib
#cgo darwin LDFLAGS: -L${SRCDIR}/lib -lswiftmmkv -lc++ -lz -L/usr/lib/swift
#cgo linux LDFLAGS: -L${SRCDIR}/lib -lswiftmmkv -lstdc++ -lz -lm -lpthread -ldl

#include <stdlib.h>
#include "swiftmmkv.h"
#include "trampolines.h"
*/
import "C"

import (
	"bytes"
	"fmt"
	"runtime/cgo"
	"strings"
	"unsafe"
)

// Version

const ABI_VERSION uint32 = C.SWIFTMMKV_ABI_VERSION

func ABIVersion() uint32 {
	return uint32(C.swiftmmkv_abi_version())
}

func init() {
	if got := ABIVersion(); got != ABI_VERSION {
		panic(fmt.Sprintf(
			"swiftmmkv: ABI version mismatch: linked library has version %d, header has %d",
			got, ABI_VERSION,
		))
	}
}

// Status

type Status = int32

const (
	StatusOK                           Status = C.SWIFTMMKV_OK
	StatusOpenFailed                   Status = C.SWIFTMMKV_OPEN_FAILED
	StatusInvalidEncryptionKey         Status = C.SWIFTMMKV_INVALID_ENCRYPTION_KEY
	StatusRekeyFailed                  Status = C.SWIFTMMKV_REKEY_FAILED
	StatusStoreIsOpen                  Status = C.SWIFTMMKV_STORE_IS_OPEN
	StatusStoresAreOpen                Status = C.SWIFTMMKV_STORES_ARE_OPEN
	StatusDirectoryUnreadable          Status = C.SWIFTMMKV_DIRECTORY_UNREADABLE
	StatusStoreIsSuspended             Status = C.SWIFTMMKV_STORE_IS_SUSPENDED
	StatusInvalidArgument              Status = C.SWIFTMMKV_INVALID_ARGUMENT
	StatusBackupFailed                 Status = C.SWIFTMMKV_BACKUP_FAILED
	StatusRestoreFailed                Status = C.SWIFTMMKV_RESTORE_FAILED
	StatusStoresNotBackedUp            Status = C.SWIFTMMKV_STORES_NOT_BACKED_UP
	StatusStoresNotRestored            Status = C.SWIFTMMKV_STORES_NOT_RESTORED
	StatusBackupInvalid                Status = C.SWIFTMMKV_BACKUP_INVALID
	StatusBackupIsStoreDirectory       Status = C.SWIFTMMKV_BACKUP_IS_STORE_DIRECTORY
	StatusWriteFailed                  Status = C.SWIFTMMKV_WRITE_FAILED
	StatusAppGroupContainerUnavailable Status = C.SWIFTMMKV_APP_GROUP_CONTAINER_UNAVAILABLE
	StatusDisableExpiryFailed          Status = C.SWIFTMMKV_DISABLE_EXPIRY_FAILED
	StatusUnknownError                 Status = C.SWIFTMMKV_UNKNOWN_ERROR
	StatusStoreIsClosed                Status = C.SWIFTMMKV_STORE_IS_CLOSED
)

func StatusMessage(status Status) string {
	return C.GoString(C.swiftmmkv_status_message(C.swiftmmkv_status(status)))
}

// Expiry

type Expiry = uint64

const ExpiryDefault Expiry = C.SWIFTMMKV_EXPIRY_DEFAULT

func ExpiryNever() Expiry {
	return Expiry(C.swiftmmkv_expiry_never())
}

func ExpiryAfter(seconds float64) Expiry {
	return Expiry(C.swiftmmkv_expiry_after(C.double(seconds)))
}

func ExpiryAt(secondsSince1970 float64) Expiry {
	return Expiry(C.swiftmmkv_expiry_at(C.double(secondsSince1970)))
}

// Configuration

type Mode = int32

const (
	ModeSingleProcess Mode = C.SWIFTMMKV_MODE_SINGLE_PROCESS
	ModeMultiProcess  Mode = C.SWIFTMMKV_MODE_MULTI_PROCESS
)

type Encryption = int32

const (
	EncryptionNone   Encryption = C.SWIFTMMKV_ENCRYPTION_NONE
	EncryptionAES128 Encryption = C.SWIFTMMKV_ENCRYPTION_AES128
	EncryptionAES256 Encryption = C.SWIFTMMKV_ENCRYPTION_AES256
)

type Recovery = int32

const (
	RecoveryDiscard Recovery = C.SWIFTMMKV_RECOVERY_DISCARD
	RecoveryRecover Recovery = C.SWIFTMMKV_RECOVERY_RECOVER
)

type FileProtection = int32

const (
	FileProtectionCompleteUntilFirstUserAuthentication FileProtection = C.SWIFTMMKV_FILE_PROTECTION_COMPLETE_UNTIL_FIRST_USER_AUTHENTICATION
	FileProtectionNone                                 FileProtection = C.SWIFTMMKV_FILE_PROTECTION_NONE
	FileProtectionUnchanged                            FileProtection = C.SWIFTMMKV_FILE_PROTECTION_UNCHANGED
)

type Configuration struct {
	ptr *C.swiftmmkv_configuration
}

func ConfigurationCreate(directory string, mode Mode) Configuration {
	cDir := C.CString(directory)
	defer C.free(unsafe.Pointer(cDir))
	return Configuration{ptr: C.swiftmmkv_configuration_create(cDir, C.swiftmmkv_mode(mode))}
}

func ConfigurationCreateTemporary() Configuration {
	return Configuration{ptr: C.swiftmmkv_configuration_create_temporary()}
}

func ConfigurationDestroy(configuration Configuration) {
	C.swiftmmkv_configuration_destroy(configuration.ptr)
}

func ConfigurationSetID(configuration Configuration, id string) {
	cID := C.CString(id)
	defer C.free(unsafe.Pointer(cID))
	C.swiftmmkv_configuration_set_id(configuration.ptr, cID)
}

func ConfigurationSetDirectory(configuration Configuration, directory string) {
	cDir := C.CString(directory)
	defer C.free(unsafe.Pointer(cDir))
	C.swiftmmkv_configuration_set_directory(configuration.ptr, cDir)
}

func ConfigurationDirectory(configuration Configuration) string {
	buf := make([]byte, 256)
	for {
		var outLen C.size_t
		C.swiftmmkv_configuration_directory(
			configuration.ptr,
			(*C.char)(unsafe.Pointer(&buf[0])),
			C.size_t(len(buf)),
			&outLen,
		)
		n := int(outLen)
		if n < len(buf) {
			return string(buf[:n])
		}
		buf = make([]byte, n+1)
	}
}

func ConfigurationSetMode(configuration Configuration, mode Mode) {
	C.swiftmmkv_configuration_set_mode(configuration.ptr, C.swiftmmkv_mode(mode))
}

func ConfigurationSetReadOnly(configuration Configuration, readOnly bool) {
	C.swiftmmkv_configuration_set_read_only(configuration.ptr, C.bool(readOnly))
}

func ConfigurationSetEncryption(configuration Configuration, encryption Encryption, key []byte) {
	var ptr unsafe.Pointer
	if len(key) > 0 {
		ptr = unsafe.Pointer(&key[0])
	}
	C.swiftmmkv_configuration_set_encryption(
		configuration.ptr,
		C.swiftmmkv_encryption(encryption),
		ptr,
		C.size_t(len(key)),
	)
}

func ConfigurationSetExpectedCapacity(configuration Configuration, numBytes uint) {
	C.swiftmmkv_configuration_set_expected_capacity(configuration.ptr, C.size_t(numBytes))
}

func ConfigurationSetRecovery(configuration Configuration, recovery Recovery) {
	C.swiftmmkv_configuration_set_recovery(configuration.ptr, C.swiftmmkv_recovery(recovery))
}

func ConfigurationSetFileProtection(configuration Configuration, protection FileProtection) {
	C.swiftmmkv_configuration_set_file_protection(configuration.ptr, C.swiftmmkv_file_protection(protection))
}

func ConfigurationSetCompareBeforeSet(configuration Configuration, enabled bool) {
	C.swiftmmkv_configuration_set_compare_before_set(configuration.ptr, C.bool(enabled))
}

func ConfigurationSetItemSizeLimit(configuration Configuration, numBytes uint) {
	C.swiftmmkv_configuration_set_item_size_limit(configuration.ptr, C.size_t(numBytes))
}

func ConfigurationSetDefaultExpiry(configuration Configuration, expiry Expiry) {
	C.swiftmmkv_configuration_set_default_expiry(configuration.ptr, C.swiftmmkv_expiry(expiry))
}

// Stores

type Store struct {
	ptr *C.swiftmmkv_store
}

func (s Store) IsNil() bool { return s.ptr == nil }

func StoreOpen(configuration Configuration) (Store, Status) {
	var outStore *C.swiftmmkv_store
	status := Status(C.swiftmmkv_store_open(configuration.ptr, &outStore))
	return Store{ptr: outStore}, status
}

func StoreDestroy(store Store) {
	C.swiftmmkv_store_destroy(store.ptr)
}

// Helpers for NUL checks and packed string lists

func hasNUL(s string) bool {
	return strings.IndexByte(s, 0) >= 0
}

func packStrings(values []string) ([]byte, bool) {
	if len(values) == 0 {
		return nil, true
	}
	total := 0
	for _, s := range values {
		if hasNUL(s) {
			return nil, false
		}
		total += len(s) + 1
	}
	buf := make([]byte, 0, total)
	for _, s := range values {
		buf = append(buf, s...)
		buf = append(buf, 0)
	}
	return buf, true
}

func unpackStrings(buf []byte, count int) []string {
	if count == 0 {
		return []string{}
	}
	out := make([]string, 0, count)
	rest := buf
	for len(out) < count {
		idx := bytes.IndexByte(rest, 0)
		if idx < 0 {
			out = append(out, string(rest))
			break
		}
		out = append(out, string(rest[:idx]))
		rest = rest[idx+1:]
	}
	return out
}

// Writes

func StoreSetBool(store Store, key string, value bool, expiry Expiry) bool {
	if hasNUL(key) {
		return false
	}
	cKey := C.CString(key)
	defer C.free(unsafe.Pointer(cKey))
	return bool(C.swiftmmkv_store_set_bool(store.ptr, cKey, C.bool(value), C.swiftmmkv_expiry(expiry)))
}

func StoreSetInt32(store Store, key string, value int32, expiry Expiry) bool {
	if hasNUL(key) {
		return false
	}
	cKey := C.CString(key)
	defer C.free(unsafe.Pointer(cKey))
	return bool(C.swiftmmkv_store_set_int32(store.ptr, cKey, C.int32_t(value), C.swiftmmkv_expiry(expiry)))
}

func StoreSetUint32(store Store, key string, value uint32, expiry Expiry) bool {
	if hasNUL(key) {
		return false
	}
	cKey := C.CString(key)
	defer C.free(unsafe.Pointer(cKey))
	return bool(C.swiftmmkv_store_set_uint32(store.ptr, cKey, C.uint32_t(value), C.swiftmmkv_expiry(expiry)))
}

func StoreSetInt64(store Store, key string, value int64, expiry Expiry) bool {
	if hasNUL(key) {
		return false
	}
	cKey := C.CString(key)
	defer C.free(unsafe.Pointer(cKey))
	return bool(C.swiftmmkv_store_set_int64(store.ptr, cKey, C.int64_t(value), C.swiftmmkv_expiry(expiry)))
}

func StoreSetUint64(store Store, key string, value uint64, expiry Expiry) bool {
	if hasNUL(key) {
		return false
	}
	cKey := C.CString(key)
	defer C.free(unsafe.Pointer(cKey))
	return bool(C.swiftmmkv_store_set_uint64(store.ptr, cKey, C.uint64_t(value), C.swiftmmkv_expiry(expiry)))
}

func StoreSetFloat(store Store, key string, value float32, expiry Expiry) bool {
	if hasNUL(key) {
		return false
	}
	cKey := C.CString(key)
	defer C.free(unsafe.Pointer(cKey))
	return bool(C.swiftmmkv_store_set_float(store.ptr, cKey, C.float(value), C.swiftmmkv_expiry(expiry)))
}

func StoreSetDouble(store Store, key string, value float64, expiry Expiry) bool {
	if hasNUL(key) {
		return false
	}
	cKey := C.CString(key)
	defer C.free(unsafe.Pointer(cKey))
	return bool(C.swiftmmkv_store_set_double(store.ptr, cKey, C.double(value), C.swiftmmkv_expiry(expiry)))
}

func StoreSetString(store Store, key string, value string, expiry Expiry) bool {
	if hasNUL(key) || hasNUL(value) {
		return false
	}
	cKey := C.CString(key)
	defer C.free(unsafe.Pointer(cKey))
	cVal := C.CString(value)
	defer C.free(unsafe.Pointer(cVal))
	return bool(C.swiftmmkv_store_set_string(store.ptr, cKey, cVal, C.swiftmmkv_expiry(expiry)))
}

func StoreSetBytes(store Store, key string, value []byte, expiry Expiry) bool {
	if hasNUL(key) {
		return false
	}
	cKey := C.CString(key)
	defer C.free(unsafe.Pointer(cKey))
	var ptr unsafe.Pointer
	if len(value) > 0 {
		ptr = unsafe.Pointer(&value[0])
	}
	return bool(C.swiftmmkv_store_set_bytes(store.ptr, cKey, ptr, C.size_t(len(value)), C.swiftmmkv_expiry(expiry)))
}

func StoreSetStrings(store Store, key string, values []string, expiry Expiry) bool {
	if hasNUL(key) {
		return false
	}
	packed, ok := packStrings(values)
	if !ok {
		return false
	}
	cKey := C.CString(key)
	defer C.free(unsafe.Pointer(cKey))
	var ptr *C.char
	if len(packed) > 0 {
		ptr = (*C.char)(unsafe.Pointer(&packed[0]))
	}
	return bool(C.swiftmmkv_store_set_strings(store.ptr, cKey, ptr, C.size_t(len(packed)), C.swiftmmkv_expiry(expiry)))
}

// Reads

func StoreGetBool(store Store, key string) (bool, bool) {
	if hasNUL(key) {
		return false, false
	}
	cKey := C.CString(key)
	defer C.free(unsafe.Pointer(cKey))
	var out C.bool
	if !bool(C.swiftmmkv_store_get_bool(store.ptr, cKey, &out)) {
		return false, false
	}
	return bool(out), true
}

func StoreGetInt32(store Store, key string) (int32, bool) {
	if hasNUL(key) {
		return 0, false
	}
	cKey := C.CString(key)
	defer C.free(unsafe.Pointer(cKey))
	var out C.int32_t
	if !bool(C.swiftmmkv_store_get_int32(store.ptr, cKey, &out)) {
		return 0, false
	}
	return int32(out), true
}

func StoreGetUint32(store Store, key string) (uint32, bool) {
	if hasNUL(key) {
		return 0, false
	}
	cKey := C.CString(key)
	defer C.free(unsafe.Pointer(cKey))
	var out C.uint32_t
	if !bool(C.swiftmmkv_store_get_uint32(store.ptr, cKey, &out)) {
		return 0, false
	}
	return uint32(out), true
}

func StoreGetInt64(store Store, key string) (int64, bool) {
	if hasNUL(key) {
		return 0, false
	}
	cKey := C.CString(key)
	defer C.free(unsafe.Pointer(cKey))
	var out C.int64_t
	if !bool(C.swiftmmkv_store_get_int64(store.ptr, cKey, &out)) {
		return 0, false
	}
	return int64(out), true
}

func StoreGetUint64(store Store, key string) (uint64, bool) {
	if hasNUL(key) {
		return 0, false
	}
	cKey := C.CString(key)
	defer C.free(unsafe.Pointer(cKey))
	var out C.uint64_t
	if !bool(C.swiftmmkv_store_get_uint64(store.ptr, cKey, &out)) {
		return 0, false
	}
	return uint64(out), true
}

func StoreGetFloat(store Store, key string) (float32, bool) {
	if hasNUL(key) {
		return 0, false
	}
	cKey := C.CString(key)
	defer C.free(unsafe.Pointer(cKey))
	var out C.float
	if !bool(C.swiftmmkv_store_get_float(store.ptr, cKey, &out)) {
		return 0, false
	}
	return float32(out), true
}

func StoreGetDouble(store Store, key string) (float64, bool) {
	if hasNUL(key) {
		return 0, false
	}
	cKey := C.CString(key)
	defer C.free(unsafe.Pointer(cKey))
	var out C.double
	if !bool(C.swiftmmkv_store_get_double(store.ptr, cKey, &out)) {
		return 0, false
	}
	return float64(out), true
}

func StoreValueSize(store Store, key string) (uint, bool) {
	if hasNUL(key) {
		return 0, false
	}
	cKey := C.CString(key)
	defer C.free(unsafe.Pointer(cKey))
	var out C.size_t
	if !bool(C.swiftmmkv_store_value_size(store.ptr, cKey, &out)) {
		return 0, false
	}
	return uint(out), true
}

func StoreGetString(store Store, key string) (string, bool) {
	if hasNUL(key) {
		return "", false
	}
	cKey := C.CString(key)
	defer C.free(unsafe.Pointer(cKey))

	buf := make([]byte, 256)
	for {
		var outLen C.size_t
		if !bool(C.swiftmmkv_store_get_string(
			store.ptr,
			cKey,
			(*C.char)(unsafe.Pointer(&buf[0])),
			C.size_t(len(buf)),
			&outLen,
		)) {
			return "", false
		}
		n := int(outLen)
		if n < len(buf) {
			return string(buf[:n]), true
		}
		buf = make([]byte, n+1)
	}
}

func StoreGetBytes(store Store, key string) ([]byte, bool) {
	if hasNUL(key) {
		return nil, false
	}
	cKey := C.CString(key)
	defer C.free(unsafe.Pointer(cKey))

	buf := make([]byte, 256)
	for {
		var outCount C.size_t
		if !bool(C.swiftmmkv_store_get_bytes(
			store.ptr,
			cKey,
			unsafe.Pointer(&buf[0]),
			C.size_t(len(buf)),
			&outCount,
		)) {
			return nil, false
		}
		n := int(outCount)
		if n <= len(buf) {
			out := make([]byte, n)
			copy(out, buf[:n])
			return out, true
		}
		buf = make([]byte, n)
	}
}

func StoreGetStrings(store Store, key string) ([]string, bool) {
	if hasNUL(key) {
		return nil, false
	}
	cKey := C.CString(key)
	defer C.free(unsafe.Pointer(cKey))

	buf := make([]byte, 256)
	for {
		var outSize, outCount C.size_t
		if !bool(C.swiftmmkv_store_get_strings(
			store.ptr,
			cKey,
			(*C.char)(unsafe.Pointer(&buf[0])),
			C.size_t(len(buf)),
			&outSize,
			&outCount,
		)) {
			return nil, false
		}
		size := int(outSize)
		if size <= len(buf) {
			return unpackStrings(buf[:size], int(outCount)), true
		}
		buf = make([]byte, size)
	}
}

// Keys

func StoreContains(store Store, key string) bool {
	if hasNUL(key) {
		return false
	}
	cKey := C.CString(key)
	defer C.free(unsafe.Pointer(cKey))
	return bool(C.swiftmmkv_store_contains(store.ptr, cKey))
}

func StoreCount(store Store) uint {
	return uint(C.swiftmmkv_store_count(store.ptr))
}

func StoreKeys(store Store) []string {
	buf := make([]byte, 256)
	for {
		var outSize, outCount C.size_t
		C.swiftmmkv_store_keys(
			store.ptr,
			(*C.char)(unsafe.Pointer(&buf[0])),
			C.size_t(len(buf)),
			&outSize,
			&outCount,
		)
		size := int(outSize)
		if size <= len(buf) {
			return unpackStrings(buf[:size], int(outCount))
		}
		buf = make([]byte, size)
	}
}

func StoreKeysUnder(store Store, prefix string, separator *string) []string {
	if hasNUL(prefix) {
		return []string{}
	}
	cPrefix := C.CString(prefix)
	defer C.free(unsafe.Pointer(cPrefix))
	var cSep *C.char
	if separator != nil {
		if hasNUL(*separator) {
			return []string{}
		}
		cSep = C.CString(*separator)
		defer C.free(unsafe.Pointer(cSep))
	}

	buf := make([]byte, 256)
	for {
		var outSize, outCount C.size_t
		C.swiftmmkv_store_keys_under(
			store.ptr,
			cPrefix,
			cSep,
			(*C.char)(unsafe.Pointer(&buf[0])),
			C.size_t(len(buf)),
			&outSize,
			&outCount,
		)
		size := int(outSize)
		if size <= len(buf) {
			return unpackStrings(buf[:size], int(outCount))
		}
		buf = make([]byte, size)
	}
}

// Removal & Import

func StoreRemove(store Store, key string) bool {
	if hasNUL(key) {
		return false
	}
	cKey := C.CString(key)
	defer C.free(unsafe.Pointer(cKey))
	return bool(C.swiftmmkv_store_remove(store.ptr, cKey))
}

func StoreRemoveMany(store Store, keys []string) {
	if len(keys) == 0 {
		C.swiftmmkv_store_remove_many(store.ptr, nil, 0)
		return
	}
	valid := keys
	for _, k := range keys {
		if hasNUL(k) {
			filtered := make([]string, 0, len(keys))
			for _, candidate := range keys {
				if !hasNUL(candidate) {
					filtered = append(filtered, candidate)
				}
			}
			valid = filtered
			break
		}
	}
	packed, _ := packStrings(valid)
	var ptr *C.char
	if len(packed) > 0 {
		ptr = (*C.char)(unsafe.Pointer(&packed[0]))
	}
	C.swiftmmkv_store_remove_many(store.ptr, ptr, C.size_t(len(packed)))
}

func StoreRemoveUnder(store Store, prefix string, separator *string) {
	if hasNUL(prefix) {
		return
	}
	cPrefix := C.CString(prefix)
	defer C.free(unsafe.Pointer(cPrefix))
	var cSep *C.char
	if separator != nil {
		if hasNUL(*separator) {
			return
		}
		cSep = C.CString(*separator)
		defer C.free(unsafe.Pointer(cSep))
	}
	C.swiftmmkv_store_remove_under(store.ptr, cPrefix, cSep)
}

func StoreRemoveAll(store Store, keepingCapacity bool) {
	C.swiftmmkv_store_remove_all(store.ptr, C.bool(keepingCapacity))
}

func StoreImportAll(store Store, source Store) uint {
	return uint(C.swiftmmkv_store_import_all(store.ptr, source.ptr))
}

// Exclusive Access

type LockedCallback func(store Store)

func StoreWithExclusiveLock(store Store, body LockedCallback) {
	state := &lockedCallbackState{fn: body}
	h := cgo.NewHandle(state)
	defer h.Delete()
	C.swiftmmkv_go_store_with_exclusive_lock(store.ptr, C.uintptr_t(h))
	if state.panicked {
		panic(state.panicVal)
	}
}

func StoreLockExclusive(store Store) bool {
	return bool(C.swiftmmkv_store_lock_exclusive(store.ptr))
}

func StoreUnlockExclusive(store Store) bool {
	return bool(C.swiftmmkv_store_unlock_exclusive(store.ptr))
}

// Changes

type ChangeBatch struct {
	Keys       []string
	IsExternal bool
}

type ChangeCallback func(batch ChangeBatch)
type ContextRelease func()

type Subscription struct {
	ptr *C.swiftmmkv_subscription
}

func SubscriptionCancel(subscription Subscription) {
	C.swiftmmkv_subscription_cancel(subscription.ptr)
}

func StoreSubscribe(store Store, onChange ChangeCallback, release ContextRelease) Subscription {
	h := cgo.NewHandle(&changeCallbackState{fn: onChange, release: release})
	return Subscription{ptr: C.swiftmmkv_go_store_subscribe(store.ptr, C.uintptr_t(h))}
}

func StoreSubscribeKey(store Store, key string, onChange ChangeCallback, release ContextRelease) Subscription {
	cKey := C.CString(key)
	defer C.free(unsafe.Pointer(cKey))
	h := cgo.NewHandle(&changeCallbackState{fn: onChange, release: release})
	return Subscription{ptr: C.swiftmmkv_go_store_subscribe_key(store.ptr, cKey, C.uintptr_t(h))}
}

func StoreSubscribeUnder(store Store, prefix string, separator *string, onChange ChangeCallback, release ContextRelease) Subscription {
	cPrefix := C.CString(prefix)
	defer C.free(unsafe.Pointer(cPrefix))
	var cSep *C.char
	if separator != nil {
		cSep = C.CString(*separator)
		defer C.free(unsafe.Pointer(cSep))
	}
	h := cgo.NewHandle(&changeCallbackState{fn: onChange, release: release})
	return Subscription{ptr: C.swiftmmkv_go_store_subscribe_under(store.ptr, cPrefix, cSep, C.uintptr_t(h))}
}

func StoreCheckForExternalChanges(store Store) {
	C.swiftmmkv_store_check_for_external_changes(store.ptr)
}

// Suspension

func StoreIsSuspended(store Store) bool {
	return bool(C.swiftmmkv_store_is_suspended(store.ptr))
}

func StoreSuspend(store Store) {
	C.swiftmmkv_store_suspend(store.ptr)
}

func StoreResume(store Store) {
	C.swiftmmkv_store_resume(store.ptr)
}

// Closing

func StoreIsClosed(store Store) bool {
	return bool(C.swiftmmkv_store_is_closed(store.ptr))
}

func StoreClose(store Store) {
	C.swiftmmkv_store_close(store.ptr)
}

// Maintenance

func StoreByteSize(store Store) uint {
	return uint(C.swiftmmkv_store_byte_size(store.ptr))
}

func StoreUsedByteSize(store Store) uint {
	return uint(C.swiftmmkv_store_used_byte_size(store.ptr))
}

func StoreTrim(store Store) {
	C.swiftmmkv_store_trim(store.ptr)
}

func StoreReleaseMemory(store Store) {
	C.swiftmmkv_store_release_memory(store.ptr)
}

func StoreSync(store Store) {
	C.swiftmmkv_store_sync(store.ptr)
}

func StoreIsExpiryEnabled(store Store) bool {
	return bool(C.swiftmmkv_store_is_expiry_enabled(store.ptr))
}

func StoreDisableExpiry(store Store) Status {
	return Status(C.swiftmmkv_store_disable_expiry(store.ptr))
}

func StoreRekey(store Store, encryption Encryption, key []byte) Status {
	var ptr unsafe.Pointer
	if len(key) > 0 {
		ptr = unsafe.Pointer(&key[0])
	}
	return Status(C.swiftmmkv_store_rekey(store.ptr, C.swiftmmkv_encryption(encryption), ptr, C.size_t(len(key))))
}

func StoreBackUp(store Store, backup string) Status {
	if hasNUL(backup) {
		return StatusInvalidArgument
	}
	cBackup := C.CString(backup)
	defer C.free(unsafe.Pointer(cBackup))
	return Status(C.swiftmmkv_store_back_up(store.ptr, cBackup))
}

func StoreRestore(store Store, backup string) (bool, Status) {
	if hasNUL(backup) {
		return false, StatusInvalidArgument
	}
	cBackup := C.CString(backup)
	defer C.free(unsafe.Pointer(cBackup))
	var outRestored C.bool
	status := Status(C.swiftmmkv_store_restore(store.ptr, cBackup, &outRestored))
	return bool(outRestored), status
}

// Directories

func DirectoryContainsStore(directory, id string) bool {
	if hasNUL(directory) || hasNUL(id) {
		return false
	}
	cDir := C.CString(directory)
	defer C.free(unsafe.Pointer(cDir))
	cID := C.CString(id)
	defer C.free(unsafe.Pointer(cID))
	return bool(C.swiftmmkv_directory_contains_store(cDir, cID))
}

func DirectoryIsStoreValid(directory, id string) bool {
	if hasNUL(directory) || hasNUL(id) {
		return false
	}
	cDir := C.CString(directory)
	defer C.free(unsafe.Pointer(cDir))
	cID := C.CString(id)
	defer C.free(unsafe.Pointer(cID))
	return bool(C.swiftmmkv_directory_is_store_valid(cDir, cID))
}

func DirectoryRemoveStore(directory, id string) (bool, Status) {
	if hasNUL(directory) || hasNUL(id) {
		return false, StatusInvalidArgument
	}
	cDir := C.CString(directory)
	defer C.free(unsafe.Pointer(cDir))
	cID := C.CString(id)
	defer C.free(unsafe.Pointer(cID))
	var outRemoved C.bool
	status := Status(C.swiftmmkv_directory_remove_store(cDir, cID, &outRemoved))
	return bool(outRemoved), status
}

func DirectoryRemoveAllStores(directory string) (uint, Status) {
	if hasNUL(directory) {
		return 0, StatusInvalidArgument
	}
	cDir := C.CString(directory)
	defer C.free(unsafe.Pointer(cDir))
	var outCount C.size_t
	status := Status(C.swiftmmkv_directory_remove_all_stores(cDir, &outCount))
	return uint(outCount), status
}

func DirectoryBackUpStore(directory, id, backup string) (bool, Status) {
	if hasNUL(directory) || hasNUL(id) || hasNUL(backup) {
		return false, StatusInvalidArgument
	}
	cDir := C.CString(directory)
	defer C.free(unsafe.Pointer(cDir))
	cID := C.CString(id)
	defer C.free(unsafe.Pointer(cID))
	cBackup := C.CString(backup)
	defer C.free(unsafe.Pointer(cBackup))
	var outBackedUp C.bool
	status := Status(C.swiftmmkv_directory_back_up_store(cDir, cID, cBackup, &outBackedUp))
	return bool(outBackedUp), status
}

func DirectoryBackUpAllStores(directory, backup string) (uint, Status) {
	if hasNUL(directory) || hasNUL(backup) {
		return 0, StatusInvalidArgument
	}
	cDir := C.CString(directory)
	defer C.free(unsafe.Pointer(cDir))
	cBackup := C.CString(backup)
	defer C.free(unsafe.Pointer(cBackup))
	var outCount C.size_t
	status := Status(C.swiftmmkv_directory_back_up_all_stores(cDir, cBackup, &outCount))
	return uint(outCount), status
}

func DirectoryRestoreStore(directory, id, backup string) (bool, Status) {
	if hasNUL(directory) || hasNUL(id) || hasNUL(backup) {
		return false, StatusInvalidArgument
	}
	cDir := C.CString(directory)
	defer C.free(unsafe.Pointer(cDir))
	cID := C.CString(id)
	defer C.free(unsafe.Pointer(cID))
	cBackup := C.CString(backup)
	defer C.free(unsafe.Pointer(cBackup))
	var outRestored C.bool
	status := Status(C.swiftmmkv_directory_restore_store(cDir, cID, cBackup, &outRestored))
	return bool(outRestored), status
}

func DirectoryRestoreAllStores(directory, backup string) (uint, Status) {
	if hasNUL(directory) || hasNUL(backup) {
		return 0, StatusInvalidArgument
	}
	cDir := C.CString(directory)
	defer C.free(unsafe.Pointer(cDir))
	cBackup := C.CString(backup)
	defer C.free(unsafe.Pointer(cBackup))
	var outCount C.size_t
	status := Status(C.swiftmmkv_directory_restore_all_stores(cDir, cBackup, &outCount))
	return uint(outCount), status
}

// Logging

type LogLevel = int32

const (
	LogInfo    LogLevel = C.SWIFTMMKV_LOG_INFO
	LogWarning LogLevel = C.SWIFTMMKV_LOG_WARNING
	LogError   LogLevel = C.SWIFTMMKV_LOG_ERROR
	LogNone    LogLevel = C.SWIFTMMKV_LOG_NONE
)

type LogCallback func(level LogLevel, text, file, function string, line int32)

func LogMinimumLevel() LogLevel {
	return LogLevel(C.swiftmmkv_log_minimum_level())
}

func LogSetMinimumLevel(level LogLevel) {
	C.swiftmmkv_log_set_minimum_level(C.swiftmmkv_log_level(level))
}

func LogSetHandler(handler LogCallback, release ContextRelease) {
	if handler == nil {
		C.swiftmmkv_go_log_clear_handler()
		return
	}
	h := cgo.NewHandle(&logCallbackState{fn: handler, release: release})
	C.swiftmmkv_go_log_set_handler(C.uintptr_t(h))
}

// Integrity Failures

type IntegrityFailureKind = int32

const (
	IntegrityFailureChecksum   IntegrityFailureKind = C.SWIFTMMKV_INTEGRITY_FAILURE_CHECKSUM
	IntegrityFailureFileLength IntegrityFailureKind = C.SWIFTMMKV_INTEGRITY_FAILURE_FILE_LENGTH
)

type IntegrityFailureCallback func(id string, kind IntegrityFailureKind)

func SubscribeToIntegrityFailures(onFailure IntegrityFailureCallback, release ContextRelease) Subscription {
	h := cgo.NewHandle(&integrityCallbackState{fn: onFailure, release: release})
	return Subscription{ptr: C.swiftmmkv_go_subscribe_to_integrity_failures(C.uintptr_t(h))}
}

// OS Thread ID helper for exclusive lock tracking

func CurrentOSThreadID() uint64 {
	return uint64(C.swiftmmkv_go_current_thread_id())
}
