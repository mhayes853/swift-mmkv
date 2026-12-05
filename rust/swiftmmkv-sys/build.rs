use std::env;
use std::path::{Path, PathBuf};
use std::process::Command;

fn main() {
    let manifest_dir = PathBuf::from(
        env::var("CARGO_MANIFEST_DIR").expect("CARGO_MANIFEST_DIR must be set by Cargo"),
    );
    let repo_root = manifest_dir
        .parent()
        .and_then(Path::parent)
        .expect("swiftmmkv-sys must live at <repo>/rust/swiftmmkv-sys")
        .to_path_buf();

    let header = repo_root.join("Sources/CSwiftMMKV/include/swiftmmkv.h");
    let build_script = repo_root.join("Scripts/build-c-library.sh");

    println!("cargo:rerun-if-env-changed=SWIFTMMKV_LIB_DIR");
    println!("cargo:rerun-if-changed={}", header.display());
    println!("cargo:rerun-if-changed={}", build_script.display());

    let lib_dir = if let Ok(prebuilt) = env::var("SWIFTMMKV_LIB_DIR") {
        let dir = PathBuf::from(prebuilt);
        let lib = dir.join("libswiftmmkv.a");
        assert!(
            lib.is_file(),
            "SWIFTMMKV_LIB_DIR={} does not contain libswiftmmkv.a",
            dir.display()
        );
        dir
    } else {
        let out_dir = PathBuf::from(env::var("OUT_DIR").expect("OUT_DIR must be set by Cargo"));
        let output = out_dir.join("c-library");

        let status = Command::new(&build_script)
            .arg("--static")
            .arg("--output")
            .arg(&output)
            .current_dir(&repo_root)
            .status()
            .unwrap_or_else(|err| panic!("failed to run {}: {err}", build_script.display()));

        assert!(
            status.success(),
            "{} failed with status {status}",
            build_script.display()
        );

        output
    };

    println!("cargo:rustc-link-search=native={}", lib_dir.display());
    println!("cargo:rustc-link-lib=static=swiftmmkv");

    let target_os = env::var("CARGO_CFG_TARGET_OS").unwrap_or_default();
    match target_os.as_str() {
        "macos" | "ios" | "tvos" | "watchos" | "visionos" => {
            println!("cargo:rustc-link-search=native=/usr/lib/swift");
            println!("cargo:rustc-link-lib=c++");
            println!("cargo:rustc-link-lib=z");
        }
        "linux" => {
            println!("cargo:rustc-link-lib=stdc++");
            println!("cargo:rustc-link-lib=z");
            println!("cargo:rustc-link-lib=m");
            println!("cargo:rustc-link-lib=pthread");
            println!("cargo:rustc-link-lib=dl");
        }
        other => {
            panic!("unsupported target OS for swiftmmkv-sys: {other}");
        }
    }
}
