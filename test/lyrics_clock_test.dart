import 'package:bilibeats/core/bridge/api.dart';
import 'package:bilibeats/features/m0_harness/lyrics_clock.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('interpolates smoothly while playing and freezes when paused', () {
    const clock = LyricsClock();

    final playingAnchor = PlaybackClockAnchor(
      positionMs: BigInt.from(10000),
      durationMs: BigInt.from(180000),
      monotonicAnchorMs: BigInt.from(1000),
      isPlaying: true,
      playbackRate: 1.0,
    );
    expect(clock.interpolatedPositionMs(playingAnchor, 1250), 10250);
    expect(clock.interpolatedPositionMs(playingAnchor, 900), 10000);
    expect(clock.interpolatedPositionMs(playingAnchor, 200000), 180000);

    final pausedAnchor = PlaybackClockAnchor(
      positionMs: BigInt.from(10000),
      durationMs: BigInt.from(180000),
      monotonicAnchorMs: BigInt.from(1000),
      isPlaying: false,
      playbackRate: 1.0,
    );
    expect(clock.interpolatedPositionMs(pausedAnchor, 1500), 10000);
  });

  test('scales by playbackRate and handles missing duration', () {
    const clock = LyricsClock();

    final fastAnchor = PlaybackClockAnchor(
      positionMs: BigInt.from(5000),
      durationMs: null,
      monotonicAnchorMs: BigInt.from(2000),
      isPlaying: true,
      playbackRate: 1.5,
    );
    expect(clock.interpolatedPositionMs(fastAnchor, 2400), 5600);
  });
}
