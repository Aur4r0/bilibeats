# BiliBeats M1 Core Player MVP Verification Report

**Date:** 2026-12-29  
**Repository:** `/home/mirror/Projects/bilibeats`  
**Branch:** `feat/m1-core-mvp`  
**Base Commit:** `5b20319` (`main`, post-M0 validation)  
**Scope:** End-to-end M1 Core Player MVP verification on Fedora Linux 45 (GNOME on Wayland), covering Rust backend hardening, FRB v2 bridge + Riverpod state layer, Apple Music–inspired desktop shell (`zh`/`en`, Light/Dark), Search + multi-P BV lookup, Library + QR Login + Settings, and LRC Lyrics Overlay + production entry point wiring.

---

## 1. Environment & Toolchain

| Component | Value |
| :--- | :--- |
| OS / Display | Fedora Linux 45 (Workstation Edition), GNOME on Wayland (`XDG_SESSION_TYPE=wayland`, `WAYLAND_DISPLAY=wayland-0`) |
| Rust Workspace | 3 crates strictly: `crates/core`, `crates/engine`, `crates/bridge` (edition `2024`) |
| TLS / Codec Hygiene | Zero `openssl`, `openssl-sys`, or `native-tls` entries in `rust/Cargo.lock` (uses `rustls` + `ring`); zero FFmpeg/GStreamer runtime deps |
| Flutter / Renderer | Impeller `OpenGLESSDF` backend on Wayland |
| Bridge | `flutter_rust_bridge` `2.13.0` (`libbilibeats_bridge.so`) |

---

## 2. M1 Features Delivered

| Task | Commits | Summary |
| :--- | :--- | :--- |
| **Task 1: Rust Backend Hardening & `AppService`** | `fa5e6f4`, `ec4583b` | Implemented `AppService` + `PlaybackQueue` (sequential / loop-all / loop-one / shuffle), error capping, transactional persistence, queue removal handling, and all 5 M0 hardening follow-ups (see Section 3). |
| **Task 2: FRB v2 Bridge & Riverpod State Layer** | `db29f41`, `b04237d` | Expanded FRB v2 APIs for playback, queue, search, BV lookup, QR login, auth status, liked/recent tracks, lyrics, and preferences; added `BridgeSession` lifecycle wrapper and Riverpod stream/async providers (`app_providers.dart`). |
| **Task 3: Design System, Themes, i18n & Shell** | `900bb5f`, `2ff2c33` | Added `BiliBeatsTokens` (`light`/`dark`), spacing/radius/motion tokens, `BiliBeatsTheme`, `zh`/`en` `AppLocalizations`, `ArtworkImage` (with Bilibili anti-hotlink headers & placeholder fallback), `BiliBeatsShell`, persistent frosted `PlayerBar`, slide-over `QueueDrawer`, and global toast banner. |
| **Task 4: Search & Direct BV Lookup** | `c9c6743`, `f0b767c` | Added reusable `TrackRow` widget and `SearchPage` with keyword search, pagination deduplication, multi-P BV direct lookup hero view, play-all / play-next / add-to-queue actions, and `IndexedStack` tab state preservation. |
| **Task 5: Library, QR Login & Settings** | `d9e107a`, `72c960a` | Added `LibraryPage` (Liked Songs & Recently Played), `QrLoginDialog` (safe close lifecycle & polling), `SettingsPage` (serialized preference updates for theme, locale, motion mode, Standard/High/Hi-Res quality — no Dolby, account login/logout, degraded status, and About metadata). |
| **Task 6: LRC Lyrics Overlay & App Wiring** | `a270e68`, `98828ba` | Added `LyricsOverlay` (left large artwork + title/artist + like/prev/play-pause/next; right `Ticker` + `LyricsClock`-interpolated LRC list matching `bilibeats_core::lyrics::active_lyric_index`, click-any-line to `seekMs`, translation toggle when non-empty translations exist, empty/instrumental fallback, `FluidGlowBackground` honoring `motionMode` and freezing when paused/idle/hidden/reduced, high-contrast dark atmospheric styling in both Light & Dark themes); wired `LyricsOverlay` into `BiliBeatsShell` with warm `currentLyricsProvider` listener; wired `lib/main.dart` -> `lib/app/app.dart` (`BiliBeatsApp`) with non-blocking best-effort `restoreSession()` on startup; updated `test/widget_test.dart`. |
| **Final Review Fix Wave** | *(see `git log`)* | Centralized serialized preference mutations in `AppPreferencesNotifier` (eliminating stale `volume`/`playMode` clobbering across `PlayerBar`, `SettingsPage`, and top-bar toggles, and disabling/ignoring top-bar toggles before initial prefs load); introduced structured `ToastCode` + redacted `detail`/`count` across `bilibeats-engine` → `bilibeats-bridge` with full `zh`/`en` localization; updated toast colors and added explicit foreground tokens in `BiliBeatsTokens` so all toast variants meet WCAG AA ≥ 4.5:1 (≥ 4.83:1 measured) in Light & Dark themes; replaced Task 6 commit placeholder and refreshed final verification counts. |

---

## 3. Verification of All 5 M0 Hardening Follow-Ups

| # | M0 Deferred Follow-Up | Status | Evidence |
| :--- | :--- | :--- | :--- |
| 1 | Call `stopPlayback()` in `BridgeSession.dispose()` | **Verified** | `lib/core/bridge/bridge_session.dart` calls `stopPlayback()` before cancelling tracked subscriptions and disposing the runtime; verified by `test/bridge_session_test.dart` (`dispose calls stopPlayback before cancelling streams and disposing runtime`, `dispose ignores stopPlayback errors and still cleans up`, `dispose does not call stopPlayback when never initialized`). |
| 2 | Timestamped SQLite DB backups before future schema migrations | **Verified** | `rust/crates/core/src/storage.rs` implements `LibraryStore::open_with_backup` creating `<db>.v<ver>.<ts>.bak` (plus `-wal` copy when present) before upgrading older schemas and refusing downgrades from newer schemas. |
| 3 | Redact `qrcode_key` in auth diagnostic logs & error formatting | **Verified** | `rust/crates/core/src/bili/client.rs` includes `"qrcode_key"` in `SENSITIVE_REDACT_KEYS` (tested by `redact_sensitive_masks_qrcode_key_in_url_and_json`); `rust/crates/bridge/src/api.rs` redacts `qrcode_key` in `map_bili_error` and toast/auth formatting tests. |
| 4 | Validate `Content-Range` start byte offset on `206 Partial Content` | **Verified** | `rust/crates/engine/src/http_source.rs` `parse_content_range` validates `bytes` unit, `start <= end`, and `total_len` (tested by `parse_content_range_validates_bounds_and_star`). |
| 5 | Trigger `OutputDeviceState::Unavailable` recovery automatically on playback start | **Verified** | `rust/crates/engine/src/controller.rs` `play_track_id` checks `inner.states.output_device == OutputDeviceState::Unavailable` and calls `self.core.output.trigger_recovery(...)`. |

---

## 4. Automated Test & Hygiene Verification

| Command | Result | Details |
| :--- | :--- | :--- |
| `cd rust && cargo test --workspace` | **Pass** | **171 passed, 0 failed, 2 ignored** (live network & PipeWire tests): `bilibeats-bridge` 12 unit; `bilibeats-core` 119 unit + 6 `credential_and_codec_policy`; `bilibeats-engine` 4 unit + 9 `app_service_tests` + 9 `audio_pipeline_tests` (1 ignored) + 12 `output_and_burst_tests` (1 ignored); 0 doc-tests. |
| `cd rust && cargo clippy --workspace --all-targets -- -D warnings` | **Pass** | 0 warnings, 0 errors (`Finished dev profile` in `1.71s`). |
| `grep -E '^name = "(openssl|openssl-sys|native-tls)"' rust/Cargo.lock` | **Pass** | Exit `1` — **0 matches**. |
| `ls -1 rust/crates` | **Pass** | Exactly 3 crates: `bridge`, `core`, `engine`. |
| `flutter gen-l10n && flutter analyze` | **Pass** | `No issues found!` (`2.0s`). |
| `flutter test -r expanded` | **Pass** | **93 passed, 0 failed** across all 9 test files (`app_providers_test.dart`, `bridge_session_test.dart`, `fluid_glow_background_test.dart`, `library_auth_settings_test.dart`, `lyrics_clock_test.dart`, `lyrics_overlay_test.dart`, `search_page_test.dart`, `shell_and_theme_test.dart`, `widget_test.dart`). |
| `flutter build linux --release` | **Pass** | Built `build/linux/x64/release/bundle/bilibeats` (`19s`, incremental release build; bundle remains `121M` due to pre-existing `kernel_blob.bin`). |
| `nm -D build/linux/x64/release/bundle/lib/libbilibeats_bridge.so \| grep ' U _Unwind_'` | **Pass** | Exit `1` — **0 dynamic `U _Unwind_` matches** (private `libgcc_eh.a` isolation preserved). |
| `nm -D build/linux/x64/release/bundle/lib/libbilibeats_bridge.so \| grep 'probe_panic'` | **Pass** | Exit `1` — **0 `probe_panic` matches**. |
| `ldd build/linux/x64/release/bundle/bilibeats` | **Pass** | Resolves `libbilibeats_bridge.so` and `libflutter_linux_gtk.so` from bundle `lib/`; zero `not found` entries. |

### Release Bundle Size Breakdown

| Path | Size | Notes |
| :--- | :--- | :--- |
| `build/linux/x64/release/bundle` (total on disk) | **121M** | Includes stale `78M` `kernel_blob.bin` left over from a prior debug build (actual release contents excluding it: ~43 MB). |
| `bilibeats` launcher | `20K` | ELF launcher |
| `lib/libbilibeats_bridge.so` | `20M` | `not stripped` ELF x86-64 shared object |
| `lib/libflutter_linux_gtk.so` | `17M` | Bundled Flutter engine |
| `lib/libapp.so` | `6.4M` | Compiled AOT Dart snapshot |
| `data/icudtl.dat` | `848K` | ICU data |
| `data/flutter_assets/shaders/fluid_glow.frag` | `15K` | Compiled Impeller fragment shader (`ink_sparkle.frag`: `22K`, `stretch_effect.frag`: `18K`) |
| `data/flutter_assets/kernel_blob.bin` | `78M` | Stale debug artifact in existing `build/` dir — clean before packaging release tarballs/RPMs |

---

## 5. Release Linux Wayland Smoke Launch & Runtime Metrics

Launched `build/linux/x64/release/bundle/bilibeats` directly on Fedora 45 GNOME Wayland (`WAYLAND_DISPLAY=wayland-0`, `XDG_SESSION_TYPE=wayland`), observed startup + steady idle window, and terminated cleanly with `SIGTERM`.

| Metric | Target | Measured Value | Notes |
| :--- | :--- | :--- | :--- |
| Cold start to Impeller backend init | ≤ 3,000 ms | **159.1 ms** | Spawn to `embedder_surface_gl_impeller.cc(127)` log |
| Cold start to cursor/map readiness | ≤ 3,000 ms | **175.8 ms** | Spawn to GTK/GDK cursor warning timestamp |
| Initial smoke RSS (`t+3.0s` / `t+5.0s`) | ≤ 250 MB | **195.4 MiB → 196.8 MiB** | `200,136 kB` (`VmHWM: 200,136 kB`) → `201,472 kB` (`VmHWM: 202,236 kB`); `RssAnon: 58,816 kB → 60,088 kB`; `Threads: 65`, `FDs: 65` |
| Steady idle RSS (`t+2.0s`..`t+7.0s`) | ≤ 250 MB | **197.7 MiB → 197.6 MiB** | `202,492 kB → 202,320 kB` (zero growth); `RssAnon: 61,148 kB → 60,976 kB`; `Threads: 65 → 64` |
| Steady idle CPU (`t+2.0s`..`t+7.0s`) | Near-zero | **1.00% of 1 core** | `0.05s` CPU time over `5.000s` wall time (~0.07% of 14 cores) |
| Initial warm-up CPU (`t+3.0s`..`t+5.0s` run 1) | — | `7.00%` of 1 core | One-shot startup/GL/network warm-up window during first smoke run |
| Stability & Shutdown | Zero crashes | Clean `SIGTERM` (`-15`) | Zero stdout bytes; only known benign Wayland GTK/GDK startup notices on stderr (`atk_socket_embed`, empty cursor theme); 0 stray processes; 0 `bilibeats` coredumps in `coredumpctl` |

---

## 6. Deferred Items & Next Phase (M2)

1. **Clean Release Packaging & Stripping:** Run `flutter clean` (or clean `build/linux/x64/release/bundle`) before packaging so stale `kernel_blob.bin` (`78M`) is excluded, and strip debug symbols from `libbilibeats_bridge.so` (`20M` → ~8 MB) for distributable bundles / Fedora RPM builds.
2. **Interactive Authenticated & Device Sign-Off:**
   - Complete live VIP QR-login verification of `30251` Hi-Res FLAC playback, demux, and seek.
   - Verify live PipeWire default-sink switching / headphone unplug recovery during audible playback.
   - Sample active shader FPS (Flutter `--profile` / DevTools) and GPU % (`intel_gpu_top`) while `LyricsOverlay` is animating vs paused/hidden.
3. **M2 Feature Scope:**
   - Karaoke word-level highlighting (`LyricLine.words` + `karaoke_lit_char_count` already present in `bilibeats-core`).
   - Lyric offset adjustment UI (`lyricsOffsetLabel` key already defined in ARB files; `set_lyric_offset` already present in `LibraryStore`).
   - Dynamic cover-art palette extraction to feed track-matched ambient colors into `FluidGlowBackground` (currently derived from `BiliBeatsTokens.dark` + theme `accent`).
   - Playlists, Bilibili favorites sync, SMS login UI (backend `auth::sms` module already exists in `bilibeats-core`), and keyboard/MPRIS media-key integration.
   - `sidx`-assisted seek optimization for very long mixes/podcasts if forward-seek latency matters in practice.
   - Cross-platform builds and acceptance on macOS (`macos/`) and Ubuntu LTS.
