use std::fs;
use std::path::PathBuf;

use swiftmmkv::{Config, Directory, Encryption, Error, Expiry, Mode, Status, Store};

fn temp_dir(label: &str) -> PathBuf {
    let base = Config::temporary().directory().to_path_buf();
    let dir = base.join(label);
    fs::create_dir_all(&dir).unwrap();
    dir
}

#[test]
fn status_round_trip_and_display() {
    for raw_code in 1..=19 {
        let st = Status::from_raw(raw_code).expect("non-zero status");
        assert_eq!(st.as_raw(), raw_code);
        assert!(!st.message().is_empty());
    }
    assert_eq!(Status::from_raw(0), None);
    let other = Status::from_raw(999).unwrap();
    assert_eq!(other, Status::Other(999));
    assert_eq!(other.as_raw(), 999);
}

#[test]
fn triggerable_status_errors() {
    let dir_path = temp_dir("errors");
    let dir = Directory::new(&dir_path);

    // 1. OpenFailed: empty directory or empty id.
    let err = Store::open(&Config::new("", Mode::SingleProcess)).unwrap_err();
    assert_eq!(err, Error::OpenFailed);
    assert_eq!(err.status(), Some(Status::OpenFailed));
    assert_eq!(
        err.status_code(),
        Some(swiftmmkv_sys::SWIFTMMKV_OPEN_FAILED)
    );

    let err = Store::open(&dir.config(Mode::SingleProcess).id("")).unwrap_err();
    assert_eq!(err, Error::OpenFailed);

    // 2. InvalidEncryptionKey: empty key and oversized key.
    let err = Store::open(
        &dir.config(Mode::SingleProcess)
            .id("badkey1")
            .encryption(Encryption::aes128("")),
    )
    .unwrap_err();
    assert_eq!(err, Error::InvalidEncryptionKey);

    let err = Store::open(
        &dir.config(Mode::SingleProcess)
            .id("badkey2")
            .encryption(Encryption::aes128("12345678901234567")), // 17 > 16
    )
    .unwrap_err();
    assert_eq!(err, Error::InvalidEncryptionKey);

    let err = Store::open(
        &dir.config(Mode::SingleProcess)
            .id("badkey3")
            .encryption(Encryption::aes256("x".repeat(33))), // 33 > 32
    )
    .unwrap_err();
    assert_eq!(err, Error::InvalidEncryptionKey);

    // 3. InvalidArgument: default_expiry set to Expiry::DEFAULT or NaN.
    let err = Store::open(
        &dir.config(Mode::SingleProcess)
            .id("badexp")
            .default_expiry(Expiry::DEFAULT),
    )
    .unwrap_err();
    assert_eq!(err, Error::InvalidArgument);

    let err = Store::open(
        &dir.config(Mode::SingleProcess)
            .id("nanexp")
            .default_expiry(Expiry::after_seconds(f64::NAN)),
    )
    .unwrap_err();
    assert_eq!(err, Error::InvalidArgument);

    // 4. InvalidString: interior NUL.
    let err = Store::open(&dir.config(Mode::SingleProcess).id("bad\0id")).unwrap_err();
    assert_eq!(err, Error::InvalidString);
    assert_eq!(err.status(), None);

    // 5. StoreIsOpen & StoresAreOpen.
    let s_open = Store::open(&dir.config(Mode::SingleProcess).id("open1")).unwrap();
    s_open.set("k", "v");
    let s_closed = Store::open(&dir.config(Mode::SingleProcess).id("closed1")).unwrap();
    s_closed.set("k", "v");
    s_closed.close().unwrap();

    assert_eq!(dir.remove_store("open1"), Err(Error::StoreIsOpen));
    assert_eq!(dir.remove_all_stores(), Err(Error::StoresAreOpen));
    assert!(!dir.contains_store("closed1"));
    assert!(dir.contains_store("open1"));

    // 6. BackupIsStoreDirectory.
    assert_eq!(
        s_open.back_up(&dir_path),
        Err(Error::BackupIsStoreDirectory)
    );
    assert_eq!(
        dir.back_up_store("open1", &dir_path),
        Err(Error::BackupIsStoreDirectory)
    );

    // 7. BackupFailed: backup destination inside a regular file.
    let regular_file = dir_path.join("not-a-dir");
    fs::write(&regular_file, b"hello").unwrap();
    assert_eq!(
        s_open.back_up(regular_file.join("sub")),
        Err(Error::BackupFailed)
    );

    // 8. DirectoryUnreadable: directory path is a regular file.
    let bad_dir = Directory::new(&regular_file);
    assert_eq!(bad_dir.remove_all_stores(), Err(Error::DirectoryUnreadable));

    // 9. BackupInvalid: corrupt backup copy then try to restore.
    let backup_dir = temp_dir("corrupt-backup");
    s_open.back_up(&backup_dir).unwrap();
    let backup_file = backup_dir.join("open1");
    let mut data = fs::read(&backup_file).unwrap();
    // Flip bytes inside payload to invalidate CRC checksum.
    for b in data.iter_mut().skip(4).take(32) {
        *b ^= 0xFF;
    }
    fs::write(&backup_file, data).unwrap();
    assert!(!Directory::new(&backup_dir).is_store_valid("open1"));
    assert_eq!(s_open.restore(&backup_dir), Err(Error::BackupInvalid));

    // 10. StoreIsClosed.
    s_open.close().unwrap();
    assert_eq!(s_open.back_up(&backup_dir), Err(Error::StoreIsClosed));
    assert_eq!(s_open.restore(&backup_dir), Err(Error::StoreIsClosed));
    assert_eq!(s_open.rekey(&Encryption::None), Err(Error::StoreIsClosed));
    assert_eq!(s_open.disable_expiry(), Err(Error::StoreIsClosed));

    // 11. RekeyFailed, RestoreFailed, DisableExpiryFailed on a read-only store.
    let ro_dir = temp_dir("readonly-errors");
    let ro_backup = temp_dir("readonly-backup");
    let rw_cfg = Config::new(&ro_dir, Mode::SingleProcess).id("ro");
    let rw = Store::open(&rw_cfg).unwrap();
    rw.set_with_expiry("k", "v", Expiry::after(std::time::Duration::from_secs(60)));
    rw.back_up(&ro_backup).unwrap();
    rw.close().unwrap();

    let ro = Store::open(&rw_cfg.read_only(true)).unwrap();
    assert_eq!(
        ro.rekey(&Encryption::aes256("new-key")),
        Err(Error::RekeyFailed)
    );
    assert_eq!(ro.restore(&ro_backup), Err(Error::RestoreFailed));
    assert_eq!(ro.disable_expiry(), Err(Error::DisableExpiryFailed));
    ro.close().unwrap();

    // 12. StoreIsSuspended on a suspended multi-process store.
    let mp_dir = temp_dir("suspended-errors");
    let mp_backup = temp_dir("suspended-backup");
    let mp = Store::open(&Config::new(&mp_dir, Mode::MultiProcess).id("mp")).unwrap();
    mp.set("k", "v");
    mp.back_up(&mp_backup).unwrap();
    mp.suspend().unwrap();
    assert!(mp.is_suspended());
    assert_eq!(mp.back_up(&mp_backup), Err(Error::StoreIsSuspended));
    assert_eq!(mp.restore(&mp_backup), Err(Error::StoreIsSuspended));
    assert_eq!(mp.rekey(&Encryption::None), Err(Error::StoreIsSuspended));
    assert_eq!(mp.disable_expiry(), Err(Error::StoreIsSuspended));
    mp.resume();
    assert!(!mp.is_suspended());
    mp.close().unwrap();
}

#[test]
fn directory_backup_restore_and_maintenance() {
    let dir_path = temp_dir("maint");
    let backup_path = temp_dir("maint-backup");
    let dir = Directory::new(&dir_path);

    let cfg_a = dir.config(Mode::SingleProcess).id("alpha");
    let cfg_b = dir.config(Mode::SingleProcess).id("beta");

    let a = Store::open(&cfg_a).unwrap();
    let b = Store::open(&cfg_b).unwrap();

    // Grow file with overwritten/removed values, then trim.
    for i in 0..200 {
        a.set("blob", format!("payload-{i:04}-{}", "z".repeat(128)));
    }
    a.set("keep", "yes");
    a.remove("blob");
    let size_before_trim = a.byte_size();
    assert!(size_before_trim > 0);
    assert!(a.used_byte_size() > 0);
    a.trim();
    a.sync();
    a.release_memory();
    assert_eq!(a.get::<String>("keep"), Some("yes".into()));

    // Rekey encrypt -> decrypt.
    a.rekey(&Encryption::aes256("rekey-secret")).unwrap();
    assert_eq!(a.get::<String>("keep"), Some("yes".into()));
    a.rekey(&Encryption::None).unwrap();
    assert_eq!(a.get::<String>("keep"), Some("yes".into()));

    b.set("k", "beta-v1");

    // Store-level back_up / restore.
    assert!(dir.contains_store("alpha"));
    assert!(dir.is_store_valid("alpha"));
    a.back_up(&backup_path).unwrap();
    a.set("keep", "mutated");
    assert!(a.restore(&backup_path).unwrap());
    assert_eq!(a.get::<String>("keep"), Some("yes".into()));
    assert!(!a.restore(temp_dir("empty-backup")).unwrap());

    // Directory-level back_up_all / restore_all.
    let bulk_backup = temp_dir("bulk-backup");
    assert_eq!(dir.back_up_all_stores(&bulk_backup).unwrap(), 2);

    a.set("keep", "changed-a");
    b.set("k", "changed-b");
    a.close().unwrap();
    b.close().unwrap();

    assert_eq!(dir.restore_all_stores(&bulk_backup).unwrap(), 2);

    let a2 = Store::open(&cfg_a).unwrap();
    let b2 = Store::open(&cfg_b).unwrap();
    assert_eq!(a2.get::<String>("keep"), Some("yes".into()));
    assert_eq!(b2.get::<String>("k"), Some("beta-v1".into()));
    a2.close().unwrap();
    b2.close().unwrap();

    // Single-store directory backup & restore.
    let single_backup = temp_dir("single-backup");
    assert!(dir.back_up_store("alpha", &single_backup).unwrap());
    assert!(!dir.back_up_store("nonexistent", &single_backup).unwrap());
    assert!(dir.restore_store("alpha", &single_backup).unwrap());
    assert!(!dir.restore_store("nonexistent", &single_backup).unwrap());

    // Remove all stores.
    assert_eq!(dir.remove_all_stores().unwrap(), 2);
    assert!(!dir.contains_store("alpha"));
    assert!(!dir.contains_store("beta"));
}
