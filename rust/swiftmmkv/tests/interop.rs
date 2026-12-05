use std::env;

use swiftmmkv::{Config, Encryption, Mode, Number, Store};

/// Bidirectional interop test matching `Tests/SwiftMMKVTests/BindingInteropTests.swift`.
///
/// Skipped unless `SWIFTMMKV_INTEROP_DIRECTORY` is set.
#[test]
fn swift_interop() {
    let Ok(dir) = env::var("SWIFTMMKV_INTEROP_DIRECTORY") else {
        eprintln!("skipping swift_interop: SWIFTMMKV_INTEROP_DIRECTORY is not set");
        return;
    };
    if dir.is_empty() {
        return;
    }

    const ENCRYPTION_KEY: &str = "interop-secret";

    let open = |id: &str, encrypted: bool| -> Store {
        let full_id = if encrypted {
            format!("{id}-encrypted")
        } else {
            id.to_string()
        };
        let mut cfg = Config::new(&dir, Mode::SingleProcess).id(full_id);
        if encrypted {
            cfg = cfg.encryption(Encryption::aes256(ENCRYPTION_KEY));
        }
        Store::open(&cfg).expect("open interop store")
    };

    // 1. Read stores written by Swift.
    for encrypted in [false, true] {
        let store = open("written-by-swift", encrypted);

        assert_eq!(store.get::<bool>("bool"), Some(true));
        assert_eq!(store.get::<i32>("int32"), Some(i32::MIN));
        assert_eq!(store.get::<u32>("uint32"), Some(u32::MAX));
        assert_eq!(store.get::<i64>("int64"), Some(i64::MIN));
        assert_eq!(store.get::<u64>("uint64"), Some(u64::MAX));
        assert_eq!(store.get::<f32>("float"), Some(1.5));
        assert_eq!(store.get::<f64>("double"), Some(std::f64::consts::PI));
        assert_eq!(store.get::<String>("string"), Some("blob ✓ 日本語".into()));
        assert_eq!(store.get::<String>("empty"), Some(String::new()));
        assert_eq!(store.get::<Vec<u8>>("bytes"), Some(vec![0, 1, 2, 254, 255]));
        assert_eq!(
            store.get::<Vec<String>>("strings"),
            Some(vec!["a".into(), "".into(), "ç".into()])
        );
        assert_eq!(store.get::<Number<i64>>("number"), Some(Number(42)));
        assert_eq!(store.len(), 12);

        store.close().unwrap();
    }

    // 2. Write stores for Swift to read back.
    for encrypted in [false, true] {
        let store = open("written-by-rust", encrypted);
        store.remove_all(false);

        assert!(store.set("bool", true));
        assert!(store.set("int32", i32::MIN));
        assert!(store.set("uint32", u32::MAX));
        assert!(store.set("int64", i64::MIN));
        assert!(store.set("uint64", u64::MAX));
        assert!(store.set("float", 1.5_f32));
        assert!(store.set("double", std::f64::consts::PI));
        assert!(store.set("string", "blob ✓ 日本語"));
        assert!(store.set("empty", ""));
        assert!(store.set("bytes", [0u8, 1, 2, 254, 255]));
        assert!(store.set("strings", ["a", "", "ç"]));
        assert!(store.set("number", Number(42_i64)));
        assert_eq!(store.len(), 12);

        store.close().unwrap();
    }
}
