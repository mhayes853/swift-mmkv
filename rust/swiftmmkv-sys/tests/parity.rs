use std::collections::BTreeSet;
use std::ffi::{CStr, CString};
use std::fs;
use std::path::Path;
use std::ptr;

use swiftmmkv_sys::*;

/// Parses `swiftmmkv.h` and checks that every declared function and `#define SWIFTMMKV_*`
/// constant is declared in `swiftmmkv-sys/src/lib.rs`.
#[test]
fn header_parity() {
    let manifest_dir = Path::new(env!("CARGO_MANIFEST_DIR"));
    let header_path = manifest_dir.join("../../Sources/CSwiftMMKV/include/swiftmmkv.h");
    let lib_rs_path = manifest_dir.join("src/lib.rs");

    let header = fs::read_to_string(&header_path)
        .unwrap_or_else(|e| panic!("failed to read {}: {e}", header_path.display()));
    let lib_rs = fs::read_to_string(&lib_rs_path)
        .unwrap_or_else(|e| panic!("failed to read {}: {e}", lib_rs_path.display()));

    let header_functions = parse_header_functions(&header);
    let rust_functions = parse_rust_extern_functions(&lib_rs);

    assert!(
        !header_functions.is_empty(),
        "parsed zero functions from swiftmmkv.h"
    );

    let missing_functions: Vec<_> = header_functions.difference(&rust_functions).collect();
    let extra_functions: Vec<_> = rust_functions.difference(&header_functions).collect();
    assert!(
        missing_functions.is_empty() && extra_functions.is_empty(),
        "function mismatch between swiftmmkv.h and swiftmmkv-sys:\n  missing: {missing_functions:?}\n  extra: {extra_functions:?}"
    );

    let header_constants = parse_header_constants(&header);
    let rust_constants = parse_rust_constants(&lib_rs);

    let missing_constants: Vec<_> = header_constants.difference(&rust_constants).collect();
    let extra_constants: Vec<_> = rust_constants.difference(&header_constants).collect();
    assert!(
        missing_constants.is_empty() && extra_constants.is_empty(),
        "constant mismatch between swiftmmkv.h and swiftmmkv-sys:\n  missing: {missing_constants:?}\n  extra: {extra_constants:?}"
    );
}

fn strip_c_comments(src: &str) -> String {
    let mut out = String::with_capacity(src.len());
    for line in src.lines() {
        if let Some((before, _)) = line.split_once("//") {
            out.push_str(before);
        } else {
            out.push_str(line);
        }
        out.push('\n');
    }
    out
}

fn parse_header_functions(header: &str) -> BTreeSet<String> {
    let cleaned = strip_c_comments(header);
    let mut functions = BTreeSet::new();

    for stmt in cleaned.split(';') {
        // Strip preprocessor lines and `extern "C" {` / `}` wrappers.
        let decl: String = stmt
            .lines()
            .map(str::trim)
            .filter(|l| {
                !l.is_empty()
                    && !l.starts_with('#')
                    && !l.starts_with("extern \"C\"")
                    && *l != "{"
                    && *l != "}"
            })
            .collect::<Vec<_>>()
            .join(" ");
        let decl = decl.trim();
        if decl.is_empty() || decl.starts_with("typedef") || !decl.contains('(') {
            continue;
        }
        if let Some((before_paren, _)) = decl.split_once('(') {
            // The identifier immediately before `(` is the function name.
            let name = before_paren
                .trim_end()
                .rsplit(|c: char| !c.is_ascii_alphanumeric() && c != '_')
                .next()
                .unwrap_or("");
            if name.starts_with("swiftmmkv_") {
                functions.insert(name.to_string());
            }
        }
    }

    functions
}

fn parse_rust_extern_functions(lib_rs: &str) -> BTreeSet<String> {
    let mut functions = BTreeSet::new();
    for line in lib_rs.lines() {
        let trimmed = line.trim();
        if let Some(rest) = trimmed.strip_prefix("pub fn ") {
            if let Some((name, _)) = rest.split_once('(') {
                functions.insert(name.trim().to_string());
            }
        }
    }
    functions
}

fn parse_header_constants(header: &str) -> BTreeSet<String> {
    let mut constants = BTreeSet::new();
    for line in header.lines() {
        let trimmed = line.trim();
        if let Some(rest) = trimmed.strip_prefix("#define ") {
            if let Some(name) = rest.split_whitespace().next() {
                if name.starts_with("SWIFTMMKV_") && name != "SWIFTMMKV_H" {
                    constants.insert(name.to_string());
                }
            }
        }
    }
    constants
}

fn parse_rust_constants(lib_rs: &str) -> BTreeSet<String> {
    let mut constants = BTreeSet::new();
    for line in lib_rs.lines() {
        let trimmed = line.trim();
        if let Some(rest) = trimmed.strip_prefix("pub const ") {
            if let Some((name, _)) = rest.split_once(':') {
                let name = name.trim();
                if name.starts_with("SWIFTMMKV_") {
                    constants.insert(name.to_string());
                }
            }
        }
    }
    constants
}

#[test]
fn raw_smoke_test() {
    unsafe {
        assert_eq!(swiftmmkv_abi_version(), SWIFTMMKV_ABI_VERSION);

        let msg = CStr::from_ptr(swiftmmkv_status_message(SWIFTMMKV_OK))
            .to_str()
            .unwrap();
        assert!(!msg.is_empty());

        let cfg = swiftmmkv_configuration_create_temporary();
        assert!(!cfg.is_null());

        let mut store: *mut swiftmmkv_store = ptr::null_mut();
        let status = swiftmmkv_store_open(cfg, &mut store);
        swiftmmkv_configuration_destroy(cfg);
        assert_eq!(status, SWIFTMMKV_OK);
        assert!(!store.is_null());

        let key = CString::new("greeting").unwrap();
        let val = CString::new("hello from rust").unwrap();
        assert!(swiftmmkv_store_set_string(
            store,
            key.as_ptr(),
            val.as_ptr(),
            SWIFTMMKV_EXPIRY_DEFAULT,
        ));

        let mut len: usize = 0;
        assert!(swiftmmkv_store_get_string(
            store,
            key.as_ptr(),
            ptr::null_mut(),
            0,
            &mut len,
        ));
        let mut buf = vec![0u8; len + 1];
        let mut len2: usize = 0;
        assert!(swiftmmkv_store_get_string(
            store,
            key.as_ptr(),
            buf.as_mut_ptr().cast(),
            buf.len(),
            &mut len2,
        ));
        assert_eq!(len2, len);
        assert_eq!(&buf[..len2], b"hello from rust");

        swiftmmkv_store_close(store);
        swiftmmkv_store_destroy(store);
    }
}
