import 'dart:math' as math;

import '../../core/bridge/api.dart';

/// Computes smooth local playback positions between Rust [PlaybackClockAnchor] updates
/// without polling FFI every display frame.
class LyricsClock {
  const LyricsClock();

  /// Returns the interpolated playback position in milliseconds for [nowMonotonicMs].
  ///
  /// Freezes at `anchor.positionMs` when paused, ignores negative elapsed skew,
  /// scales elapsed time by `anchor.playbackRate`, and clamps to `anchor.durationMs`
  /// when known.
  int interpolatedPositionMs(PlaybackClockAnchor anchor, int nowMonotonicMs) {
    final basePos = anchor.positionMs.toInt();
    final duration = anchor.durationMs?.toInt();

    final rawPosition = anchor.isPlaying
        ? _advance(
            basePos,
            anchor.monotonicAnchorMs.toInt(),
            nowMonotonicMs,
            anchor.playbackRate,
          )
        : basePos;

    if (rawPosition < 0) {
      return 0;
    }
    if (duration != null && rawPosition > duration) {
      return duration;
    }
    return rawPosition;
  }

  int _advance(int basePos, int anchorMs, int nowMs, double playbackRate) {
    final elapsedMs = math.max(0, nowMs - anchorMs);
    final rate = playbackRate.isFinite && playbackRate > 0 ? playbackRate : 1.0;
    return basePos + (elapsedMs * rate).round();
  }
}
