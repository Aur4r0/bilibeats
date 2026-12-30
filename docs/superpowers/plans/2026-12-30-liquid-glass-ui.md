# BiliBeats Liquid Glass Visual System Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Transform BiliBeats's desktop UI into a unified Apple macOS Tahoe / iOS 26–inspired **Floating Liquid Glass Islands** visual system (shared `BackdropGroup` blur, directional Fresnel specular borders, full-window ambient cover-glow canvas, scroll-under floating sidebar/top capsules/bottom `PlayerBar`/right `QueueDrawer`, and unified Liquid Glass modals and `LyricsOverlay` controls) with zero Rust/FRB changes and full Light/Dark/three-tier `motionMode` support.

**Architecture:** Introduce Liquid Glass design tokens in `BiliBeatsTokens`, build three cohesive UI primitives (`LiquidGlassSurface`, `AmbientGlassCanvas`, `BiliBeatsShellInsets`), refactor `BiliBeatsShell` into a layered `BackdropGroup` + `Stack` where full-bleed content scrolls underneath floating glass islands, and unify `PlayerBar`, `QueueDrawer`, `LyricsOverlay`, and all modal dialogs onto `LiquidGlassSurface`.

**Tech Stack:** Flutter 3.50+ Desktop (`BackdropGroup`, `BackdropFilter.grouped`, `CustomPainter`), Dart, `flutter_riverpod`, `CoverPaletteExtractor`, `BiliBeatsTokens`, `AppLocalizations` (`zh_CN` / `en`).

**Spec:** `/home/mirror/Projects/bilibeats/docs/superpowers/specs/2026-12-30-liquid-glass-design.md`

## Global Constraints

- Work strictly inside `/home/mirror/Projects/bilibeats` on branch `feat/liquid-glass-ui` (split from `main`); never mutate `/home/mirror/Projects/bilimusic`.
- Pure Flutter UI/Design System enhancement: **do NOT modify `rust/`, `lib/core/bridge/`, or `rust_builder/cargokit/`**.
- All colors, glass opacities, specular rims, radii, margins, and blur sigmas must come from `lib/core/design_system/tokens.dart` (zero hardcoded palette hexes inside feature/shared widgets).
- Preserve WCAG AA ≥ 4.5:1 text contrast in both Light and Dark themes on every glass island, pill, nav item, toast, and dialog (including ≥ 14:1 on `_LyricOffsetBar` in `LyricsOverlay`).
- Three-tier `motionMode` behavior:
  - `immersive`: `BackdropFilter.grouped` / `BackdropFilter` live blur + per-track `CoverPaletteExtractor` `AmbientGlassCanvas` with 420ms crossfade (stopping at `1.0`, zero idle ticks).
  - `standard`: Live glass blur + static theme-accent wash (skips cover palette decode; zero animation ticks).
  - `reduced`: Zero `BackdropFilter` blur (uses high-contrast `glassFillDense`) + static theme wash + zero animation ticks.
- Preserve all existing widget `Key`s, `BiliBeatsShell` optional builder hooks, keyboard shortcuts, and `ExcludeFocus` behavior; `BiliBeatsShellInsets.of(context)` defaults to `EdgeInsets.zero` when pages mount standalone outside `BiliBeatsShell`.
- Responsive layout must remain completely overflow-free at BOTH `960×640` and `1280×800` in BOTH `zh` and `en` across Light & Dark themes and all 3 `motionMode` values.
- Maintain steady post-Discover Wayland RSS ≤ 250 MiB and steady idle CPU ≤ 1%.

## Review Focus

1. **`PlayerBar` compact width (`724px`) at `960×640`:** Floating `PlayerBar` aligned to the content column (`left: sidebarWidth + 24, right: 16`) gets `724px` at `960×640` (`sidebarCompactWidth = 196`); transport, seek slider, artwork/title, volume, and lyrics/queue buttons must render without `RenderFlex` overflow in both `zh` and `en` (pinned in Task 2).
2. **`LyricsOverlay` + floating dark `PlayerBar` z-order & Light-mode legibility:** When `_lyricsOpen == true` in Light app theme, `LyricsOverlay` must cover the full window behind `PlayerBar` with zero white edge gap, `LyricsOverlay` bottom content must clear the `100px` bottom dock inset, and `PlayerBar` must switch to `LiquidGlassVariant.darkOverlay` + dark `Theme` so all icons/text/sliders stay crisp dark-mode legible (pinned in Task 2 & Task 3).
3. **`reduced` motion zero-blur & zero-tick guarantee:** When `motionMode == 'reduced'`, `LiquidGlassSurface` must mount zero `BackdropFilter` widgets and `AmbientGlassCanvas` must schedule zero animation frames (pinned in Task 1 & Task 2).
4. **Scroll-under reachability & hit-testing:** First headers and last rows across `DiscoverPage`, `SearchPage`, `LibraryPage`, `ProfilePage`, and `SettingsPage` must remain fully reachable and tappable (not trapped behind the floating top bar or floating `PlayerBar`), and clicks on floating glass islands must never fall through to underlying scrolled items (pinned in Task 2).
5. **Modal dialog glass contrast & scroll safety at `960×640`:** `QrLoginDialog` (QR + SMS tabs), `AddToPlaylistDialog`, `_AccountDialog`, `_PlaylistNameDialog`, and `_DeletePlaylistDialog` wrapped in `LiquidGlassSurface(variant: modal, useBackdropGroup: false)` must stay legible and overflow-free at `960×640` in both Light & Dark themes (pinned in Task 3).

---

### Task 1: Liquid Glass Tokens, `LiquidGlassSurface`, `AmbientGlassCanvas` & `BiliBeatsShellInsets`

**Files:**
- Modify: `/home/mirror/Projects/bilibeats/lib/core/design_system/tokens.dart` (add Liquid Glass tokens `glassFill`, `glassFillDense`, `glassFillSubtle`, `glassSpecularTop`, `glassSpecularBottom`, `glassInnerGlow`, `glassShadow` wired into `copyWith` & `lerp`, plus `BiliBeatsLayout` floating island constants `islandMargin`, `islandRadius`, `dockRadius`, `capsuleHeight`, `glassBlurSigma`, `glassBlurSigmaLight`)
- Create: `/home/mirror/Projects/bilibeats/lib/shared/widgets/liquid_glass_surface.dart` (`LiquidGlassVariant { island, capsule, modal, darkOverlay }`, `LiquidGlassSurface`, `_LiquidGlassBorderPainter` diagonal Fresnel highlight stroke, `BackdropFilter.grouped` vs standalone `BackdropFilter` vs zero-blur `reduced` fallback)
- Create: `/home/mirror/Projects/bilibeats/lib/shared/widgets/ambient_glass_canvas.dart` (`AmbientGlassCanvas` watching `queueSnapshotProvider` + `appPreferencesProvider`, per-track `CoverPaletteExtractor` in `immersive` with 420ms crossfade stopping at `1.0`, static theme wash with 0 ticks & 0 extractor calls in `standard` and `reduced`, stale-extraction generation guard)
- Create: `/home/mirror/Projects/bilibeats/lib/shared/widgets/shell_insets.dart` (`BiliBeatsShellInsets` `InheritedWidget` exposing `EdgeInsets insets`, `of(BuildContext)` returning `EdgeInsets.zero` if absent)
- Create: `/home/mirror/Projects/bilibeats/test/liquid_glass_surface_test.dart`

**Interfaces:**
- Consumes: `BiliBeatsTokens`, `appPreferencesProvider`, `queueSnapshotProvider`, `coverPaletteExtractorProvider`, `CoverPaletteExtractor`.
- Produces:
  - `BiliBeatsTokens.{glassFill, glassFillDense, glassFillSubtle, glassSpecularTop, glassSpecularBottom, glassInnerGlow, glassShadow}`
  - `BiliBeatsLayout.{islandMargin, islandRadius, dockRadius, capsuleHeight, glassBlurSigma, glassBlurSigmaLight}`
  - `LiquidGlassSurface({super.key, required Widget child, LiquidGlassVariant variant = LiquidGlassVariant.island, BorderRadius? borderRadius, EdgeInsetsGeometry? padding, bool useBackdropGroup = true, bool? reducedMotion, bool showShadow = true})`
  - `AmbientGlassCanvas({super.key, CoverPaletteExtractor? paletteExtractor})`
  - `BiliBeatsShellInsets({super.key, required EdgeInsets insets, required Widget child})` + `BiliBeatsShellInsets.of(BuildContext context) -> EdgeInsets`

- [ ] **Step 1: Write failing unit & widget tests in `test/liquid_glass_surface_test.dart` covering glass tokens (`copyWith`/`lerp` + WCAG AA contrast of `textPrimary` over `glassFill`/`glassFillDense` composited on Light & Dark canvases), `LiquidGlassSurface` variants (`BackdropFilter` present in `immersive`/`standard`, zero `BackdropFilter` in `reduced`, `darkOverlay` forcing dark tokens in Light theme), `AmbientGlassCanvas` (calls `CoverPaletteExtractor` in `immersive`, skips extractor & schedules 0 frames in `standard`/`reduced`, ignores stale extraction on track switch), and `BiliBeatsShellInsets.of` default `EdgeInsets.zero` vs provided insets**
- [ ] **Step 2: Run `flutter test test/liquid_glass_surface_test.dart` to verify RED**
- [ ] **Step 3: Implement `tokens.dart` additions, `liquid_glass_surface.dart`, `ambient_glass_canvas.dart`, and `shell_insets.dart`**
- [ ] **Step 4: Run `flutter analyze && flutter test` to verify GREEN**
- [ ] **Step 5: Commit on `feat/liquid-glass-ui`**

---

### Task 2: Floating Island Shell, Floating `PlayerBar`, Floating `QueueDrawer` & Scroll-Under Content Insets

**Files:**
- Modify: `/home/mirror/Projects/bilibeats/lib/app/shell_page.dart` (refactor `BiliBeatsShell` into `BackdropGroup` + layered `Stack`: Layer 0 `AmbientGlassCanvas`, Layer 1 full-bleed `IndexedStack` wrapped in `BiliBeatsShellInsets(top: 68, bottom: 100)`, Layer 2 floating rounded left `_Sidebar` island (`left: 12, top: 12, bottom: 12`, `radius: 20`, high-contrast active nav glass pill), Layer 3 floating top Search capsule + Utility capsule (`left: sidebarWidth + 24, right: 16, top: 12`, height `44`), Layer 4 floating right `QueueDrawer` (`right: 12, top: 68, bottom: 100`), Layer 5 full-bleed `LyricsOverlay` behind Layer 6 with `ExcludeFocus` on Layers 1–4, Layer 6 floating bottom `PlayerBar` (`left: sidebarWidth + 24, right: 16, bottom: 12` normally; `left: 24, right: 24, bottom: 12` + dark `Theme` when `_lyricsOpen == true`), Layer 7 floating `_ToastBanner` at `bottom: 108` with subtle specular border)
- Modify: `/home/mirror/Projects/bilibeats/lib/shared/widgets/player_bar.dart` (replace flush `BackdropFilter` container with `LiquidGlassSurface(variant: isLyricsOpen ? darkOverlay : island, borderRadius: dockRadius)`, ensure compact layout fits cleanly inside `724px` width at `960×640` with zero overflow in `zh` and `en`)
- Modify: `/home/mirror/Projects/bilibeats/lib/shared/widgets/queue_drawer.dart` (replace flush side `BackdropFilter` with `LiquidGlassSurface(variant: island, borderRadius: islandRadius)`)
- Modify: `/home/mirror/Projects/bilibeats/lib/features/discover/discover_page.dart`, `/home/mirror/Projects/bilibeats/lib/features/search/search_page.dart`, `/home/mirror/Projects/bilibeats/lib/features/library/library_page.dart`, `/home/mirror/Projects/bilibeats/lib/features/profile/profile_page.dart`, `/home/mirror/Projects/bilibeats/lib/features/settings/settings_page.dart` (consume `BiliBeatsShellInsets.of(context)` so content starts cleanly below the floating top capsules and scrolls underneath the floating `PlayerBar` without clipping first headers or last items)
- Create: `/home/mirror/Projects/bilibeats/test/floating_shell_layout_test.dart`
- Modify: existing tests in `test/shell_and_theme_test.dart` / `test/library_playlists_and_favs_test.dart` ONLY if any layout geometry assertion assumed flush docked bars

**Interfaces:**
- Consumes: `LiquidGlassSurface`, `AmbientGlassCanvas`, `BiliBeatsShellInsets`, `BiliBeatsTokens`, `BiliBeatsLayout`.
- Produces:
  - Floating Liquid Glass Island `BiliBeatsShell` with shared `BackdropGroup`, scroll-under content stage, floating `PlayerBar` (morphing symmetrically to dark glass when `_lyricsOpen == true`), and floating `QueueDrawer`.

- [ ] **Step 1: Write failing widget tests in `test/floating_shell_layout_test.dart` covering floating island layering (`BackdropGroup`, `AmbientGlassCanvas`, `LiquidGlassSurface` on sidebar/top capsules/`PlayerBar`/`QueueDrawer`), `LyricsOverlay` open morphing `PlayerBar` to centered dark glass while remaining tappable in Light theme, zero `BackdropFilter` under `motionMode == 'reduced'`, scroll-under reachability (last item scrollable above floating `PlayerBar`), and overflow-free rendering across all 5 tabs + `QueueDrawer` at `960×640` and `1280×800` in both `zh`/`en` and Light/Dark**
- [ ] **Step 2: Run `flutter test test/floating_shell_layout_test.dart` to verify RED**
- [ ] **Step 3: Refactor `shell_page.dart`, update `player_bar.dart` and `queue_drawer.dart`, and wire `BiliBeatsShellInsets.of(context)` into all 5 feature pages**
- [ ] **Step 4: Run `flutter analyze && flutter test` to verify GREEN (all 161+ existing tests + new floating shell tests)**
- [ ] **Step 5: Commit on `feat/liquid-glass-ui`**

---

### Task 3: Unified Liquid Glass Modals, `LyricsOverlay` Glass Controls & End-to-End Verification

**Files:**
- Modify: `/home/mirror/Projects/bilibeats/lib/features/auth/qr_login_dialog.dart` (wrap dialog body in transparent `Dialog` + `LiquidGlassSurface(variant: modal, useBackdropGroup: false, borderRadius: islandRadius)`, tune `showDialog` `barrierColor` for subtle glass backdrop visibility)
- Modify: `/home/mirror/Projects/bilibeats/lib/shared/widgets/add_to_playlist_dialog.dart` (upgrade dialog container to `LiquidGlassSurface(variant: modal, useBackdropGroup: false, borderRadius: islandRadius)` and tuned `barrierColor`)
- Modify: `/home/mirror/Projects/bilibeats/lib/app/shell_page.dart` (`_AccountDialog` -> `LiquidGlassSurface(variant: modal, useBackdropGroup: false)` + tuned `barrierColor`)
- Modify: `/home/mirror/Projects/bilibeats/lib/features/library/library_page.dart` (`_PlaylistNameDialog` & `_DeletePlaylistDialog` -> `LiquidGlassSurface(variant: modal, useBackdropGroup: false)` + tuned `barrierColor`)
- Modify: `/home/mirror/Projects/bilibeats/lib/features/lyrics/lyrics_overlay.dart` (upgrade `_LyricOffsetBar`, close button, translation toggle pill, and compact transport controls to `LiquidGlassSurface(variant: darkOverlay, useBackdropGroup: false)` while preserving ≥ 14:1 contrast on non-zero offset text and adding bottom safe clearance `BiliBeatsShellInsets.of(context).bottom` / `100px` when mounted in shell so content never collides with the floating dark `PlayerBar`)
- Create: `/home/mirror/Projects/bilibeats/test/liquid_glass_modals_and_lyrics_test.dart`
- Create: `/home/mirror/Projects/bilibeats/docs/superpowers/reports/2026-12-30-liquid-glass-report.md`

**Interfaces:**
- Consumes: `LiquidGlassSurface`, `LiquidGlassVariant.{modal, darkOverlay}`, `BiliBeatsShellInsets`, `BiliBeatsTokens`.
- Produces:
  - Unified Liquid Glass styling across every modal dialog and `LyricsOverlay` control, plus verified Release build and Wayland RSS/CPU report.

- [ ] **Step 1: Write failing widget tests in `test/liquid_glass_modals_and_lyrics_test.dart` covering `LiquidGlassSurface(variant: modal)` on `QrLoginDialog` (QR + SMS), `AddToPlaylistDialog`, `_AccountDialog`, and playlist CRUD dialogs (including zero `BackdropFilter` in `reduced` motion and overflow-free rendering at `960×640` in Light/Dark `zh`/`en`), plus `LyricsOverlay` `darkOverlay` glass controls, bottom clearance above floating `PlayerBar`, and preserved WCAG AAA contrast on non-zero offset pill**
- [ ] **Step 2: Run `flutter test test/liquid_glass_modals_and_lyrics_test.dart` to verify RED**
- [ ] **Step 3: Upgrade all 5 modal dialogs and `LyricsOverlay` controls to `LiquidGlassSurface`**
- [ ] **Step 4: Run full verification (`flutter analyze`, `flutter test -r expanded`, `cd rust && cargo test --workspace --quiet`, `flutter build linux --release`, Wayland Release smoke launch verifying steady post-Discover RSS ≤ 250 MiB, idle CPU ≤ 1%, live MPRIS, and zero crashes) and write `docs/superpowers/reports/2026-12-30-liquid-glass-report.md`**
- [ ] **Step 5: Commit on `feat/liquid-glass-ui`**
