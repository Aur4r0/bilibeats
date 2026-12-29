use std::env;
use std::path::Path;
use std::process::Command;

fn main() {
    println!("cargo::rerun-if-changed=build.rs");
    println!("cargo::rerun-if-env-changed=CC");

    if env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("linux") {
        return;
    }

    // Flutter's libflutter_linux_gtk.so exports unversioned LLVM libunwind
    // `_Unwind_*` symbols that preempt libgcc_s.so.1's versioned symbols in
    // glibc's breadth-first lookup, causing `catch_unwind` to abort (error 3)
    // and backtrace capture to SIGSEGV. Link libgcc_eh.a privately (hidden)
    // into the cdylib so Rust's unwinder is fully self-contained.
    let cc = env::var("CC").unwrap_or_else(|_| "cc".to_string());
    let output = Command::new(&cc)
        .arg("-print-file-name=libgcc_eh.a")
        .output()
        .unwrap_or_else(|err| {
            panic!(
                "failed to execute '{cc} -print-file-name=libgcc_eh.a' for Linux panic isolation: {err}"
            );
        });
    if !output.status.success() {
        panic!(
            "'{cc} -print-file-name=libgcc_eh.a' exited with {}: {}",
            output.status,
            String::from_utf8_lossy(&output.stderr).trim()
        );
    }
    let path = String::from_utf8_lossy(&output.stdout).trim().to_string();
    if path.is_empty() || path == "libgcc_eh.a" || !Path::new(&path).is_file() {
        panic!(
            "'{cc} -print-file-name=libgcc_eh.a' did not resolve to an existing file (got '{path}'); refusing to skip Linux _Unwind_* isolation"
        );
    }

    println!("cargo::rustc-link-arg-cdylib=-Wl,--whole-archive");
    println!("cargo::rustc-link-arg-cdylib={path}");
    println!("cargo::rustc-link-arg-cdylib=-Wl,--no-whole-archive");
    println!("cargo::rustc-link-arg-cdylib=-Wl,--exclude-libs,libgcc_eh.a");
}
