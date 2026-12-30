import 'dart:math' as math;

import 'package:flutter/foundation.dart' show immutable;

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

/// Per-word and line-level karaoke progress computed from a [LyricLine] at an
/// effective playback timestamp (already adjusted by `offsetMs`).
@immutable
class KaraokeProgress {
  const KaraokeProgress({
    required this.litCharCount,
    required this.totalCharCount,
    required this.lineFraction,
    required this.wordFractions,
  });

  /// Highlighted Unicode scalar value count (`runes`), matching
  /// `bilibeats_core::lyrics::karaoke_lit_char_count`.
  final int litCharCount;

  /// Total Unicode scalar values (`runes`) in `line.text`.
  final int totalCharCount;

  /// Smooth line-level sweep progress in `[0.0, 1.0]`.
  final double lineFraction;

  /// Continuous per-word progress in `[0.0, 1.0]` matching `line.words` order.
  /// Empty when `line.words` is empty.
  final List<double> wordFractions;
}

/// Computes karaoke highlight character counts and continuous `[0.0, 1.0]`
/// sweep fractions for [line] at [effectiveMs] (`max(0, positionMs + offsetMs)`),
/// mirroring `bilibeats_core::lyrics::karaoke_lit_char_count`.
///
/// Handles zero-duration words, inter-word gaps, pre-start timestamps,
/// post-end timestamps, negative [effectiveMs], and Unicode surrogate pairs
/// safely without NaN or underflow.
KaraokeProgress karaokeWordProgress(
  LyricLine line,
  int effectiveMs, {
  int? nextLineTimeMs,
  int trackDurationMs = 0,
}) {
  final eff = effectiveMs < 0 ? 0 : effectiveMs;
  final totalChars = line.text.runes.length;
  if (totalChars == 0 && line.words.isEmpty) {
    return const KaraokeProgress(
      litCharCount: 0,
      totalCharCount: 0,
      lineFraction: 0.0,
      wordFractions: <double>[],
    );
  }

  if (line.words.isNotEmpty) {
    final fractions = List<double>.filled(line.words.length, 0.0);
    var lit = 0;
    var stopLitCount = false;
    var weightedSum = 0.0;
    var totalWordChars = 0;
    var fractionSum = 0.0;

    for (var i = 0; i < line.words.length; i++) {
      final word = line.words[i];
      final wordStart = word.startMs.toInt();
      final wordDur = word.durationMs.toInt();
      final wordChars = word.text.runes.length;
      totalWordChars += wordChars;

      double frac;
      if (eff < wordStart) {
        frac = 0.0;
        stopLitCount = true;
      } else {
        final elapsed = eff - wordStart;
        if (wordDur <= 0 || elapsed >= wordDur) {
          frac = 1.0;
          if (!stopLitCount) {
            lit += wordChars;
          }
        } else {
          frac = (elapsed / wordDur).clamp(0.0, 1.0);
          if (!stopLitCount) {
            if (wordChars > 0) {
              final partial = (frac * wordChars).ceil().clamp(1, wordChars);
              lit += partial;
            }
            stopLitCount = true;
          }
        }
      }

      fractions[i] = frac;
      weightedSum += frac * wordChars;
      fractionSum += frac;
    }

    final lineFraction = totalWordChars > 0
        ? (weightedSum / totalWordChars).clamp(0.0, 1.0)
        : (fractionSum / line.words.length).clamp(0.0, 1.0);

    return KaraokeProgress(
      litCharCount: math.min(lit, totalChars),
      totalCharCount: totalChars,
      lineFraction: lineFraction.isFinite ? lineFraction : 0.0,
      wordFractions: List<double>.unmodifiable(fractions),
    );
  }

  final lineStart = line.timeMs.toInt();
  if (eff < lineStart || totalChars == 0) {
    return KaraokeProgress(
      litCharCount: 0,
      totalCharCount: totalChars,
      lineFraction: 0.0,
      wordFractions: const <double>[],
    );
  }

  final nextStart = (nextLineTimeMs != null && nextLineTimeMs > lineStart)
      ? nextLineTimeMs
      : (trackDurationMs > lineStart ? trackDurationMs : lineStart + 5000);
  final rawSpan = (nextStart - lineStart).clamp(800, 10000);
  final activeSpan = math.max(500.0, rawSpan * 0.92);
  final progress = ((eff - lineStart) / activeSpan).clamp(0.0, 1.0);
  final lit = (progress * totalChars).ceil().clamp(1, totalChars);

  return KaraokeProgress(
    litCharCount: lit,
    totalCharCount: totalChars,
    lineFraction: progress,
    wordFractions: const <double>[],
  );
}
