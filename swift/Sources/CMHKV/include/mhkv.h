// A C interface to MHKV, for bindings in other languages.
//
// Conventions
//
// - Strings are NUL-terminated UTF-8. Those passed in are borrowed for the call, and those
//   passed to a callback are only valid inside the callback.
// - Bytes are a pointer and a count.
// - A list of strings is packed: its strings lie end to end, each followed by a NUL. It is a
//   pointer and a size in bytes, which counts the terminators. A packed list cannot hold a
//   string that contains U+0000. A list that is passed in may leave out its last terminator.
// - A string, a run of bytes, or a list that a function returns is copied into a buffer the
//   caller owns: see "Buffers" below. The interface allocates nothing for the caller to free.
// - Handles are owned by the caller, and are released with their own destroy, close, or cancel
//   function.
// - Nothing is written through an `out_` parameter when a function fails or finds nothing.
// - Every function may be called from any thread unless it says otherwise.
// - A callback's context must be safe to use from any thread.

#ifndef MHKV_H
#define MHKV_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// Nullability annotations are a Clang extension, which Clang itself warns about when it is
// asked to be pedantic.
#if defined(__clang__)
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wnullability-extension"
#else
#if !defined(_Nullable)
#define _Nullable
#endif
#if !defined(_Nonnull)
#define _Nonnull
#endif
#endif

#ifdef __cplusplus
extern "C" {
#endif

// MARK: - Version

/// The version of this interface. It changes when a function or constant is removed or changes
/// meaning, and not when one is added.
#define MHKV_ABI_VERSION 4

/// The `MHKV_ABI_VERSION` of the library that is linked, to compare with that of the
/// header a binding was built against.
uint32_t mhkv_abi_version(void);

// MARK: - Buffers
//
// A function that reads a value of no fixed size takes a `buffer` and its `capacity` in bytes,
// and reports the size of the value through an `out_` parameter.
//
// - The value is copied to the start of the buffer only if all of it fits. Nothing is copied
//   in part, so when the size reported is more than the capacity, the buffer is as it was.
//   Read again with a buffer of the size reported.
// - A NULL buffer copies nothing and reports the size, whatever the capacity.
//
// Another thread or process can change the value between two reads, so check the size that
// the second read reports as well.

// MARK: - Status

/// Whether a function succeeded, and why not if it did not.
typedef int32_t mhkv_status;
#define MHKV_OK 0
/// The store could not be opened, for example because its identifier or its directory's path
/// is empty.
#define MHKV_OPEN_FAILED 1
/// The encryption key is empty or longer than its cipher allows.
#define MHKV_INVALID_ENCRYPTION_KEY 2
/// The store could not be re-encrypted, for example because it is read-only.
#define MHKV_REKEY_FAILED 3
/// The store is open in this process, so its files cannot be removed or replaced.
#define MHKV_STORE_IS_OPEN 4
/// Some stores are open in this process, so they were left alone while the rest of their
/// directory's stores were dealt with.
#define MHKV_STORES_ARE_OPEN 5
/// The directory exists but its contents cannot be listed.
#define MHKV_DIRECTORY_UNREADABLE 6
/// The store is suspended, so it turned the operation away. Try again once it is resumed.
#define MHKV_STORE_IS_SUSPENDED 7
/// An argument is a value this version of the interface does not know, such as a mode that
/// is not one of the `MHKV_MODE_` constants.
#define MHKV_INVALID_ARGUMENT 8
/// The store's files could not be copied into the backup directory.
#define MHKV_BACKUP_FAILED 9
/// The store could not be overwritten with its copy in the backup directory, for example
/// because it is open as read-only.
#define MHKV_RESTORE_FAILED 10
/// Some stores could not be copied into the backup directory. The others were.
#define MHKV_STORES_NOT_BACKED_UP 11
/// Some stores could not be overwritten with their copies in the backup directory. The
/// others were.
#define MHKV_STORES_NOT_RESTORED 12
/// The store's copy in the backup directory does not match its checksum, so nothing was
/// restored from it.
#define MHKV_BACKUP_INVALID 13
/// The backup directory is the directory the stores are in.
#define MHKV_BACKUP_IS_STORE_DIRECTORY 14
/// The store did not accept a write.
#define MHKV_WRITE_FAILED 15
/// The app group has no container this process can reach.
#define MHKV_APP_GROUP_CONTAINER_UNAVAILABLE 16
/// The store's file could not be rewritten without its expiries, for example because it is
/// read-only.
#define MHKV_DISABLE_EXPIRY_FAILED 17
/// The operation failed in a way this version of the interface has no status for.
#define MHKV_UNKNOWN_ERROR 18
/// The store is closed, so it turns every operation away. Open the store again to use it.
#define MHKV_STORE_IS_CLOSED 19
/// The store's file is intact but was written with another encryption key than the one it was
/// opened with, or with a key when it was opened without one. Nothing in the file is changed.
#define MHKV_WRONG_ENCRYPTION_KEY 20
/// The store could not confirm that its data and metadata reached disk.
#define MHKV_SYNC_FAILED 21

/// A description of `status` in English. The string is static and must not be freed.
const char *_Nonnull mhkv_status_message(mhkv_status status);

// MARK: - Expiry

/// How long a store keeps a value.
///
/// Make one with the functions below. Its bits are private to the library and can change from
/// one version to the next, so never build one by hand or keep one outside the process. It is
/// a plain value: there is nothing to release, and it can be copied, kept, and used from any
/// thread.
///
/// An expired key reads as if it had been removed, and is left out of the store's keys and
/// count. Nothing reports the moment a key expires, so a change listener hears nothing until
/// the key is next written or removed.
///
/// MMKV records the second a key expires at, by the device's clock, so changing the clock moves
/// every expiry with it. Seconds are rounded up to a whole one, so that a value is never kept
/// for less time than was asked for, and the shortest a value is kept for is one second. A
/// number of seconds that is not a number makes an expiry that no function accepts.
typedef uint64_t mhkv_expiry;

/// The expiry of the store that is written to: see `mhkv_configuration_set_default_expiry`.
/// Zero is always this expiry.
#define MHKV_EXPIRY_DEFAULT 0ULL

/// The value is kept until it is removed.
mhkv_expiry mhkv_expiry_never(void);
/// The value is kept for `seconds` from the moment it is written.
mhkv_expiry mhkv_expiry_after(double seconds);
/// The value is kept until `seconds_since_1970` seconds after the start of 1970 in UTC, which
/// is how a token's `exp` claim counts. A value written after that moment is kept for one
/// second, and a moment later than MMKV can record, which is in 2106, means never.
mhkv_expiry mhkv_expiry_at(double seconds_since_1970);

// MARK: - External Changes

/// How a multi-process store watches for changes made by another process or another copy of MMKV.
///
/// Make one with the functions below. Its bits are private to the library and can change from
/// one version to the next, so never build one by hand or keep one outside the process. It is
/// a plain value: there is nothing to release, and it can be copied, kept, and used from any
/// thread.
///
/// Watching runs only while the store has at least one active listener, pauses while the store
/// is suspended, and stops when the store is closed. Single-process stores ignore this option.
typedef uint64_t mhkv_external_changes;

/// Cross-process notifications between mhkv instances plus polling at the default
/// interval (250 ms) for other writers. Zero is always this value.
#define MHKV_EXTERNAL_CHANGES_DEFAULT 0ULL

/// Cross-process notifications between mhkv instances, with no polling timer.
mhkv_external_changes mhkv_external_changes_notifications_only(void);
/// Polls the store's mapped metadata every `interval_seconds`, optionally also posting and
/// listening for cross-process notifications.
///
/// Positive intervals shorter than 1 millisecond are clamped to 1 millisecond. An interval that
/// is not a finite positive number makes a value that `mhkv_store_open` rejects with
/// `MHKV_INVALID_ARGUMENT`.
mhkv_external_changes mhkv_external_changes_polling(
  double interval_seconds, bool notifications);
/// Checks only on reads, writes, and `mhkv_store_check_for_external_changes`.
mhkv_external_changes mhkv_external_changes_manual(void);

// MARK: - Configuration

/// Whether anything other than this copy of MMKV may have a store's files open. Every opener
/// of a file must agree on the mode, because the wrong choice loses writes.
typedef int32_t mhkv_mode;
/// Nothing else has the store's files open, so reads and writes take no file lock.
#define MHKV_MODE_SINGLE_PROCESS 0
/// Another process, or another copy of MMKV in this process, may have the store's files
/// open. Every operation takes a file lock and picks up the other side's changes.
///
/// WebAssembly has no file locks, so `mhkv_store_open` returns `MHKV_INVALID_ARGUMENT` for this
/// mode there.
#define MHKV_MODE_MULTI_PROCESS 1

/// The cipher a store's contents are encrypted with.
typedef int32_t mhkv_encryption;
#define MHKV_ENCRYPTION_NONE 0
/// AES-128 in CFB mode, with a key of 1 to 16 bytes.
#define MHKV_ENCRYPTION_AES128 1
/// AES-256 in CFB mode, with a key of 1 to 32 bytes.
#define MHKV_ENCRYPTION_AES256 2

/// What to do when a store's file fails its integrity check, which can happen after the
/// process is killed in the middle of a write.
typedef int32_t mhkv_recovery;
/// Discard the file's contents and start empty.
#define MHKV_RECOVERY_DISCARD 0
/// Keep whatever key-value pairs can still be read.
#define MHKV_RECOVERY_RECOVER 1

/// The data protection a store's files are given, which decides when iOS lets them be read.
///
/// A store's file is mapped into memory, and iOS ends a process that touches a mapped file
/// the device's lock has made unreadable. The classes that make a file unreadable while the
/// device is locked are therefore not offered.
typedef int32_t mhkv_file_protection;
/// The files can be read once the device has been unlocked for the first time since it
/// started, which is what iOS gives an app's files by default.
#define MHKV_FILE_PROTECTION_COMPLETE_UNTIL_FIRST_USER_AUTHENTICATION 0
/// The files can always be read, even before the device is first unlocked.
#define MHKV_FILE_PROTECTION_NONE 1
/// The files keep whatever protection they have.
#define MHKV_FILE_PROTECTION_UNCHANGED 2

/// Which store to open and how to open it. A configuration is not thread-safe: use it from one
/// thread at a time.
typedef struct mhkv_configuration mhkv_configuration;

/// Creates a configuration for the store "mmkv.default" in `directory`, which is created when
/// the store is opened if it does not exist. The store is writable and unencrypted until the
/// setters below say otherwise.
///
/// The mode has no default because the wrong choice corrupts data: see `mhkv_mode`.
mhkv_configuration *_Nonnull mhkv_configuration_create(
  const char *_Nonnull directory, mhkv_mode mode);
/// Creates a configuration for a single-process store in a new directory inside the system's
/// temporary directory, for stores that do not need to last, such as those of tests.
mhkv_configuration *_Nonnull mhkv_configuration_create_temporary(void);
/// Destroys a configuration. NULL is ignored.
void mhkv_configuration_destroy(mhkv_configuration *_Nullable configuration);

/// Sets the store's identifier, which names its files inside its directory.
void mhkv_configuration_set_id(
  mhkv_configuration *_Nonnull configuration, const char *_Nonnull id);
void mhkv_configuration_set_directory(
  mhkv_configuration *_Nonnull configuration, const char *_Nonnull directory);
/// Copies the path of the configuration's directory and a terminator into `buffer`, as
/// "Buffers" describes, which is how to learn the directory that
/// `mhkv_configuration_create_temporary` made. `out_length` receives the path's length in
/// bytes without its terminator, so the path was copied if the length is less than `capacity`.
void mhkv_configuration_directory(
  const mhkv_configuration *_Nonnull configuration, char *_Nullable buffer,
  size_t capacity, size_t *_Nonnull out_length);
void mhkv_configuration_set_mode(
  mhkv_configuration *_Nonnull configuration, mhkv_mode mode);
/// Sets whether writes and removals are rejected. All handles must agree until the store
/// is closed with `mhkv_store_close`.
void mhkv_configuration_set_read_only(
  mhkv_configuration *_Nonnull configuration, bool read_only);
/// Sets the cipher and key the store's contents are encrypted with. The key is copied, and is
/// ignored for `MHKV_ENCRYPTION_NONE`.
void mhkv_configuration_set_encryption(
  mhkv_configuration *_Nonnull configuration, mhkv_encryption encryption,
  const void *_Nullable key, size_t key_count);
/// Sets the size in bytes to create the store's file with. Zero uses one memory page.
void mhkv_configuration_set_expected_capacity(
  mhkv_configuration *_Nonnull configuration, size_t bytes);
/// Has the store also try to reclaim the space left by overwritten or removed records once it
/// has been idle for `idle_seconds`, without shrinking its file. Unless this is called, a store
/// does so only on demand, when a write runs out of room, which every store does either way.
///
/// Reads and writes that arrive during a rewrite wait for it to finish. This can move stalls out
/// of a burst of writes at the cost of more disk writes. Read-only and multi-process stores
/// ignore this option, and the first open of a store selects its policy.
///
/// Positive intervals shorter than 1 millisecond are clamped to 1 millisecond. An interval that
/// is not a finite positive number fails `mhkv_store_open` with `MHKV_INVALID_ARGUMENT`.
void mhkv_configuration_set_opportunistic_compaction(
  mhkv_configuration *_Nonnull configuration, double idle_seconds);
void mhkv_configuration_set_recovery(
  mhkv_configuration *_Nonnull configuration, mhkv_recovery recovery);
/// Sets the data protection the store's files are given each time the store is opened, which
/// is `MHKV_FILE_PROTECTION_COMPLETE_UNTIL_FIRST_USER_AUTHENTICATION` unless this says
/// otherwise.
///
/// A read-only store's files are left as they are, and nothing happens on a platform without
/// data protection. A file whose protection cannot be set is logged and does not fail the open.
void mhkv_configuration_set_file_protection(
  mhkv_configuration *_Nonnull configuration, mhkv_file_protection protection);
/// Sets whether a write is skipped when the key already holds an identical value, which keeps
/// the file from growing. MMKV ignores this for encrypted stores and stores with expiring keys.
void mhkv_configuration_set_compare_before_set(
  mhkv_configuration *_Nonnull configuration, bool enabled);
/// Sets the largest key-value pair the store accepts, in bytes. Zero means no limit.
void mhkv_configuration_set_item_size_limit(
  mhkv_configuration *_Nonnull configuration, size_t bytes);
/// Sets how long the store keeps a value written with `MHKV_EXPIRY_DEFAULT`, which is
/// until it is removed unless this says otherwise. `MHKV_EXPIRY_DEFAULT` is not an expiry
/// a store can have, and fails the open.
///
/// This belongs to the store that is opened and not to its files, so it applies to that
/// store's writes alone. Values that are already stored keep the expiry they were written
/// with.
void mhkv_configuration_set_default_expiry(
  mhkv_configuration *_Nonnull configuration, mhkv_expiry expiry);
/// Sets how a multi-process store watches for external changes, which is
/// `MHKV_EXTERNAL_CHANGES_DEFAULT` unless this says otherwise.
///
/// A value that was not made by the functions of "External Changes", or a polling interval
/// that is not a finite positive number, fails `mhkv_store_open` with
/// `MHKV_INVALID_ARGUMENT`.
void mhkv_configuration_set_external_changes(
  mhkv_configuration *_Nonnull configuration, mhkv_external_changes external_changes);

// MARK: - Stores

/// An open store. Handles opened over the same files share their contents and their
/// listeners. The first open selects the shared settings. Later opens must agree on whether
/// the store is read-only.
typedef struct mhkv_store mhkv_store;

/// Opens a store. The configuration is copied, so it can be destroyed or changed afterwards.
///
/// If the store is already open in this process with a different read-only setting, returns
/// `MHKV_OPEN_FAILED` and leaves the open store unchanged. Destroying the last handle does
/// not close the store. Call `mhkv_store_close` before changing access.
///
/// An option that was set to something invalid is reported here: a mode, cipher, recovery, or
/// file protection that is not one of its constants as `MHKV_INVALID_ARGUMENT`, and a key
/// of the wrong length as `MHKV_INVALID_ENCRYPTION_KEY`.
mhkv_status mhkv_store_open(
  const mhkv_configuration *_Nonnull configuration,
  mhkv_store *_Nullable *_Nonnull out_store);
/// Releases a handle, which must not be used afterwards. NULL is ignored.
///
/// This does not close the store: its files stay open, and its other handles work as before.
/// To make the store removable, call `mhkv_store_close` first.
void mhkv_store_destroy(mhkv_store *_Nullable store);

// MARK: - Writes
//
// Each returns whether the value was stored. A write fails when the key is empty, the store is
// read-only or suspended, the pair exceeds the store's item size limit, or `expiry` is not one
// that the functions of "Expiry" made.
//
// The first write that expires switches the store's file to a format that react-native-mmkv
// has no option for, so avoid one on a store shared with JavaScript.
// `mhkv_store_disable_expiry` switches it back.

bool mhkv_store_set_bool(
  mhkv_store *_Nonnull store, const char *_Nonnull key, bool value,
  mhkv_expiry expiry);
bool mhkv_store_set_int32(
  mhkv_store *_Nonnull store, const char *_Nonnull key, int32_t value,
  mhkv_expiry expiry);
bool mhkv_store_set_uint32(
  mhkv_store *_Nonnull store, const char *_Nonnull key, uint32_t value,
  mhkv_expiry expiry);
bool mhkv_store_set_int64(
  mhkv_store *_Nonnull store, const char *_Nonnull key, int64_t value,
  mhkv_expiry expiry);
bool mhkv_store_set_uint64(
  mhkv_store *_Nonnull store, const char *_Nonnull key, uint64_t value,
  mhkv_expiry expiry);
bool mhkv_store_set_float(
  mhkv_store *_Nonnull store, const char *_Nonnull key, float value,
  mhkv_expiry expiry);
bool mhkv_store_set_double(
  mhkv_store *_Nonnull store, const char *_Nonnull key, double value,
  mhkv_expiry expiry);
bool mhkv_store_set_string(
  mhkv_store *_Nonnull store, const char *_Nonnull key, const char *_Nonnull value,
  mhkv_expiry expiry);
/// MMKV copies the bytes before this returns. `bytes` may be NULL when `count` is zero.
bool mhkv_store_set_bytes(
  mhkv_store *_Nonnull store, const char *_Nonnull key, const void *_Nullable bytes,
  size_t count, mhkv_expiry expiry);
/// Stores the strings of a packed list of `size` bytes. `values` may be NULL when `size` is
/// zero, which stores an empty list.
bool mhkv_store_set_strings(
  mhkv_store *_Nonnull store, const char *_Nonnull key, const char *_Nullable values,
  size_t size, mhkv_expiry expiry);

// MARK: - Reads
//
// Each returns whether the key has a value, and only then writes through its `out_`
// parameters. Nothing has a value while the store is suspended.
//
// MMKV does not record a value's type, so read a key as the type it was written as.

bool mhkv_store_get_bool(
  mhkv_store *_Nonnull store, const char *_Nonnull key, bool *_Nonnull out_value);
bool mhkv_store_get_int32(
  mhkv_store *_Nonnull store, const char *_Nonnull key, int32_t *_Nonnull out_value);
bool mhkv_store_get_uint32(
  mhkv_store *_Nonnull store, const char *_Nonnull key, uint32_t *_Nonnull out_value);
bool mhkv_store_get_int64(
  mhkv_store *_Nonnull store, const char *_Nonnull key, int64_t *_Nonnull out_value);
bool mhkv_store_get_uint64(
  mhkv_store *_Nonnull store, const char *_Nonnull key, uint64_t *_Nonnull out_value);
bool mhkv_store_get_float(
  mhkv_store *_Nonnull store, const char *_Nonnull key, float *_Nonnull out_value);
bool mhkv_store_get_double(
  mhkv_store *_Nonnull store, const char *_Nonnull key, double *_Nonnull out_value);
/// The length in bytes of the string or bytes stored under `key`, without reading them. It is
/// what `mhkv_store_get_string` and `mhkv_store_get_bytes` report.
bool mhkv_store_value_size(
  mhkv_store *_Nonnull store, const char *_Nonnull key, size_t *_Nonnull out_size);
/// Copies the string's UTF-8 and a terminator into `buffer`, as "Buffers" describes.
///
/// `out_length` receives the string's length in bytes without its terminator, so the string
/// was copied if the length is less than `capacity`. That length is more than `strlen` reports
/// when another writer stored a string that contains U+0000.
bool mhkv_store_get_string(
  mhkv_store *_Nonnull store, const char *_Nonnull key, char *_Nullable buffer,
  size_t capacity, size_t *_Nonnull out_length);
/// Copies the bytes into `buffer`, as "Buffers" describes. They were copied if `out_count` is
/// no more than `capacity`. A string is read as its UTF-8, without a terminator.
bool mhkv_store_get_bytes(
  mhkv_store *_Nonnull store, const char *_Nonnull key, void *_Nullable buffer,
  size_t capacity, size_t *_Nonnull out_count);
/// Copies the strings into `buffer` as a packed list, as "Buffers" describes. `out_size`
/// receives the list's size in bytes and `out_count` the number of strings in it. The list was
/// copied if its size is no more than `capacity`.
bool mhkv_store_get_strings(
  mhkv_store *_Nonnull store, const char *_Nonnull key, char *_Nullable buffer,
  size_t capacity, size_t *_Nonnull out_size, size_t *_Nonnull out_count);

// MARK: - Keys

bool mhkv_store_contains(mhkv_store *_Nonnull store, const char *_Nonnull key);
/// The number of keys in the store.
size_t mhkv_store_count(mhkv_store *_Nonnull store);
/// Copies every key in the store into `buffer` as a packed list, in no particular order, as
/// "Buffers" describes. `out_size` receives the list's size in bytes and `out_count` the
/// number of keys in it. The list was copied if its size is no more than `capacity`.
///
/// Keys are told apart by their bytes, here and everywhere in this interface, so strings that are
/// only equivalent in Unicode, such as the two forms of "é", are different keys.
void mhkv_store_keys(
  mhkv_store *_Nonnull store, char *_Nullable buffer, size_t capacity,
  size_t *_Nonnull out_size, size_t *_Nonnull out_count);
/// Copies `prefix`, if it has a value, and every key under it into `buffer`, as
/// `mhkv_store_keys` does. These are the keys `mhkv_store_remove_under` removes.
///
/// A key is under `prefix` when it starts with `prefix` and then `separator`, so
/// "settings.theme" is under "settings" with the separator ".", and "settingsTheme" is not. An
/// empty `prefix` has every key under it. A NULL `separator` is ".". The keys are whole keys,
/// with the prefix. This reads every key in the store.
void mhkv_store_keys_under(
  mhkv_store *_Nonnull store, const char *_Nonnull prefix,
  const char *_Nullable separator, char *_Nullable buffer, size_t capacity,
  size_t *_Nonnull out_size, size_t *_Nonnull out_count);

// MARK: - Removal

/// Removes `key` and its value, and returns whether there was a value to remove. That is
/// false for a key that had no value, and when the store turns the removal away as it does a
/// write.
bool mhkv_store_remove(mhkv_store *_Nonnull store, const char *_Nonnull key);
/// Removes the values of the keys in a packed list of `size` bytes, all at once. `keys` may be
/// NULL when `size` is zero. What `mhkv_store_keys` wrote can be passed straight back.
void mhkv_store_remove_many(
  mhkv_store *_Nonnull store, const char *_Nullable keys, size_t size);
/// Removes `prefix` and every key under it, all at once, as `mhkv_store_keys_under`
/// describes. A NULL `separator` is ".".
void mhkv_store_remove_under(
  mhkv_store *_Nonnull store, const char *_Nonnull prefix,
  const char *_Nullable separator);
/// Removes every key and value. With `keeping_capacity` the store's file keeps its current
/// size, which is faster and saves growing it again. Without, it shrinks back to its initial
/// size.
void mhkv_store_remove_all(mhkv_store *_Nonnull store, bool keeping_capacity);

/// Copies every key and value of `source` into `store`, replacing the keys `store` already
/// has, and returns the number of keys copied.
size_t mhkv_store_import_all(
  mhkv_store *_Nonnull store, mhkv_store *_Nonnull source);

// MARK: - Exclusive Access

typedef void (*mhkv_locked_callback)(
  void *_Nullable context, mhkv_store *_Nonnull store);

/// Calls `body` once, before returning, with exclusive access to the store.
///
/// Nothing else can read or write the store until `body` returns: not another thread, and, for
/// a multi-process store, not another process or another copy of MMKV in this process. Use it
/// for a read-modify-write that must not be interleaved, and for batches. The lock is
/// recursive, so `body` may call any function on the store it is given, including this one.
///
/// Listeners are told about the keys `body` changed once it returns, each key once.
void mhkv_store_with_exclusive_lock(
  mhkv_store *_Nonnull store, void *_Nullable context,
  mhkv_locked_callback _Nonnull body);

/// Takes exclusive access to the store, as `mhkv_store_with_exclusive_lock` does for the
/// length of its body, and keeps it until `mhkv_store_unlock_exclusive` is called on the
/// same thread. For a language whose scopes are not functions, such as a `with` block or a
/// guard that unlocks when it is dropped. Prefer `mhkv_store_with_exclusive_lock`
/// otherwise, which cannot be left unbalanced.
///
/// Returns whether it took the access. While the store is suspended, and once it is closed,
/// it takes nothing and returns false, and every operation that follows is turned away.
///
/// The access belongs to the calling thread of the operating system, and is recursive: a
/// thread that holds it may take it again, and gives it up once for each time it took it. A
/// language that moves its tasks between threads must keep a task on its thread from this
/// call to the unlock, or use `mhkv_store_with_exclusive_lock`, whose body stays on one.
bool mhkv_store_lock_exclusive(mhkv_store *_Nonnull store);
/// Gives up the exclusive access the calling thread last took with
/// `mhkv_store_lock_exclusive`, and returns whether there was any to give up. Listeners
/// are told about the keys that were changed in between once the thread has given up all it
/// took, each key once.
///
/// This does nothing and returns false on a thread that took none, which is how it balances
/// a `mhkv_store_lock_exclusive` that returned false. It gives up nothing that
/// `mhkv_store_with_exclusive_lock` holds for its body, and nothing another thread took,
/// so false after a lock that returned true means the two calls were on different threads,
/// and the first still holds the access.
bool mhkv_store_unlock_exclusive(mhkv_store *_Nonnull store);

// MARK: - Changes

// The kinds of `mhkv_change_batch`.

/// One operation set or removed `keys` through this package, in this process. An operation is
/// one call, such as `mhkv_store_remove_under`, or everything the body of a
/// `mhkv_store_with_exclusive_lock` does.
#define MHKV_CHANGE_LOCAL_KEYS 0
/// Another process, or another copy of MMKV in this process, set or removed `keys`. The keys are
/// those that may read differently: every key the other process wrote since the store last
/// looked, or, when it rewrote the whole file, every key whose value is now different.
#define MHKV_CHANGE_EXTERNAL_KEYS 1
/// Any key may read differently, and the store can't say which. `whole_store_reason` says why.
#define MHKV_CHANGE_WHOLE_STORE 2

// Why a `MHKV_CHANGE_WHOLE_STORE` batch says any key may read differently. More reasons may
// be added, so treat an unknown one like `MHKV_WHOLE_STORE_REASON_EXTERNAL_CHANGE`.

/// The `whole_store_reason` of a batch of any other kind.
#define MHKV_WHOLE_STORE_REASON_NONE (-1)
/// Another process, or another copy of MMKV in this process, changed keys the store couldn't
/// identify.
#define MHKV_WHOLE_STORE_REASON_EXTERNAL_CHANGE 0
/// The store was resumed. Reads were turned away while it was suspended, and another process may
/// have changed it in the meantime.
#define MHKV_WHOLE_STORE_REASON_RESUMED 1
/// The store was overwritten with its copy in a backup.
#define MHKV_WHOLE_STORE_REASON_RESTORED_FROM_BACKUP 2
/// The store was closed, so every value now reads as missing. This is the last batch a callback
/// is given.
#define MHKV_WHOLE_STORE_REASON_CLOSED 3

/// One change to a store: the keys one operation set or removed here, the keys another process
/// set or removed, or a change that may have touched any key.
///
/// A batch is only ever one kind of change. An operation that notices another process's changes
/// before making its own is reported as two batches: the external one first, and then its own.
///
/// A batch and its keys are valid only until the callback that was given it returns. The
/// library may add fields to the end of this struct, so read it through the pointer a callback
/// is given, and do not create or copy one.
typedef struct mhkv_change_batch {
  /// A `MHKV_CHANGE_*` kind.
  uint32_t kind;
  /// A `MHKV_WHOLE_STORE_REASON_*` reason for a whole-store batch, and
  /// `MHKV_WHOLE_STORE_REASON_NONE` for any other.
  int32_t whole_store_reason;
  /// Whether the change came from another process, or another copy of MMKV in this process,
  /// rather than through this package: true for external keys, and for a whole-store batch
  /// whose reason is an external change or a resume.
  bool is_external;
  /// The keys of a local or external batch, each once, in the order they first changed. NULL
  /// when `key_count` is 0, which it always is for a whole-store batch.
  const char *_Nonnull const *_Nullable keys;
  /// The number of `keys`.
  size_t key_count;
} mhkv_change_batch;

/// Whether `batch` may have changed the value of `key`: it names `key`, or it is a whole-store
/// batch.
bool mhkv_change_batch_has_change_candidate(
  const mhkv_change_batch *_Nonnull batch, const char *_Nonnull key);
/// Whether `batch` may have changed the value of `prefix` or of any key under it: it names such
/// a key, or it is a whole-store batch. Which keys are under `prefix` is as for
/// `mhkv_store_subscribe_under`, and a NULL `separator` is ".".
bool mhkv_change_batch_has_change_candidates_under(
  const mhkv_change_batch *_Nonnull batch, const char *_Nonnull prefix,
  const char *_Nullable separator);

/// Receives one change to a store.
///
/// It runs on the thread that made or noticed the change, after the operation has returned,
/// and may read and write the store. The values of the keys are read from the store, with the
/// functions that read any value.
typedef void (*mhkv_change_callback)(
  void *_Nullable context, const mhkv_change_batch *_Nonnull batch);

/// Called once with a callback's context, when the callback will not be called again.
typedef void (*mhkv_context_release)(void *_Nullable context);

/// A registration of a callback.
typedef struct mhkv_subscription mhkv_subscription;

/// Stops a subscription's callback from being called, and frees the subscription. NULL is
/// ignored.
///
/// A call that another thread already has under way may still finish afterwards. The
/// context's release function runs once no call can be.
void mhkv_subscription_cancel(mhkv_subscription *_Nullable subscription);

/// Calls `on_change` once for each change to the store's contents, until the subscription is
/// cancelled.
mhkv_subscription *_Nonnull mhkv_store_subscribe(
  mhkv_store *_Nonnull store, void *_Nullable context,
  mhkv_change_callback _Nonnull on_change, mhkv_context_release _Nullable release);
/// Calls `on_change` once for each change that may have changed the value of `key`, until the
/// subscription is cancelled. That is each batch that sets or removes `key`, here or in another
/// process, which then holds `key` alone, and each whole-store batch.
mhkv_subscription *_Nonnull mhkv_store_subscribe_key(
  mhkv_store *_Nonnull store, const char *_Nonnull key, void *_Nullable context,
  mhkv_change_callback _Nonnull on_change, mhkv_context_release _Nullable release);
/// Calls `on_change` once for each operation that may have changed `prefix` or a key under
/// it, until the subscription is cancelled, which makes a value spread over several keys
/// observable as one. That is each batch that sets or removes such a key, here or in another
/// process, however many of them it changes, which then holds only the keys at or under
/// `prefix`, and each whole-store batch.
///
/// So a value that is written into several keys inside the body of a
/// `mhkv_store_with_exclusive_lock` can be read back whole, once, from `on_change`.
/// `mhkv_store_keys_under` says which keys are under `prefix`, and a NULL `separator` is
/// ".".
mhkv_subscription *_Nonnull mhkv_store_subscribe_under(
  mhkv_store *_Nonnull store, const char *_Nonnull prefix,
  const char *_Nullable separator, void *_Nullable context,
  mhkv_change_callback _Nonnull on_change, mhkv_context_release _Nullable release);

/// Checks whether another process, or another copy of MMKV, changed the store, reloading it
/// and telling listeners what changed if so. Reads and writes make the same check, so this is only needed
/// while the store is otherwise idle.
void mhkv_store_check_for_external_changes(mhkv_store *_Nonnull store);

// MARK: - Suspension
//
// iOS terminates an app that is suspended while it holds a lock on a file in a container it
// shares with other processes. A multi-process store takes such a lock for every read and
// write, so suspend it when the app is about to stop running and resume it afterwards.
//
// While a store is suspended, reads find nothing, writes and removals do nothing, and
// functions that return a status return `MHKV_STORE_IS_SUSPENDED`. A single-process store
// takes no file lock, so suspending one does nothing.

bool mhkv_store_is_suspended(mhkv_store *_Nonnull store);
/// Turns new operations away, waits for those under way, and returns once nothing holds the
/// store's file lock. Suspending a store that already is waits in the same way, until the store
/// is resumed.
///
/// Avoid calling this from inside `mhkv_store_with_exclusive_lock`, or while the thread holds
/// `mhkv_store_lock_exclusive`. It then returns without waiting, while the file lock is still
/// held, and operations other threads had under way may take the file lock after the thread
/// gives it up. Call this again after that to wait until nothing holds it.
void mhkv_store_suspend(mhkv_store *_Nonnull store);
/// Lets the store take its file lock again. If it was suspended, listeners are given a
/// whole-store batch for `MHKV_WHOLE_STORE_REASON_RESUMED`.
void mhkv_store_resume(mhkv_store *_Nonnull store);

// MARK: - Closing
//
// An open store cannot be removed, and its directory cannot restore over it. Closing a store
// releases its memory and its files for good, so that both can be done.
//
// A closed store stays closed: reads find nothing, writes and removals do nothing, and
// functions that return a status return `MHKV_STORE_IS_CLOSED`. Its handle is still
// valid, and is still released with `mhkv_store_destroy`. To use the store again, open it
// again, which reads its files as they then are.

bool mhkv_store_is_closed(mhkv_store *_Nonnull store);
/// Turns new operations away, waits for those under way, and returns once the store's files
/// are closed. Closing twice does nothing more.
///
/// Every handle that was opened over the same files is closed with this one, since they share
/// the open files. Listeners are given one more batch, a whole-store batch for
/// `MHKV_WHOLE_STORE_REASON_CLOSED`, because every value now reads as missing, and are
/// told nothing after that, so each listener's context is released then. Their subscriptions are still released with `mhkv_subscription_cancel`.
///
/// Called from inside `mhkv_store_with_exclusive_lock`, or while the thread holds
/// `mhkv_store_lock_exclusive`, this returns without waiting. The thread can go on reading and
/// writing the store until it gives up the access it took. The store's files are closed once it
/// has, and the operations other threads had under way have finished. Until then the store
/// cannot be removed. Closing it again after giving up the access waits for that.
void mhkv_store_close(mhkv_store *_Nonnull store);

// MARK: - Maintenance

/// The size of the store's file in bytes.
size_t mhkv_store_byte_size(mhkv_store *_Nonnull store);
/// The number of bytes of the store's file that hold data.
size_t mhkv_store_used_byte_size(mhkv_store *_Nonnull store);
/// Rewrites the store's file without the space left behind by removed and overwritten values.
void mhkv_store_trim(mhkv_store *_Nonnull store);
/// Lets go of the memory the store holds: its in-memory copy of its contents, and its mapping
/// of its file. Nothing is lost, and the next read or write loads the file again, which costs as
/// much as opening the store did. For a store that is large or seldom used, when the system
/// reports that memory is short. Listeners are not told anything.
void mhkv_store_release_memory(mhkv_store *_Nonnull store);
/// Blocks until the store's contents are flushed to disk. The operating system flushes a
/// memory-mapped file by itself, even if the process crashes, so this only matters when the
/// device may lose power.
/// Returns MHKV_SYNC_FAILED if the flush could not be confirmed, or the corresponding
/// status if the store is closed or suspended.
mhkv_status mhkv_store_sync(mhkv_store *_Nonnull store);
/// Whether the store's file records when each key expires, which it does from the first write
/// that expires until `mhkv_store_disable_expiry`. A suspended store answers false.
bool mhkv_store_is_expiry_enabled(mhkv_store *_Nonnull store);
/// Rewrites the store's file in the format it had before its first expiring write, which is
/// the format react-native-mmkv reads.
///
/// Keys that have expired are dropped, and every other key is kept until it is removed,
/// whatever expiry it was written with. The next write that expires switches the file back.
mhkv_status mhkv_store_disable_expiry(mhkv_store *_Nonnull store);
/// Re-encrypts the store with `encryption` and `key`, or decrypts it with
/// `MHKV_ENCRYPTION_NONE`.
mhkv_status mhkv_store_rekey(
  mhkv_store *_Nonnull store, mhkv_encryption encryption,
  const void *_Nullable key, size_t key_count);

/// Copies the store's files into the directory `backup`, replacing a copy already there.
mhkv_status mhkv_store_back_up(
  mhkv_store *_Nonnull store, const char *_Nonnull backup);
/// Replaces the store's contents with those of its copy in the directory `backup`.
/// `out_restored` receives whether `backup` held a copy of the store.
mhkv_status mhkv_store_restore(
  mhkv_store *_Nonnull store, const char *_Nonnull backup, bool *_Nullable out_restored);

// MARK: - Directories
//
// These work on the stores in a directory without opening them.

/// Whether `directory` holds a store with this identifier, which it does once the store has
/// been opened.
bool mhkv_directory_contains_store(
  const char *_Nonnull directory, const char *_Nonnull id);
/// Whether the store with this identifier has files whose contents match their checksum.
bool mhkv_directory_is_store_valid(
  const char *_Nonnull directory, const char *_Nonnull id);
/// Deletes a store's files. `out_removed` receives whether there were any.
///
/// Fails with `MHKV_STORE_IS_OPEN` if the store is open in this process, which it is
/// from `mhkv_store_open` until `mhkv_store_close`, even if its handles have since
/// been destroyed.
mhkv_status mhkv_directory_remove_store(
  const char *_Nonnull directory, const char *_Nonnull id, bool *_Nullable out_removed);
/// Deletes the files of every store in `directory`. `out_count` receives the number removed.
///
/// Stores that are open in this process are left alone, and reported with
/// `MHKV_STORES_ARE_OPEN` once every other store has been removed.
mhkv_status mhkv_directory_remove_all_stores(
  const char *_Nonnull directory, size_t *_Nullable out_count);

/// Copies a store's files into the directory `backup`. `out_backed_up` receives whether there
/// was a store to back up.
mhkv_status mhkv_directory_back_up_store(
  const char *_Nonnull directory, const char *_Nonnull id, const char *_Nonnull backup,
  bool *_Nullable out_backed_up);
/// Copies every store in `directory` into the directory `backup`. `out_count` receives the
/// number backed up.
mhkv_status mhkv_directory_back_up_all_stores(
  const char *_Nonnull directory, const char *_Nonnull backup, size_t *_Nullable out_count);
/// Overwrites a store with its copy in the directory `backup`. `out_restored` receives whether
/// `backup` held a copy of the store.
mhkv_status mhkv_directory_restore_store(
  const char *_Nonnull directory, const char *_Nonnull id, const char *_Nonnull backup,
  bool *_Nullable out_restored);
/// Overwrites the stores in `directory` with their copies in the directory `backup`.
/// `out_count` receives the number restored.
mhkv_status mhkv_directory_restore_all_stores(
  const char *_Nonnull directory, const char *_Nonnull backup, size_t *_Nullable out_count);

// MARK: - Logging
//
// Logging is shared by every store in the process: there is one minimum level and one
// destination. By default, warnings and errors are printed to standard error, or to the system
// log on Android.

typedef int32_t mhkv_log_level;
/// What MMKV is doing, such as loading a file or growing one.
#define MHKV_LOG_INFO 1
/// Something unexpected that MMKV carried on from.
#define MHKV_LOG_WARNING 2
/// A failure, such as a file that cannot be opened or that fails its integrity check.
#define MHKV_LOG_ERROR 3
/// As a minimum level, logs nothing. No message has this level.
#define MHKV_LOG_NONE 4

/// The least severe level that is logged, which starts as `MHKV_LOG_WARNING`.
mhkv_log_level mhkv_log_minimum_level(void);
/// Sets the least severe level that is logged. A value that is not a level is ignored.
void mhkv_log_set_minimum_level(mhkv_log_level level);

/// Receives a message MMKV logged, with the MMKV source file, function, and line that logged
/// it.
///
/// It runs on the thread that logged the message, usually while MMKV holds the lock of the
/// store the message is about. It must not read or write a store.
typedef void (*mhkv_log_callback)(
  void *_Nullable context, mhkv_log_level level, const char *_Nonnull text,
  const char *_Nonnull file, const char *_Nonnull function, int32_t line);

/// Sends every message to `handler` instead of where messages go by default, or with a NULL
/// handler sends them there again. The context of the handler this replaces is released.
void mhkv_log_set_handler(
  void *_Nullable context, mhkv_log_callback _Nullable handler,
  mhkv_context_release _Nullable release);

// MARK: - Integrity Failures

/// The check a store's file failed as it was loaded.
typedef int32_t mhkv_integrity_failure_kind;
/// The file's contents do not match their checksum.
#define MHKV_INTEGRITY_FAILURE_CHECKSUM 0
/// The file is not as long as it records itself to be.
#define MHKV_INTEGRITY_FAILURE_FILE_LENGTH 1
/// The file is intact but cannot be read with the encryption key the store was opened with.
#define MHKV_INTEGRITY_FAILURE_WRONG_ENCRYPTION_KEY 2

/// Receives the identifier of a store whose file failed its integrity check. MMKV reports the
/// identifier alone, so stores with the same identifier in different directories cannot be
/// told apart.
///
/// It runs on the thread that was loading the file, while MMKV holds the store's lock. It must
/// not read or write a store.
typedef void (*mhkv_integrity_failure_callback)(
  void *_Nullable context, const char *_Nonnull id, mhkv_integrity_failure_kind kind);

/// Calls `on_failure` whenever the file of any store in this process fails its integrity
/// check, until the subscription is cancelled. Subscribe before using the stores to be told
/// about.
mhkv_subscription *_Nonnull mhkv_subscribe_to_integrity_failures(
  void *_Nullable context, mhkv_integrity_failure_callback _Nonnull on_failure,
  mhkv_context_release _Nullable release);

#ifdef __cplusplus
}
#endif

#if defined(__clang__)
#pragma clang diagnostic pop
#endif

#endif
