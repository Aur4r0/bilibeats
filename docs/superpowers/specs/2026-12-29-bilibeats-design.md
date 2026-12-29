# BiliBeats Design & Architecture Specification

**Version:** v1.2 (Merged & Refined)  
**Date:** 2026-12-29  
**Status:** Ready for User Approval  
**Target Repository:** `/home/mirror/Projects/bilibeats` (standalone open-source repository)  
**Reference Codebase:** `/home/mirror/Projects/bilimusic` (BiliTune v1.0.2)  
**Target Platforms:** Linux (multi-distro, Tier 1: Fedora GNOME Wayland & Ubuntu LTS) and macOS (Apple Silicon primary, Intel conditional); **no Windows**.

---

## 1. Intent, Principles & Scope

### 1.1 Intent & Why
BiliTune was built as a personal Linux terminal music player for Bilibili. **BiliBeats** evolves that proven Rust core into a **mass-market, open-source desktop GUI music player** for Linux and macOS.

The product delivers an **Apple Music–inspired modern desktop experience**—clean typography, smooth spring animations, and a GPU-accelerated fluid dynamic-glow karaoke lyrics view—while remaining fast, low-overhead, and installable out of the box via GitHub Releases, **Flathub (Flatpak)**, **Fedora COPR / DNF**, and **macOS DMG**.

### 1.2 Engineering & Product Principles
- **Playback first:** Continuous, recoverable playback beats visual flair.
- **Progressive enhancement:** System tray, GPU shaders, and dynamic visual effects must never block core playback.
- **Graceful degradation:** Unsupported codecs, missing tray hosts, or shader failures degrade safely with clear user feedback.
- **No silent data loss:** Schema migrations, cache clearing, and logout never silently destroy user favorites or local playlists.
- **Platform-aware, not platform-fragmented:** Consistent UX across Linux and macOS while respecting each OS's native audio, media controls, and packaging conventions.

### 1.3 Goals (v1.0)
- **Modern Apple Music–inspired UI**: Sidebar + top bar + content workspace + persistent frosted bottom `PlayerBar` + right `QueueDrawer` + expandable full-screen lyrics view; **Light / Dark / Follow System** themes backed by centralized Design Tokens.
- **Three-Tier Karaoke Lyrics Experience**:
  1. *Immersive Mode*: Album-art dominant-color GPU GLSL mesh-gradient fluid background + 60fps word-by-word (YRC/LRC) highlighting + spring line scrolling.
  2. *Standard Mode*: Clean, low-overhead LRC/YRC lyrics.
  3. *Low-Power / Reduced Motion Mode*: Static gradient background with shaders disabled (also automatic fallback if shader compilation fails).
  - Supports click-line-to-seek, bilingual translation toggle, and ±200ms timing offset.
- **Full Core Parity with BiliTune v1.0.2** (delivered incrementally across M1–M2):
  - Discover / Hot Charts / Music Region / Infinite Roaming.
  - Search (video music, UP collections & multi-P expansion, direct BV lookup, local library search).
  - Library (Liked songs, local playlists with create/rename/move, collected series, Bilibili favorite folders, recent plays).
  - Personal Center (listening duration, 7-day activity, time-of-day distribution, annual tags, Weekly Top 10 & All-Time Top 100).
  - Queue management, play modes (order / list loop / single loop / shuffle), audio quality tiers (**Standard / High / Hi-Res FLAC**), fault-tolerant recovery.
  - Bilibili Auth (QR login prioritized in M1; SMS login in M2).
- **Bilingual i18n**: Simplified Chinese (`zh_CN`) and English (`en`), defaulting to OS locale with instant runtime switching.
- **Native OS Integration**:
  - Linux: PipeWire/PulseAudio output, MPRIS 2.2 over Session D-Bus (`zbus`, independent of tray availability), optional system tray (`StatusNotifierItem`), XDG directories, `oo7` Secret Service keyring.
  - macOS: CoreAudio output, `MPNowPlayingInfoCenter` / `MPRemoteCommandCenter` (via `souvlaki` or native bindings), Dock/menu bar integration.

### 1.4 Non-Goals (Deferred to v1.1+)
- Windows support (explicitly out of scope).
- Mac App Store distribution (macOS builds are distributed strictly via GitHub Releases for direct sideloading).
- Video playback mode.
- Floating desktop lyrics overlay window (v1.1).
- Offline audio download / permanent local track caching (v1.1).
- Plugin marketplace, third-party music sources, or cloud account sync.
- Advanced audio DSP / equalizer chains.

### 1.5 Anti-Goals (Failure Conditions)
- WebView lag, DMABUF freezes, or >100% CPU idle/playback loops on Linux Wayland/X11.
- Electron-level baseline RAM bloat (>400 MB idle).
- Requiring users to hunt for non-free codec packs just to play Bilibili DASH audio.
- Leaking Bilibili cookies/tokens in plain logs or silently storing plaintext credentials.

---

## 2. Approaches Considered

| Approach | Summary | Trade-offs | Decision |
| :--- | :--- | :--- | :--- |
| **1. Flutter + Rust Core (`flutter_rust_bridge` v2)** | Flutter GPU-rendered UI (Skia/Impeller + GLSL Shaders) paired with reused Rust core & pure-Rust audio engine. | **Pros:** Pixel-consistent 60fps fluid shaders & spring animations across Linux distros & macOS; low CPU/RAM; avoids Linux `WebKitGTK` freezes; Hot Reload speeds up UI iteration; mature Flathub & macOS DMG tooling.<br>**Cons:** Dart ↔ Rust bridge boundary; Fedora COPR requires binary-repack RPM model from CI build artifacts. | **Selected** |
| **2. Tauri 2 (Rust + Web Frontend)** | Rust backend + Vue/React frontend on system `WebKitGTK` (Linux) / `WKWebView` (macOS). | **Pros:** Zero FFI bridge; tiny binary; standard source-build COPR RPM.<br>**Cons:** Linux `WebKitGTK` suffers from Wayland DMABUF freezes, inconsistent `backdrop-filter`/WebGL performance, and high CPU during continuous animations across distros. | Rejected |
| **3. Pure Rust GUI (Iced / `wgpu`)** | 100% Rust UI on `wgpu` (Vulkan/Metal) with WGSL shaders. | **Pros:** Lowest RAM (~50–80 MB); single binary; cleanest offline `cargo vendor` RPM.<br>**Cons:** Immature animation/rich-typography ecosystem and Linux CJK IME friction substantially slow achieving Apple Music–level polish. | Rejected |

---

## 3. Staged Milestones & Delivery Strategy

Rather than building everything at once, delivery proceeds through gated milestones where each stage produces a runnable, testable artifact:

- **M0 — Technical Validation Spike (Gate before full UI build):**
  Validate the 4 highest-risk technical assumptions with runnable prototypes on Fedora GNOME Wayland:
  1. Flutter ↔ `flutter_rust_bridge` v2 commands, reactive event streams, clean subscription teardown, and panic isolation.
  2. Real Bilibili DASH audio playback (`symphonia` handling fragmented MP4 `.m4s` init + media segments for AAC-LC and FLAC) over HTTP Range streaming with pause, resume, seek, and reconnect recovery.
  3. `cpal` audio output on Linux PipeWire / PulseAudio, including default-device change & disconnect recovery.
  4. GLSL fluid-glow shader prototype confirming smooth 60fps rendering when visible and near-zero GPU/CPU when paused or hidden.
  *Gate:* Write a concise M0 validation report (`Pass / Conditional / Fail` per item). Do not start full UI build until the audio pipeline and FRB lifecycle pass (or an alternate decoder/adapter is chosen if `symphonia` hits a DASH blocker).

- **M1 — Core Player MVP:**
  App shell, navigation, Design Tokens, Light/Dark theme, QR login, search + BV direct lookup, play/pause/prev/next/seek/volume, queue & play modes, basic LRC lyrics, SQLite storage (likes, recent plays, versioned schema + pre-migration backup), log redaction, verified on Fedora GNOME Wayland.

- **M2 — Full Feature Parity & Polish:**
  Discover / Hot Charts / Music Region / Infinite Roaming, UP collections & multi-P, Bilibili favorite folders, local playlist management (create/rename/move), YRC word-by-word karaoke lyrics (local timestamp interpolation, translation toggle, ±200ms offset, immersive fluid-glow shader + low-power mode), Personal Center listening stats (Top 10 / Top 100), instant `zh_CN` / `en` switching, Linux MPRIS 2.2 + optional tray, and macOS CoreAudio + Now Playing verification.

- **M3 — Cross-Platform Packaging & Release Candidate:**
  Independent Flathub offline Flatpak manifest + local build/lint verification, Fedora RPM / COPR binary-repack pipeline (CI-verified checksums), Ubuntu LTS regression testing, macOS `.dmg` (Apple Silicon primary; Intel conditional), install/upgrade/uninstall/data-retention testing, privacy & legal notices.

- **M4 — v1.0.0 Hardening & Release:**
  8-hour soak playback test, network-drop/rate-limit/device-switch stress tests, database migration & rollback verification, measured performance benchmarks (cold start, RAM, CPU, FPS), and public GitHub / Flathub / COPR release.

---

## 4. Architecture & Module Design

### 4.1 Layered Architecture

```text
┌──────────────────────────────────────────────────────────┐
│                       Flutter UI                         │
│   Pages / Widgets / Design Tokens / i18n / GLSL Shader   │
└────────────────────────────┬─────────────────────────────┘
                             │ FRB v2 Commands / Event Streams
┌────────────────────────────▼─────────────────────────────┐
│                   bilibeats-bridge                       │
│   Typed Facade / Session Lifecycle / Error Code Mapping  │
└────────────────────┬───────────────────────┬─────────────┘
                     │                       │
┌────────────────────▼────────┐   ┌──────────▼─────────────┐
│       bilibeats-core        │   │    bilibeats-engine    │
│ Domain Models / Bili API    │   │ PlayerController FSM   │
│ Auth / Lyrics / SQLite DB   │   │ Pure-Rust Audio Engine │
│ Cover Cache / Credentials   │   │ OS Media Controls      │
└─────────────────────────────┘   └────────────────────────┘
```

### 4.2 Repository Layout (`/home/mirror/Projects/bilibeats`)

Keep the Rust workspace lean at **3 crates** (`core`, `engine`, `bridge`) with internal `mod` boundaries (`domain`, `storage`, `platform`) to avoid unnecessary crate proliferation while preserving strict dependency boundaries:

```text
bilibeats/
├── pubspec.yaml
├── shaders/
│   └── fluid_glow.frag           # GPU Fragment Shader for album-art mesh gradient
├── lib/
│   ├── app/                      # app.dart, router.dart, bootstrap.dart
│   ├── core/
│   │   ├── bridge/               # Generated FRB bindings & Riverpod stream providers
│   │   ├── design_system/        # Centralized Color, Type, Spacing, Radius, Motion tokens
│   │   ├── theme/                # Light / Dark ThemeData derived from tokens
│   │   ├── l10n/                 # app_zh.arb, app_en.arb & generated localizations
│   │   └── window/               # Window chrome, tray manager, close-to-tray policy
│   ├── shared/
│   │   ├── widgets/              # PlayerBar, TrackRow, AlbumCard, QueueDrawer, Artwork
│   │   └── shaders/              # FluidGlowController & dominant palette extraction
│   └── features/
│       ├── discover/             # Home, Hot Charts, Music Region, Infinite Roaming
│       ├── search/               # Video music, UP collections/multi-P, BV direct, local
│       ├── library/              # Liked, local playlists, series, Bilibili fav folders
│       ├── lyrics/               # Standard / Immersive / Low-Power karaoke lyrics
│       ├── profile/              # Listening stats, 7-day chart, Top 10 / Top 100
│       └── settings/             # Theme, language, quality, motion, auth, cache, logs
├── rust/
│   ├── Cargo.toml
│   └── crates/
│       ├── core/                 # Reused from bilitune-core + cross-platform CredentialStore
│       ├── engine/               # PlayerController + pure-Rust audio + Linux/macOS media
│       └── bridge/               # flutter_rust_bridge v2 API & StreamSinks
├── packaging/
│   ├── flatpak/                  # io.github.sh1j13.BiliBeats.yml + metainfo + desktop + SVG
│   ├── rpm/                      # bilibeats.spec (binary-repack from CI artifact)
│   └── macos/                    # Info.plist, entitlements, DMG build script
├── scripts/                      # Dev, build, and release helper scripts
└── .github/workflows/            # ci, build-linux, build-macos, package-flatpak/rpm, release
```

---

## 5. Audio Engine & Threading Design (`bilibeats-engine`)

### 5.1 Real-Time Thread Isolation
```text
Network Task (HTTP Range + Retry/Backoff)
    │
    ▼
Compressed Ring Buffer (bounded)
    │
    ▼
Demux & Decoder Worker (DASH Fragment Adapter -> symphonia -> Resampler)
    │
    ▼
Lock-Free PCM Ring Buffer (bounded)
    │
    ▼
Real-Time cpal Audio Output Callback (NO network, NO disk I/O, NO blocking locks, NO unbounded alloc)
```

### 5.2 DASH / M4S & Codec Policy
- **Do not assume `.m4s` is a standalone MP4 file.** M0 must explicitly validate `symphonia` handling of Bilibili DASH fragmented MP4 (initialization segment + `moof`/`mdat` media segments), timestamp continuity across segments, HTTP Range seeking, and clean decoder reset on seek/reconnect.
- **Codec scope (v1.0):** `AAC-LC`, `FLAC`, and `MP3` via `symphonia` (pure Rust, zero external codec packs).
  - Settings exposes **Standard / High / Hi-Res (FLAC)** tiers (omitting Dolby E-AC-3/AC-4 which `symphonia` cannot decode).
  - Rare legacy non-DASH FLV (`durl`) tracks emit a clear localized "unsupported legacy format" notice and auto-skip to the next track without stalling the queue.

### 5.3 Orthogonal State Machines
Model playback, networking, and audio hardware independently so failures are explicit and testable:
- **`PlaybackState`**: `Idle | Loading | Buffering | Playing | Paused | Seeking | Recovering | Failed`
- **`NetworkState`**: `Disconnected | Connecting | Streaming | Retrying | Exhausted`
- **`OutputDeviceState`**: `Uninitialized | Ready | Switching | Unavailable | Recovering`

### 5.4 Error Recovery & Resource Safety
- Transient HTTP failures use bounded exponential backoff (reusing `PlayerController`'s recovery & consecutive-skip guards); auth failures prompt re-login instead of infinite retries.
- Audio device disconnects trigger controlled output-stream re-enumeration / fallback to default device without crashing the app.
- Track change, stop, and app exit enforce explicit task cancellation and clean `cpal` stream teardown.

---

## 6. Bridge Contract & Lyrics Timing (`bilibeats-bridge`)

- **Command / Event Separation:**
  - *Commands* (Dart → Rust): `play_track`, `toggle_pause`, `seek`, `set_volume`, `search`, `login_qr_start`, `create_playlist`, `delete_playlist`, `get_stats`, etc.
  - *Events* (Rust → Dart): `playback_state_changed`, `track_changed`, `queue_changed`, `lyrics_changed`, `network_state_changed`, `output_device_changed`, `toast_requested`.
- **High-Frequency Progress Without Bridge Spam:**
  - Never push full track/lyrics payloads on progress ticks.
  - Rust emits compact playback clock anchors (`position_ms`, `monotonic_anchor_ms`, `is_playing`, `playback_rate`) at low frequency (e.g., ~250–500ms and on every state/seek transition).
  - Flutter's lyrics view interpolates sub-frame position locally on its `Ticker` (60/120fps) for silky word-by-word karaoke sweep with minimal FFI traffic.
- **Safety & Lifecycle:** Rust panics never cross FFI uncaught; all errors map to stable, localizable error codes; all subscriptions cancel cleanly on Provider disposal and app exit.

---

## 7. Platform Matrix, Security & Data

### 7.1 Platform Support Tiers
| Tier | Environment | Commitment |
| :--- | :--- | :--- |
| **Tier 1** | Fedora Workstation (GNOME Wayland), Ubuntu LTS (Wayland/X11) | Primary dev & full release acceptance |
| **Tier 1 (macOS)** | macOS Apple Silicon (`arm64`) | Primary macOS build & acceptance |
| **Tier 2** | Arch Linux (GNOME/KDE), KDE Plasma, macOS Intel (`x86_64`) | Best-effort / conditional support |
| **Tier 3** | Other Linux distros & window managers | Community supported |

- **Linux Tray & MPRIS Decoupling:** MPRIS 2.2 (`org.mpris.MediaPlayer2.BiliBeats`) works independently of whether a system tray host (e.g., GNOME AppIndicator extension) is present.

### 7.2 Credential Security & Privacy
- **Linux:** `oo7` Secret Service (GNOME Keyring / KWallet) primary. If unavailable, inform the user explicitly rather than silently dropping to plaintext; any encrypted-file fallback must avoid naive key-next-to-ciphertext storage and document its security boundary honestly.
- **macOS (v1.0 Ad-hoc Signed Strategy):**
  - Because v1.0 ships **ad-hoc signed** (no paid Apple Developer ID yet), every release changes the binary CDHash, which causes macOS Keychain ACL prompts or denied access across updates.
  - Therefore, v1.0 uses an explicit local `0600` encrypted credential store under `~/Library/Application Support/BiliBeats/` with key material derived from OS/user-scoped parameters (with clear documentation that migrating to Developer ID signing + Notarization in a future release will enable native Keychain seamlessly).
- **Universal Rules:** Cookies, tokens, and QR login payloads are strictly redacted from all logs and diagnostic exports; logout clears stored credentials completely.

### 7.3 Storage & Migrations
- Dedicated app paths isolated from `biliTune`:
  - Linux: XDG (`~/.config/bilibeats`, `~/.local/share/bilibeats/bilibeats.db`, `~/.cache/bilibeats`).
  - macOS: `~/Library/Application Support/BiliBeats/` and `~/Library/Caches/BiliBeats/`.
- Versioned SQLite schema with automatic pre-migration backup (rollback on failure; refuse silent downgrade by older app binaries).
- Optional explicit "Import from BiliTune" flow (preview + non-destructive merge) can be added cleanly without sharing a live DB file.

---

## 8. Packaging, CI/CD & Quality Gates

### 8.1 Packaging Channels
- **Flathub (`io.github.sh1j13.BiliBeats`):** Independent Flatpak manifest using offline-reproducible Flutter + vendored Cargo sources (`flatpak-flutter` + `flatpak-cargo-generator`), minimal permissions (`wayland`, `fallback-x11`, `pulseaudio`, `network`, `org.freedesktop.secrets`, `org.kde.StatusNotifierWatcher`, MPRIS own-name). Must pass local Flatpak build and Flathub linter before submission.
- **Fedora COPR / DNF (Binary-Repack Model):** GitHub Actions compiles `x86_64` (and `aarch64` once verified) Linux release tarballs with SHA-256 checksums; `packaging/rpm/bilibeats.spec` repackages the verified tarball cleanly with only Fedora runtime dependencies (GTK3, `libayatana-appindicator`, etc., never build toolchains), tested under Fedora SELinux for install, upgrade, and uninstall.
- **macOS `.dmg` (GitHub Releases sideload only, no Mac App Store):** Built via GitHub Actions with ad-hoc signing for v1.0 and published on GitHub Releases; README documents Gatekeeper quarantine removal (`xattr -cr`) and Homebrew Cask (`--no-quarantine`) installation. Upgrading to Apple Developer ID signing + Notarization remains purely optional if a Developer ID is ever acquired later.

### 8.2 Measurable Performance Targets (To Be Benchmarked in M0 & M4)
- Cold start: target ≤ 3 s on reference desktop hardware.
- Normal playback RAM: target ≤ 250 MB (measured per platform).
- Idle / paused state: near-zero CPU, shader animation frozen when paused or hidden.
- UI & immersive lyrics animation: target smooth 60 FPS (with automatic/manual static fallback).
- Endurance: ≥ 8 hours continuous playback without crash, deadlock, or monotonic memory growth.

### 8.3 Testing Strategy
- **Rust unit & integration tests:** State machine transitions (`PlaybackState`/`NetworkState`/`OutputDeviceState`), queue/play modes, LRC/YRC timing, SQLite migrations & backup rollback, mocked Bilibili API contracts, DASH segment parsing & recovery.
- **Flutter tests:** Widget tests, Riverpod provider/stream tests, Light/Dark & `zh_CN`/`en` switching, responsive layout checks down to `960×640`.
- **Release acceptance:** End-to-end login → search → play → seek → lyrics → MPRIS/media keys → upgrade/uninstall verification on Tier 1 platforms.

---

## 9. Decisions Summary

### Confirmed with User
- Standalone repository `/home/mirror/Projects/bilibeats`, named **BiliBeats** (MIT License, unofficial Bilibili client).
- Stack: **Flutter + Rust (`flutter_rust_bridge` v2, 3-crate workspace) + pure-Rust audio (`symphonia` + `cpal`)**.
- Staged delivery (**M0 validation gate → M1 MVP → M2 parity/polish → M3 packaging → M4 release**).
- Platforms: Linux multi-distro (Tier 1: Fedora GNOME Wayland & Ubuntu LTS) + macOS (Apple Silicon primary); no Windows.
- Bilingual `zh_CN` & `en`; Apple Music–inspired Light/Dark UI with three-tier karaoke lyrics.
- Fedora COPR: **Binary-repack RPM** from CI release artifacts (Option 1A).
- macOS v1.0: **Ad-hoc signed `.dmg`** + ad-hoc-safe local credential storage (Option 2A); Developer ID + Notarization deferred until certificate availability.

### Builder Calls (Editable on Request)
- **State management:** Riverpod.
- **Codec surface:** Pure `symphonia` (Standard / High AAC-LC / Hi-Res FLAC; Dolby omitted; legacy FLV notifies & auto-skips).
- **Crate granularity:** 3 Rust crates (`core`, `engine`, `bridge`) instead of 7 to avoid over-engineering while keeping clean internal module boundaries.
- **M0 scope discipline:** Focus M0 strictly on the 4 highest-risk technical gates (FRB lifecycle, DASH+`symphonia` playback/seek, PipeWire `cpal` output, GLSL shader perf/freeze) rather than blocking M1 on Flatpak/macOS packaging.
