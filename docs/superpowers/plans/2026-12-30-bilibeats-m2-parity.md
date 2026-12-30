# BiliBeats M2 Full Feature Parity & Polish Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver BiliBeats M2 (Full Feature Parity & Polish) — bringing full BiliTune v1.0.2 feature parity (Discover / Hot Charts / Music Region / Infinite Roaming, UP Collections & Local Search, Local Playlists CRUD & Move, Saved Collections, Bilibili Favorite Folders, YRC Word-by-Word Karaoke Lyrics + ±200ms Offset + Dynamic Cover-Art Palette Shader, Personal Center Listening Stats + Top 10 / Top 100, SMS Login, Queue Persistence, Desktop Keyboard Shortcuts, and Linux MPRIS 2.2 over `zbus`) plus M1 polish fixes on top of the verified M1 `main` baseline (`b8c04cf`).

**Architecture:** Expose the already-implemented `bilibeats-core` domain APIs (`BiliApi` discover/collections/favorites, `LibraryStore` playlists/collections/stats/queue-snapshot/lyric-offset, `SmsAuthService`, and `LyricsService` YRC) through `AppService` (`bilibeats-engine`) and `bilibeats-bridge` (`flutter_rust_bridge` v2 `generate` only), add a decoupled Linux MPRIS 2.2 D-Bus service (`zbus`) in `bilibeats-engine`, and build focused Riverpod-backed Flutter feature views sharing `BiliBeatsTokens` and bilingual `zh_CN`/`en` ARB strings.

**Tech Stack:** Flutter 3.50+ Desktop, Dart, `flutter_riverpod`, `flutter_localizations` + `intl`, GLSL Fragment Shader (`shaders/fluid_glow.frag`), Rust (`edition = "2024"`), `flutter_rust_bridge` 2.13, `zbus` (Linux MPRIS 2.2, `#[cfg(target_os = "linux")]`), `bilibeats-core`, `bilibeats-engine`, `bilibeats-bridge`.

**Spec:** `/home/mirror/Projects/bilibeats/docs/superpowers/specs/2026-12-29-bilibeats-design.md`  
**M1 Report:** `/home/mirror/Projects/bilibeats/docs/superpowers/reports/2026-12-29-m1-mvp-report.md`

## Global Constraints

- Work strictly inside `/home/mirror/Projects/bilibeats` on a dedicated feature branch `feat/m2-parity-polish` (split from `main`); never mutate `/home/mirror/Projects/bilimusic`.
- Keep Rust workspace at exactly **3 crates** (`core`, `engine`, `bridge`); isolate internal concerns via `mod` (e.g. `mpris` inside `bilibeats-engine`).
- Zero `openssl` / `openssl-sys` / `native-tls` entries in `rust/Cargo.lock`; zero GStreamer/FFmpeg runtime dependencies.
- Keep `rust/crates/bridge/build.rs` intact (Linux private `libgcc_eh.a` link, zero dynamic `_Unwind_` symbols in `libbilibeats_bridge.so`). Never run `flutter_rust_bridge_codegen integrate` (use `flutter_rust_bridge_codegen generate` only so `rust_builder/cargokit` patches stay intact).
- Data directories isolated under `bilibeats` (`~/.config/bilibeats`, `~/.local/share/bilibeats/bilibeats.db` on Linux; `~/Library/Application Support/BiliBeats/` on macOS).
- Never log cookies, tokens, `qrcode_key`, phone numbers, SMS codes, `captcha_key`, `validate`, or `seccode` in logs, errors, or toasts; never silently drop to plaintext credentials.
- Real-time `cpal` callback (`render_from_ringbuf`) remains strictly lock-free, allocation-free, and I/O-free.
- All user-visible strings in new M2 UI must live in `lib/core/l10n/app_zh.arb` and `lib/core/l10n/app_en.arb` with 100% key parity (no hardcoded UI strings); all visual colors/spacing/radii/motion come from `lib/core/design_system/tokens.dart`.
- Audio quality tiers exposed in UI remain strictly **Standard / High / Hi-Res (FLAC)** (no Dolby).
- Linux MPRIS 2.2 (`org.mpris.MediaPlayer2.BiliBeats`) must operate completely independently of system tray availability and degrade cleanly without failing startup when no Session D-Bus is present.

## Review Focus

1. **Dark-mode inline error contrast & WCAG AA parity (M1 parked ruling):** Separating `errorText` (`#FF453A` dark / `#DC2626` light) from filled `toastError` (`#DC2626`) must restore ≥ 4.5:1 contrast on dark surfaces while keeping filled toast banners ≥ 4.83:1 (pinned in Task 1).
2. **SMS & Geetest secret redaction + cross-platform browser launch:** `SmsAuthService` / `AppService` / `bilibeats-bridge` must never echo `phone`, `code`, `captcha_key`, `validate`, or `seccode` in errors/toasts, and must share `auth_epoch` + `mutation_lock` with `QrAuthService` so logout/QR login cannot race SMS login (pinned in Task 1 & Task 5).
3. **Queue snapshot restore & Infinite Roaming deduplication:** Restoring a saved queue on startup must populate the queue in `Idle`/`Paused` state without auto-playing audio, and Infinite Roaming must never append duplicate tracks already queued or infinitely loop when related tracks are empty (pinned in Task 1 & Task 2).
4. **YRC word-sweep 60fps performance, offset bounds & cover-palette fallback:** `LyricsOverlay` must stop its `Ticker` when paused/hidden/reduced, clamp/persist ±200ms lyric offsets safely without negative underflow, and fall back gracefully to theme tokens when cover artwork fails to decode or load (pinned in Task 4).
5. **MPRIS D-Bus unavailability & keyboard shortcut focus safety:** Starting BiliBeats without a Session D-Bus (headless CI / minimal WM) must log a non-fatal warning and run normally, and global `Space`/`L`/`Q` shortcuts must never fire while focus is inside any `EditableText` search/playlist/SMS input (pinned in Task 6).

---

### Task 1: M1 Polish + M2 `AppService`, FRB v2 Bridge & Riverpod Providers

**Files:**
- Modify: `/home/mirror/Projects/bilibeats/lib/core/design_system/tokens.dart` (add `errorText` token: `#FF453A` dark / `#DC2626` light; wire `copyWith` & `lerp`)
- Modify: `/home/mirror/Projects/bilibeats/lib/core/theme/app_theme.dart` (use `tokens.errorText` for `ColorScheme.error`)
- Modify: `/home/mirror/Projects/bilibeats/lib/features/settings/settings_page.dart`, `/home/mirror/Projects/bilibeats/lib/app/shell_page.dart`, `/home/mirror/Projects/bilibeats/lib/features/auth/qr_login_dialog.dart`, `/home/mirror/Projects/bilibeats/lib/features/library/library_page.dart`, `/home/mirror/Projects/bilibeats/lib/features/search/search_page.dart` (switch inline error text/icons/outline buttons to `tokens.errorText`, keeping filled toast & filled logout button on `tokens.toastError` + `tokens.toastErrorForeground`)
- Modify: `/home/mirror/Projects/bilibeats/rust/crates/core/src/bili/client.rs` (extend `SENSITIVE_REDACT_KEYS` with `captcha_key`, `validate`, `seccode`, `tel`, `code` for SMS auth redaction)
- Modify: `/home/mirror/Projects/bilibeats/rust/crates/core/src/auth/sms.rs` (support macOS `open` alongside Linux `xdg-open` in browser launcher)
- Modify: `/home/mirror/Projects/bilibeats/rust/crates/engine/src/controller.rs` (fill missing `duration_hint_ms` fallback in `BiliTrackResolver::resolve_with_cid` when `video_details` is fetched)
- Modify: `/home/mirror/Projects/bilibeats/rust/crates/engine/src/app_service.rs` (fix M1 deferred minors: `next_track` sequential-end play-event recording & `poll_qr_login` clearing stale `degraded_reason`; wire `SmsAuthService` sharing `auth_epoch`/`mutation_lock` with `QrAuthService`; add queue snapshot save/restore without auto-play; expose M2 methods: `fetch_toplist`, `fetch_region_rcmd`, `fetch_related_tracks`, `start_roaming`, `search_collections`, `list_saved_collections`, `toggle_saved_collection`, `remove_saved_collection`, `list_playlists`, `create_playlist`, `rename_playlist`, `delete_playlist`, `playlist_tracks`, `add_to_playlist`, `remove_from_playlist`, `move_track_between_playlists`, `fetch_fav_folders`, `fetch_fav_items`, `set_lyric_offset`, `get_listening_stats`, `start_sms_captcha`, `run_sms_geetest`, `send_sms_code`, `submit_sms_login`)
- Modify: `/home/mirror/Projects/bilibeats/rust/crates/bridge/src/api.rs` (mirror new DTOs: `CollectionKind`, `BiliCollection`, `Playlist`, `FavFolder`, `FavItemsPage`, `ListeningRankEntry`, `AnnualTag`, `ListeningStats`, `GeetestChallenge`, `GeetestResult`, `SmsSendResult`; expose all new M2 `AppService` commands; redact SMS errors/secrets; regenerate FRB glue with `flutter_rust_bridge_codegen generate` ONLY)
- Modify: `/home/mirror/Projects/bilibeats/lib/core/bridge/bridge_session.dart` & `/home/mirror/Projects/bilibeats/lib/core/bridge/app_providers.dart` (typed `BridgeSession` wrappers + Riverpod providers: `playlistsProvider`, `savedCollectionsProvider`, `listeningStatsProvider`, `toplistProvider`, `regionRcmdProvider`, `favFoldersProvider`, plus `restoreQueueSnapshot()` on startup)
- Modify: `/home/mirror/Projects/bilibeats/rust/crates/engine/tests/app_service_tests.rs`, `/home/mirror/Projects/bilibeats/test/app_providers_test.dart`, `/home/mirror/Projects/bilibeats/test/shell_and_theme_test.dart`

**Interfaces:**
- Consumes: `bilibeats_core::{auth::sms::SmsAuthService, bili::api::BiliApi, models::*, storage::LibraryStore}`; existing `AppService`, `BridgeSession`, `BiliBeatsTokens`.
- Produces:
  - `BiliBeatsTokens.errorText` (verified ≥ 4.5:1 on all Light & Dark canvas/sidebar/surface/elevated backgrounds).
  - Full M2 `AppService` + FRB `api.rs` + `BridgeSession` methods and Riverpod notifiers (`playlistsProvider`, `savedCollectionsProvider`, `listeningStatsProvider`, `favFoldersProvider`, `toplistProvider`, `regionRcmdProvider`).

- [ ] **Step 1: Write failing Rust tests in `rust/crates/engine/tests/app_service_tests.rs` & `rust/crates/bridge/src/api.rs` covering playlist CRUD/move, saved collections, lyric offset update + live lyrics emit, queue snapshot restore (paused/idle), roaming deduplication, listening stats, and SMS secret redaction; write failing Flutter contrast test for `errorText` in `test/shell_and_theme_test.dart`**
- [ ] **Step 2: Run targeted Rust & Flutter tests to verify RED**
- [ ] **Step 3: Implement `errorText` token split, M1 engine minor fixes, M2 `AppService` + `bilibeats-bridge` methods, run `flutter_rust_bridge_codegen generate` (NEVER `integrate`), and add `BridgeSession` + Riverpod providers + tests in `test/app_providers_test.dart`**
- [ ] **Step 4: Run `cargo test --workspace && cargo clippy --workspace --all-targets -- -D warnings && flutter analyze && flutter test` to verify GREEN**
- [ ] **Step 5: Commit on `feat/m2-parity-polish`**

---

### Task 2: Discover Page (Hot Charts, Music Region & Infinite Roaming) + Search UP Collections & Local Search

**Files:**
- Create: `/home/mirror/Projects/bilibeats/lib/features/discover/discover_page.dart`
- Modify: `/home/mirror/Projects/bilibeats/lib/features/search/search_page.dart` (add segmented mode tabs: Videos / UP Collections / Local Library; collection detail/expand + save/play-all; instant client-side filter over liked/recent/playlist tracks)
- Modify: `/home/mirror/Projects/bilibeats/lib/app/shell_page.dart` (add `Discover` navigation item as primary entry alongside Search/Library/Settings, preserving optional test builder hooks)
- Modify: `/home/mirror/Projects/bilibeats/lib/core/l10n/app_zh.arb` & `/home/mirror/Projects/bilibeats/lib/core/l10n/app_en.arb` (+ `flutter gen-l10n`)
- Create: `/home/mirror/Projects/bilibeats/test/discover_and_collections_test.dart`
- Modify: `/home/mirror/Projects/bilibeats/test/shell_and_theme_test.dart` & `/home/mirror/Projects/bilibeats/test/search_page_test.dart` (if default section or tab count assertions update)

**Interfaces:**
- Consumes: `toplistProvider`, `regionRcmdProvider`, `BridgeSession.{fetchToplist, fetchRegionRcmd, startRoaming, searchCollections, toggleSavedCollection}`, `likedTracksProvider`, `recentTracksProvider`, `savedCollectionsProvider`, `TrackRow`, `ArtworkImage`, `BiliBeatsTokens`.
- Produces:
  - `DiscoverPage` (Apple Music–style Hero Roaming banner + Hot Charts section + Music Region paginated grid/list + one-click Infinite Roaming trigger + refresh/error retry)
  - Enhanced `SearchPage` with Videos | UP Collections | Local Library tabs and collection expansion/saving.

- [ ] **Step 1: Write failing widget tests in `test/discover_and_collections_test.dart` covering Hot Charts + Music Region pagination, Infinite Roaming button seeding queue, Search UP Collections tab (search, expand tracks, save collection, play all), Local Library instant filtering, and responsive overflow-free rendering at `960×640` & `1280×800` in `zh`/`en`**
- [ ] **Step 2: Run `flutter test test/discover_and_collections_test.dart` to verify RED**
- [ ] **Step 3: Implement `discover_page.dart`, expand `search_page.dart`, wire `Discover` into `shell_page.dart`, and add `zh`/`en` ARB keys**
- [ ] **Step 4: Run `flutter gen-l10n && flutter analyze && flutter test` to verify GREEN**
- [ ] **Step 5: Commit on `feat/m2-parity-polish`**

---

### Task 3: Full Library Workspace (Local Playlists CRUD & Move, Saved Collections, Bilibili Fav Folders) + Add-to-Playlist Picker

**Files:**
- Create: `/home/mirror/Projects/bilibeats/lib/shared/widgets/add_to_playlist_dialog.dart` (reusable picker to add/move a track into any custom local playlist or create one inline)
- Modify: `/home/mirror/Projects/bilibeats/lib/shared/widgets/track_row.dart` (add optional `onAddToPlaylist` / overflow menu callback while preserving backward-compatible constructor signature)
- Modify: `/home/mirror/Projects/bilibeats/lib/features/library/library_page.dart` (expand into 5 sub-tabs: Liked Songs, Local Playlists with master-detail CRUD — Create, Rename, Delete, Remove Track, Move Track to another playlist, Saved Collections/Series with expand & unsave, Bilibili Favorite Folders with folder picker + paginated items + logged-out prompt, Recent Plays)
- Modify: `/home/mirror/Projects/bilibeats/lib/features/search/search_page.dart` & `/home/mirror/Projects/bilibeats/lib/features/discover/discover_page.dart` (wire `onAddToPlaylist` on `TrackRow` to open `AddToPlaylistDialog`)
- Modify: `/home/mirror/Projects/bilibeats/lib/core/l10n/app_zh.arb` & `/home/mirror/Projects/bilibeats/lib/core/l10n/app_en.arb` (+ `flutter gen-l10n`)
- Create: `/home/mirror/Projects/bilibeats/test/library_playlists_and_favs_test.dart`

**Interfaces:**
- Consumes: `playlistsProvider`, `savedCollectionsProvider`, `favFoldersProvider`, `authStatusProvider`, `BridgeSession.{createPlaylist, renamePlaylist, deletePlaylist, playlistTracks, addToPlaylist, removeFromPlaylist, moveTrackBetweenPlaylists, removeSavedCollection, fetchFavFolders, fetchFavItems}`.
- Produces:
  - `AddToPlaylistDialog.show(context, track: ..., sourcePlaylistId: ...)`
  - Full 5-section `LibraryPage` with zero silent data loss (confirmation dialog on playlist deletion; localized error toasts on failure).

- [ ] **Step 1: Write failing widget tests in `test/library_playlists_and_favs_test.dart` covering playlist Create/Rename/Delete (with confirmation), Add-to-Playlist + Move-between-Playlists, Saved Collections expand/unsave, Bilibili Fav Folders (logged-out prompt + logged-in folder/season paginated items + play all), and responsive `960×640`/`1280×800` in `zh`/`en`**
- [ ] **Step 2: Run `flutter test test/library_playlists_and_favs_test.dart` to verify RED**
- [ ] **Step 3: Implement `add_to_playlist_dialog.dart`, update `track_row.dart`, expand `library_page.dart`, wire `onAddToPlaylist` in `search_page.dart` & `discover_page.dart`, and add ARB strings**
- [ ] **Step 4: Run `flutter gen-l10n && flutter analyze && flutter test` to verify GREEN**
- [ ] **Step 5: Commit on `feat/m2-parity-polish`**

---

### Task 4: Immersive Three-Tier YRC Karaoke Lyrics, ±200ms Offset & Dynamic Cover-Art Palette Extraction

**Files:**
- Create: `/home/mirror/Projects/bilibeats/lib/shared/shaders/cover_palette.dart` (lightweight dominant 4-color palette extractor from decoded cover `ImageProvider` with LRU cache, downscaled sampling, saturation/luminance clamping for legible dark ambient shader glow, and deterministic fallback to `BiliBeatsTokens.dark` palette; injectable decoder hook for pure unit tests)
- Modify: `/home/mirror/Projects/bilibeats/lib/shared/utils/lyrics_clock.dart` (add pure-Dart `karaokeWordProgress(LyricLine line, int effectiveMs)` helper mirroring `bilibeats_core::lyrics::karaoke_lit_char_count` and sub-word smooth fraction `[0.0, 1.0]` for 60fps shader/gradient sweep)
- Modify: `/home/mirror/Projects/bilibeats/lib/features/lyrics/lyrics_overlay.dart` (upgrade to 3-tier lyrics: YRC word-by-word karaoke sweep in Immersive/Standard mode when `line.words.isNotEmpty`, graceful line-level LRC fallback otherwise; ±200ms timing offset control bar `−200ms` / current offset / `+200ms` + reset calling `setLyricOffset`; dynamic `CoverPaletteExtractor` feeding smoothly interpolated 4-color palette into `FluidGlowBackground` in Immersive mode; fix M1 minor `lyricsAsync.hasValue` track-switch stale-lyrics lag; unify play/pause source of truth; optimize active-line rebuild scope so only the active/previous lines animate per frame)
- Modify: `/home/mirror/Projects/bilibeats/lib/app/shell_page.dart` (wrap background shell in `ExcludeFocus(excluding: _lyricsOpen)` while `LyricsOverlay` is open)
- Modify: `/home/mirror/Projects/bilibeats/lib/core/l10n/app_zh.arb` & `/home/mirror/Projects/bilibeats/lib/core/l10n/app_en.arb` (+ `flutter gen-l10n`)
- Create: `/home/mirror/Projects/bilibeats/test/cover_palette_and_yrc_test.dart`
- Modify: `/home/mirror/Projects/bilibeats/test/lyrics_overlay_test.dart`

**Interfaces:**
- Consumes: `LyricsDocument.{lines, offsetMs}`, `LyricLine.words` (`LyricWord.{startMs, durationMs, text}`), `BridgeSession.setLyricOffset`, `FluidGlowBackground`, `BiliBeatsTokens`.
- Produces:
  - `CoverPaletteExtractor` (`extract(String coverUrl)` -> `List<Color>` of length 4 with caching & fallback)
  - `karaokeWordProgress` / YRC sweep rendering + persisted ±200ms offset controls in `LyricsOverlay`.

- [ ] **Step 1: Write failing unit & widget tests in `test/cover_palette_and_yrc_test.dart` and `test/lyrics_overlay_test.dart` covering YRC word-by-word sweep progression across timestamps, ±200ms offset adjustment + reset calling `setLyricOffset`, cover-palette extraction + cache hit + error fallback to theme tokens, `ExcludeFocus` when overlay is open, and `960×640` overflow check**
- [ ] **Step 2: Run `flutter test test/cover_palette_and_yrc_test.dart test/lyrics_overlay_test.dart` to verify RED**
- [ ] **Step 3: Implement `cover_palette.dart`, extend `lyrics_clock.dart`, upgrade `lyrics_overlay.dart`, add `ExcludeFocus` in `shell_page.dart`, and add ARB strings**
- [ ] **Step 4: Run `flutter gen-l10n && flutter analyze && flutter test` to verify GREEN**
- [ ] **Step 5: Commit on `feat/m2-parity-polish`**

---

### Task 5: Personal Center (Listening Stats, Charts, Top 10 / Top 100) + SMS Login Tab

**Files:**
- Create: `/home/mirror/Projects/bilibeats/lib/features/profile/profile_page.dart` (Personal Center: summary stat cards — total listening time, total plays, unique tracks; custom-painted 7-day activity bar chart from `weeklyDailyCounts`; 4-segment time-of-day distribution bar from `timeDistributionPct` [Morning/Day/Evening/Night]; localized annual tag pills; tabbed playable Weekly Top 10 & All-Time Top 100 lists with play-count badges, Play All, enqueue, like, add-to-playlist; empty state when no plays yet)
- Modify: `/home/mirror/Projects/bilibeats/lib/features/auth/qr_login_dialog.dart` (add optional segmented mode switch: **QR Code** | **SMS Login** — country code `86` default + phone input + "Verify & Send SMS" invoking `startSmsCaptcha` -> `runSmsGeetest` -> `sendSmsCode` + 60s resend cooldown timer cancelled cleanly on close/dispose + SMS code input + `submitSmsLogin`; never log or echo phone/code/captcha_key in error messages)
- Modify: `/home/mirror/Projects/bilibeats/lib/app/shell_page.dart` (wire `Profile` tab into sidebar navigation with optional `profileBuilder` override)
- Modify: `/home/mirror/Projects/bilibeats/lib/core/l10n/app_zh.arb` & `/home/mirror/Projects/bilibeats/lib/core/l10n/app_en.arb` (+ `flutter gen-l10n`)
- Create: `/home/mirror/Projects/bilibeats/test/profile_and_sms_test.dart`

**Interfaces:**
- Consumes: `listeningStatsProvider`, `BridgeSession.{getListeningStats, startSmsCaptcha, runSmsGeetest, sendSmsCode, submitSmsLogin}`, `TrackRow`, `AddToPlaylistDialog`, `BiliBeatsTokens`.
- Produces:
  - `ProfilePage` (Personal Center stats & rankings)
  - Dual-mode QR + SMS login inside `QrLoginDialog` with strict secret redaction and timer cleanup.

- [ ] **Step 1: Write failing widget tests in `test/profile_and_sms_test.dart` covering `ProfilePage` stats summary, 7-day & time-of-day charts, annual tags, Weekly Top 10 / All-Time Top 100 playback, empty state, SMS login full flow (`startSmsCaptcha -> runSmsGeetest -> sendSmsCode -> submitSmsLogin`), cooldown timer cleanup on close, secret redaction in SMS errors, and responsive `960×640`/`1280×800` in `zh`/`en`**
- [ ] **Step 2: Run `flutter test test/profile_and_sms_test.dart` to verify RED**
- [ ] **Step 3: Implement `profile_page.dart`, add SMS tab to `qr_login_dialog.dart`, wire `Profile` tab in `shell_page.dart`, and add ARB strings**
- [ ] **Step 4: Run `flutter gen-l10n && flutter analyze && flutter test` to verify GREEN**
- [ ] **Step 5: Commit on `feat/m2-parity-polish`**

---

### Task 6: Linux MPRIS 2.2 (`zbus`), Desktop Keyboard Shortcuts & M2 End-to-End Verification

**Files:**
- Modify: `/home/mirror/Projects/bilibeats/rust/crates/engine/Cargo.toml` (add `[target.'cfg(target_os = "linux")'.dependencies] zbus = { version = "5", default-features = false, features = ["tokio"] }` — verify zero OpenSSL introduced in `Cargo.lock`)
- Create: `/home/mirror/Projects/bilibeats/rust/crates/engine/src/mpris.rs` (`#[cfg(target_os = "linux")]` `org.mpris.MediaPlayer2` + `org.mpris.MediaPlayer2.Player` over Session D-Bus via `zbus`; owns `org.mpris.MediaPlayer2.BiliBeats`; maps `PlaybackStatus`, `Metadata` (`xesam:title`, `xesam:artist`, `mpris:artUrl`, `mpris:length`, `mpris:trackid`), `LoopStatus`, `Shuffle`, `Volume`, `Position`, and handles `Play`/`Pause`/`PlayPause`/`Stop`/`Next`/`Previous`/`Seek`/`SetPosition`; gracefully no-ops with a warning if Session D-Bus is absent; stops cleanly when `AppService` shuts down)
- Modify: `/home/mirror/Projects/bilibeats/rust/crates/engine/src/lib.rs` & `/home/mirror/Projects/bilibeats/rust/crates/engine/src/app_service.rs` (spawn & sync MPRIS bridge on Linux when `AppService` is constructed for production paths; keep `new_for_test` D-Bus-free unless explicitly tested; add unit tests for MPRIS metadata/loop/status mapping & clean shutdown)
- Modify: `/home/mirror/Projects/bilibeats/lib/app/shell_page.dart` (add global desktop keyboard shortcuts via `CallbackShortcuts`/`Shortcuts` guarded so `EditableText` focus is never hijacked: `Space` play/pause, `Ctrl+F`/`Cmd+F` focus search bar, `Ctrl+ArrowRight`/`Cmd+ArrowRight` next track, `Ctrl+ArrowLeft`/`Cmd+ArrowLeft` prev track, `L` toggle lyrics overlay, `Q` toggle queue drawer, `Esc` close overlays)
- Modify: `/home/mirror/Projects/bilibeats/lib/app/app.dart` (restore saved queue snapshot on startup alongside `restoreSession()` without auto-playing)
- Create: `/home/mirror/Projects/bilibeats/test/shortcuts_and_m2_integration_test.dart`
- Create: `/home/mirror/Projects/bilibeats/docs/superpowers/reports/2026-12-30-m2-parity-report.md`

**Interfaces:**
- Consumes: `AppService` state/queue/clock subscribers and playback commands (`toggle_pause`, `next_track`, `prev_track`, `seek_ms`, `set_volume`, `set_play_mode`, `stop_playback`); `BiliBeatsShell` focus/overlay controls.
- Produces:
  - Live Linux MPRIS 2.2 service (`org.mpris.MediaPlayer2.BiliBeats`) independent of tray host availability
  - Full desktop keyboard shortcut handling & startup queue restoration
  - Comprehensive M2 verification report (`docs/superpowers/reports/2026-12-30-m2-parity-report.md`).

- [ ] **Step 1: Write failing Rust unit tests for MPRIS metadata/state/loop/position mapping in `rust/crates/engine/src/mpris.rs` and failing Flutter tests in `test/shortcuts_and_m2_integration_test.dart` covering keyboard shortcuts (firing outside text fields, ignored inside search/SMS `TextField`), startup queue restoration (paused/idle), and full 5-tab shell navigation**
- [ ] **Step 2: Run targeted Rust & Flutter tests to verify RED**
- [ ] **Step 3: Implement `mpris.rs`, wire into `app_service.rs`, add keyboard shortcuts in `shell_page.dart` & queue restore in `app.dart`**
- [ ] **Step 4: Run full M2 acceptance verification (`cargo test --workspace`, `cargo clippy --workspace --all-targets -- -D warnings`, `flutter clean && flutter pub get && flutter gen-l10n && flutter analyze && flutter test -r expanded`, `flutter build linux --release`, `nm -D` zero `_Unwind_`, `Cargo.lock` zero OpenSSL, Wayland smoke launch verifying `org.mpris.MediaPlayer2.BiliBeats` registration on Session D-Bus + cold-start/RSS/CPU metrics) and write `docs/superpowers/reports/2026-12-30-m2-parity-report.md`**
- [ ] **Step 5: Commit on `feat/m2-parity-polish`**
