use std::collections::HashSet;
use std::time::Duration;

use swiftmmkv::{
    BytesConverter, ConvertedKey, DefaultConvertedKey, DefaultKey, Expiry, Key, Store,
    TextConverter,
};

const USERNAME: Key<String> = Key::new("username");
const VOLUME: DefaultKey<f64> = DefaultKey::new("volume", 0.5);
const THEME: DefaultKey<String> = DefaultKey::from_fn("theme", || "light".to_string());
const AVATAR: Key<Vec<u8>> = Key::new("avatar");
const TAGS: Key<Vec<String>> = Key::new("tags");

#[derive(Debug, Clone, PartialEq, Eq)]
struct Profile {
    name: String,
    age: u32,
}

fn encode_profile_text(p: &Profile) -> Result<String, String> {
    if p.name.contains(':') {
        return Err("name cannot contain ':'".into());
    }
    Ok(format!("{}:{}", p.name, p.age))
}

fn decode_profile_text(s: &str) -> Result<Profile, String> {
    let (name, age_str) = s.split_once(':').ok_or_else(|| "missing ':'".to_string())?;
    let age = age_str.parse::<u32>().map_err(|e| e.to_string())?;
    Ok(Profile {
        name: name.to_string(),
        age,
    })
}

fn encode_u32_pair_bytes(pair: &(u32, u32)) -> Result<Vec<u8>, String> {
    let mut out = Vec::with_capacity(8);
    out.extend_from_slice(&pair.0.to_le_bytes());
    out.extend_from_slice(&pair.1.to_le_bytes());
    Ok(out)
}

fn decode_u32_pair_bytes(bytes: &[u8]) -> Result<(u32, u32), String> {
    if bytes.len() != 8 {
        return Err(format!("expected 8 bytes, got {}", bytes.len()));
    }
    let a = u32::from_le_bytes(bytes[0..4].try_into().unwrap());
    let b = u32::from_le_bytes(bytes[4..8].try_into().unwrap());
    Ok((a, b))
}

#[test]
fn typed_keys_and_default_keys() {
    let store = Store::open_temporary().unwrap();

    assert_eq!(store.get_key(&USERNAME), None);
    assert_eq!(store.get_key(&VOLUME), 0.5);
    assert_eq!(store.get_key(&THEME), "light");

    assert!(store.set_key(&USERNAME, "blob"));
    assert_eq!(store.get_key(&USERNAME), Some("blob".into()));
    // Interoperable with string key APIs.
    assert_eq!(store.get::<String>("username"), Some("blob".into()));
    assert!(store.contains(&USERNAME));

    assert!(store.set_key(&VOLUME, 0.8));
    assert_eq!(store.get_key(&VOLUME), 0.8);

    assert!(store.set_key(&THEME, "dark"));
    assert_eq!(store.get_key(&THEME), "dark");

    assert!(store.set_key(&AVATAR, b"png-bytes"));
    assert_eq!(store.get_key(&AVATAR), Some(b"png-bytes".to_vec()));

    assert!(store.set_key(&TAGS, ["rust", "swift"]));
    assert_eq!(
        store.get_key(&TAGS),
        Some(vec!["rust".to_string(), "swift".to_string()])
    );

    // Dynamic key.
    let draft = Key::<String>::owned(format!("draft.{}", 42));
    assert!(store.set_key_with_expiry(&draft, "hello", Expiry::after(Duration::from_secs(60))));
    assert_eq!(store.get_key(&draft), Some("hello".into()));

    // Atomic update on Key and DefaultKey.
    assert!(store.update_key(&VOLUME, |v| *v += 0.1));
    assert!((store.get_key(&VOLUME) - 0.9).abs() < 1e-9);

    assert!(store.update_key(&USERNAME, |cur| {
        assert_eq!(cur.as_deref(), Some("blob"));
        *cur = None; // removes key
    }));
    assert!(!store.contains(&USERNAME));

    assert!(store.remove(&VOLUME));
    assert_eq!(store.get_key(&VOLUME), 0.5);

    store.close().unwrap();
}

#[test]
fn converters_and_converted_keys() {
    let store = Store::open_temporary().unwrap();

    let text_conv = TextConverter::new(encode_profile_text, decode_profile_text);
    let bytes_conv = BytesConverter::new(encode_u32_pair_bytes, decode_u32_pair_bytes);

    let p = Profile {
        name: "ada".into(),
        age: 36,
    };

    // Direct converter calls.
    assert_eq!(store.get_converted("p", &text_conv), Ok(None));
    assert_eq!(store.set_converted("p", &p, &text_conv), Ok(true));
    assert_eq!(store.get_converted("p", &text_conv), Ok(Some(p.clone())));

    // Encode error propagates without writing.
    let bad = Profile {
        name: "a:b".into(),
        age: 1,
    };
    assert!(store.set_converted("bad", &bad, &text_conv).is_err());
    assert!(!store.contains("bad"));

    // Decode error propagates when stored value is malformed.
    assert!(store.set("corrupt_profile", "not-a-profile"));
    assert!(store.get_converted("corrupt_profile", &text_conv).is_err());

    // BytesConverter round-trip.
    let pair_key = ConvertedKey::new("dims", bytes_conv);
    assert_eq!(store.set_key(&pair_key, (1920, 1080)), Ok(true));
    assert_eq!(store.get_key(&pair_key), Ok(Some((1920, 1080))));

    // DefaultConvertedKey returns default when missing, but still errors on corrupt data.
    let profile_key = DefaultConvertedKey::from_fn("profile", text_conv, || Profile {
        name: "guest".into(),
        age: 0,
    });
    assert_eq!(
        store.get_key(&profile_key),
        Ok(Profile {
            name: "guest".into(),
            age: 0
        })
    );
    assert_eq!(
        store.update_key(&profile_key, |prof| {
            prof.name = "grace".into();
            prof.age = 85;
        }),
        Ok(true)
    );
    assert_eq!(
        store.get_key(&profile_key),
        Ok(Profile {
            name: "grace".into(),
            age: 85
        })
    );
    assert!(store.set("profile", "broken"));
    assert!(store.get_key(&profile_key).is_err());

    store.close().unwrap();
}

#[test]
fn keys_listing_removal_and_import() {
    let store = Store::open_temporary().unwrap();

    store.set("settings", "root");
    store.set("settings.theme", "dark");
    store.set("settings.sync.enabled", true);
    store.set("settingsTheme", "unrelated");
    store.set("other/a", 1_i32);
    store.set("other/b", 2_i32);

    assert_eq!(store.len(), 6);
    assert!(!store.is_empty());

    assert_eq!(
        store.keys_under("settings"),
        HashSet::from([
            "settings".to_string(),
            "settings.theme".to_string(),
            "settings.sync.enabled".to_string(),
        ])
    );
    assert_eq!(
        store.keys_under_with_separator("other", "/"),
        HashSet::from(["other/a".to_string(), "other/b".to_string()])
    );

    store.remove_under("settings");
    assert!(!store.contains("settings"));
    assert!(!store.contains("settings.theme"));
    assert!(store.contains("settingsTheme"));

    store.remove_under_with_separator("other", "/");
    assert_eq!(store.keys(), HashSet::from(["settingsTheme".to_string()]));

    store.set("k1", 1_i64);
    store.set("k2", 2_i64);
    store.set("k3", 3_i64);
    store.remove_many(["k1", "k3"]);
    assert!(!store.contains("k1"));
    assert!(store.contains("k2"));
    assert!(!store.contains("k3"));

    // Import into another store.
    let dest = Store::open_temporary().unwrap();
    dest.set("existing", "keep");
    let imported = dest.import_all(&store);
    assert_eq!(imported, 2);
    assert_eq!(dest.get::<i64>("k2"), Some(2));
    assert_eq!(dest.get::<String>("existing"), Some("keep".into()));

    store.remove_all(true);
    assert!(store.is_empty());

    store.close().unwrap();
    dest.close().unwrap();
}
