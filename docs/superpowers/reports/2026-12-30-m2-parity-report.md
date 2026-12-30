# BiliBeats M2 Full Feature Parity & Polish Verification Report

**Date:** 2026-12-30  
**Repository:** `/home/mirror/Projects/bilibeats`  
**Branch:** `feat/m2-parity-polish`  
**Base Commit:** `b8c04cf` (`main`, post-M1 MVP verification)  
**Scope:** End-to-end M2 verification on Fedora Linux 45 (GNOME on Wayland), covering Discover & Roaming, UP Collections & Local Library Search, 5-tab Library & Playlist management, YRC karaoke lyrics sweep with ±200 ms offset & dynamic cover-art palette glow, Personal Center listening statistics & SMS login UI, Linux MPRIS 2.2 (`zbus`) over Session D-Bus, desktop keyboard shortcuts, startup queue snapshot restoration, clean release packaging, and full automated/runtime acceptance.

---

## 1. Environment & Toolchain

| Component | Value |
| :--- | :--- |
| OS / Display | Fedora Linux 45 (Workstation Edition), GNOME on Wayland (`XDG_SESSION_TYPE=wayland`, `WAYLAND_DISPLAY=wayland-0`) |
| Rust Workspace | Strictly 3 crates: `crates/core`, `crates/engine`, `crates/bridge` (edition `2024`) |
| TLS / D-Bus / Codec Hygiene | Zero `openssl`, `openssl-sys`, or `native-tls` entries in `rust/Cargo.lock` (uses `rustls` + `ring`, pure-Rust `zbus` 5.19.1 with `tokio`); zero FFmpeg/GStreamer runtime deps |
| Build Script Hygiene | `git diff rust/crates/bridge/build.rs rust_builder/cargokit` empty (untouched) |
| Flutter / Renderer | Impeller `OpenGLESSDF` backend on Wayland |
| Bridge | `flutter_rust_bridge` `2.13.0` (`libbilibeats_bridge.so`, zero dynamic `U _Unwind_`, zero `probe_panic`) |

---

## 2. M2 Features Delivered

| Task | Commits | Summary |
| :--- | :--- | :--- |
| **Task 1: AppService M2 APIs, FRB Bridge & Providers** | `769f266`, `8ed4e42` | Added `errorText` contrast token, M2 `AppService` APIs (Discover/roaming, UP collections, favorites, full playlist CRUD, lyric offset, listening stats, SMS auth, queue snapshot restore), FRB v2 bridge bindings, Riverpod providers, and generation-counter guards in `RegionRcmdNotifier`. |
| **Task 2: Discover Page, UP Collections & Local Library Search** | `7e84975`, `9476fe9` | Added `DiscoverPage` (toplist, region recommendations, infinite roaming pill), UP Collections search tab, Local Library playlist search tab, contrast improvements, and local error banner handling. |
| **Task 3: 5-Tab Library Workspace & Playlist Actions** | `a5d9941`, `96c1fd2` | Added 5-tab `LibraryPage` (Liked, Recent, Saved Collections, Playlists, Bilibili Favorites with `isSeason` keying), `AddToPlaylistDialog`, `TrackRow` playlist actions, and scroll-safe states at `960x640`. |
| **Task 4: YRC Karaoke, ±200 ms Offset & Cover Palette Glow** | `f158227`, `58d300d` | Added YRC word-level karaoke sweep, ±200 ms lyric timing offset controls with WCAG AAA pill contrast, dynamic cover-art palette extraction driving `FluidGlowBackground`, and `ExcludeFocus` isolation behind `LyricsOverlay`. |
| **Task 5: Personal Center Stats & SMS Login UI** | `e5d4a3d`, `56a7935` | Added `ProfilePage` listening stats dashboard (weekly daily bars, time-of-day distribution, top tracks, localized annual tag pills in `zh`/`en`) and SMS login tab in `QrLoginDialog`. |
| **Task 6: Linux MPRIS 2.2, Keyboard Shortcuts & M2 Verification** | `feat/m2-parity-polish` (HEAD) | Added `#[cfg(target_os = "linux")]` MPRIS 2.2 service (`org.mpris.MediaPlayer2` & `org.mpris.MediaPlayer2.Player` via `zbus` 5.19.1, owning `org.mpris.MediaPlayer2.BiliBeats` with `.instance<pid>` fallback, `Weak<ServiceCore>` shutdown without cycles, non-fatal fallback if Session D-Bus is absent), global desktop keyboard shortcuts in `BiliBeatsShell` (`Space`, `Ctrl/Cmd+F`, `Ctrl/Cmd+ArrowRight`, `Ctrl/Cmd+ArrowLeft`, `L`, `Q`, `Esc`) guarded against hijacking `EditableText` and interactive controls, `FocusScope` retention across `ExcludeFocus`, search unfocus on sidebar navigation, integration test coverage for startup queue restore & 5-tab navigation (`test/shortcuts_and_m2_integration_test.dart`), and this verification report. |

---

## 3. Linux MPRIS 2.2 & Desktop Keyboard Shortcuts

### MPRIS 2.2 Surface (`rust/crates/engine/src/mpris.rs`)

- **Bus Name & Path:** `org.mpris.MediaPlayer2.BiliBeats` (fallback: `org.mpris.MediaPlayer2.BiliBeats.instance<pid>`) at `/org/mpris/MediaPlayer2`.
- **`org.mpris.MediaPlayer2`:** `Identity = "BiliBeats"`, `DesktopEntry = "io.github.sh1j13.BiliBeats"`, `CanQuit = false`, `CanRaise = false`, `HasTrackList = false`, empty `SupportedUriSchemes` / `SupportedMimeTypes`.
- **`org.mpris.MediaPlayer2.Player`:**
  - Properties: `PlaybackStatus` (`"Playing"` / `"Paused"` / `"Stopped"`), `LoopStatus` (`"None"` / `"Track"` / `"Playlist"`), `Shuffle`, `Volume` (read/write, clamped `0.0..=1.0`, rejects non-finite), `Position` (microseconds, interpolated from `PlaybackClockAnchor` using local monotonic elapsed time), `Metadata` (`mpris:trackid` sanitized D-Bus `ObjectPath`, `xesam:title`, `xesam:artist`, normalized `mpris:artUrl`, `mpris:length` in microseconds), `Rate = 1.0`, `MinimumRate = 1.0`, `MaximumRate = 1.0`, `CanGoNext`, `CanGoPrevious`, `CanPlay`, `CanPause`, `CanSeek`, `CanControl`.
  - Methods: `Play` (resumes when `Paused`, starts active/first queue item when `Idle`/`Failed`, no-op when already playing/buffering), `Pause` (pauses only when `Playing`, never blindly toggles), `PlayPause`, `Stop`, `Next`, `Previous`, `Seek(offset_us)`, `SetPosition(track_id, position_us)` (verifies `mpris:trackid` match and ignores negative offsets per spec), `OpenUri` (no-op).
  - Signals: `PropertiesChanged` on state/queue/metadata/volume updates (synced via `watch::Sender<f32>` from `AppService::set_volume` & `update_preferences`), and `Seeked(position_us)`.
- **Lifecycle:** Spawned only in `AppService::new_with_paths` (`AppService::new_for_test` remains strictly D-Bus-free). Holds only `Weak<ServiceCore>` + `CancellationToken`, releasing the D-Bus name immediately when `AppService` drops.

### Desktop Keyboard Shortcuts (`lib/app/shell_page.dart`)

| Shortcut | Action | Guard |
| :--- | :--- | :--- |
| `Space` | `togglePause()` | Ignored inside `EditableText` and interactive buttons/sliders/switches/menus |
| `Ctrl+F` / `Cmd+F` | Close `LyricsOverlay` if open, switch to Search tab, focus & select top-bar search `TextField` | Works globally (defers focus 1 frame when lifting `ExcludeFocus`) |
| `Ctrl+ArrowRight` / `Cmd+ArrowRight` | `nextTrack()` | Ignored inside `EditableText` |
| `Ctrl+ArrowLeft` / `Cmd+ArrowLeft` | `prevTrack()` | Ignored inside `EditableText` |
| `L` | Toggle `LyricsOverlay` | Ignored inside `EditableText` and when `Ctrl`/`Meta`/`Alt` held |
| `Q` | Toggle `QueueDrawer` | Ignored inside `EditableText` and when `Ctrl`/`Meta`/`Alt` held |
| `Esc` | Close `LyricsOverlay` (priority), else close `QueueDrawer` | Works even when previous focus was inside `ExcludeFocus` (`FocusScope`) |

---

## 4. Automated Test & Hygiene Verification

| Command | Result | Details |
| :--- | :--- | :--- |
| `cd rust && cargo test --workspace` | **Pass** | **184 passed, 0 failed, 2 ignored** (live network & PipeWire tests): `bilibeats-bridge` 13 unit; `bilibeats-core` 120 unit + 6 `credential_and_codec_policy`; `bilibeats-engine` 13 unit (incl. 9 new `mpris::tests`) + 11 `app_service_tests` + 9 `audio_pipeline_tests` (1 ignored) + 12 `output_and_burst_tests` (1 ignored); 0 doc-tests. |
| `cd rust && cargo clippy --workspace --all-targets -- -D warnings` | **Pass** | 0 warnings, 0 errors (`2.50s`). |
| `grep -E '^name = "(openssl|openssl-sys|native-tls)"' rust/Cargo.lock` | **Pass** | Exit `1` — **0 matches**. Adding `zbus` added only 1 line (`"zbus"` edge under `bilibeats-engine`, reusing `zbus 5.19.1` already locked for `oo7`). |
| `ls -1 rust/crates` | **Pass** | Strictly 3 crates: `bridge`, `core`, `engine`. |
| `git diff rust/crates/bridge/build.rs rust_builder/cargokit` | **Pass** | Empty (0 changes). |
| `flutter clean && flutter pub get && flutter gen-l10n && flutter analyze` | **Pass** | `No issues found!` (`1.7s`). |
| `flutter test -r expanded` | **Pass** | **157 passed, 0 failed** across all 14 test files (all 152 existing tests + 5 new tests in `test/shortcuts_and_m2_integration_test.dart`). |
| `flutter build linux --release` | **Pass** | Built clean `build/linux/x64/release/bundle/bilibeats` with **no stale `kernel_blob.bin`**. |
| `nm -D build/linux/x64/release/bundle/lib/libbilibeats_bridge.so \| grep ' U _Unwind_'` | **Pass** | **0 dynamic `U _Unwind_` matches**. |
| `nm -D build/linux/x64/release/bundle/lib/libbilibeats_bridge.so \| grep 'probe_panic'` | **Pass** | **0 `probe_panic` matches**. |
| `ldd build/linux/x64/release/bundle/bilibeats` | **Pass** | Resolves `libbilibeats_bridge.so` and `libflutter_linux_gtk.so` from bundle `lib/`; zero `not found` entries. |

### Clean Release Bundle Size Breakdown

| Path | Size | Notes |
| :--- | :--- | :--- |
| `build/linux/x64/release/bundle` (total) | **47M** | Down from `121M` in M1 after `flutter clean` removed stale `78M` `kernel_blob.bin`. |
| `bilibeats` launcher | `20K` | ELF launcher |
| `lib/libbilibeats_bridge.so` | `23M` | Unstripped ELF x86-64 shared object (includes pure-Rust `zbus` MPRIS) |
| `lib/libflutter_linux_gtk.so` | `17M` | Bundled Flutter engine |
| `lib/libapp.so` | `6.8M` | Compiled AOT Dart snapshot |
| `data/flutter_assets/shaders/fluid_glow.frag` | `15K` | Compiled Impeller fragment shader |

---

## 5. Wayland Release Smoke Launch & Live MPRIS D-Bus Verification

Launched `build/linux/x64/release/bundle/bilibeats` on Fedora 45 GNOME Wayland (`WAYLAND_DISPLAY=wayland-0`, `XDG_SESSION_TYPE=wayland`, active Session D-Bus).

### Live Session D-Bus Introspection (`busctl --user`)

```text
org.mpris.MediaPlayer2.BiliBeats  <pid> bilibeats  mirror  :1.570  user@1000.service
```

| Interface.Property | Live Value |
| :--- | :--- |
| `org.mpris.MediaPlayer2.Identity` | `s "BiliBeats"` (`rc=0`) |
| `org.mpris.MediaPlayer2.DesktopEntry` | `s "io.github.sh1j13.BiliBeats"` (`rc=0`) |
| `org.mpris.MediaPlayer2.CanQuit` / `CanRaise` / `HasTrackList` | `false` / `false` / `false` (`rc=0`) |
| `org.mpris.MediaPlayer2.Player.PlaybackStatus` | `s "Stopped"` (`rc=0`) |
| `org.mpris.MediaPlayer2.Player.LoopStatus` | `s "None"` (`rc=0`) |
| `org.mpris.MediaPlayer2.Player.Shuffle` | `b false` (`rc=0`) |
| `org.mpris.MediaPlayer2.Player.Volume` | `d 1` (`rc=0`) |
| `org.mpris.MediaPlayer2.Player.Position` | `x 0` (`rc=0`) |
| `org.mpris.MediaPlayer2.Player.Metadata` | `a{sv} 1 "mpris:trackid" o "/org/mpris/MediaPlayer2/TrackList/NoTrack"` (`rc=0`) |
| `org.mpris.MediaPlayer2.Player.CanControl` | `b true` (`rc=0`) |

Both `org.mpris.MediaPlayer2` and `org.mpris.MediaPlayer2.Player` (all properties, `Next`/`Previous`/`Pause`/`Play`/`PlayPause`/`Stop`/`Seek`/`SetPosition`/`OpenUri` methods, and `Seeked` signal) introspected cleanly. After `SIGTERM`, `org.mpris.MediaPlayer2.BiliBeats` disappeared cleanly from Session D-Bus (`[]`).

### Runtime Performance Metrics

| Metric | Run 1 (Bus Introspection) | Run 2 (`stdin=DEVNULL`, 13 s) | Notes |
| :--- | :--- | :--- | :--- |
| Cold start to MPRIS D-Bus registration | **300.8 ms** | **209.3 ms** | Includes GTK + Impeller + Rust `AppService` + `zbus` Session D-Bus registration |
| Initial RSS (`t+1s`) | — | **210,104 kB (~205.2 MiB)** | `RssAnon: 65,620 kB`, `Threads: 65`, `FDs: 68` (comparable to M1's ~196 MiB) |
| Post-Discover live fetch RSS (`t+4s`..`t+13s`) | `274,000 kB` at `t+2s` | **297,768 kB (~290.8 MiB)** | `VmHWM: 316,896 kB`, `RssAnon: 151,280 kB`, `Threads: 65`, `FDs: 71` (flat zero growth across 9 s) |
| Steady idle CPU (5 s window) | — | **0.80% of 1 core** | `0.040s / 5.000s` (~0.06% of 14 cores) |
| Stdout / Stderr | 0 bytes stdout | 0 bytes stdout | Only 3 benign GTK/GDK/Impeller notices (`atk_socket_embed`, `OpenGLESSDF`, empty cursor theme) |
| Exit & Hygiene | `MPRIS_AFTER_EXIT: []` | `FINAL_RC: -15` (`SIGTERM`), `MPRIS_AFTER_EXIT: []` | 0 stray processes, 0 `bilibeats` coredumps in `coredumpctl` |

> **Note on RSS observation:** Initial startup RSS (`~205 MiB`) stays below 250 MB. After the default Discover tab loads live Bilibili toplist, region recommendations, and cover images, steady RSS settles flat at `~291 MiB` (likely dominated by Flutter's default 100 MB decoded `ImageCache`). Run 1 also exited with code `0` between `t+2s` and `t+7s` before the script sent `SIGTERM` (likely window close or inherited stdin), whereas Run 2 stayed alive and completely flat through `t+13s` and exited cleanly on `SIGTERM` (`-15`).

---

## 6. Deferred Items for Packaging / M3

1. **Image Cache & RSS Tuning:** Set explicit `cacheWidth`/`cacheHeight` on Discover/Library cover thumbnails (and consider capping `PaintingBinding.instance.imageCache.maximumSizeBytes`) to keep post-Discover steady RSS under 250 MB.
2. **Release Symbol Stripping & Packaging:** Strip debug symbols from `libbilibeats_bridge.so` (`23M` → ~8–9 MB) during Fedora RPM / Flatpak (`io.github.sh1j13.BiliBeats`) packaging.
3. **Interactive Authenticated & Hardware QA:**
   - Complete live VIP QR/SMS login verification of `30251` Hi-Res FLAC playback, demux, and seek.
   - Verify live PipeWire sink switching / headphone unplug recovery during audible playback.
   - Exercise GNOME Shell quick-settings media applet controls against `org.mpris.MediaPlayer2.BiliBeats` during live playback (`Play`, `Pause`, `Next`, `Previous`, seekbar drag, cover art thumbnail).
   - Sample active shader FPS (`flutter --profile`) and GPU % while `LyricsOverlay` animates with dynamic cover palette glow.
4. **Cross-Platform Expansion:** Validate builds and shortcuts/native media controls on macOS (`macos/`) and Ubuntu LTS.
