# BiliBeats M1 Core Player MVP Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver BiliBeats M1 (Core Player MVP) — a complete, polished Apple Music–inspired desktop Bilibili music player on Linux (Fedora GNOME Wayland) & macOS with QR login, search & BV direct lookup, full playback queue & play modes, basic LRC lyrics with click-to-seek, SQLite likes & recent plays, Light/Dark themes, `zh_CN`/`en` i18n, and all 5 M0 hardening follow-ups resolved.

**Architecture:** Extend `bilibeats-engine` with a unified `AppService` combining `bilibeats-core` (`BiliApi`, `QrAuthService`, `LyricsService`, `LibraryStore`, `AppConfig`) and the queue-aware `PlaybackController` (on top of the validated pure-Rust `HttpRangeSource` + `symphonia` + lock-free `cpal` pipeline). Expose typed commands and compact reactive streams via `bilibeats-bridge` (`flutter_rust_bridge` v2) into a Riverpod-managed Flutter desktop UI driven by centralized Design Tokens and ARB i18n (`zh_CN` / `en`).

**Tech Stack:** Flutter 3.50+ Desktop, Dart, `flutter_riverpod`, `flutter_localizations` + `intl`, `qr` (pure-Dart matrix), GLSL Fragment Shader (`shaders/fluid_glow.frag`), Rust (`edition = "2024"`), `flutter_rust_bridge` 2.13, `bilibeats-core`, `bilibeats-engine`, `bilibeats-bridge`.

**Spec:** `/home/mirror/Projects/bilibeats/docs/superpowers/specs/2026-12-29-bilibeats-design.md`  
**M0 Report:** `/home/mirror/Projects/bilibeats/docs/superpowers/reports/2026-12-29-m0-validation-report.md`

## Global Constraints

- Work strictly inside `/home/mirror/Projects/bilibeats` on branch `feat/m1-core-mvp`; never mutate `/home/mirror/Projects/bilimusic`.
- Keep Rust workspace at exactly **3 crates** (`core`, `engine`, `bridge`); isolate internal concerns via `mod`.
- Zero `openssl` / `openssl-sys` / `native-tls` entries in `rust/Cargo.lock`; zero GStreamer/FFmpeg runtime dependencies.
- Keep `rust/crates/bridge/build.rs` intact (Linux private `libgcc_eh.a` link, zero dynamic `_Unwind_` symbols in `libbilibeats_bridge.so`). Never run `flutter_rust_bridge_codegen integrate` (use `generate` only so `rust_builder/cargokit` patches stay intact).
- Data directories isolated under `bilibeats` (`~/.config/bilibeats`, `~/.local/share/bilibeats/bilibeats.db` on Linux; `~/Library/Application Support/BiliBeats/` on macOS).
- Never log cookies, tokens, or `qrcode_key` in logs, errors, or toasts; never silently drop to plaintext credentials.
- Real-time `cpal` callback (`render_from_ringbuf`) remains strictly lock-free, allocation-free, and I/O-free.
- All user-visible strings in new M1 UI must live in `lib/core/l10n/app_zh.arb` and `lib/core/l10n/app_en.arb` (no hardcoded UI strings); all visual colors/spacing/radii/typography come from `lib/core/design_system/tokens.dart`.
- Audio quality tiers exposed in UI are strictly **Standard / High / Hi-Res (FLAC)** (no Dolby).

## Review Focus

1. **Queue auto-advance & consecutive failure protection:** When a track ends (`EndOfStream`) or fails (`UnsupportedLegacyFormat` / network error), the queue advances according to `PlayMode` (`Sequential`, `LoopAll`, `LoopOne`, `Shuffle`) and stops safely after 5 consecutive errors instead of infinite-looping (pinned in Task 1).
2. **Bilibili cover artwork 403 blocking & broken image fallback:** Bilibili CDN (`i0.hdslb.com`) rejects requests missing `Referer: https://www.bilibili.com` or valid `User-Agent`; `ArtworkImage` must send proper headers and gracefully render a styled fallback placeholder on load failure (pinned in Task 4).
3. **QR login expiry, cancellation & secret redaction:** Polling an expired QR code or closing the dialog mid-poll must stop the timer cleanly, never leak `qrcode_key` in logs/errors, and allow one-click QR regeneration (pinned in Task 1 & Task 5).
4. **Responsive layout at minimum window size (`960×640`) & long CJK/English strings:** Sidebar, top bar, `PlayerBar`, `SearchPage`, `LibraryPage`, `SettingsPage`, and `LyricsPage` must render without `RenderFlex` overflow at `960×640` in both `zh_CN` and `en` (pinned in Tasks 3–6).
5. **App shutdown & `BridgeSession.dispose()` cleanup:** Disposing the bridge session must call `stopPlayback()` and cancel all active Rust streams cleanly so no audio leaks or hangs on exit (pinned in Task 2).

---

### Task 1: M0 Hardening & Full `AppService` Engine (Queue, Search, QR Auth, Likes/Recent, LRC Lyrics, Config, Toasts)

**Files:**
- Modify: `/home/mirror/Projects/bilibeats/rust/crates/core/src/bili/client.rs` (add `qrcode_key` to `SENSITIVE_REDACT_KEYS`)
- Modify: `/home/mirror/Projects/bilibeats/rust/crates/core/src/storage.rs` (timestamped non-overwriting `.v{old}.{unix_ms}.bak` pre-migration backup + `user_version.max(table_version)` check)
- Modify: `/home/mirror/Projects/bilibeats/rust/crates/core/src/config.rs` (add UI preference fields: `theme_mode`, `locale`, `motion_mode`, `volume`, `play_mode` with serde defaults so existing configs deserialize cleanly)
- Modify: `/home/mirror/Projects/bilibeats/rust/crates/engine/src/http_source.rs` (validate `Content-Range` start byte offset matches requested start in `parse_content_range`)
- Modify: `/home/mirror/Projects/bilibeats/rust/crates/engine/src/controller.rs` (auto-trigger recovery when `play` is called while `OutputDeviceState::Unavailable`; expose optional EOS/error callbacks or event stream for `AppService`)
- Create: `/home/mirror/Projects/bilibeats/rust/crates/engine/src/queue.rs` (`PlaybackQueue`: `Vec<Track>`, `current_index`, `PlayMode`, `next_index`, `prev_index`, `shuffle`, `enqueue`, `remove_at`, `clear`)
- Create: `/home/mirror/Projects/bilibeats/rust/crates/engine/src/app_service.rs` (`AppService`: coordinates `PlaybackController`, `PlaybackQueue`, `BiliApi`, `QrAuthService`, `LyricsService`, `LibraryStore`, `AppConfig`, `ToastEvent` broadcast, auto-advance on EOS, max 5 consecutive error skips, recent play recording)
- Modify: `/home/mirror/Projects/bilibeats/rust/crates/engine/src/lib.rs` (export `queue` and `app_service`)
- Test: `/home/mirror/Projects/bilibeats/rust/crates/engine/tests/app_service_tests.rs`

**Interfaces:**
- Consumes: `bilibeats_core::{auth::qr::QrAuthService, auth::credential_store::default_credential_store, bili::api::BiliApi, bili::client::BiliClient, config::{AppConfig, AppPaths}, lyrics::LyricsService, models::*, storage::LibraryStore}`; `bilibeats_engine::{controller::*, output::*, state::*}`.
- Produces:
  - `bilibeats_engine::queue::PlaybackQueue`
  - `bilibeats_engine::app_service::{AppService, ToastEvent, ToastLevel, AppPreferences}` with async/sync methods:
    - `new_with_paths(paths: AppPaths, rt_handle: tokio::runtime::Handle) -> Result<Self>` (and `new_for_test(...)` with injectable resolver/output/store)
    - `play_track(track: Track) -> Result<()>`, `play_queue(tracks: Vec<Track>, start_index: usize) -> Result<()>`, `enqueue_track(track: Track) -> Result<()>`, `play_queue_index(index: usize) -> Result<()>`, `remove_queue_index(index: usize) -> Result<()>`, `clear_queue() -> Result<()>`
    - `next_track() -> Result<()>`, `prev_track() -> Result<()>`, `toggle_pause() -> Result<()>`, `seek_ms(ms: u64) -> Result<()>`, `set_volume(vol: f32) -> Result<()>`, `set_play_mode(mode: PlayMode) -> Result<()>`, `stop_playback() -> Result<()>`
    - `search_tracks(keyword: String, page: u32) -> Result<Vec<Track>>`, `lookup_bvid(bvid: String) -> Result<(Track, Vec<PageInfo>)>`
    - `start_qr_login() -> Result<QrLoginInfo>`, `poll_qr_login(qrcode_key: String) -> Result<(QrPollStatus, AuthStatus)>`, `restore_session() -> Result<AuthStatus>`, `logout() -> Result<AuthStatus>`, `auth_status() -> AuthStatus`
    - `list_liked() -> Result<Vec<Track>>`, `toggle_like(track: Track) -> Result<bool>`, `list_recent(limit: usize) -> Result<Vec<Track>>`
    - `current_lyrics() -> Option<LyricsDocument>`, `preferences() -> AppPreferences`, `update_preferences(prefs: AppPreferences) -> Result<AppPreferences>`
    - Broadcast/watch subscribers: `subscribe_states()`, `subscribe_clock()`, `subscribe_queue()`, `subscribe_lyrics()`, `subscribe_auth()`, `subscribe_toasts()`

- [ ] **Step 1: Write failing tests covering the 5 M0 hardening fixes (`qrcode_key` redaction, timestamped DB backup, `Content-Range` start validation, `Unavailable` auto-recovery on play) and `AppService` queue/play-modes/auto-advance/5-error-cap/likes/recent/LRC/toasts**
- [ ] **Step 2: Run tests to verify RED**
- [ ] **Step 3: Implement the 4 Rust-side M0 hardening fixes (`client.rs`, `storage.rs`, `http_source.rs`, `controller.rs`), extend `config.rs`, and implement `queue.rs` + `app_service.rs`**
- [ ] **Step 4: Run `cargo test --workspace` and `cargo clippy --workspace --all-targets -- -D warnings` to verify GREEN**
- [ ] **Step 5: Commit on `feat/m1-core-mvp`**

---

### Task 2: FRB v2 Bridge Expansion (`bilibeats-bridge`) & Riverpod State Layer (`lib/core/bridge/`)

**Files:**
- Modify: `/home/mirror/Projects/bilibeats/rust/crates/bridge/src/api.rs` (switch singleton to `Arc<AppService>`, export all M1 DTOs, commands, and `StreamSink` subscriptions, keep `guarded_call` & `redact_sensitive`)
- Regenerate: `/home/mirror/Projects/bilibeats/rust/crates/bridge/src/frb_generated.rs` and `/home/mirror/Projects/bilibeats/lib/core/bridge/{api.dart,frb_generated*.dart}` via `flutter_rust_bridge_codegen generate`
- Modify: `/home/mirror/Projects/bilibeats/lib/core/bridge/bridge_session.dart` (call `stopPlayback()` during `dispose()` before tearing down runtime, clamp `seekMs >= 0`, expose typed wrappers for all M1 commands & streams)
- Create: `/home/mirror/Projects/bilibeats/lib/core/bridge/app_providers.dart` (Riverpod providers for states, clock, queue, lyrics, auth, likes, recent, preferences, toasts)
- Modify: `/home/mirror/Projects/bilibeats/test/bridge_session_test.dart` (add tests verifying `dispose()` calls `stopPlayback()`, `seekMs` clamps negative inputs, and new stream subscriptions clean up on dispose)
- Create: `/home/mirror/Projects/bilibeats/test/app_providers_test.dart` (test provider state updates from fake bridge streams)

**Interfaces:**
- Consumes: `bilibeats_engine::app_service::AppService` and all DTOs from Task 1.
- Produces:
  - Dart `BridgeSession` methods for playback, queue, search/BV, QR login/logout, likes/recent, preferences, and stream subscriptions (`subscribeStates`, `subscribeClock`, `subscribeQueue`, `subscribeLyrics`, `subscribeAuth`, `subscribeToasts`).
  - Riverpod providers in `lib/core/bridge/app_providers.dart`: `engineStatesProvider`, `clockAnchorProvider`, `queueSnapshotProvider`, `currentLyricsProvider`, `authStatusProvider`, `toastStreamProvider`, `likedTracksProvider`, `likedIdsProvider`, `recentTracksProvider`, `appPreferencesProvider`.

- [ ] **Step 1: Write failing tests in `rust/crates/bridge/src/api.rs` (DTO mapping & redaction) and `test/bridge_session_test.dart` (`dispose()` triggers `stopPlayback()`, negative `seekMs` clamps to `0`)**
- [ ] **Step 2: Run tests to verify RED**
- [ ] **Step 3: Implement expanded `rust/crates/bridge/src/api.rs`, run `flutter_rust_bridge_codegen generate`, update `bridge_session.dart`, and create `lib/core/bridge/app_providers.dart` + `test/app_providers_test.dart`**
- [ ] **Step 4: Run `cargo test --workspace`, `cargo clippy --workspace --all-targets -- -D warnings`, `flutter analyze`, `flutter test`, and `flutter build linux --debug` (confirming zero `_Unwind_` symbols & zero OpenSSL)**
- [ ] **Step 5: Commit on `feat/m1-core-mvp`**

---

### Task 3: Design System Tokens, Light/Dark Themes, i18n (`zh_CN`/`en`) & Apple Music–Inspired Desktop Shell

**Files:**
- Modify: `/home/mirror/Projects/bilibeats/pubspec.yaml` (add `flutter_localizations`, `intl`, `generate: true`)
- Create: `/home/mirror/Projects/bilibeats/l10n.yaml`
- Create: `/home/mirror/Projects/bilibeats/lib/core/l10n/app_zh.arb`
- Create: `/home/mirror/Projects/bilibeats/lib/core/l10n/app_en.arb`
- Create: `/home/mirror/Projects/bilibeats/lib/core/design_system/tokens.dart`
- Create: `/home/mirror/Projects/bilibeats/lib/core/theme/app_theme.dart`
- Create: `/home/mirror/Projects/bilibeats/lib/shared/widgets/artwork_image.dart` (with Bilibili `Referer`/`User-Agent` headers and styled placeholder/error fallback)
- Create: `/home/mirror/Projects/bilibeats/lib/shared/widgets/player_bar.dart`
- Create: `/home/mirror/Projects/bilibeats/lib/shared/widgets/queue_drawer.dart`
- Create: `/home/mirror/Projects/bilibeats/lib/app/shell_page.dart`
- Create: `/home/mirror/Projects/bilibeats/lib/app/app.dart`
- Create: `/home/mirror/Projects/bilibeats/test/shell_and_theme_test.dart`

**Interfaces:**
- Consumes: `lib/core/bridge/app_providers.dart` (Task 2), `lib/features/m0_harness/lyrics_clock.dart` (move/re-export cleanly under `lib/shared/utils/lyrics_clock.dart` while keeping `m0_harness/lyrics_clock.dart` re-exporting so existing tests stay unbroken).
- Produces:
  - `BiliBeatsTokens` (`ThemeExtension<BiliBeatsTokens>`) & `BiliBeatsTheme.light()` / `BiliBeatsTheme.dark()`
  - `AppLocalizations` (`zh` & `en`)
  - `ArtworkImage({ required String? url, required double size, double borderRadius = 8 })`
  - `AppSection` enum (`search`, `library`, `settings`) + `BiliBeatsShell` hosting sidebar, top bar, content slot, `PlayerBar`, slide-over `QueueDrawer`, expandable lyrics trigger, and toast overlay.

- [ ] **Step 1: Write failing widget tests in `test/shell_and_theme_test.dart` covering Light/Dark theme application, `zh`/`en` localization strings, overflow-free `960×640` & `1280×800` shell rendering, `PlayerBar` transport/seek/play-mode/volume controls, and `QueueDrawer` toggle/remove/clear**
- [ ] **Step 2: Run `flutter test test/shell_and_theme_test.dart` to verify RED**
- [ ] **Step 3: Configure `l10n.yaml` + ARB files (`app_zh.arb`, `app_en.arb`), implement `tokens.dart`, `app_theme.dart`, `artwork_image.dart`, `player_bar.dart`, `queue_drawer.dart`, `shell_page.dart`, and `app.dart`**
- [ ] **Step 4: Run `flutter gen-l10n && flutter analyze && flutter test` to verify GREEN**
- [ ] **Step 5: Commit on `feat/m1-core-mvp`**

---

### Task 4: Search & BV Direct Page + Reusable `TrackRow` Widget

**Files:**
- Create: `/home/mirror/Projects/bilibeats/lib/shared/widgets/track_row.dart`
- Create: `/home/mirror/Projects/bilibeats/lib/features/search/search_page.dart`
- Modify: `/home/mirror/Projects/bilibeats/lib/app/shell_page.dart` (wire `SearchPage` into the Search route & top-bar quick search submit)
- Create: `/home/mirror/Projects/bilibeats/test/search_page_test.dart`

**Interfaces:**
- Consumes: `BiliBeatsTokens`, `AppLocalizations`, `ArtworkImage` (Task 3); `BridgeSession` & Riverpod providers (Task 2).
- Produces:
  - `TrackRow({ required TrackDto track, required bool isPlaying, required bool isLiked, required VoidCallback onPlay, required VoidCallback onToggleLike, VoidCallback? onEnqueue, int? index })`
  - `SearchPage` supporting keyword search, pagination ("Load More"), automatic `BV[0-9A-Za-z]{10}` direct lookup + multi-P episode cards, play/enqueue/like actions, and empty/loading/error states.

- [ ] **Step 1: Write failing widget tests in `test/search_page_test.dart` covering keyword search results, BV direct lookup with multi-P episodes, Load More pagination, play/enqueue/like callbacks, and error retry state (tested at `960×640` in `zh` and `en`)**
- [ ] **Step 2: Run `flutter test test/search_page_test.dart` to verify RED**
- [ ] **Step 3: Implement `track_row.dart`, `search_page.dart`, and wire into `shell_page.dart`**
- [ ] **Step 4: Run `flutter analyze && flutter test` to verify GREEN**
- [ ] **Step 5: Commit on `feat/m1-core-mvp`**

---

### Task 5: Library Page (Liked & Recent), QR Login Dialog & Settings Page

**Files:**
- Modify: `/home/mirror/Projects/bilibeats/pubspec.yaml` (add pure-Dart `qr` package for matrix rendering)
- Create: `/home/mirror/Projects/bilibeats/lib/features/library/library_page.dart`
- Create: `/home/mirror/Projects/bilibeats/lib/features/auth/qr_login_dialog.dart`
- Create: `/home/mirror/Projects/bilibeats/lib/features/settings/settings_page.dart`
- Modify: `/home/mirror/Projects/bilibeats/lib/app/shell_page.dart` (wire `LibraryPage`, `SettingsPage`, sidebar user chip -> `QrLoginDialog` / Logout)
- Create: `/home/mirror/Projects/bilibeats/test/library_auth_settings_test.dart`

**Interfaces:**
- Consumes: `BiliBeatsTokens`, `AppLocalizations`, `ArtworkImage`, `TrackRow` (Tasks 3–4); `BridgeSession` & Riverpod providers (Task 2).
- Produces:
  - `LibraryPage` (Liked Songs & Recent Plays views, Play All, like toggle, empty states)
  - `QrLoginDialog` (pure-Dart `CustomPaint` QR matrix renderer, 2s poll timer cancelled cleanly on close/confirm/expiry, `Waiting -> Scanned -> Confirmed / Expired` UI states with one-click Refresh)
  - `SettingsPage` (Theme: System/Light/Dark, Language: System/简体中文/English, Audio Quality: Standard/High/Hi-Res FLAC — no Dolby, Motion Mode: Immersive/Standard/Reduced Motion, Account Login/Logout, About).

- [ ] **Step 1: Write failing widget tests in `test/library_auth_settings_test.dart` covering Liked/Recent tabs + Play All, QR login state transitions (`Waiting -> Scanned -> Confirmed` and `Expired -> Refresh`, clean timer stop on dismiss), and Settings theme/locale/quality/motion persistence**
- [ ] **Step 2: Run `flutter test test/library_auth_settings_test.dart` to verify RED**
- [ ] **Step 3: Implement `library_page.dart`, `qr_login_dialog.dart`, `settings_page.dart`, and wire into `shell_page.dart`**
- [ ] **Step 4: Run `flutter analyze && flutter test` to verify GREEN**
- [ ] **Step 5: Commit on `feat/m1-core-mvp`**

---

### Task 6: Basic LRC Lyrics Overlay, App Entry Point Wiring & M1 End-to-End Verification

**Files:**
- Create: `/home/mirror/Projects/bilibeats/lib/features/lyrics/lyrics_overlay.dart`
- Modify: `/home/mirror/Projects/bilibeats/lib/app/shell_page.dart` (animated full-screen slide-up/fade `LyricsOverlay` opened from `PlayerBar` artwork or lyrics button)
- Modify: `/home/mirror/Projects/bilibeats/lib/main.dart` (mount `BiliBeatsApp` inside `ProviderScope` and trigger `restoreSession()` on startup)
- Modify: `/home/mirror/Projects/bilibeats/test/widget_test.dart` (update top-level app smoke test for `BiliBeatsApp`)
- Create: `/home/mirror/Projects/bilibeats/test/lyrics_overlay_test.dart`
- Create: `/home/mirror/Projects/bilibeats/docs/superpowers/reports/2026-12-29-m1-mvp-report.md`

**Interfaces:**
- Consumes: `FluidGlowBackground`, `LyricsClock`, `ArtworkImage`, `BiliBeatsTokens`, `AppLocalizations`, `app_providers.dart`.
- Produces:
  - `LyricsOverlay`: Full-screen Apple Music–style Now Playing view (left large artwork + title/artist + transport/like controls; right LRC line list driven by `Ticker` + `LyricsClock` local interpolation, active-line highlight & smooth scroll, **click-any-line to seek**, translation toggle when available, empty/instrumental state; background uses `FluidGlowBackground` honoring `motionMode` and freezing when paused/hidden).
  - Production `lib/main.dart` launching `BiliBeatsApp` + verified release Linux bundle + `docs/superpowers/reports/2026-12-29-m1-mvp-report.md`.

- [ ] **Step 1: Write failing widget tests in `test/lyrics_overlay_test.dart` covering LRC line rendering, active-line tracking via clock interpolation, click-line-to-seek (`seekMs`), translation toggle, empty/instrumental state, and `FluidGlowBackground` motion-mode / paused-freeze binding**
- [ ] **Step 2: Run `flutter test test/lyrics_overlay_test.dart` to verify RED**
- [ ] **Step 3: Implement `lyrics_overlay.dart`, wire into `shell_page.dart` and `lib/main.dart`, and update `test/widget_test.dart`**
- [ ] **Step 4: Run full M1 acceptance verification (`cargo test --workspace`, `cargo clippy --workspace --all-targets -- -D warnings`, `flutter analyze`, `flutter test`, `flutter build linux --release`, `nm -D` `_Unwind_` check, `Cargo.lock` zero-OpenSSL check, release Wayland smoke launch & cold-start/RSS measurement) and write `docs/superpowers/reports/2026-12-29-m1-mvp-report.md`**
- [ ] **Step 5: Commit on `feat/m1-core-mvp`**
