package swiftmmkv

import (
	"errors"
	"fmt"

	"github.com/mhayes853/swift-mmkv/go/internal/raw"
)

// Status identifies why an operation failed.
//
// Status implements error so callers can match errors directly with errors.Is,
// such as errors.Is(err, swiftmmkv.StatusStoreIsOpen).
type Status int32

const (
	StatusOK                           Status = Status(raw.StatusOK)
	StatusOpenFailed                   Status = Status(raw.StatusOpenFailed)
	StatusInvalidEncryptionKey         Status = Status(raw.StatusInvalidEncryptionKey)
	StatusRekeyFailed                  Status = Status(raw.StatusRekeyFailed)
	StatusStoreIsOpen                  Status = Status(raw.StatusStoreIsOpen)
	StatusStoresAreOpen                Status = Status(raw.StatusStoresAreOpen)
	StatusDirectoryUnreadable          Status = Status(raw.StatusDirectoryUnreadable)
	StatusStoreIsSuspended             Status = Status(raw.StatusStoreIsSuspended)
	StatusInvalidArgument              Status = Status(raw.StatusInvalidArgument)
	StatusBackupFailed                 Status = Status(raw.StatusBackupFailed)
	StatusRestoreFailed                Status = Status(raw.StatusRestoreFailed)
	StatusStoresNotBackedUp            Status = Status(raw.StatusStoresNotBackedUp)
	StatusStoresNotRestored            Status = Status(raw.StatusStoresNotRestored)
	StatusBackupInvalid                Status = Status(raw.StatusBackupInvalid)
	StatusBackupIsStoreDirectory       Status = Status(raw.StatusBackupIsStoreDirectory)
	StatusWriteFailed                  Status = Status(raw.StatusWriteFailed)
	StatusAppGroupContainerUnavailable Status = Status(raw.StatusAppGroupContainerUnavailable)
	StatusDisableExpiryFailed          Status = Status(raw.StatusDisableExpiryFailed)
	StatusUnknownError                 Status = Status(raw.StatusUnknownError)
	StatusStoreIsClosed                Status = Status(raw.StatusStoreIsClosed)
)

var statusNames = [...]string{
	StatusOK:                           "OK",
	StatusOpenFailed:                   "OpenFailed",
	StatusInvalidEncryptionKey:         "InvalidEncryptionKey",
	StatusRekeyFailed:                  "RekeyFailed",
	StatusStoreIsOpen:                  "StoreIsOpen",
	StatusStoresAreOpen:                "StoresAreOpen",
	StatusDirectoryUnreadable:          "DirectoryUnreadable",
	StatusStoreIsSuspended:             "StoreIsSuspended",
	StatusInvalidArgument:              "InvalidArgument",
	StatusBackupFailed:                 "BackupFailed",
	StatusRestoreFailed:                "RestoreFailed",
	StatusStoresNotBackedUp:            "StoresNotBackedUp",
	StatusStoresNotRestored:            "StoresNotRestored",
	StatusBackupInvalid:                "BackupInvalid",
	StatusBackupIsStoreDirectory:       "BackupIsStoreDirectory",
	StatusWriteFailed:                  "WriteFailed",
	StatusAppGroupContainerUnavailable: "AppGroupContainerUnavailable",
	StatusDisableExpiryFailed:          "DisableExpiryFailed",
	StatusUnknownError:                 "UnknownError",
	StatusStoreIsClosed:                "StoreIsClosed",
}

// String returns the human-readable name of the status.
func (s Status) String() string {
	if s >= 0 && int(s) < len(statusNames) {
		return statusNames[s]
	}
	return fmt.Sprintf("Status(%d)", int32(s))
}

// Error returns the library's English description of the status.
func (s Status) Error() string {
	return raw.StatusMessage(raw.Status(s))
}

func knownStatus(code raw.Status) Status {
	if code >= 0 && int(code) < len(statusNames) {
		return Status(code)
	}
	return StatusUnknownError
}

// Error is returned for any status other than StatusOK reported by the MMKV library.
type Error struct {
	// Status is the known Status constant, or StatusUnknownError if a newer library
	// returned a code this version does not recognize.
	Status Status
	// Code is the exact numeric status code returned by the C library.
	Code int32
	// Message is the English description reported by the library.
	Message string
}

// Error implements the error interface.
func (e *Error) Error() string {
	if e.Message != "" {
		return fmt.Sprintf("swiftmmkv: %s (%s)", e.Message, e.Status.String())
	}
	return fmt.Sprintf("swiftmmkv: %s (code %d)", e.Status.String(), e.Code)
}

// Unwrap returns e.Status so errors.Is(err, Status...) matches this error.
func (e *Error) Unwrap() error {
	return e.Status
}

// Is matches another *Error with the same Code or a matching Status.
func (e *Error) Is(target error) bool {
	if t, ok := target.(*Error); ok {
		return e.Code == t.Code
	}
	if s, ok := target.(Status); ok {
		return e.Status == s || int32(s) == e.Code
	}
	return false
}

func statusError(code raw.Status) error {
	if code == raw.StatusOK {
		return nil
	}
	return &Error{
		Status:  knownStatus(code),
		Code:    code,
		Message: raw.StatusMessage(code),
	}
}

var (
	// ErrLocked is returned when Close or Suspend is called on a store from inside
	// an Exclusive block on the same store's files.
	ErrLocked = errors.New("swiftmmkv: cannot close or suspend store while holding its exclusive lock")

	// ErrLockThreadMismatch is returned when an exclusive lock could not be released
	// because the goroutine left its pinned OS thread before unlocking.
	ErrLockThreadMismatch = errors.New("swiftmmkv: exclusive lock released on a different OS thread than acquired")
)
