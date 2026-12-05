use std::collections::HashSet;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::Duration;

use swiftmmkv::{Config, DefaultKey, Error, Key, Mode, Store};

const COUNTER: DefaultKey<i64> = DefaultKey::new("counter", 0);
const TOKEN: Key<String> = Key::new("token");

#[test]
fn exclusive_lock_coalesces_batches_supports_recursion_and_forbids_close() {
    let tmp = Config::temporary();
    let cfg = Config::new(tmp.directory(), Mode::MultiProcess).id("locked");
    let store = Store::open(&cfg).unwrap();
    let store2 = Store::open(&cfg).unwrap();

    let batches: Arc<Mutex<Vec<Vec<String>>>> = Arc::new(Mutex::new(Vec::new()));
    let batches_cb = Arc::clone(&batches);
    let _sub = store.subscribe(move |batch| {
        batches_cb.lock().unwrap().push(batch.keys().to_vec());
    });

    // Guard form + recursive nesting + close/suspend rejection (even through second handle!).
    {
        let guard = store.lock().expect("store should lock");
        guard.set("a", 1_i64);
        {
            let nested = guard.lock().expect("recursive lock should succeed");
            nested.set("b", 2_i64);
            assert_eq!(store.close(), Err(Error::Locked));
            assert_eq!(store.suspend(), Err(Error::Locked));
            assert_eq!(store2.close(), Err(Error::Locked));
            assert_eq!(store2.suspend(), Err(Error::Locked));
            nested.unlock().unwrap();
        }
        // Still locked by outer guard: no batch delivered yet.
        assert!(batches.lock().unwrap().is_empty());
        assert_eq!(store.close(), Err(Error::Locked));
    }

    // One coalesced batch containing both keys.
    {
        let recorded = batches.lock().unwrap();
        assert_eq!(recorded.len(), 1);
        let keys: HashSet<_> = recorded[0].iter().cloned().collect();
        assert_eq!(keys, HashSet::from(["a".to_string(), "b".to_string()]));
    }

    // Closure form.
    let sum = store.with_lock(|s| {
        let a = s.get::<i64>("a").unwrap();
        let b = s.get::<i64>("b").unwrap();
        s.set("sum", a + b);
        a + b
    });
    assert_eq!(sum, Some(3));

    // Panic inside with_lock still releases the lock cleanly.
    let panicked = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        store.with_lock(|s| {
            s.set("before_panic", true);
            panic!("intentional panic inside lock");
        });
    }));
    assert!(panicked.is_err());
    // Lock is released, so locking again and closing work.
    assert!(store.lock().is_some());
    assert_eq!(store.get::<bool>("before_panic"), Some(true));

    // Suspended store returns None from lock() and with_lock().
    store.suspend().unwrap();
    assert!(store.lock().is_none());
    assert!(store.with_lock(|_| 42).is_none());
    store.resume();

    store.close().unwrap();
    assert!(store.lock().is_none());
    assert!(store.with_lock(|_| 42).is_none());
}

#[test]
fn two_handles_share_changes_and_external_checks() {
    let tmp = Config::temporary();
    let cfg = Config::new(tmp.directory(), Mode::MultiProcess).id("shared");
    let writer = Store::open(&cfg).unwrap();
    let reader = Store::open(&cfg).unwrap();

    let seen = Arc::new(Mutex::new(Vec::<(Vec<String>, Option<String>)>::new()));
    let seen_cb = Arc::clone(&seen);
    let _sub = reader.subscribe(move |batch| {
        let val = batch.get::<String>("msg");
        seen_cb.lock().unwrap().push((batch.keys().to_vec(), val));
    });

    assert!(writer.set("msg", "hello"));
    reader.check_for_external_changes();

    {
        let events = seen.lock().unwrap();
        assert_eq!(events.len(), 1);
        assert_eq!(events[0].0, vec!["msg".to_string()]);
        assert_eq!(events[0].1.as_deref(), Some("hello"));
    }

    writer.close().unwrap();
}

#[test]
fn subscription_cancel_on_drop_detach_and_cancel_inside_callback() {
    let store = Store::open_temporary().unwrap();

    // Cancel on Drop.
    let count = Arc::new(AtomicUsize::new(0));
    {
        let c = Arc::clone(&count);
        let sub = store.subscribe(move |_| {
            c.fetch_add(1, Ordering::SeqCst);
        });
        store.set("x", 1_i32);
        assert_eq!(count.load(Ordering::SeqCst), 1);
        sub.cancel();
        sub.cancel(); // idempotent
    }
    store.set("x", 2_i32);
    assert_eq!(count.load(Ordering::SeqCst), 1);

    // Cancel from inside the callback itself!
    let self_sub: Arc<Mutex<Option<swiftmmkv::Subscription>>> = Arc::new(Mutex::new(None));
    let self_sub_cb = Arc::clone(&self_sub);
    let fired = Arc::new(AtomicUsize::new(0));
    let fired_cb = Arc::clone(&fired);
    let sub = store.subscribe(move |_| {
        fired_cb.fetch_add(1, Ordering::SeqCst);
        if let Some(s) = self_sub_cb.lock().unwrap().take() {
            s.cancel();
        }
    });
    *self_sub.lock().unwrap() = Some(sub);

    store.set("y", 1_i32);
    store.set("y", 2_i32);
    assert_eq!(fired.load(Ordering::SeqCst), 1);

    // Detached subscription stays alive until store closes/drops.
    let detached_count = Arc::new(AtomicUsize::new(0));
    let dc = Arc::clone(&detached_count);
    store
        .subscribe(move |_| {
            dc.fetch_add(1, Ordering::SeqCst);
        })
        .detach();
    store.set("z", 1_i32);
    assert_eq!(detached_count.load(Ordering::SeqCst), 1);

    // Panic inside callback is caught and does not crash or prevent subsequent callbacks.
    let after_panic = Arc::new(AtomicUsize::new(0));
    let ap = Arc::clone(&after_panic);
    let _panic_sub = store.subscribe(move |_| {
        let n = ap.fetch_add(1, Ordering::SeqCst);
        if n == 0 {
            panic!("boom inside callback");
        }
    });
    store.set("p", 1_i32);
    store.set("p", 2_i32);
    assert_eq!(after_panic.load(Ordering::SeqCst), 2);

    // Closing store while listeners are attached fires final external notification cleanly.
    let closed_notified = Arc::new(AtomicUsize::new(0));
    let cn = Arc::clone(&closed_notified);
    let _alive_sub = store.subscribe(move |batch| {
        if batch.is_external() {
            cn.fetch_add(1, Ordering::SeqCst);
        }
    });
    store.close().unwrap();
    assert_eq!(closed_notified.load(Ordering::SeqCst), 1);
}

#[test]
fn subscribe_key_under_observe_and_iterators() {
    let store = Store::open_temporary().unwrap();

    // subscribe_under
    let under_keys = Arc::new(Mutex::new(Vec::<Vec<String>>::new()));
    let uk = Arc::clone(&under_keys);
    let _under_sub = store.subscribe_under("prefs", move |batch| {
        uk.lock().unwrap().push(batch.keys().to_vec());
    });
    store.set("other", 1_i32);
    store.set("prefs.font", 14_i32);
    store.set("prefsExtra", 1_i32);
    assert_eq!(
        *under_keys.lock().unwrap(),
        vec![vec!["prefs.font".to_string()]]
    );

    // observe_key delivers initial value immediately and subsequent updates.
    let observed = Arc::new(Mutex::new(Vec::<i64>::new()));
    let obs_cb = Arc::clone(&observed);
    let _obs_sub = store.observe_key(&COUNTER, move |v| {
        obs_cb.lock().unwrap().push(v);
    });
    store.set_key(&COUNTER, 10);
    store.set_key(&COUNTER, 20);
    assert_eq!(*observed.lock().unwrap(), vec![0, 10, 20]);

    // Changes iterator coalesces when consumer falls behind and ends on close.
    let mut changes = store.changes();
    store.set("c1", 1_i32);
    store.set("c2", 2_i32);
    store.set("c1", 3_i32);
    let batch = changes.try_next().expect("coalesced batch");
    let batch_keys: HashSet<_> = batch.keys().iter().cloned().collect();
    assert_eq!(
        batch_keys,
        HashSet::from(["c1".to_string(), "c2".to_string()])
    );

    // Values iterator delivers initial, skips to newest, and ends on close.
    let mut vals = store.values_for(&TOKEN);
    assert_eq!(vals.try_next(), Some(None));
    store.set_key(&TOKEN, "t1");
    store.set_key(&TOKEN, "t2");
    assert_eq!(vals.try_next(), Some(Some("t2".to_string())));

    // Closing ends both iterators from another thread.
    let store_bg = store.clone();
    let handle = thread::spawn(move || {
        thread::sleep(Duration::from_millis(30));
        store_bg.close().unwrap();
    });

    // Drain final external batch on changes, then expect None.
    let mut ended = false;
    for _ in 0..5 {
        if changes.recv_timeout(Duration::from_secs(2)).is_none() {
            ended = true;
            break;
        }
    }
    assert!(ended, "Changes iterator should end on store close");
    assert_eq!(vals.recv_timeout(Duration::from_secs(2)), None);
    handle.join().unwrap();
}

#[test]
fn multithreaded_concurrent_access() {
    let store = Store::open_temporary().unwrap();
    let notify_count = Arc::new(AtomicUsize::new(0));
    let nc = Arc::clone(&notify_count);
    let _sub = store.subscribe(move |_| {
        nc.fetch_add(1, Ordering::Relaxed);
    });

    let threads: Vec<_> = (0..8)
        .map(|t| {
            let s = store.clone();
            thread::spawn(move || {
                for i in 0..50 {
                    let key = format!("t{t}.k{i}");
                    assert!(s.set(&key, (t * 100 + i) as i64));
                    assert_eq!(s.get::<i64>(&key), Some((t * 100 + i) as i64));
                    assert!(s.update_key(&COUNTER, |c| *c += 1));
                }
            })
        })
        .collect();

    for h in threads {
        h.join().unwrap();
    }

    assert_eq!(store.get_key(&COUNTER), 8 * 50);
    assert!(notify_count.load(Ordering::Relaxed) >= 8 * 50);
    store.close().unwrap();
}
