# BiliBeats Liquid Glass Visual System Verification Report

**Date:** 2026-12-30  
**Repository:** `/home/mirror/Projects/bilibeats`  
**Branch:** `feat/liquid-glass-ui`  
**Base Commit:** `11668e9` (`main`, post-M2 parity & polish)  
**Design Spec:** [2026-12-30-liquid-glass-design.md](../specs/2026-12-30-liquid-glass-design.md)  
**Scope:** Unified macOS Tahoe / iOS 26–inspired "Floating Liquid Glass Islands" desktop UI across BiliBeats's design tokens, reusable `LiquidGlassSurface` material, `AmbientGlassCanvas`, floating desktop shell & scroll-under insets, morphing bottom dock `PlayerBar`, all 5 modal dialogs, and `LyricsOverlay` glass controls — strictly pure Flutter UI with zero changes to `rust/`, `lib/core/bridge/`, or `rust_builder/cargokit/`.

---

## 1. Environment & Toolchain

| Component | Value |
| :--- | :--- |
| OS / Display | Fedora Linux 45 (Workstation Edition), GNOME on Wayland (`XDG_SESSION_TYPE=wayland`, `WAYLAND_DISPLAY=wayland-0`) |
| Rust Workspace | Strictly 3 crates (`core`, `engine`, `bridge`), untouched in this branch |
| Bridge / Build Hygiene | Zero diff in `rust/`, `lib/core/bridge/`, or `rust_builder/cargokit/` |
| Renderer | Flutter 3.50 with Impeller `OpenGLESSDF` backend on Wayland |
| Shared Glass Backend | `BackdropGroup` + `BackdropFilter.grouped` on shell islands; standalone `BackdropFilter` (`useBackdropGroup: false`) on overlapping modals and `LyricsOverlay` controls; zero `BackdropFilter` under `motionMode == 'reduced'` |

---

## 2. Commits Delivered on `feat/liquid-glass-ui`

| Stage | Commits | Summary |
| :--- | :--- | :--- |
| **Design & Plan** | `395394b` | Added approved Liquid Glass visual system design specification and implementation plan. |
| **Task 1: Glass Tokens, Primitive & Ambient Canvas** | `9790ed1`, `4537c6b` | Added Liquid Glass tokens & `BiliBeatsLayout` constants, `LiquidGlassSurface` (`island`, `capsule`, `modal`, `darkOverlay`) with Fresnel specular border and exterior-clipped drop shadow, `AmbientGlassCanvas` (track cover-palette crossfade in `immersive`, static wash in `standard`/`reduced`), and `BiliBeatsShellInsets`. Follow-up `4537c6b` clipped drop shadows strictly outside `RRect` and deferred ambient palette extraction until prefs load. |
| **Task 2: Floating Island Shell & Scroll-Under Insets** | `f8576d4`, `1b23758` | Converted `BiliBeatsShell` to layered `BackdropGroup` + `Stack` with full-bleed `AmbientGlassCanvas`, scroll-under content stage (`top: 68`, `bottom: 100`), floating rounded sidebar (`radius: 20`), split top Search + Utility capsules (`height: 44`), floating `QueueDrawer` (`radius: 20`), full-bleed `LyricsOverlay` layer behind the always-accessible `PlayerBar` dock (`radius: 22`, morphing to centered dark glass when lyrics open). Follow-up `1b23758` smoothed `PlayerBar` theme/backdrop transitions, standalone dark consistency, and shell layout tests. |
| **Task 3: Unified Glass Modals, `LyricsOverlay` Controls & Verification** | `76ffddf` | Added `BiliBeatsTokens.modalBarrier` (`Light: 0x38000000`, `Dark: 0x59000000`); upgraded all 5 modal dialogs (`QrLoginDialog`, `AddToPlaylistDialog`, `_AccountDialog`, `_PlaylistNameDialog`, `_DeletePlaylistDialog`) to transparent `Dialog` + `LiquidGlassSurface(variant: modal, useBackdropGroup: false)` with `barrierColor: tokens.modalBarrier`; upgraded `LyricsOverlay` close button, translation toggle pill, transport deck, and `_LyricOffsetBar` to `LiquidGlassSurface(variant: darkOverlay, useBackdropGroup: false)` with `bottomSafeInset: 100.0` passed from `BiliBeatsShell` (default `0.0` standalone); stabilized `PlayerBar` root widget to always return `Theme` (eliminating mid-`AnimatedTheme` element remount); added `test/liquid_glass_modals_and_lyrics_test.dart` (17 tests) and this report. |
| **Final Review Fix Wave** | Follow-up commit on `feat/liquid-glass-ui` | Switched `PlayerBar` elapsed and total timestamp `Text` widgets from `tokens.textTertiary` to `tokens.textSecondary` (WCAG AA ≥ 4.5:1 in Light & Dark over `glassFill` and top `glassInnerGlow`), added widget contrast test in `test/floating_shell_layout_test.dart`, and ran `dart format` on the 7 modified `lib/` files. |

---

## 3. Contrast & Accessibility Verification

| Surface / Text Pair | Composited Background | Contrast | Rating |
| :--- | :--- | :--- | :--- |
| Light modal `textPrimary` (`#1D1D1F`) | `glassFillDense` (`0xE8FBFBFD`) over `#F4F5F8` + `modalBarrier` (`0x38000000`) | **15.54:1** | WCAG AAA |
| Light modal `textSecondary` (`#6E6E73`) | Same | **4.68:1** | WCAG AA |
| Light modal `errorText` (`#B91C1C`) | Same | **5.97:1** | WCAG AA |
| Dark modal `textPrimary` (`#F5F5F7`) | `glassFillDense` (`0xE01C1C24`) over `#0A0B0F` + `modalBarrier` (`0x59000000`) | **15.98:1** | WCAG AAA |
| Dark modal `textSecondary` (`#A1A1A6`) | Same | **6.76:1** | WCAG AA+ |
| Dark modal `errorText` (`#FF453A`) | Same | **5.11:1** | WCAG AA |
| `_LyricOffsetBar` non-zero `+200 ms` (`#F5F5F7`) | `pillFill` (`#0D0D10` @ `0.60`) alone over worst-case bright glow (`#915D1B`) + `0.40` scrim | **14.52:1** | WCAG AAA |
| `_LyricOffsetBar` non-zero `+200 ms` (`#F5F5F7`) | `pillFill` stacked over `darkOverlay` (`#22222C` @ `0x88`) + worst-case glow + `0.40` scrim | **15.73:1** | WCAG AAA |

> **Transparency note on extreme opposite backdrops:** If composited over an artificial pure-opposite backdrop (Light `glassFillDense` over `#000000` + `0x38000000` barrier, or Dark `glassFillDense` over `#FFFFFF` + `0x59000000` barrier), Light `textSecondary` falls to `4.01:1` and Dark `errorText` falls to `4.02:1`. Neither case occurs in BiliBeats navigation because modals render over matching-theme canvases and `LyricsOverlay` isolates shell triggers via `ExcludeFocus`. Existing `glassFillDense` values from Task 1 were left untouched to preserve full token stability.

---

## 4. Automated Test & Hygiene Verification

| Command | Result | Details |
| :--- | :--- | :--- |
| `flutter analyze` | **Pass** | `No issues found!` (`1.5s`) |
| `flutter test -r expanded` | **Pass** | **211 passed, 0 failed** (up from 161 at M2; includes 17 new tests in `test/liquid_glass_modals_and_lyrics_test.dart` covering `modalBarrier`, contrast, all 5 modals at `960×640` Light/Dark × `zh`/`en` × `immersive`/`standard`/`reduced`, SMS secret redaction, `LyricsOverlay` `darkOverlay` controls, zero idle ticks, `bottomSafeInset: 100.0` dock clearance at `960×640` & `1280×800`, and `PlayerBar` root `Theme` stability) |
| `cd rust && cargo test --workspace --quiet` | **Pass** | **187 passed, 0 failed, 2 ignored** (live network & PipeWire tests; zero Rust edits) |
| `git diff rust/ lib/core/bridge/ rust_builder/cargokit/` | **Pass** | Empty (0 changes) |
| Hardcoded hex check on modified feature files | **Pass** | 0 new hardcoded `0x` hex colors added in feature files |
| `flutter build linux --release` | **Pass** | Built clean `build/linux/x64/release/bundle/bilibeats` (`18s`) |
| `nm -D .../libbilibeats_bridge.so \| grep ' U _Unwind_'` | **Pass** | **0 matches** |
| `nm -D .../libbilibeats_bridge.so \| grep 'probe_panic'` | **Pass** | **0 matches** |
| `find build/linux/x64/release/bundle -name '*kernel_blob*'` | **Pass** | **0 matches** |
| `ldd build/linux/x64/release/bundle/bilibeats` | **Pass** | Resolves `libbilibeats_bridge.so` and `libflutter_linux_gtk.so` from bundle `lib/`; zero `not found` |

### Release Bundle Size Breakdown

| Path | Size |
| :--- | :--- |
| `build/linux/x64/release/bundle` (total) | **48M** |
| `bilibeats` launcher | `20K` |
| `lib/libbilibeats_bridge.so` | `23M` |
| `lib/libflutter_linux_gtk.so` | `17M` |
| `lib/libapp.so` | `6.9M` |
| `data/flutter_assets/shaders/fluid_glow.frag` | `16K` |

---

## 5. Wayland Release Smoke Launch & Live MPRIS Verification

Launched `build/linux/x64/release/bundle/bilibeats` with `stdin=DEVNULL` on Fedora 45 GNOME Wayland (`WAYLAND_DISPLAY=wayland-0`, `XDG_SESSION_TYPE=wayland`, live Session D-Bus) for 13 s, then terminated cleanly with `SIGTERM`.

| Metric | M2 Baseline (`11668e9`) | Liquid Glass (`feat/liquid-glass-ui`) | Target | Status |
| :--- | :--- | :--- | :--- | :--- |
| Cold start to MPRIS D-Bus registration | `266.7 ms` | **283.4 ms** | — | Pass |
| Initial RSS (`t+1s`) | `209,720 kB` (`204.8 MiB`) | **207,788 kB (`202.9 MiB`)** | — | Pass |
| Steady post-Discover RSS (`t+5s..t+13s`) | `252,060 kB` (`246.2 MiB`) | **237,368 kB (`231.8 MiB`)** | ≤ 250 MiB | Pass (**-14.4 MiB**) |
| Peak RSS (`VmHWM`) | `256,896 kB` (`250.9 MiB`) | **248,140 kB (`242.3 MiB`)** | — | Pass |
| `RssAnon` / `Threads` / `FDs` (steady) | `105,596 kB` / `62` / `70` | **`90,588 kB` / `62` / `70`** | Flat | Pass |
| 5 s steady idle CPU (`t+8s..t+13s`) | `0.40%` (`0.020s / 5.000s`) | **0.20% (`0.010s / 5.000s`)** | ≤ 1% | Pass (**-50%**) |
| MPRIS registration & cleanup | Registered; `[]` on `SIGTERM` | **Registered (all 11 props `rc=0`); `[]` on `SIGTERM`** | Clean | Pass |
| Exit code / stdout / stray procs / coredumps | `-15` / `0 B` / `0` / `0` | **`-15` / `0 B` / `0` / `0`** | Clean | Pass |

Only the 3 expected benign GTK/GDK/Impeller stderr notices appeared (`atk_socket_embed`, `OpenGLESSDF`, empty cursor theme). Steady RSS stayed completely flat at `237,368 kB` (`231.8 MiB`; `237.4 MB` decimal) from `t+5s` through `t+13s`.

### Live MPRIS D-Bus Property Check

`org.mpris.MediaPlayer2.BiliBeats` answered all 11 queried properties with `rc=0`:
- `Identity`: `"BiliBeats"`, `DesktopEntry`: `"io.github.sh1j13.BiliBeats"`, `CanQuit`: `false`, `CanRaise`: `false`, `HasTrackList`: `false`
- `PlaybackStatus`: `"Stopped"`, `LoopStatus`: `"None"`, `Shuffle`: `false`, `Volume`: `1.0`, `Position`: `0`, `CanControl`: `true`

---

## 6. Interactive QA Items Remaining (Non-Blocking)

1. Visual screenshot review across Light/Dark themes and `immersive`/`standard`/`reduced` motion modes during live playback with colorful album covers scrolling behind top capsules and bottom `PlayerBar`.
2. Active-playback GPU frame-time profiling (`flutter --profile`) with `LyricsOverlay` YRC sweep and `BackdropFilter` active simultaneously.
3. Existing M2 interactive QA items (VIP `30251` Hi-Res FLAC login/seek, live PipeWire sink switch, GNOME quick-settings MPRIS control test, release `.so` stripping for RPM/Flatpak).
