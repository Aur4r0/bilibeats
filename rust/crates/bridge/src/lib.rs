mod frb_generated; /* AUTO INJECTED BY flutter_rust_bridge. This line may not be accurate, and you can change it according to your needs. */
pub mod api;

/// Debug-only C ABI probe verifying panic isolation when co-loaded with
/// `libflutter_linux_gtk.so` (which exports unversioned `_Unwind_*` symbols).
#[cfg(debug_assertions)]
#[unsafe(no_mangle)]
pub extern "C" fn bilibeats_bridge_probe_panic_isolation() -> i32 {
    api::init_app();
    match api::guarded_call::<(), _>(|| panic!("ffi-panic-probe")) {
        Err(err) if err.code == "INTERNAL_PANIC" && err.message.contains("ffi-panic-probe") => 0,
        _ => 1,
    }
}
