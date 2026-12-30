# BiliBeats Liquid Glass Visual System Design

**Date:** 2026-12-30  
**Target Repository:** `/home/mirror/Projects/bilibeats` (post-M2 `main` @ `11668e9`)  
**Status:** Approved (2026-12-30)

---

## 1. Intent & Why

BiliBeats M2 achieved functional parity with BiliTune and strong engineering hygiene (`187` Rust + `161` Flutter tests, `246.2 MiB` steady RSS, `0.40%` idle CPU), but its desktop shell still uses flush, mostly opaque surfaces (`bgSidebar`, `bgCanvas`, docked bottom `PlayerBar`). Because scrolling content does not pass underneath the chrome, existing `BackdropFilter` layers blur solid backgrounds rather than delivering a living translucent feel.

This upgrade transforms BiliBeats into a unified **Apple macOS Tahoe / iOS 26–inspired "Floating Liquid Glass Islands"** desktop aesthetic:
- Floating rounded-corner glass sidebar, floating capsule search/utility top bar, floating dock `PlayerBar`, floating right `QueueDrawer`, glass pill controls inside `LyricsOverlay`, and unified Liquid Glass modals.
- Full-bleed content scrolling underneath the floating top capsule and floating bottom `PlayerBar` so album covers, cards, and tracks softly bleed through the translucent glass.
- A whisper-quiet full-window **Ambient Cover-Glow Canvas** derived from the active track's cover palette (reusing `CoverPaletteExtractor`), crossfading smoothly only on track change with **zero per-frame redraws** while playing or idle.

---

## 2. Goals, Non-Goals & Anti-Goals

### Goals
- **Unified Liquid Glass Material (`LiquidGlassSurface`):** Shared GPU blur via Flutter 3.50 `BackdropGroup` + `BackdropFilter.grouped`, multi-stop translucent glass tint, top specular sheen, custom-painted directional Fresnel refraction border (bright top-left specular catchlight fading softly to bottom-right), subtle inner rim highlight, and elevated floating drop shadow.
- **Floating Island Desktop Shell:**
  - Left floating rounded sidebar (`radius: 20`, outer margin `12`) floating over the Ambient Cover-Glow Canvas.
  - Top floating capsule bar (centered/flexible glass search capsule + glass circular Theme/Locale utility capsules) floating over scrolling content.
  - Bottom floating dock `PlayerBar` (`radius: 22`, horizontal margin `16`, bottom margin `12`) floating over scrolling content, with crisp specular edge and active track glow.
  - Floating rounded `QueueDrawer` (`radius: 20`) inset cleanly on the right above the floating `PlayerBar`.
- **Unified Glass Across Overlays & Modals:** `LyricsOverlay` controls/pills (`_LyricOffsetBar`, close/translation pills, transport deck) and all dialogs (`QrLoginDialog`, `AddToPlaylistDialog`, `_AccountDialog`, `_PlaylistNameDialog`, `_DeletePlaylistDialog`) adopt `LiquidGlassSurface` variants.
- **Light & Dark Theme Parity + WCAG AA:** Hand-tuned Light Glass (bright frosted crystal with white specular rim and crisp dark ink) and Dark Glass (obsidian smoked glass with luminous pearl specular rim and crisp light ink) preserving WCAG AA ≥ 4.5:1 text contrast on every surface.
- **Three-Tier `motionMode` Matrix:**
  - `immersive`: Full `BackdropFilter.grouped` live glass blur + per-track `CoverPaletteExtractor` ambient cover-glow canvas with `420ms` smooth crossfade on track change.
  - `standard`: Keeps live `BackdropFilter.grouped` glass blur (preserving the core Liquid Glass look) + clean static theme-accent ambient wash (skips per-track cover palette extraction/decoding, matching `LyricsOverlay`'s `standard` tier).
  - `reduced`: Zero `BackdropFilter` blur (renders crisp high-contrast `glassFillDense` with the same floating island geometry and Fresnel border) + static theme wash + instant transitions (zero animation ticks).
- **Performance & Layout Discipline:** Maintain idle CPU ≤ 1%, steady post-Discover RSS ≤ 250 MiB, zero `RenderFlex` overflow at both `960×640` and `1280×800` in both `zh` and `en`, and zero regressions across all 161+ Flutter tests.

### Non-Goals
- No separate "Classic Flat vs Liquid Glass" theme toggle — Liquid Glass becomes BiliBeats's unified modern look (with `motionMode == 'reduced'` serving as the crisp zero-blur low-power fallback).
- No OS-native compositor window transparency (`transparent` GTK/Wayland window surface) — stays self-contained inside an opaque Flutter window so appearance is pixel-consistent across Fedora GNOME Wayland, Ubuntu, KDE, and macOS without compositor quirks.
- No custom GLSL UV-warping lens shader (`ImageFilter.shader`) in this pass.

### Anti-Goals (Failure Conditions)
- Muddy, illegible low-contrast text over scrolling colorful album art.
- Per-frame GPU blur storms or continuous background repaint ticks burning idle CPU > 1–2%.
- Clipped top headers or unreachable bottom rows hidden permanently behind the floating top bar or floating `PlayerBar`.
- Broken hit-testing where clicks on glass margins or behind floating islands trigger unintended elements.

---

## 3. Approaches Considered

| Approach | Summary | Trade-offs | Decision |
| :--- | :--- | :--- | :--- |
| **A. Shared `BackdropGroup` Blur + Optical Fresnel Specular Layer + Floating Island Shell** | Reuse Flutter 3.50 `BackdropGroup` / `BackdropFilter.grouped` for shared blur passes, overlay directional specular gradients + Fresnel border `CustomPainter` + ambient cover-glow canvas, and float chrome over padded full-bleed content. | **Pros:** 100% deterministic across Linux Wayland OpenGL ES Impeller, macOS Metal, and Flutter widget tests; low GPU/RAM overhead; crisp text contrast; effortless `reduced` motion fallback.<br>**Cons:** Simulates edge refraction optically via directional Fresnel highlights rather than geometrically warping background pixels. | **Selected by User** |
| **B. Full-UI Custom GLSL `ImageFilter.shader` Lens Refraction** | Custom `liquid_glass.frag` warping UV coordinates + RGB chromatic dispersion on every island edge. | **Pros:** True geometric pixel refraction at borders.<br>**Cons:** Cannot share `BackdropGroup` blur pass; significantly higher GPU bandwidth/RSS on Linux integrated GPUs; risks text aliasing and cross-backend inconsistency. | Rejected |
| **C. Hybrid A + `ImageFilter.shader` on `PlayerBar` Only** | Approach A everywhere plus optional lens shader only on `PlayerBar` in `immersive` mode. | **Pros:** Focal refraction on bottom dock.<br>**Cons:** Added shader/fallback complexity and slight visual mismatch between bottom dock and sidebar/top bar edges. | Rejected |

---

## 4. Detailed Architecture & Visual Specification

### 4.1 Design System Extensions (`lib/core/design_system/tokens.dart`)

Extend `BiliBeatsTokens` (wired cleanly through `copyWith` and `lerp`) with dedicated Liquid Glass material tokens:
- **Glass Fill & Specular Tokens:**
  - `glassFill` — primary floating island tint (`Light`: `Color(0xB8FFFFFF)` ~72% translucent white; `Dark`: `Color(0xA61A1A22)` ~65% smoked obsidian).
  - `glassFillDense` — denser glass for dialogs, queue drawer, and `reduced` motion fallback (`Light`: `Color(0xE8FBFBFD)`; `Dark`: `Color(0xE01C1C24)`).
  - `glassFillSubtle` — lighter pill/card glass for top search capsule, buttons, and lyrics pills (`Light`: `Color(0x9EFFFFFF)`; `Dark`: `Color(0x8822222C)`).
  - `glassSpecularTop` — bright top/top-left Fresnel specular highlight (`Light`: `Color(0xE6FFFFFF)`; `Dark`: `Color(0x4DFFFFFF)`).
  - `glassSpecularBottom` — subtle bottom-right counter-reflection (`Light`: `Color(0x4DFFFFFF)`; `Dark`: `Color(0x18FFFFFF)`).
  - `glassInnerGlow` — gentle inner top sheen gradient start (`Light`: `Color(0x52FFFFFF)`; `Dark`: `Color(0x1AFFFFFF)`).
  - `glassShadow` — deep soft floating island elevation shadow (`Light`: `Color(0x1F0F172A)`; `Dark`: `Color(0x66000000)`).
- **Layout Constants (`BiliBeatsLayout`):**
  - `islandMargin = 12.0` (outer breathing room around floating sidebar, top bar, queue drawer, and bottom dock)
  - `islandRadius = 20.0` (sidebar, drawer, dialogs)
  - `dockRadius = 22.0` (floating `PlayerBar` island)
  - `capsuleHeight = 44.0` (floating top bar capsule height)
  - `playerBarHeight = 76.0` (floating `PlayerBar` height)
  - `glassBlurSigma = 24.0` (primary floating islands)
  - `glassBlurSigmaLight = 18.0` (subtle pills/capsules)

### 4.2 Reusable `LiquidGlassSurface` Primitive (`lib/shared/widgets/liquid_glass_surface.dart`)

A single cohesive widget used across all glass chrome, overlays, and dialogs:
- **Variants (`LiquidGlassVariant`):**
  - `island` (sidebar, floating `PlayerBar`, `QueueDrawer`) — `glassFill`, `sigma: 24`, full Fresnel rim + top inner sheen + floating shadow.
  - `capsule` (top search bar, circular utility buttons, lyrics offset/action pills) — `glassFillSubtle`, `sigma: 18`, pill radius + crisp Fresnel rim + lighter shadow.
  - `modal` (dialogs: `QrLoginDialog`, `AddToPlaylistDialog`, `_AccountDialog`, playlist dialogs) — `glassFillDense`, `sigma: 28`, strong contrast readability + Fresnel rim + modal shadow.
  - `darkOverlay` (pills/controls inside `LyricsOverlay` which always sits over dark ambient glow) — uses `BiliBeatsTokens.dark` glass tokens regardless of app Light/Dark mode.
- **Rendering Stack:**
  1. Outer `DecoratedBox` with floating `BoxShadow` (`tokens.glassShadow` + subtle ambient lift shadow).
  2. `ClipRRect(borderRadius: ...)` clipping all interior layers crisply.
  3. Conditional blur: when `!reducedMotion`, wraps child in `BackdropFilter.grouped(filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma))` when `useBackdropGroup` is true (default for shell islands inside `BackdropGroup`), or standalone `BackdropFilter` for modals/overlays outside the shell group. When `reducedMotion` is true, omits `BackdropFilter` completely and uses `glassFillDense` for crisp high-contrast legibility.
  4. Translucent glass fill + subtle vertical inner-sheen `LinearGradient` (`glassInnerGlow` at top 0% → transparent by 42%).
  5. Foreground `CustomPaint` (`_LiquidGlassBorderPainter`) painting a `1.1px` `RRect` stroke with a diagonal `SweepGradient` / `LinearGradient` from `glassSpecularTop` (top-left) through subtle mid-tone to `glassSpecularBottom` (bottom-right), giving the signature liquid glass refractive edge without clipping inner widgets.
- **Motion Mode Binding:** Reads `appPreferencesProvider` (`motionMode`) via an optional override parameter (`bool? reducedMotion`) so unit tests and `LyricsOverlay` can control it directly without extra provider boilerplate (`immersive` & `standard` enable live blur; `reduced` disables blur and uses `glassFillDense`).

### 4.3 Full-Window Ambient Cover-Glow Canvas (`lib/shared/widgets/ambient_glass_canvas.dart`)

A whisper-quiet backdrop behind the entire `BiliBeatsShell` so the floating glass sidebar, top capsules, and bottom dock always have subtle depth even over clean whitespace:
- Watches `queueSnapshotProvider` for the current track's `coverUrl` and `appPreferencesProvider` for `motionMode`.
- In `immersive` mode, uses `CoverPaletteExtractor` (`coverPaletteExtractorProvider`) to derive soft ambient tint colors from the active track's cover art (falling back to soft theme-appropriate accent/neutral washes when idle or on failure). In `standard` and `reduced` modes, skips cover palette extraction and renders a clean static theme-accent wash.
- Renders a static multi-radial soft pastel wash (Light mode: very gentle ~8–14% pastel color blooms over `#F4F5F8`; Dark mode: deep muted ~18–26% atmospheric blooms over `#0A0B0F`) painted in a single `RepaintBoundary`.
- **Zero idle CPU:** Animates smoothly over `420ms` *only* when the track palette or theme changes in `immersive` mode (`AnimationController` stops immediately at `1.0`), and snaps instantly with zero ticks when `motionMode != 'immersive'`.

### 4.4 Floating Island Shell & Scroll-Under Insets (`lib/app/shell_page.dart`)

Refactor `BiliBeatsShell` layout from a rigid `Column`/`Row` into a layered `BackdropGroup` + `Stack`:
1. **Layer 0 — Full-Window `AmbientGlassCanvas`** (`Positioned.fill`).
2. **Layer 1 — Full-Bleed Content Stage (Right of Floating Sidebar):**
   - Positioned from `left: sidebarWidth + islandMargin` (leaving clean breathing space beside the floating sidebar, or full-bleed with left inset) and spanning the **entire window height (`top: 0, bottom: 0`)**!
   - Wraps the lazy `IndexedStack` in a new `BiliBeatsShellInsets` `InheritedWidget` providing:
     - `top`: `BiliBeatsLayout.islandMargin + BiliBeatsLayout.capsuleHeight + BiliBeatsLayout.islandMargin` (`68px`)
     - `bottom`: `BiliBeatsLayout.islandMargin + BiliBeatsLayout.playerBarHeight + BiliBeatsLayout.islandMargin` (`100px`)
   - Content pages consume `BiliBeatsShellInsets.of(context)` (defaulting to `EdgeInsets.zero` when mounted standalone in tests!):
     - `DiscoverPage`, `ProfilePage`, `SettingsPage`: add `insets.top` to top scroll padding and `insets.bottom` to bottom scroll padding so cards, charts, and rows scroll smoothly *underneath* both the floating top capsules and the floating `PlayerBar`!
     - `SearchPage`, `LibraryPage`: pad above their top mode/tab bar by `insets.top` so tabs stay clearly clickable below the floating search capsule, while their scrollable lists extend behind the floating `PlayerBar` with `insets.bottom` bottom padding!
3. **Layer 2 — Floating Left Sidebar Island:**
   - Positioned at `left: 12, top: 12, bottom: 12`, width `sidebarWidth` (`224` standard / `196` compact at `< 1080`).
   - Wrapped in `LiquidGlassSurface(variant: LiquidGlassVariant.island, borderRadius: 20)`.
   - Active nav item styled as a subtle glass pill (`accentSoft` fill + crisp `accent` icon + `textPrimary` label + faint inner highlight) so contrast stays ≥ 10:1.
4. **Layer 3 — Floating Top Capsule Bar:**
   - Positioned at `left: sidebarWidth + 24, right: 16, top: 12`, height `44`.
   - Split into two cohesive floating glass capsules (macOS Tahoe style):
     - Left/center flexible **Search Capsule** (`LiquidGlassSurface(variant: capsule, borderRadius: 999)`).
     - Right **Utility Capsule** (`LiquidGlassSurface(variant: capsule, borderRadius: 999)`) housing the Theme & Locale toggle buttons cleanly together.
5. **Layer 4 — Floating Right `QueueDrawer` Island:**
   - Positioned at `right: 12, top: 68, bottom: 100`, width `320` (slides/fades in cleanly without overlapping the top utility capsule or bottom `PlayerBar`).
   - Wrapped in `LiquidGlassSurface(variant: island, borderRadius: 20)`.
6. **Layer 5 — Full-Window `LyricsOverlay` (when open):**
   - Slides/fades in full-bleed (`Positioned.fill`) over Layers 0–4 so there is zero light-mode edge gap around its dark `FluidGlowBackground`, while keeping `ExcludeFocus(excluding: _lyricsOpen)` on Layers 1–4.
   - Adds `bottom: 100px` safe bottom padding inside `LyricsOverlay` so its content clears the floating `PlayerBar` dock cleanly.
7. **Layer 6 — Floating Bottom `PlayerBar` Dock (Always Accessible):**
   - Positioned at `left: sidebarWidth + 24, right: 16, bottom: 12` when `_lyricsOpen == false` (aligning cleanly with the floating top bar and content column, never colliding with the full-height floating left sidebar, leaving `724px` at `960×640`), and centered symmetrically (`left: 24, right: 24, bottom: 12`) when `_lyricsOpen == true`!
   - Wrapped in `LiquidGlassSurface(variant: _lyricsOpen ? LiquidGlassVariant.darkOverlay : LiquidGlassVariant.island, borderRadius: 22)` — when `LyricsOverlay` is open, `PlayerBar` seamlessly morphs into a dark liquid-glass dock floating directly over the glowing `FluidGlowBackground` (using `BiliBeatsTokens.dark` theme styling so icons/text/sliders remain crisp dark-mode legible even if the app is in Light theme), keeping seek, volume, play-mode, queue, and lyrics toggle accessible at all times!
8. **Layer 7 — Global Floating Toast Banner:**
   - Positioned above the floating `PlayerBar` (`bottom: 108`), styled with crisp glass specular border + high-contrast WCAG AA toast fill/foreground tokens (`>= 4.83:1`).

### 4.5 Unified Glass on Modals & `LyricsOverlay`
- **Dialogs:** Replace opaque `Dialog(backgroundColor: tokens.bgElevated)` containers in `QrLoginDialog`, `AddToPlaylistDialog`, `_AccountDialog`, `_PlaylistNameDialog`, and `_DeletePlaylistDialog` with `Dialog(backgroundColor: Colors.transparent, elevation: 0, child: LiquidGlassSurface(variant: modal, ...))` (with `barrierColor` tuned to `0x38000000` Light / `0x59000000` Dark so blurred backdrop remains subtly visible).
- **`LyricsOverlay`:** Upgrade `_LyricOffsetBar`, close button, translation toggle pill, and compact transport controls container to `LiquidGlassSurface(variant: darkOverlay, useBackdropGroup: false)` while keeping the ≥ 14:1 contrast verified in M2.

---

## 5. Builder Calls & Constraints
- **`LyricsOverlay` + Floating `PlayerBar` Z-Order (Builder Call):** `LyricsOverlay` fills the full window behind Layer 6 (`PlayerBar`), and `PlayerBar` stays accessible while automatically switching to dark liquid-glass styling (`LiquidGlassVariant.darkOverlay` + dark `Theme`) whenever `_lyricsOpen == true` — preserving seek, volume, play-mode, and queue controls with zero Light-mode border clash.
- **Three-Tier `motionMode` Mapping (Builder Call):** `immersive` = live blur + cover-art ambient glow; `standard` = live blur + static theme wash (no extra cover decode); `reduced` = zero blur (`glassFillDense`) + static theme wash + zero animation ticks.
- **Shell `PlayerBar` alignment:** Aligning the floating `PlayerBar` to the content column (`left: sidebarWidth + 24, right: 16`) avoids colliding with the floating left sidebar's bottom user profile chip and keeps `960×640` compact width (`724px`) comfortably overflow-free. (At `724px`, verify `PlayerBar` compact layout adapts cleanly without overflow!)
- **Backward compatibility for tests:** Keep all existing `Key`s, `BiliBeatsShell` optional builder hooks, and keyboard shortcuts untouched; `BiliBeatsShellInsets.of(context)` defaults to `EdgeInsets.zero` outside `BiliBeatsShell`.
- **No Rust/FRB changes required:** Pure Flutter UI/Design System enhancement (zero changes to `rust/` or `bilibeats-bridge`).
- **Verification Gate:** Full `flutter analyze`, full `flutter test` (161+ existing + new Liquid Glass unit/widget/contrast/overflow tests at `960×640` and `1280×800` in both `zh` and `en`, Light & Dark, `immersive` / `standard` / `reduced`), clean `flutter build linux --release`, and live Wayland smoke test confirming steady RSS ≤ 250 MiB and idle CPU ≤ 1%.
