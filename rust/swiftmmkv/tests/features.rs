#[cfg(feature = "log")]
#[test]
fn log_crate_bridge_receives_mmkv_messages() {
    use std::sync::{Arc, Mutex};
    use swiftmmkv::logging::{self, LogLevel};
    use swiftmmkv::Store;

    struct CaptureLogger {
        records: Arc<Mutex<Vec<(log::Level, String)>>>,
    }

    impl log::Log for CaptureLogger {
        fn enabled(&self, _metadata: &log::Metadata<'_>) -> bool {
            true
        }

        fn log(&self, record: &log::Record<'_>) {
            if record.target() == "swiftmmkv" {
                self.records
                    .lock()
                    .unwrap()
                    .push((record.level(), record.args().to_string()));
            }
        }

        fn flush(&self) {}
    }

    let records = Arc::new(Mutex::new(Vec::new()));
    let logger = Box::leak(Box::new(CaptureLogger {
        records: Arc::clone(&records),
    }));
    log::set_logger(logger).unwrap();
    log::set_max_level(log::LevelFilter::Info);

    logging::set_minimum_level(LogLevel::Info);
    logging::bridge_to_log();

    let store = Store::open_temporary().unwrap();
    store.set("k", "v");
    store.close().unwrap();

    assert!(
        !records.lock().unwrap().is_empty(),
        "expected bridged log records under target 'swiftmmkv'"
    );

    logging::reset_handler();
    logging::set_minimum_level(LogLevel::Warning);
}

#[cfg(feature = "stream")]
#[test]
fn stream_feature_polls_changes_and_values() {
    use std::pin::Pin;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::Arc;
    use std::task::{Context, Poll, Wake, Waker};
    use std::thread;
    use std::time::Duration;

    use futures_core::Stream;
    use swiftmmkv::{DefaultKey, Store};

    struct FlagWaker(AtomicBool);
    impl Wake for FlagWaker {
        fn wake(self: Arc<Self>) {
            self.0.store(true, Ordering::SeqCst);
        }
    }

    const COUNT: DefaultKey<i64> = DefaultKey::new("count", 0);

    let store = Store::open_temporary().unwrap();
    let mut changes = store.changes();
    let mut values = store.values_for(&COUNT);

    let flag = Arc::new(FlagWaker(AtomicBool::new(false)));
    let waker = Waker::from(Arc::clone(&flag));
    let mut cx = Context::from_waker(&waker);

    // Initial value is immediately Ready.
    assert_eq!(
        Pin::new(&mut values).poll_next(&mut cx),
        Poll::Ready(Some(0))
    );
    assert_eq!(Pin::new(&mut values).poll_next(&mut cx), Poll::Pending);
    assert!(matches!(
        Pin::new(&mut changes).poll_next(&mut cx),
        Poll::Pending
    ));

    // Writing wakes the registered waker and makes both streams Ready.
    flag.0.store(false, Ordering::SeqCst);
    store.set_key(&COUNT, 7);
    assert!(flag.0.load(Ordering::SeqCst));

    let batch = match Pin::new(&mut changes).poll_next(&mut cx) {
        Poll::Ready(Some(b)) => b,
        other => panic!("expected Ready(Some(batch)), got {other:?}"),
    };
    assert_eq!(batch.keys(), &["count".to_string()]);
    assert_eq!(
        Pin::new(&mut values).poll_next(&mut cx),
        Poll::Ready(Some(7))
    );

    // Closing from another thread wakes and terminates both streams.
    assert!(matches!(
        Pin::new(&mut values).poll_next(&mut cx),
        Poll::Pending
    ));
    flag.0.store(false, Ordering::SeqCst);
    let bg = store.clone();
    let handle = thread::spawn(move || {
        thread::sleep(Duration::from_millis(20));
        bg.close().unwrap();
    });
    handle.join().unwrap();

    assert!(flag.0.load(Ordering::SeqCst));
    assert_eq!(Pin::new(&mut values).poll_next(&mut cx), Poll::Ready(None));

    // Drain any final external batch on `changes`, then expect Ready(None).
    let mut saw_none = false;
    for _ in 0..3 {
        if let Poll::Ready(None) = Pin::new(&mut changes).poll_next(&mut cx) {
            saw_none = true;
            break;
        }
    }
    assert!(
        saw_none,
        "Changes stream must end with Ready(None) after close"
    );
}
