# BiliBeats M0 Technical Validation Report

**Date:** 2026-12-29  
**Repository:** `/home/mirror/Projects/bilibeats`  
**Branch:** `feat/m0-validation`  
**Scope:** Gate validation for M0 per [`docs/superpowers/specs/2026-12-29-bilibeats-design.md`](../specs/2026-12-29-bilibeats-design.md) before starting full M1 GUI implementation.

---

## 1. Environment & Toolchain

| Component | Exact Measured Value |
| :--- | :--- |
| OS / Kernel | Fedora Linux 45 (Workstation Edition), `Linux 7.3.11-300.fc45.x86_64 x86_64` |
| Desktop / Display | GNOME on Wayland (`XDG_SESSION_TYPE=wayland`, `WAYLAND_DISPLAY=wayland-0`, `XDG_CURRENT_DESKTOP=GNOME`) |
| CPU / Memory | Intel Core Ultra 5 225H (14 cores), 30 GiB RAM |
| GPU / Renderer | Intel Arrow Lake-P `[Arc Pro 130T/140T]` (rev 03), Flutter Impeller `OpenGLESSDF` |
| Audio Server | PipeWire `1.6.12` (routed via `pipewire-alsa` for `cpal`) |
| Rust Toolchain | `rustc 1.100.1` / `cargo 1.100.1` (Fedora RPM toolchain, no `rustup`), edition `2024` |
| Flutter / Dart | Flutter `3.50.4` (stable), Dart `3.14.4` |
| Bridge / Deps | `flutter_rust_bridge` `2.13.0`, `flutter_riverpod` `3.5.0`, `tokio` `1.55.1`, `symphonia` `0.6.1`, `rubato` `5.2.0`, `cpal` `0.18.2`, `ringbuf` `0.6.1`, `reqwest` `0.12` (`rustls-tls`, `core`), `hyper` `1.13` / `hyper-util` `0.1` / `hyper-rustls` `0.27` (`ring`, `engine`) |
| TLS / Codec Hygiene | Zero `openssl`, `openssl-sys`, or `native-tls` entries in `rust/Cargo.lock`; zero FFmpeg/GStreamer runtime deps |

---

## 2. M0 Gate Summary

| Gate | Requirement | Verdict | Summary |
| :--- | :--- | :--- | :--- |
| **Gate 1** | Flutter ↔ `flutter_rust_bridge` v2 commands, streams, clean teardown, panic isolation | **Pass** | Verified in unit/widget tests, `LD_PRELOAD=libflutter_linux_gtk.so` panic-isolation probes, and release `.so` symbol audit (zero dynamic `_Unwind_*` refs). |
| **Gate 2** | Pure-Rust Bilibili DASH playback (`symphonia` fMP4 AAC-LC & FLAC) over HTTP Range, seek & retry recovery | **Conditional** | 5 live unauthenticated Bilibili AAC-LC DASH tracks + local fMP4 AAC-LC/FLAC + `rubato` resampling + burst/past-EOS seeks all pass. Live authenticated Hi-Res FLAC (`30251`) was not testable without VIP/login credentials; verify in M1 after QR login lands. |
| **Gate 3** | `cpal` output on PipeWire/PulseAudio, default-device switch & disconnect recovery | **Conditional** | Live `cpal_output_pipewire_smoke` on PipeWire `1.6.12` and simulated recovery/gain-ramp tests pass. Physical default-sink switching/unplug during live audible playback was not tested interactively in this CLI session. |
| **Gate 4** | GLSL fluid-glow shader (60fps when visible; near-zero CPU/GPU when paused or hidden) + fallback | **Conditional** | `shaders/fluid_glow.frag` compiles cleanly (`15 KB` bundled), widget tests prove `LinearGradient` fallback & immediate Ticker stop on `animate: false` and `inactive/hidden/paused`, and release idle CPU is `0.80%` of 1 core. Active-animation FPS raster timing and GPU % (`intel_gpu_top` absent, no input-injection tool) remain to be sampled interactively. |

> **Recommendation for M1:** Proceed to M1 architecture & core UI work — Gate 1 is **Pass** and no architectural blockers were found in Gates 2–4. Complete the 3 short interactive/authenticated sign-off items listed in Section 6 (live VIP `30251` FLAC check, live PipeWire device unplug/switch audition, and active-shader FPS/GPU % measurement) before locking M1 acceptance.

---

## 3. Release Build & Automated Test Verification

Measured after the Final Review Fix Wave (post-`d7ed373`):

- `flutter analyze`: **Pass** (`No issues found!`, 6.1s)
- `flutter test`: **Pass** (`13 passed; 0 failed` across `widget_test.dart`, `fluid_glow_background_test.dart`, `bridge_session_test.dart`, `lyrics_clock_test.dart`)
- `cargo test --manifest-path rust/Cargo.toml --workspace`: **Pass** (`151 passed; 0 failed; 2 ignored` live tests)
  - `bilibeats-bridge`: 6 unit tests passed
  - `bilibeats-core`: 118 unit + 6 `credential_and_codec_policy` integration tests passed
  - `bilibeats-engine`: 3 unit + 7 `audio_pipeline_tests` (1 ignored live network test) + 11 `output_and_burst_tests` (1 ignored live PipeWire test) passed
- `http_range_source_streams_large_200_ok_without_redownload_or_unbounded_cache` (10× repeat): **Pass** (`10/10`)
- `cargo clippy --manifest-path rust/Cargo.toml --workspace --all-targets -- -D warnings`: **Pass** (0 warnings, 0 errors)
- `flutter build linux --release`: **Pass** (`build/linux/x64/release/bundle`, total bundle size **32 MB**):
  - `bilibeats` launcher: `20 KB`
  - `lib/libbilibeats_bridge.so`: `8.3 MB`
  - `data/flutter_assets/shaders/fluid_glow.frag`: `15 KB`
  - `ldd` check: resolves `libbilibeats_bridge.so` and `libflutter_linux_gtk.so` from bundle `lib/`, zero `not found` entries
  - `nm -D build/linux/x64/release/bundle/lib/libbilibeats_bridge.so | grep -E '_Unwind_|probe_panic'`: **CLEAN** (zero dynamic `_Unwind_` refs and no debug-only `probe_panic` export)
- Live PipeWire smoke re-run (`cargo test -p bilibeats-engine --test output_and_burst_tests -- --ignored --nocapture cpal_output_pipewire_smoke`): **Pass** (0.18s)

---

## 4. Measured Benchmarks (Release Linux Bundle on Fedora 45 GNOME Wayland)

| Metric | Target (Spec §8.2) | Measured Result | Notes |
| :--- | :--- | :--- | :--- |
| Cold start (Impeller init) | ≤ 3,000 ms | **147.8 ms median** (`142.3–149.5 ms`, 3 runs) | Spawn to `embedder_surface_gl_impeller.cc` ready log |
| Cold start (post-cursor map) | ≤ 3,000 ms | **159.8 ms median** (`157.2–169.6 ms`, 3 runs) | First GTK/GDK map cursor warning timestamp |
| Idle RSS (`PlaybackState::idle`, frozen shader) | ≤ 250 MB | **186.9 MiB** (`191,420 kB` ÷ 1024) | `VmRSS` / `VmHWM` identical at `t+2.0s` and `t+7.0s`; zero growth |
| Idle Private Anon (`RssAnon`) | — | **60.3 MiB** (`61,776 kB` ÷ 1024) | `RssFile`: `109.4 MiB` (`112,016 kB`), `VmSize`: `1,881.4 MiB` (`1,926,592 kB`) |
| Active playback RSS | ≤ 250 MB | **Not Tested** | Requires interactive playback session (no Wayland input-injection tool installed) |
| Steady idle CPU (`PlaybackState::idle`, frozen shader) | Near-zero | **0.80% of 1 core** (~0.06% total 14 cores) | `0.04s` CPU time over `5.001s` wall time (startup idle, shader frozen) |
| Active-playback CPU % | Low | **Not Tested** | Requires interactive live playback session |
| Paused/minimized idle CPU % & GPU % | Near-zero | **Not Tested** | Minimized/paused state not triggered interactively; `intel_gpu_top` not installed |
| Active shader FPS & GPU % | 60 FPS | **Not measured** | `intel_gpu_top` and Wayland input tools (`ydotool`/`wtype`/`xdotool`) not installed in CLI session |
| Threads / Open FDs | Stable | `64 → 62` threads / `62` FDs | Measured at `t+2.0s` and `t+7.0s` |
| Release stability / crash check | Zero crashes | Clean `SIGTERM` exit (`-15`) | `coredumpctl list --since "10 minutes ago"`: zero `bilibeats` dumps |

---

## 5. Live Network DASH Observations (From Task 3, `f8b9c74`)

Unauthenticated `cargo test -p bilibeats-engine -- --ignored --nocapture` passed (`18.82s`) against 5 public Bilibili tracks:

| BV / CID | Resolved Stream | Decoded Params | Mid-Track Seek | Near-End Seek |
| :--- | :--- | :--- | :--- | :--- |
| `BV1YYUazDEca` / `44552948583` | `High (30280)` DASH `audio/mp4` (2 backups) | `aac`, 48 kHz, 2 ch, 264,960 ms | 119,232 → 119,232 ms (`2.09s`) | 259,960 → 259,946 ms (`2.23s`) |
| `BV1t5CEzZE8S` / `44341332774` | `High (30280)` DASH `audio/mp4` (2 backups) | `aac`, 44.1 kHz, 2 ch, 93,622 ms | 42,129 → 42,120 ms (`0.80s`) | 88,622 → 88,607 ms (`0.46s`) |
| `BV117ULzdEpU` / `44584995090` | `High (30280)` DASH `audio/mp4` (2 backups) | `aac`, 44.1 kHz, 2 ch, 284,049 ms | 127,822 → 127,802 ms (`1.17s`) | 279,049 → 279,034 ms (`1.01s`) |
| `BV14nrkBPEBE` / `35422145108` | `High (30280)` DASH `audio/mp4` (2 backups) | `aac`, 48 kHz, 2 ch, 295,509 ms | 132,979 → 132,970 ms (`2.53s`) | 290,509 → 290,496 ms (`3.04s`) |
| `BV1Lf4y197Yk` / `223786365` | `High (30280)` DASH `audio/mp4` (2 backups) | `aac`, 48 kHz, 2 ch, 217,173 ms | 97,727 → 97,706 ms (`1.06s`) | 212,173 → 212,160 ms (`0.81s`) |

Local fragmented MP4 fixture verification (`tests/fixtures/flac_frag.m4s`, `tests/fixtures/aac_frag.m4s`) validated `symphonia` 0.6.1 fMP4 FLAC/AAC-LC decoding, `rubato` 5.2 resampling (`48 kHz → 44.1 kHz`), rapid 8-seek convergence, and past-EOS seek handling with overestimated duration.

---

## 6. Key Findings, Risks & Mitigations for M1+

1. **Linux FFI Panic Isolation (`libgcc_eh.a` Link Fix — Resolved in Task 1 Fix Round 1, `2bb215f`):**  
   `libflutter_linux_gtk.so` exports unversioned LLVM libunwind `_Unwind_*` symbols that preempt `libgcc_s.so.1` in glibc lookup, causing Rust panics to abort (`error 3`) or SIGSEGV under `RUST_BACKTRACE=1`. Fixed permanently in `rust/crates/bridge/build.rs` by linking `libgcc_eh.a` privately with `--whole-archive` and `--exclude-libs,libgcc_eh.a`. **Keep `build.rs` intact in all future releases and audit `nm -D libbilibeats_bridge.so` in CI.**
2. **Cargokit Local Patches (Fedora RPM Rust & Hyphenated Crate Name — Task 1):**  
   `rust_builder/cargokit/build_tool/lib/src/{artifacts_provider,builder,build_pod}.dart` were patched so system `cargo` works without `rustup` and `bilibeats-bridge` maps to `libbilibeats_bridge.{so,dylib,a}`. Preserve these patches if re-running `flutter_rust_bridge_codegen integrate`.
3. **`symphonia-format-isomp4` 0.6.1 `duration_hint_ms` & Forward-Seek Scan Latency (Task 3):**  
   Per-fragment `sidx` boxes in dashed `.m4s` files cause `IsoMp4Reader::try_new` to report only the first fragment's duration (`~512 ms`). Always pass `duration_hint_ms` from Bilibili metadata (already wired in `BiliTrackResolver`). Forward seeks sequentially scan unvisited `moof` headers (`0.46–3.04s` over 256 KiB Range blocks); consider a `sidx`-assisted jump adapter if long podcasts/mixes show noticeable seek lag.
4. **Live `30251` Hi-Res FLAC Requires Authenticated VIP Session (M1 Action):**  
   Unauthenticated Bilibili API requests resolve to `30280` AAC-LC. Add a real VIP QR-login smoke test in M1 to confirm live `30251` FLAC demux/decode/seek end-to-end.
5. **Headless Startup With Zero Output Devices (M1 Action):**  
   If no audio device exists at startup, `CpalOutput` starts in `OutputDeviceState::Unavailable` and waits for a stream error or recovery trigger. Trigger a recovery attempt on `play_bvid()` when `output_device == Unavailable` in M1.
6. **Non-Blocking Wayland Log Noise (Observed on Fedora 45):**  
   `Atk-CRITICAL: atk_socket_embed: assertion 'plug_id != NULL' failed` and `Gdk-Message: Unable to load  from the cursor theme` appear on startup without affecting rendering or exit status.
7. **Interactive Desktop Sign-Off Checklist (Pending Manual Run):**
   - Launch `build/linux/x64/release/bundle/bilibeats`, play `BV1YYUazDEca` and `BV1t5CEzZE8S`, verify pop-free pause/resume, 5+ rapid slider seeks, track switching, and `Active` ↔ `Reduced Motion` toggle.
   - Switch default PipeWire output sink / unplug headphones mid-track and confirm seamless recovery or `Recovering → Ready` badge transition.
   - Sample active shader FPS (Flutter DevTools / `--profile`) and GPU % (`intel_gpu_top` on Intel Arc Pro 130T/140T) while playing vs paused/minimized.
8. **Deferred Cross-Platform Verification:**  
   macOS build (`macos/`, `rust_builder/macos/`, `IOPlatformUUID` local credential salt path) and Ubuntu LTS acceptance remain uncompiled/untested on this Fedora 45 Linux host and are scheduled in M2/M3.
9. **M1 Follow-Up Items (Non-Blocking Hardening Deferred From M0):**
   - Call `stopPlayback()` from `BridgeSession.dispose()` so shutting down the UI explicitly cancels active engine playback before dropping the session.
   - Add timestamped SQLite DB backups before future schema migrations.
   - Redact `qrcode_key` in auth diagnostic logs / error formatting alongside existing cookie/token redaction.
   - Validate `Content-Range` start byte offset in `parse_content_range` (in addition to `total_len`) for `206 Partial Content` responses.
   - Trigger `OutputDeviceState::Unavailable` recovery automatically when `play_bvid()` is invoked while no output device is active.
