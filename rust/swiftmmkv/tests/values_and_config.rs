use std::collections::HashSet;
use std::time::{Duration, SystemTime};

use swiftmmkv::{
    Config, Directory, Encryption, Expiry, FileProtection, Mode, Number, ReadValue, Recovery,
    Store, ValueReader, ValueWriter, WriteValue,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Theme {
    Light,
    Dark,
}

impl ReadValue for Theme {
    fn read(reader: &ValueReader<'_>) -> Option<Self> {
        match reader.string()?.as_str() {
            "light" => Some(Self::Light),
            "dark" => Some(Self::Dark),
            _ => None,
        }
    }
}

impl WriteValue for Theme {
    fn write(&self, writer: &mut ValueWriter<'_>) -> bool {
        let s = match self {
            Self::Light => "light",
            Self::Dark => "dark",
        };
        writer.set_str(s)
    }
}

#[test]
fn all_primitive_types_and_missing_vs_zero() {
    let store = Store::open_temporary().unwrap();

    // Missing keys are None, distinct from stored zero/false/empty values.
    assert_eq!(store.get::<bool>("b"), None);
    assert_eq!(store.get::<i32>("i32"), None);
    assert_eq!(store.get::<u32>("u32"), None);
    assert_eq!(store.get::<i64>("i64"), None);
    assert_eq!(store.get::<u64>("u64"), None);
    assert_eq!(store.get::<f32>("f32"), None);
    assert_eq!(store.get::<f64>("f64"), None);
    assert_eq!(store.get::<String>("s"), None);
    assert_eq!(store.get::<Vec<u8>>("bytes"), None);
    assert_eq!(store.get::<Vec<String>>("list"), None);

    // Zero / empty values round-trip as Some(zero).
    assert!(store.set("b", false));
    assert!(store.set("i32", 0_i32));
    assert!(store.set("u32", 0_u32));
    assert!(store.set("i64", 0_i64));
    assert!(store.set("u64", 0_u64));
    assert!(store.set("f32", 0.0_f32));
    assert!(store.set("f64", 0.0_f64));
    assert!(store.set("s", ""));
    assert!(store.set("bytes", b"".as_slice()));
    assert!(store.set("list", &[] as &[&str]));

    assert_eq!(store.get::<bool>("b"), Some(false));
    assert_eq!(store.get::<i32>("i32"), Some(0));
    assert_eq!(store.get::<u32>("u32"), Some(0));
    assert_eq!(store.get::<i64>("i64"), Some(0));
    assert_eq!(store.get::<u64>("u64"), Some(0));
    assert_eq!(store.get::<f32>("f32"), Some(0.0));
    assert_eq!(store.get::<f64>("f64"), Some(0.0));
    assert_eq!(store.get::<String>("s"), Some(String::new()));
    assert_eq!(store.get::<Vec<u8>>("bytes"), Some(Vec::new()));
    assert_eq!(store.get::<Vec<String>>("list"), Some(Vec::new()));

    // Extreme values & Unicode.
    assert!(store.set("b", true));
    assert!(store.set("i32", i32::MIN));
    assert!(store.set("u32", u32::MAX));
    assert!(store.set("i64", i64::MIN));
    assert!(store.set("u64", u64::MAX));
    assert!(store.set("f32", 1.5_f32));
    assert!(store.set("f64", std::f64::consts::PI));
    assert!(store.set("s", "blob ✓ 日本語"));
    assert!(store.set("bytes", [0u8, 1, 2, 254, 255]));
    assert!(store.set("list", ["a", "", "ç"]));

    assert_eq!(store.get::<bool>("b"), Some(true));
    assert_eq!(store.get::<i32>("i32"), Some(i32::MIN));
    assert_eq!(store.get::<u32>("u32"), Some(u32::MAX));
    assert_eq!(store.get::<i64>("i64"), Some(i64::MIN));
    assert_eq!(store.get::<u64>("u64"), Some(u64::MAX));
    assert_eq!(store.get::<f32>("f32"), Some(1.5));
    assert_eq!(store.get::<f64>("f64"), Some(std::f64::consts::PI));
    assert_eq!(store.get::<String>("s"), Some("blob ✓ 日本語".to_string()));
    assert_eq!(store.get::<Vec<u8>>("bytes"), Some(vec![0, 1, 2, 254, 255]));
    assert_eq!(
        store.get::<Vec<String>>("list"),
        Some(vec!["a".into(), "".into(), "ç".into()])
    );

    // Custom ReadValue + WriteValue type.
    assert!(store.set("theme", Theme::Dark));
    assert_eq!(store.get::<Theme>("theme"), Some(Theme::Dark));
    assert!(store.set("theme", Theme::Light));
    assert_eq!(store.get::<Theme>("theme"), Some(Theme::Light));

    store.close().unwrap();
}

#[test]
fn large_values_exercise_buffer_retry_and_value_size() {
    let store = Store::open_temporary().unwrap();

    let big_string = "x".repeat(64 * 1024);
    let big_bytes: Vec<u8> = (0..100_000).map(|i| (i % 251) as u8).collect();
    let big_list: Vec<String> = (0..500).map(|i| format!("entry-{i:04}")).collect();

    assert!(store.set("big_s", &big_string));
    assert!(store.set("big_b", &big_bytes));
    assert!(store.set("big_l", &big_list));

    assert_eq!(store.value_size("big_s"), Some(big_string.len()));
    assert_eq!(store.value_size("big_b"), Some(big_bytes.len()));
    assert_eq!(store.value_size("missing"), None);

    assert_eq!(store.get::<String>("big_s"), Some(big_string));
    assert_eq!(store.get::<Vec<u8>>("big_b"), Some(big_bytes.clone()));
    assert_eq!(store.get::<Vec<String>>("big_l"), Some(big_list));

    // Reuse buffer with get_bytes_into.
    let mut reusable = Vec::with_capacity(16);
    assert_eq!(
        store.get_bytes_into("big_b", &mut reusable),
        Some(big_bytes.len())
    );
    assert_eq!(reusable, big_bytes);
    assert_eq!(store.get_bytes_into("missing", &mut reusable), None);
    assert!(reusable.is_empty());

    store.close().unwrap();
}

#[test]
fn js_interop_number_encoding() {
    let store = Store::open_temporary().unwrap();

    assert!(store.set("n_i64", Number(42_i64)));
    assert_eq!(store.get::<f64>("n_i64"), Some(42.0));
    assert_eq!(store.get::<Number<i64>>("n_i64"), Some(Number(42)));
    assert_eq!(store.get::<Number<u32>>("n_i64"), Some(Number(42)));

    // Beyond 2^53 is rejected on write.
    assert!(!store.set("too_big", Number((1_i64 << 53) + 1)));
    assert!(!store.contains("too_big"));
    assert!(store.set("max_safe", Number(1_i64 << 53)));
    assert_eq!(store.get::<Number<i64>>("max_safe"), Some(Number(1 << 53)));

    // Fractional or negative-for-unsigned reads as None.
    assert!(store.set("frac", 3.5_f64));
    assert_eq!(store.get::<Number<i64>>("frac"), None);
    assert!(store.set("neg", -5.0_f64));
    assert_eq!(store.get::<Number<u64>>("neg"), None);
    assert_eq!(store.get::<Number<i32>>("neg"), Some(Number(-5)));

    store.close().unwrap();
}

#[test]
fn write_rejections_return_false() {
    let tmp = Config::temporary();
    let cfg = Config::new(tmp.directory(), Mode::SingleProcess)
        .id("limited")
        .item_size_limit(64);
    let store = Store::open(&cfg).unwrap();

    // Empty key rejected.
    assert!(!store.set("", "value"));
    // Interior NUL in key, string value, or string list rejected.
    assert!(!store.set("bad\0key", "value"));
    assert!(!store.set("k", "bad\0val"));
    assert!(!store.set("list", ["ok", "bad\0item"]));
    assert_eq!(store.get::<String>("bad\0key"), None);
    assert!(!store.contains("bad\0key"));
    assert!(!store.remove("bad\0key"));

    // Item size limit exceeded.
    assert!(!store.set("huge", "a".repeat(512)));
    // NaN expiry rejected.
    assert!(!store.set_with_expiry("k", "v", Expiry::after_seconds(f64::NAN)));
    assert!(!store.set_with_expiry("k", "v", Expiry::at_unix_seconds(f64::NAN)));

    store.close().unwrap();

    // Read-only store rejects writes and removals.
    let ro = Store::open(&cfg.clone().read_only(true)).unwrap();
    assert!(!ro.set("k", "v"));
    assert!(!ro.remove("k"));
    ro.close().unwrap();
}

#[test]
fn configuration_options_and_encryption() {
    let tmp = Config::temporary();
    let dir = Directory::new(tmp.directory());

    let enc = Encryption::aes256("my-secret-key");
    let dbg = format!("{enc:?}");
    assert!(
        !dbg.contains("my-secret-key"),
        "Debug must redact key: {dbg}"
    );

    let cfg = dir
        .config(Mode::SingleProcess)
        .id("secure")
        .encryption(enc)
        .expected_capacity(16 * 1024)
        .recovery(Recovery::Recover)
        .file_protection(FileProtection::Unchanged)
        .compare_before_set(true);

    let store = Store::open(&cfg).unwrap();
    assert!(store.set("secret", "value"));
    assert_eq!(store.get::<String>("secret"), Some("value".into()));
    store.close().unwrap();

    // Reopen with same key reads the value back.
    let reopened = Store::open(&cfg).unwrap();
    assert_eq!(reopened.get::<String>("secret"), Some("value".into()));
    reopened.close().unwrap();

    // AES-128 also works.
    let cfg128 = dir
        .config(Mode::SingleProcess)
        .id("aes128")
        .encryption(Encryption::aes128("16-byte-key-1234"));
    let store128 = Store::open(&cfg128).unwrap();
    assert!(store128.set("k", 7_i64));
    assert_eq!(store128.get::<i64>("k"), Some(7));
    store128.close().unwrap();
}

#[test]
fn expiry_default_and_per_write() {
    let tmp = Config::temporary();
    let cfg = Config::new(tmp.directory(), Mode::SingleProcess)
        .id("expiring")
        .default_expiry(Expiry::after(Duration::from_secs(1)));

    let store = Store::open(&cfg).unwrap();
    assert!(store.set("short", "bye"));
    assert!(store.set_with_expiry("forever", "stay", Expiry::NEVER));
    assert!(store.set_with_expiry(
        "past",
        "soon-gone",
        Expiry::at(SystemTime::now() - Duration::from_secs(10)),
    ));
    assert!(store.is_expiry_enabled());
    assert_eq!(store.get::<String>("short"), Some("bye".into()));
    assert_eq!(store.get::<String>("forever"), Some("stay".into()));

    std::thread::sleep(Duration::from_millis(1300));

    assert_eq!(store.get::<String>("short"), None);
    assert_eq!(store.get::<String>("past"), None);
    assert_eq!(store.get::<String>("forever"), Some("stay".into()));
    assert_eq!(store.keys(), HashSet::from(["forever".to_string()]));

    store.disable_expiry().unwrap();
    assert!(!store.is_expiry_enabled());
    assert_eq!(store.get::<String>("forever"), Some("stay".into()));

    store.close().unwrap();
}

#[test]
fn closed_store_remains_usable_and_drop_does_not_close() {
    let tmp = Config::temporary();
    let dir = Directory::new(tmp.directory());
    let cfg = dir.config(Mode::SingleProcess).id("life");

    {
        let s = Store::open(&cfg).unwrap();
        assert!(s.set("a", "1"));
        // Drop without closing: files stay open in process, so remove_store fails with StoreIsOpen.
    }
    assert!(matches!(
        dir.remove_store("life"),
        Err(swiftmmkv::Error::StoreIsOpen)
    ));

    let s1 = Store::open(&cfg).unwrap();
    let s2 = Store::open(&cfg).unwrap();
    assert_eq!(s2.get::<String>("a"), Some("1".into()));

    // Closing one handle closes all handles over the same files.
    s1.close().unwrap();
    s1.close().unwrap(); // closing twice is harmless
    assert!(s1.is_closed());
    assert!(s2.is_closed());
    assert_eq!(s1.get::<String>("a"), None);
    assert_eq!(s2.get::<String>("a"), None);
    assert!(!s1.set("b", "2"));
    assert_eq!(s1.len(), 0);
    assert!(s1.is_empty());
    assert!(s1.keys().is_empty());
    assert!(s1.lock().is_none());

    // Now the files can be removed.
    assert!(dir.remove_store("life").unwrap());
}
