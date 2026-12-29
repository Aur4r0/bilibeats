import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FragmentProgram;

import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/bridge/api.dart';
import '../../core/bridge/app_providers.dart';
import '../../core/bridge/bridge_session.dart';
import '../../core/design_system/tokens.dart';
import '../../core/l10n/generated/app_localizations.dart';
import '../../shared/shaders/fluid_glow_background.dart';
import '../../shared/utils/local_toast.dart';
import '../../shared/utils/lyrics_clock.dart';
import '../../shared/widgets/artwork_image.dart';

/// Returns the active lyric line index for [positionMs] adjusted by [offsetMs],
/// matching `bilibeats_core::lyrics::active_lyric_index`.
int? activeLyricIndex(List<LyricLine> lines, int positionMs, int offsetMs) {
  if (lines.isEmpty) {
    return null;
  }
  final effectivePos = math.max(0, positionMs + offsetMs);
  for (var i = lines.length - 1; i >= 0; i--) {
    if (lines[i].timeMs.toInt() <= effectivePos) {
      return i;
    }
  }
  return null;
}

/// Full-screen Apple Music–style Now Playing lyrics overlay driven by a local
/// [Ticker] and [LyricsClock] interpolating Rust [PlaybackClockAnchor] updates.
///
/// The background uses [FluidGlowBackground], honoring `AppPreferences.motionMode`
/// and freezing immediately when paused, idle, hidden, or set to `'reduced'`.
/// Closing or unmounting the overlay disposes its internal [Ticker] cleanly.
class LyricsOverlay extends ConsumerStatefulWidget {
  const LyricsOverlay({
    super.key,
    required this.onClose,
    this.glowProgramOverride,
    this.glowProgramLoader,
    @visibleForTesting this.elapsedNowOverride,
  });

  static const closeButtonKey = ValueKey<String>('lyrics_overlay_close');
  static const translationToggleKey = ValueKey<String>(
    'lyrics_overlay_translation_toggle',
  );
  static const likeButtonKey = ValueKey<String>('lyrics_overlay_like');
  static const prevButtonKey = ValueKey<String>('lyrics_overlay_prev');
  static const playPauseButtonKey = ValueKey<String>(
    'lyrics_overlay_play_pause',
  );
  static const nextButtonKey = ValueKey<String>('lyrics_overlay_next');
  static const emptyStateKey = ValueKey<String>('lyrics_overlay_empty_state');

  static Key lineKey(int index) => ValueKey<String>('lyrics_line_$index');
  static Key translationTextKey(int index) =>
      ValueKey<String>('lyrics_translation_$index');

  final VoidCallback onClose;
  final FragmentProgram? glowProgramOverride;
  final Future<FragmentProgram> Function()? glowProgramLoader;

  /// Optional monotonic elapsed-time source used for deterministic lifecycle
  /// catch-up tests.
  final Duration Function()? elapsedNowOverride;

  @override
  ConsumerState<LyricsOverlay> createState() => _LyricsOverlayState();
}

class _LyricsOverlayState extends ConsumerState<LyricsOverlay>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const _clock = LyricsClock();

  final _scrollController = ScrollController();
  final _stopwatch = Stopwatch()..start();
  late final Ticker _ticker;

  PlaybackClockAnchor _anchor = PlaybackClockAnchor(
    positionMs: BigInt.zero,
    durationMs: null,
    monotonicAnchorMs: BigInt.zero,
    isPlaying: false,
    playbackRate: 1.0,
  );
  Duration _lastTickerElapsed = Duration.zero;
  Duration _anchorTickerElapsed = Duration.zero;
  Duration? _hiddenAt;
  int _accumulatedHiddenMs = 0;

  LyricsDocument? _lyrics;
  List<GlobalKey> _lineKeys = const [];
  int? _activeLineIndex;
  String? _activeTrackKey;
  bool _showTranslations = true;
  bool _scrollScheduled = false;
  AppLifecycleState _lifecycleState = AppLifecycleState.resumed;

  bool get _isVisible => _lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    _lifecycleState =
        WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);

    _ticker = createTicker(_onTick);

    _activeTrackKey = _trackKeyFor(ref.read(queueSnapshotProvider).value);
    _syncLyricsDocument(ref.read(currentLyricsProvider).value, notify: false);
    final initialAnchor = ref.read(clockAnchorProvider).value;
    if (initialAnchor != null) {
      _applyAnchor(initialAnchor, notify: false);
    } else {
      _recomputeActiveLine(notify: false, scrollOnChange: false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Duration _now() => widget.elapsedNowOverride?.call() ?? _stopwatch.elapsed;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final wasVisible = _isVisible;
    _lifecycleState = state;
    final nowVisible = _isVisible;

    if (wasVisible && !nowVisible && _anchor.isPlaying) {
      final deltaMs = (_lastTickerElapsed - _anchorTickerElapsed).inMilliseconds;
      _accumulatedHiddenMs += deltaMs < 0 ? 0 : deltaMs;
      _hiddenAt = _now();
      _stopTicker();
      return;
    }

    if (!wasVisible && nowVisible) {
      final hiddenAt = _hiddenAt;
      _hiddenAt = null;
      if (hiddenAt != null && _anchor.isPlaying) {
        final hiddenDeltaMs = (_now() - hiddenAt).inMilliseconds;
        _accumulatedHiddenMs += hiddenDeltaMs < 0 ? 0 : hiddenDeltaMs;
      }
      _syncTicker();
      _recomputeActiveLine(notify: true, scrollOnChange: true);
    }
  }

  void _stopTicker() {
    if (_ticker.isActive) {
      _ticker.stop();
    }
    _lastTickerElapsed = Duration.zero;
    _anchorTickerElapsed = Duration.zero;
  }

  void _syncTicker() {
    final shouldTick = _anchor.isPlaying && _isVisible;
    if (shouldTick) {
      if (!_ticker.isActive) {
        _lastTickerElapsed = Duration.zero;
        _anchorTickerElapsed = Duration.zero;
        unawaited(_ticker.start());
      }
    } else {
      _stopTicker();
    }
  }

  int _interpolatedMs(Duration tickerElapsed) {
    final deltaMs = (tickerElapsed - _anchorTickerElapsed).inMilliseconds;
    final elapsedSinceAnchorMs =
        _accumulatedHiddenMs + (deltaMs < 0 ? 0 : deltaMs);
    final nowMonotonicMs =
        _anchor.monotonicAnchorMs.toInt() + elapsedSinceAnchorMs;
    return _clock.interpolatedPositionMs(_anchor, nowMonotonicMs);
  }

  void _onTick(Duration elapsed) {
    if (!mounted) {
      return;
    }
    _lastTickerElapsed = elapsed;
    final nextPos = _interpolatedMs(elapsed);
    final nextIndex = _computeActiveIndex(nextPos);
    if (nextIndex != _activeLineIndex) {
      setState(() => _activeLineIndex = nextIndex);
      _scheduleScrollToActive(nextIndex);
    }
  }

  int? _computeActiveIndex(int positionMs) {
    final doc = _lyrics;
    if (doc == null || doc.lines.isEmpty) {
      return null;
    }
    return activeLyricIndex(doc.lines, positionMs, doc.offsetMs.toInt());
  }

  void _recomputeActiveLine({
    required bool notify,
    required bool scrollOnChange,
    bool forceScroll = false,
  }) {
    final nextPos = _interpolatedMs(_lastTickerElapsed);
    final nextIndex = _computeActiveIndex(nextPos);
    final changed = nextIndex != _activeLineIndex;
    if (!changed && !forceScroll) {
      return;
    }
    if (notify && mounted) {
      setState(() => _activeLineIndex = nextIndex);
    } else {
      _activeLineIndex = nextIndex;
    }
    if (scrollOnChange || forceScroll) {
      _scheduleScrollToActive(nextIndex);
    }
  }

  void _applyAnchor(PlaybackClockAnchor anchor, {bool notify = true}) {
    _anchor = anchor;
    _hiddenAt = (!_isVisible && anchor.isPlaying) ? _now() : null;
    _accumulatedHiddenMs = 0;
    _anchorTickerElapsed = _lastTickerElapsed;
    _syncTicker();
    _recomputeActiveLine(notify: notify, scrollOnChange: true);
  }

  void _syncLyricsDocument(LyricsDocument? doc, {bool notify = true}) {
    final prevDoc = _lyrics;
    if (prevDoc == doc) {
      return;
    }
    _lyrics = doc;
    final linesChanged =
        prevDoc == null ||
        doc == null ||
        prevDoc.lines.length != doc.lines.length ||
        !identical(prevDoc.lines, doc.lines);
    if (linesChanged) {
      _lineKeys = doc == null
          ? const []
          : List<GlobalKey>.generate(
              doc.lines.length,
              (_) => GlobalKey(),
              growable: false,
            );
    }
    _recomputeActiveLine(
      notify: notify,
      scrollOnChange: true,
      forceScroll: linesChanged,
    );
  }

  void _scheduleScrollToActive(int? index) {
    if (index == null ||
        index < 0 ||
        index >= _lineKeys.length ||
        _scrollScheduled) {
      return;
    }
    _scrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      if (!mounted || !_scrollController.hasClients) {
        return;
      }
      final currentIndex = _activeLineIndex;
      if (currentIndex == null || currentIndex >= _lineKeys.length) {
        return;
      }
      final targetContext = _lineKeys[currentIndex].currentContext;
      if (targetContext == null) {
        return;
      }
      final motionMode =
          ref.read(appPreferencesProvider).value?.motionMode ?? 'immersive';
      final reducedMotion = motionMode.trim().toLowerCase() == 'reduced';
      final tokens = BiliBeatsTokens.of(context);
      unawaited(
        Scrollable.ensureVisible(
          targetContext,
          alignment: 0.35,
          duration: reducedMotion ? Duration.zero : tokens.motionSlow,
          curve: tokens.curveStandard,
        ),
      );
    });
  }

  Track? _activeTrack(QueueSnapshot? queue) {
    if (queue == null) {
      return null;
    }
    final idx = queue.currentIndex?.toInt();
    if (idx == null || idx < 0 || idx >= queue.items.length) {
      return null;
    }
    return queue.items[idx];
  }

  String? _trackKeyFor(QueueSnapshot? queue) {
    final track = _activeTrack(queue);
    return track == null ? null : trackIdKey(track.id);
  }

  void _reportError(Object error) {
    if (!mounted) {
      return;
    }
    final l10n = AppLocalizations.of(context);
    ref
        .read(localToastProvider.notifier)
        .showError(formatCommandError(l10n, error));
  }

  Future<void> _invoke(Future<void> Function(BridgeSession s) action) async {
    try {
      await action(ref.read(bridgeSessionProvider));
    } on Object catch (error) {
      _reportError(error);
    }
  }

  List<Color> _glowPalette(BiliBeatsTokens themeTokens) {
    const dark = BiliBeatsTokens.dark;
    return <Color>[
      Color.alphaBlend(
        themeTokens.accent.withValues(alpha: 0.70),
        dark.bgCanvas,
      ),
      Color.alphaBlend(
        dark.accent.withValues(alpha: 0.34),
        Color.lerp(dark.bgElevated, dark.toastInfo, 0.50) ?? dark.bgElevated,
      ),
      Color.lerp(dark.bgSidebar, dark.toastInfo, 0.42) ?? dark.bgSidebar,
      dark.bgCanvas,
    ];
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<PlaybackClockAnchor>>(clockAnchorProvider, (_, next) {
      final anchor = next.value;
      if (anchor != null) {
        _applyAnchor(anchor);
      }
    });
    ref.listen<AsyncValue<LyricsDocument?>>(currentLyricsProvider, (_, next) {
      if (next.hasValue) {
        _syncLyricsDocument(next.value);
      }
    });
    ref.listen<AsyncValue<QueueSnapshot>>(queueSnapshotProvider, (_, next) {
      if (!next.hasValue) {
        return;
      }
      final nextTrackKey = _trackKeyFor(next.value);
      if (nextTrackKey != _activeTrackKey) {
        _activeTrackKey = nextTrackKey;
        if (_scrollController.hasClients) {
          _scrollController.jumpTo(0);
        }
        _recomputeActiveLine(
          notify: true,
          scrollOnChange: true,
          forceScroll: true,
        );
      }
    });

    final themeTokens = BiliBeatsTokens.of(context);
    const overlayTokens = BiliBeatsTokens.dark;
    final l10n = AppLocalizations.of(context);

    final queue = ref.watch(queueSnapshotProvider).value;
    final states = ref.watch(engineStatesProvider).value;
    final likedIds = ref.watch(likedIdsProvider);
    final prefs = ref.watch(appPreferencesProvider).value;
    final lyricsAsync = ref.watch(currentLyricsProvider);
    final lyrics = lyricsAsync.value ?? _lyrics;

    final track = _activeTrack(queue);
    final isLiked = track != null && likedIds.contains(trackIdKey(track.id));
    final playbackState = states?.playback ?? PlaybackState.idle;
    final isBusy =
        playbackState == PlaybackState.loading ||
        playbackState == PlaybackState.buffering;
    final isPlaying = playbackState == PlaybackState.playing;

    final motionMode = (prefs?.motionMode ?? 'immersive').trim().toLowerCase();
    final reducedMotion = motionMode == 'reduced';
    final animateBackground = !reducedMotion && isPlaying;
    final scrimAlpha = reducedMotion
        ? 0.50
        : (motionMode == 'standard' ? 0.58 : 0.40);

    final lines = lyrics?.lines ?? const <LyricLine>[];
    final hasTranslations = lines.any(
      (line) => line.translation != null && line.translation!.trim().isNotEmpty,
    );
    final sourceLabel = lyrics?.source.trim() ?? '';

    return FluidGlowBackground(
      palette: _glowPalette(themeTokens),
      animate: animateBackground,
      reducedMotion: reducedMotion,
      programOverride: widget.glowProgramOverride,
      programLoader: widget.glowProgramLoader,
      child: ColoredBox(
        color: overlayTokens.bgCanvas.withValues(alpha: scrimAlpha),
        child: SafeArea(
          bottom: false,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final isCompact =
                  constraints.maxWidth < BiliBeatsLayout.compactBreakpoint;
              final horizontalPadding = isCompact
                  ? overlayTokens.spaceLg
                  : overlayTokens.space2xl;
              final bodyHeight = math.max(
                200.0,
                constraints.maxHeight - BiliBeatsLayout.topBarHeight,
              );
              final artworkSize = math.min(
                340.0,
                math.max(
                  140.0,
                  math.min(constraints.maxWidth * 0.28, bodyHeight * 0.48),
                ),
              );

              return Column(
                children: <Widget>[
                  _OverlayHeader(
                    sourceLabel: sourceLabel,
                    hasTranslations: hasTranslations,
                    showTranslations: _showTranslations,
                    tokens: overlayTokens,
                    accentColor: themeTokens.accent,
                    l10n: l10n,
                    horizontalPadding: horizontalPadding,
                    onToggleTranslations: () {
                      setState(() => _showTranslations = !_showTranslations);
                    },
                    onClose: widget.onClose,
                  ),
                  Expanded(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        horizontalPadding,
                        overlayTokens.spaceSm,
                        horizontalPadding,
                        overlayTokens.spaceLg,
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          Expanded(
                            flex: isCompact ? 5 : 4,
                            child: _NowPlayingPane(
                              track: track,
                              artworkSize: artworkSize,
                              isLiked: isLiked,
                              isPlaying: isPlaying || _anchor.isPlaying,
                              isBusy: isBusy,
                              tokens: overlayTokens,
                              accentColor: themeTokens.accent,
                              l10n: l10n,
                              onToggleLike: track == null
                                  ? null
                                  : () {
                                      unawaited(
                                        ref
                                            .read(likedTracksProvider.notifier)
                                            .toggleLike(track)
                                            .then<void>(
                                              (_) {},
                                              onError: _reportError,
                                            ),
                                      );
                                    },
                              onPrev: () =>
                                  unawaited(_invoke((s) => s.prevTrack())),
                              onPlayPause: () =>
                                  unawaited(_invoke((s) => s.togglePause())),
                              onNext: () =>
                                  unawaited(_invoke((s) => s.nextTrack())),
                            ),
                          ),
                          SizedBox(
                            width: isCompact
                                ? overlayTokens.spaceLg
                                : overlayTokens.space2xl,
                          ),
                          Expanded(
                            flex: 6,
                            child: lines.isEmpty
                                ? _EmptyLyricsPane(
                                    hasTrack: track != null,
                                    isLoading:
                                        lyricsAsync.isLoading &&
                                        track != null &&
                                        lyrics == null,
                                    tokens: overlayTokens,
                                    l10n: l10n,
                                  )
                                : _LyricsLineList(
                                    lines: lines,
                                    lineKeys: _lineKeys,
                                    activeIndex: _activeLineIndex,
                                    showTranslations:
                                        hasTranslations && _showTranslations,
                                    reducedMotion: reducedMotion,
                                    scrollController: _scrollController,
                                    tokens: overlayTokens,
                                    isCompact: isCompact,
                                    onTapLine: (line) => unawaited(
                                      _invoke(
                                        (s) => s.seekMs(line.timeMs.toInt()),
                                      ),
                                    ),
                                  ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _OverlayHeader extends StatelessWidget {
  const _OverlayHeader({
    required this.sourceLabel,
    required this.hasTranslations,
    required this.showTranslations,
    required this.tokens,
    required this.accentColor,
    required this.l10n,
    required this.horizontalPadding,
    required this.onToggleTranslations,
    required this.onClose,
  });

  final String sourceLabel;
  final bool hasTranslations;
  final bool showTranslations;
  final BiliBeatsTokens tokens;
  final Color accentColor;
  final AppLocalizations l10n;
  final double horizontalPadding;
  final VoidCallback onToggleTranslations;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final mutedText = tokens.textPrimary.withValues(alpha: 0.65);

    return SizedBox(
      height: BiliBeatsLayout.topBarHeight,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
        child: Row(
          children: <Widget>[
            IconButton(
              key: LyricsOverlay.closeButtonKey,
              tooltip: l10n.lyricsCollapse,
              onPressed: onClose,
              iconSize: 24,
              style: IconButton.styleFrom(
                foregroundColor: tokens.textPrimary,
                backgroundColor: tokens.textPrimary.withValues(alpha: 0.10),
              ),
              icon: const Icon(Icons.keyboard_arrow_down_rounded),
            ),
            SizedBox(width: tokens.spaceMd),
            if (sourceLabel.isNotEmpty)
              Flexible(
                child: Text(
                  l10n.lyricsSourceLabel(sourceLabel),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: mutedText,
                  ),
                ),
              ),
            const Spacer(),
            if (hasTranslations)
              Tooltip(
                message: showTranslations
                    ? l10n.lyricsHideTranslation
                    : l10n.lyricsShowTranslation,
                child: OutlinedButton.icon(
                  key: LyricsOverlay.translationToggleKey,
                  onPressed: onToggleTranslations,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: showTranslations
                        ? tokens.textPrimary
                        : mutedText,
                    backgroundColor: showTranslations
                        ? accentColor.withValues(alpha: 0.30)
                        : tokens.textPrimary.withValues(alpha: 0.08),
                    side: BorderSide(
                      color: showTranslations
                          ? accentColor.withValues(alpha: 0.70)
                          : tokens.textPrimary.withValues(alpha: 0.18),
                    ),
                    padding: EdgeInsets.symmetric(
                      horizontal: tokens.spaceMd,
                      vertical: 6,
                    ),
                    shape: const StadiumBorder(),
                  ),
                  icon: const Icon(Icons.translate_rounded, size: 15),
                  label: Text(
                    l10n.lyricsTranslationLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _NowPlayingPane extends StatelessWidget {
  const _NowPlayingPane({
    required this.track,
    required this.artworkSize,
    required this.isLiked,
    required this.isPlaying,
    required this.isBusy,
    required this.tokens,
    required this.accentColor,
    required this.l10n,
    required this.onToggleLike,
    required this.onPrev,
    required this.onPlayPause,
    required this.onNext,
  });

  final Track? track;
  final double artworkSize;
  final bool isLiked;
  final bool isPlaying;
  final bool isBusy;
  final BiliBeatsTokens tokens;
  final Color accentColor;
  final AppLocalizations l10n;
  final VoidCallback? onToggleLike;
  final VoidCallback onPrev;
  final VoidCallback onPlayPause;
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) {
    final active = track;
    final secondaryText = tokens.textPrimary.withValues(alpha: 0.72);

    return Center(
      child: SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: artworkSize + 40),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(tokens.radiusLg),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: tokens.shadowColor.withValues(alpha: 0.55),
                      blurRadius: 36,
                      offset: const Offset(0, 18),
                    ),
                  ],
                ),
                child: ArtworkImage(
                  url: active?.coverUrl,
                  size: artworkSize,
                  borderRadius: tokens.radiusLg,
                ),
              ),
              SizedBox(height: tokens.spaceLg),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          active?.title ?? l10n.playerNoTrack,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.3,
                            height: 1.2,
                            color: tokens.textPrimary,
                          ),
                        ),
                        SizedBox(height: tokens.spaceXs),
                        Text(
                          active?.artist.name ?? l10n.playerNoArtist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                            color: secondaryText,
                          ),
                        ),
                      ],
                    ),
                  ),
                  SizedBox(width: tokens.spaceSm),
                  IconButton(
                    key: LyricsOverlay.likeButtonKey,
                    tooltip: isLiked ? l10n.playerUnlike : l10n.playerLike,
                    onPressed: onToggleLike,
                    iconSize: 22,
                    style: IconButton.styleFrom(
                      foregroundColor: isLiked
                          ? accentColor
                          : tokens.textPrimary.withValues(alpha: 0.78),
                      backgroundColor: tokens.textPrimary.withValues(
                        alpha: 0.10,
                      ),
                    ),
                    icon: Icon(
                      isLiked
                          ? Icons.favorite_rounded
                          : Icons.favorite_border_rounded,
                    ),
                  ),
                ],
              ),
              SizedBox(height: tokens.spaceLg),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  IconButton(
                    key: LyricsOverlay.prevButtonKey,
                    tooltip: l10n.playerPrevious,
                    onPressed: onPrev,
                    iconSize: 28,
                    style: IconButton.styleFrom(
                      foregroundColor: tokens.textPrimary,
                    ),
                    icon: const Icon(Icons.skip_previous_rounded),
                  ),
                  SizedBox(width: tokens.spaceLg),
                  SizedBox(
                    width: 52,
                    height: 52,
                    child: IconButton(
                      key: LyricsOverlay.playPauseButtonKey,
                      tooltip: isPlaying ? l10n.playerPause : l10n.playerPlay,
                      onPressed: onPlayPause,
                      style: IconButton.styleFrom(
                        backgroundColor: tokens.textPrimary,
                        foregroundColor: tokens.bgCanvas,
                        shape: const CircleBorder(),
                      ),
                      icon: isBusy
                          ? SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.2,
                                color: tokens.bgCanvas,
                              ),
                            )
                          : Icon(
                              isPlaying
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                              size: 30,
                            ),
                    ),
                  ),
                  SizedBox(width: tokens.spaceLg),
                  IconButton(
                    key: LyricsOverlay.nextButtonKey,
                    tooltip: l10n.playerNext,
                    onPressed: onNext,
                    iconSize: 28,
                    style: IconButton.styleFrom(
                      foregroundColor: tokens.textPrimary,
                    ),
                    icon: const Icon(Icons.skip_next_rounded),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyLyricsPane extends StatelessWidget {
  const _EmptyLyricsPane({
    required this.hasTrack,
    required this.isLoading,
    required this.tokens,
    required this.l10n,
  });

  final bool hasTrack;
  final bool isLoading;
  final BiliBeatsTokens tokens;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final secondaryText = tokens.textPrimary.withValues(alpha: 0.70);
    return Center(
      key: LyricsOverlay.emptyStateKey,
      child: Padding(
        padding: EdgeInsets.all(tokens.spaceXl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.lyrics_outlined,
              size: 48,
              color: tokens.textPrimary.withValues(alpha: 0.55),
            ),
            SizedBox(height: tokens.spaceMd),
            Text(
              isLoading ? l10n.lyricsLoading : l10n.lyricsEmpty,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w700,
                color: tokens.textPrimary,
              ),
            ),
            SizedBox(height: tokens.spaceSm),
            Text(
              hasTrack ? l10n.lyricsInstrumentalHint : l10n.lyricsNoTrack,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: secondaryText),
            ),
          ],
        ),
      ),
    );
  }
}

class _LyricsLineList extends StatelessWidget {
  const _LyricsLineList({
    required this.lines,
    required this.lineKeys,
    required this.activeIndex,
    required this.showTranslations,
    required this.reducedMotion,
    required this.scrollController,
    required this.tokens,
    required this.isCompact,
    required this.onTapLine,
  });

  final List<LyricLine> lines;
  final List<GlobalKey> lineKeys;
  final int? activeIndex;
  final bool showTranslations;
  final bool reducedMotion;
  final ScrollController scrollController;
  final BiliBeatsTokens tokens;
  final bool isCompact;
  final ValueChanged<LyricLine> onTapLine;

  @override
  Widget build(BuildContext context) {
    final activeFontSize = isCompact ? 22.0 : 28.0;
    final inactiveFontSize = isCompact ? 18.0 : 22.0;
    final animDuration = reducedMotion ? Duration.zero : tokens.motionMedium;

    return RepaintBoundary(
      child: SingleChildScrollView(
        controller: scrollController,
        padding: EdgeInsets.only(
          top: isCompact ? 48 : 88,
          bottom: isCompact ? 96 : 160,
          right: tokens.spaceMd,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            for (var i = 0; i < lines.length; i++)
              _LyricLineTile(
                key: i < lineKeys.length ? lineKeys[i] : null,
                index: i,
                line: lines[i],
                isActive: i == activeIndex,
                showTranslation: showTranslations,
                activeFontSize: activeFontSize,
                inactiveFontSize: inactiveFontSize,
                animDuration: animDuration,
                tokens: tokens,
                onTap: () => onTapLine(lines[i]),
              ),
          ],
        ),
      ),
    );
  }
}

class _LyricLineTile extends StatelessWidget {
  const _LyricLineTile({
    super.key,
    required this.index,
    required this.line,
    required this.isActive,
    required this.showTranslation,
    required this.activeFontSize,
    required this.inactiveFontSize,
    required this.animDuration,
    required this.tokens,
    required this.onTap,
  });

  final int index;
  final LyricLine line;
  final bool isActive;
  final bool showTranslation;
  final double activeFontSize;
  final double inactiveFontSize;
  final Duration animDuration;
  final BiliBeatsTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final trimmedTranslation = line.translation?.trim();
    final hasTranslation =
        showTranslation &&
        trimmedTranslation != null &&
        trimmedTranslation.isNotEmpty;

    final primaryColor = isActive
        ? tokens.textPrimary
        : tokens.textPrimary.withValues(alpha: 0.48);
    final translationColor = isActive
        ? tokens.textPrimary.withValues(alpha: 0.80)
        : tokens.textPrimary.withValues(alpha: 0.40);

    return Padding(
      padding: EdgeInsets.symmetric(vertical: tokens.spaceSm),
      child: Semantics(
        key: LyricsOverlay.lineKey(index),
        button: true,
        selected: isActive,
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(tokens.radiusMd),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(tokens.radiusMd),
            hoverColor: tokens.textPrimary.withValues(alpha: 0.08),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: tokens.spaceMd,
                vertical: tokens.spaceSm,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  AnimatedDefaultTextStyle(
                    duration: animDuration,
                    curve: tokens.curveStandard,
                    style: TextStyle(
                      fontSize: isActive ? activeFontSize : inactiveFontSize,
                      fontWeight: isActive ? FontWeight.w700 : FontWeight.w600,
                      height: 1.32,
                      letterSpacing: isActive ? -0.35 : -0.15,
                      color: primaryColor,
                    ),
                    child: Text(line.text),
                  ),
                  if (hasTranslation) ...<Widget>[
                    SizedBox(height: tokens.spaceXs),
                    AnimatedDefaultTextStyle(
                      duration: animDuration,
                      curve: tokens.curveStandard,
                      style: TextStyle(
                        fontSize: isActive ? 15 : 13,
                        fontWeight: isActive
                            ? FontWeight.w500
                            : FontWeight.w400,
                        height: 1.35,
                        color: translationColor,
                      ),
                      child: Text(
                        trimmedTranslation,
                        key: LyricsOverlay.translationTextKey(index),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
