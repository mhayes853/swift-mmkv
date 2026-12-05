use std::fs;
use std::sync::{Arc, Mutex};

use swiftmmkv::logging::{self, LogLevel};
use swiftmmkv::{
    subscribe_to_integrity_failures, Config, IntegrityFailure, IntegrityFailureKind, Mode,
    Recovery, Store,
};

#[test]
fn logging_level_handler_and_integrity_failures() {
    let original_level = logging::minimum_level();
    logging::set_minimum_level(LogLevel::Info);
    assert_eq!(logging::minimum_level(), LogLevel::Info);

    let logs: Arc<Mutex<Vec<(LogLevel, String)>>> = Arc::new(Mutex::new(Vec::new()));
    let logs_cb = Arc::clone(&logs);
    logging::set_handler(move |msg| {
        logs_cb
            .lock()
            .unwrap()
            .push((msg.level, msg.text.to_string()));
    });

    let failures: Arc<Mutex<Vec<IntegrityFailure>>> = Arc::new(Mutex::new(Vec::new()));
    let failures_cb = Arc::clone(&failures);
    let _integrity_sub = subscribe_to_integrity_failures(move |failure| {
        failures_cb.lock().unwrap().push(failure);
    });

    // Open a store, write data, close, corrupt its file checksum, and reopen.
    let tmp = Config::temporary();
    let cfg = Config::new(tmp.directory(), Mode::SingleProcess)
        .id("corrupt-me")
        .recovery(Recovery::Discard);
    let store = Store::open(&cfg).unwrap();
    store.set("hello", "world");
    store.close().unwrap();

    let file_path = tmp.directory().join("corrupt-me");
    let mut bytes = fs::read(&file_path).unwrap();
    for b in bytes.iter_mut().skip(4).take(32) {
        *b ^= 0xAA;
    }
    fs::write(&file_path, bytes).unwrap();

    let reopened = Store::open(&cfg).unwrap();
    // Recovery::Discard wiped the corrupt store.
    assert_eq!(reopened.get::<String>("hello"), None);
    reopened.close().unwrap();

    assert!(
        !logs.lock().unwrap().is_empty(),
        "expected MMKV to emit log messages at LogLevel::Info"
    );
    let recorded_failures = failures.lock().unwrap();
    assert!(
        recorded_failures
            .iter()
            .any(|f| f.id == "corrupt-me" && f.kind == IntegrityFailureKind::Checksum),
        "expected checksum integrity failure for 'corrupt-me', got: {recorded_failures:?}"
    );

    logging::reset_handler();
    logging::set_minimum_level(original_level);
}
