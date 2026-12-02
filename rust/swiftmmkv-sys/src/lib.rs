//! Raw FFI bindings to `Sources/CSwiftMMKV/include/swiftmmkv.h`.
//!
//! Every constant, type, and function declared in `swiftmmkv.h` is exposed here
//! under its exact C name. Most users should depend on the safe `swiftmmkv` crate
//! instead of calling these functions directly.

#![allow(non_camel_case_types)]

use std::ffi::{c_char, c_double, c_float, c_void};

// MARK: - Version

/// The version of the C interface this crate was built against.
pub const SWIFTMMKV_ABI_VERSION: u32 = 1;

// MARK: - Status

/// Whether a function succeeded, and why not if it did not.
pub type swiftmmkv_status = i32;

pub const SWIFTMMKV_OK: swiftmmkv_status = 0;
pub const SWIFTMMKV_OPEN_FAILED: swiftmmkv_status = 1;
pub const SWIFTMMKV_INVALID_ENCRYPTION_KEY: swiftmmkv_status = 2;
pub const SWIFTMMKV_REKEY_FAILED: swiftmmkv_status = 3;
pub const SWIFTMMKV_STORE_IS_OPEN: swiftmmkv_status = 4;
pub const SWIFTMMKV_STORES_ARE_OPEN: swiftmmkv_status = 5;
pub const SWIFTMMKV_DIRECTORY_UNREADABLE: swiftmmkv_status = 6;
pub const SWIFTMMKV_STORE_IS_SUSPENDED: swiftmmkv_status = 7;
pub const SWIFTMMKV_INVALID_ARGUMENT: swiftmmkv_status = 8;
pub const SWIFTMMKV_BACKUP_FAILED: swiftmmkv_status = 9;
pub const SWIFTMMKV_RESTORE_FAILED: swiftmmkv_status = 10;
pub const SWIFTMMKV_STORES_NOT_BACKED_UP: swiftmmkv_status = 11;
pub const SWIFTMMKV_STORES_NOT_RESTORED: swiftmmkv_status = 12;
pub const SWIFTMMKV_BACKUP_INVALID: swiftmmkv_status = 13;
pub const SWIFTMMKV_BACKUP_IS_STORE_DIRECTORY: swiftmmkv_status = 14;
pub const SWIFTMMKV_WRITE_FAILED: swiftmmkv_status = 15;
pub const SWIFTMMKV_APP_GROUP_CONTAINER_UNAVAILABLE: swiftmmkv_status = 16;
pub const SWIFTMMKV_DISABLE_EXPIRY_FAILED: swiftmmkv_status = 17;
pub const SWIFTMMKV_UNKNOWN_ERROR: swiftmmkv_status = 18;
pub const SWIFTMMKV_STORE_IS_CLOSED: swiftmmkv_status = 19;

// MARK: - Expiry

/// How long a store keeps a value.
pub type swiftmmkv_expiry = u64;

/// The expiry of the store that is written to.
pub const SWIFTMMKV_EXPIRY_DEFAULT: swiftmmkv_expiry = 0;

// MARK: - Configuration

/// Whether anything other than this copy of MMKV may have a store's files open.
pub type swiftmmkv_mode = i32;

pub const SWIFTMMKV_MODE_SINGLE_PROCESS: swiftmmkv_mode = 0;
pub const SWIFTMMKV_MODE_MULTI_PROCESS: swiftmmkv_mode = 1;

/// The cipher a store's contents are encrypted with.
pub type swiftmmkv_encryption = i32;

pub const SWIFTMMKV_ENCRYPTION_NONE: swiftmmkv_encryption = 0;
pub const SWIFTMMKV_ENCRYPTION_AES128: swiftmmkv_encryption = 1;
pub const SWIFTMMKV_ENCRYPTION_AES256: swiftmmkv_encryption = 2;

/// What to do when a store's file fails its integrity check.
pub type swiftmmkv_recovery = i32;

pub const SWIFTMMKV_RECOVERY_DISCARD: swiftmmkv_recovery = 0;
pub const SWIFTMMKV_RECOVERY_RECOVER: swiftmmkv_recovery = 1;

/// The data protection a store's files are given on Apple platforms.
pub type swiftmmkv_file_protection = i32;

pub const SWIFTMMKV_FILE_PROTECTION_COMPLETE_UNTIL_FIRST_USER_AUTHENTICATION:
    swiftmmkv_file_protection = 0;
pub const SWIFTMMKV_FILE_PROTECTION_NONE: swiftmmkv_file_protection = 1;
pub const SWIFTMMKV_FILE_PROTECTION_UNCHANGED: swiftmmkv_file_protection = 2;

/// Opaque configuration handle.
#[repr(C)]
pub struct swiftmmkv_configuration {
    _private: [u8; 0],
}

// MARK: - Stores

/// Opaque open store handle.
#[repr(C)]
pub struct swiftmmkv_store {
    _private: [u8; 0],
}

// MARK: - Exclusive Access

/// Callback invoked with exclusive access to a store.
pub type swiftmmkv_locked_callback =
    extern "C" fn(context: *mut c_void, store: *mut swiftmmkv_store);

// MARK: - Changes

/// What one operation changed in a store.
#[repr(C)]
pub struct swiftmmkv_change_batch {
    pub keys: *const *const c_char,
    pub key_count: usize,
    pub is_external: bool,
}

/// Callback invoked with a change batch.
pub type swiftmmkv_change_callback =
    extern "C" fn(context: *mut c_void, batch: *const swiftmmkv_change_batch);

/// Called once with a callback's context when the callback will not be called again.
pub type swiftmmkv_context_release = extern "C" fn(context: *mut c_void);

/// Opaque subscription handle.
#[repr(C)]
pub struct swiftmmkv_subscription {
    _private: [u8; 0],
}

// MARK: - Logging

/// Log severity level.
pub type swiftmmkv_log_level = i32;

pub const SWIFTMMKV_LOG_INFO: swiftmmkv_log_level = 1;
pub const SWIFTMMKV_LOG_WARNING: swiftmmkv_log_level = 2;
pub const SWIFTMMKV_LOG_ERROR: swiftmmkv_log_level = 3;
pub const SWIFTMMKV_LOG_NONE: swiftmmkv_log_level = 4;

/// Callback invoked with a log message from MMKV.
pub type swiftmmkv_log_callback = extern "C" fn(
    context: *mut c_void,
    level: swiftmmkv_log_level,
    text: *const c_char,
    file: *const c_char,
    function: *const c_char,
    line: i32,
);

// MARK: - Integrity Failures

/// The check a store's file failed as it was loaded.
pub type swiftmmkv_integrity_failure_kind = i32;

pub const SWIFTMMKV_INTEGRITY_FAILURE_CHECKSUM: swiftmmkv_integrity_failure_kind = 0;
pub const SWIFTMMKV_INTEGRITY_FAILURE_FILE_LENGTH: swiftmmkv_integrity_failure_kind = 1;

/// Callback invoked when a store file fails an integrity check.
pub type swiftmmkv_integrity_failure_callback =
    extern "C" fn(context: *mut c_void, id: *const c_char, kind: swiftmmkv_integrity_failure_kind);

extern "C" {
    // Version
    pub fn swiftmmkv_abi_version() -> u32;

    // Status
    pub fn swiftmmkv_status_message(status: swiftmmkv_status) -> *const c_char;

    // Expiry
    pub fn swiftmmkv_expiry_never() -> swiftmmkv_expiry;
    pub fn swiftmmkv_expiry_after(seconds: c_double) -> swiftmmkv_expiry;
    pub fn swiftmmkv_expiry_at(seconds_since_1970: c_double) -> swiftmmkv_expiry;

    // Configuration
    pub fn swiftmmkv_configuration_create(
        directory: *const c_char,
        mode: swiftmmkv_mode,
    ) -> *mut swiftmmkv_configuration;
    pub fn swiftmmkv_configuration_create_temporary() -> *mut swiftmmkv_configuration;
    pub fn swiftmmkv_configuration_destroy(configuration: *mut swiftmmkv_configuration);
    pub fn swiftmmkv_configuration_set_id(
        configuration: *mut swiftmmkv_configuration,
        id: *const c_char,
    );
    pub fn swiftmmkv_configuration_set_directory(
        configuration: *mut swiftmmkv_configuration,
        directory: *const c_char,
    );
    pub fn swiftmmkv_configuration_directory(
        configuration: *const swiftmmkv_configuration,
        buffer: *mut c_char,
        capacity: usize,
        out_length: *mut usize,
    );
    pub fn swiftmmkv_configuration_set_mode(
        configuration: *mut swiftmmkv_configuration,
        mode: swiftmmkv_mode,
    );
    pub fn swiftmmkv_configuration_set_read_only(
        configuration: *mut swiftmmkv_configuration,
        read_only: bool,
    );
    pub fn swiftmmkv_configuration_set_encryption(
        configuration: *mut swiftmmkv_configuration,
        encryption: swiftmmkv_encryption,
        key: *const c_void,
        key_count: usize,
    );
    pub fn swiftmmkv_configuration_set_expected_capacity(
        configuration: *mut swiftmmkv_configuration,
        bytes: usize,
    );
    pub fn swiftmmkv_configuration_set_recovery(
        configuration: *mut swiftmmkv_configuration,
        recovery: swiftmmkv_recovery,
    );
    pub fn swiftmmkv_configuration_set_file_protection(
        configuration: *mut swiftmmkv_configuration,
        protection: swiftmmkv_file_protection,
    );
    pub fn swiftmmkv_configuration_set_compare_before_set(
        configuration: *mut swiftmmkv_configuration,
        enabled: bool,
    );
    pub fn swiftmmkv_configuration_set_item_size_limit(
        configuration: *mut swiftmmkv_configuration,
        bytes: usize,
    );
    pub fn swiftmmkv_configuration_set_default_expiry(
        configuration: *mut swiftmmkv_configuration,
        expiry: swiftmmkv_expiry,
    );

    // Stores
    pub fn swiftmmkv_store_open(
        configuration: *const swiftmmkv_configuration,
        out_store: *mut *mut swiftmmkv_store,
    ) -> swiftmmkv_status;
    pub fn swiftmmkv_store_destroy(store: *mut swiftmmkv_store);

    // Writes
    pub fn swiftmmkv_store_set_bool(
        store: *mut swiftmmkv_store,
        key: *const c_char,
        value: bool,
        expiry: swiftmmkv_expiry,
    ) -> bool;
    pub fn swiftmmkv_store_set_int32(
        store: *mut swiftmmkv_store,
        key: *const c_char,
        value: i32,
        expiry: swiftmmkv_expiry,
    ) -> bool;
    pub fn swiftmmkv_store_set_uint32(
        store: *mut swiftmmkv_store,
        key: *const c_char,
        value: u32,
        expiry: swiftmmkv_expiry,
    ) -> bool;
    pub fn swiftmmkv_store_set_int64(
        store: *mut swiftmmkv_store,
        key: *const c_char,
        value: i64,
        expiry: swiftmmkv_expiry,
    ) -> bool;
    pub fn swiftmmkv_store_set_uint64(
        store: *mut swiftmmkv_store,
        key: *const c_char,
        value: u64,
        expiry: swiftmmkv_expiry,
    ) -> bool;
    pub fn swiftmmkv_store_set_float(
        store: *mut swiftmmkv_store,
        key: *const c_char,
        value: c_float,
        expiry: swiftmmkv_expiry,
    ) -> bool;
    pub fn swiftmmkv_store_set_double(
        store: *mut swiftmmkv_store,
        key: *const c_char,
        value: c_double,
        expiry: swiftmmkv_expiry,
    ) -> bool;
    pub fn swiftmmkv_store_set_string(
        store: *mut swiftmmkv_store,
        key: *const c_char,
        value: *const c_char,
        expiry: swiftmmkv_expiry,
    ) -> bool;
    pub fn swiftmmkv_store_set_bytes(
        store: *mut swiftmmkv_store,
        key: *const c_char,
        bytes: *const c_void,
        count: usize,
        expiry: swiftmmkv_expiry,
    ) -> bool;
    pub fn swiftmmkv_store_set_strings(
        store: *mut swiftmmkv_store,
        key: *const c_char,
        values: *const c_char,
        size: usize,
        expiry: swiftmmkv_expiry,
    ) -> bool;

    // Reads
    pub fn swiftmmkv_store_get_bool(
        store: *mut swiftmmkv_store,
        key: *const c_char,
        out_value: *mut bool,
    ) -> bool;
    pub fn swiftmmkv_store_get_int32(
        store: *mut swiftmmkv_store,
        key: *const c_char,
        out_value: *mut i32,
    ) -> bool;
    pub fn swiftmmkv_store_get_uint32(
        store: *mut swiftmmkv_store,
        key: *const c_char,
        out_value: *mut u32,
    ) -> bool;
    pub fn swiftmmkv_store_get_int64(
        store: *mut swiftmmkv_store,
        key: *const c_char,
        out_value: *mut i64,
    ) -> bool;
    pub fn swiftmmkv_store_get_uint64(
        store: *mut swiftmmkv_store,
        key: *const c_char,
        out_value: *mut u64,
    ) -> bool;
    pub fn swiftmmkv_store_get_float(
        store: *mut swiftmmkv_store,
        key: *const c_char,
        out_value: *mut c_float,
    ) -> bool;
    pub fn swiftmmkv_store_get_double(
        store: *mut swiftmmkv_store,
        key: *const c_char,
        out_value: *mut c_double,
    ) -> bool;
    pub fn swiftmmkv_store_value_size(
        store: *mut swiftmmkv_store,
        key: *const c_char,
        out_size: *mut usize,
    ) -> bool;
    pub fn swiftmmkv_store_get_string(
        store: *mut swiftmmkv_store,
        key: *const c_char,
        buffer: *mut c_char,
        capacity: usize,
        out_length: *mut usize,
    ) -> bool;
    pub fn swiftmmkv_store_get_bytes(
        store: *mut swiftmmkv_store,
        key: *const c_char,
        buffer: *mut c_void,
        capacity: usize,
        out_count: *mut usize,
    ) -> bool;
    pub fn swiftmmkv_store_get_strings(
        store: *mut swiftmmkv_store,
        key: *const c_char,
        buffer: *mut c_char,
        capacity: usize,
        out_size: *mut usize,
        out_count: *mut usize,
    ) -> bool;

    // Keys
    pub fn swiftmmkv_store_contains(store: *mut swiftmmkv_store, key: *const c_char) -> bool;
    pub fn swiftmmkv_store_count(store: *mut swiftmmkv_store) -> usize;
    pub fn swiftmmkv_store_keys(
        store: *mut swiftmmkv_store,
        buffer: *mut c_char,
        capacity: usize,
        out_size: *mut usize,
        out_count: *mut usize,
    );
    pub fn swiftmmkv_store_keys_under(
        store: *mut swiftmmkv_store,
        prefix: *const c_char,
        separator: *const c_char,
        buffer: *mut c_char,
        capacity: usize,
        out_size: *mut usize,
        out_count: *mut usize,
    );

    // Removal
    pub fn swiftmmkv_store_remove(store: *mut swiftmmkv_store, key: *const c_char) -> bool;
    pub fn swiftmmkv_store_remove_many(
        store: *mut swiftmmkv_store,
        keys: *const c_char,
        size: usize,
    );
    pub fn swiftmmkv_store_remove_under(
        store: *mut swiftmmkv_store,
        prefix: *const c_char,
        separator: *const c_char,
    );
    pub fn swiftmmkv_store_remove_all(store: *mut swiftmmkv_store, keeping_capacity: bool);
    pub fn swiftmmkv_store_import_all(
        store: *mut swiftmmkv_store,
        source: *mut swiftmmkv_store,
    ) -> usize;

    // Exclusive Access
    pub fn swiftmmkv_store_with_exclusive_lock(
        store: *mut swiftmmkv_store,
        context: *mut c_void,
        body: swiftmmkv_locked_callback,
    );
    pub fn swiftmmkv_store_lock_exclusive(store: *mut swiftmmkv_store) -> bool;
    pub fn swiftmmkv_store_unlock_exclusive(store: *mut swiftmmkv_store) -> bool;

    // Changes
    pub fn swiftmmkv_subscription_cancel(subscription: *mut swiftmmkv_subscription);
    pub fn swiftmmkv_store_subscribe(
        store: *mut swiftmmkv_store,
        context: *mut c_void,
        on_change: swiftmmkv_change_callback,
        release: Option<swiftmmkv_context_release>,
    ) -> *mut swiftmmkv_subscription;
    pub fn swiftmmkv_store_subscribe_key(
        store: *mut swiftmmkv_store,
        key: *const c_char,
        context: *mut c_void,
        on_change: swiftmmkv_change_callback,
        release: Option<swiftmmkv_context_release>,
    ) -> *mut swiftmmkv_subscription;
    pub fn swiftmmkv_store_subscribe_under(
        store: *mut swiftmmkv_store,
        prefix: *const c_char,
        separator: *const c_char,
        context: *mut c_void,
        on_change: swiftmmkv_change_callback,
        release: Option<swiftmmkv_context_release>,
    ) -> *mut swiftmmkv_subscription;
    pub fn swiftmmkv_store_check_for_external_changes(store: *mut swiftmmkv_store);

    // Suspension
    pub fn swiftmmkv_store_is_suspended(store: *mut swiftmmkv_store) -> bool;
    pub fn swiftmmkv_store_suspend(store: *mut swiftmmkv_store);
    pub fn swiftmmkv_store_resume(store: *mut swiftmmkv_store);

    // Closing
    pub fn swiftmmkv_store_is_closed(store: *mut swiftmmkv_store) -> bool;
    pub fn swiftmmkv_store_close(store: *mut swiftmmkv_store);

    // Maintenance
    pub fn swiftmmkv_store_byte_size(store: *mut swiftmmkv_store) -> usize;
    pub fn swiftmmkv_store_used_byte_size(store: *mut swiftmmkv_store) -> usize;
    pub fn swiftmmkv_store_trim(store: *mut swiftmmkv_store);
    pub fn swiftmmkv_store_release_memory(store: *mut swiftmmkv_store);
    pub fn swiftmmkv_store_sync(store: *mut swiftmmkv_store);
    pub fn swiftmmkv_store_is_expiry_enabled(store: *mut swiftmmkv_store) -> bool;
    pub fn swiftmmkv_store_disable_expiry(store: *mut swiftmmkv_store) -> swiftmmkv_status;
    pub fn swiftmmkv_store_rekey(
        store: *mut swiftmmkv_store,
        encryption: swiftmmkv_encryption,
        key: *const c_void,
        key_count: usize,
    ) -> swiftmmkv_status;
    pub fn swiftmmkv_store_back_up(
        store: *mut swiftmmkv_store,
        backup: *const c_char,
    ) -> swiftmmkv_status;
    pub fn swiftmmkv_store_restore(
        store: *mut swiftmmkv_store,
        backup: *const c_char,
        out_restored: *mut bool,
    ) -> swiftmmkv_status;

    // Directories
    pub fn swiftmmkv_directory_contains_store(directory: *const c_char, id: *const c_char) -> bool;
    pub fn swiftmmkv_directory_is_store_valid(directory: *const c_char, id: *const c_char) -> bool;
    pub fn swiftmmkv_directory_remove_store(
        directory: *const c_char,
        id: *const c_char,
        out_removed: *mut bool,
    ) -> swiftmmkv_status;
    pub fn swiftmmkv_directory_remove_all_stores(
        directory: *const c_char,
        out_count: *mut usize,
    ) -> swiftmmkv_status;
    pub fn swiftmmkv_directory_back_up_store(
        directory: *const c_char,
        id: *const c_char,
        backup: *const c_char,
        out_backed_up: *mut bool,
    ) -> swiftmmkv_status;
    pub fn swiftmmkv_directory_back_up_all_stores(
        directory: *const c_char,
        backup: *const c_char,
        out_count: *mut usize,
    ) -> swiftmmkv_status;
    pub fn swiftmmkv_directory_restore_store(
        directory: *const c_char,
        id: *const c_char,
        backup: *const c_char,
        out_restored: *mut bool,
    ) -> swiftmmkv_status;
    pub fn swiftmmkv_directory_restore_all_stores(
        directory: *const c_char,
        backup: *const c_char,
        out_count: *mut usize,
    ) -> swiftmmkv_status;

    // Logging
    pub fn swiftmmkv_log_minimum_level() -> swiftmmkv_log_level;
    pub fn swiftmmkv_log_set_minimum_level(level: swiftmmkv_log_level);
    pub fn swiftmmkv_log_set_handler(
        context: *mut c_void,
        handler: Option<swiftmmkv_log_callback>,
        release: Option<swiftmmkv_context_release>,
    );

    // Integrity Failures
    pub fn swiftmmkv_subscribe_to_integrity_failures(
        context: *mut c_void,
        on_failure: swiftmmkv_integrity_failure_callback,
        release: Option<swiftmmkv_context_release>,
    ) -> *mut swiftmmkv_subscription;
}
