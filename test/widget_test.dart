import 'dart:async';

import 'package:bilibeats/core/bridge/api.dart';
import 'package:bilibeats/core/bridge/bridge_session.dart';
import 'package:bilibeats/core/bridge/frb_generated.dart';
import 'package:bilibeats/main.dart';
import 'package:bilibeats/shared/shaders/fluid_glow_background.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _FakeRustLibApi implements RustLibApi {
  final statesController = StreamController<EngineStates>.broadcast();
  final clockController = StreamController<PlaybackClockAnchor>.broadcast();
  final List<String> playedBvids = [];
  int pauseCalls = 0;
  int stopCalls = 0;
  double? lastVolume;
  BigInt? lastSeekMs;

  @override
  Future<void> crateApiInitApp() async {}

  @override
  Future<String> crateApiPing({required String input}) async => 'pong: $input';

  @override
  Stream<BigInt> crateApiSubscribeHeartbeat() => const Stream.empty();

  @override
  Future<void> crateApiPlayBvid({required String bvid}) async {
    playedBvids.add(bvid);
  }

  @override
  Future<void> crateApiSeekMs({required BigInt positionMs}) async {
    lastSeekMs = positionMs;
  }

  @override
  Future<void> crateApiSetVolume({required double volume}) async {
    lastVolume = volume;
  }

  @override
  Future<void> crateApiStopPlayback() async {
    stopCalls++;
  }

  @override
  Future<void> crateApiTogglePause() async {
    pauseCalls++;
  }

  @override
  Stream<PlaybackClockAnchor> crateApiSubscribeClock() => clockController.stream;

  @override
  Stream<EngineStates> crateApiSubscribeStates() => statesController.stream;

  Future<void> close() async {
    await statesController.close();
    await clockController.close();
  }
}

void main() {
  testWidgets(
    'mounts M0HarnessPage, updates state/clock streams, toggles shader, and disposes cleanly',
    (WidgetTester tester) async {
      final fakeApi = _FakeRustLibApi();
      var disposed = false;
      RustLib.initMock(api: fakeApi);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            bridgeSessionProvider.overrideWith((ref) {
              final session = BridgeSession(
                onInit: () async {},
                onDispose: () => disposed = true,
              );
              ref.onDispose(() {
                unawaited(session.dispose());
              });
              return session;
            }),
          ],
          child: const BiliBeatsApp(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Bridge ready'), findsOneWidget);
      expect(fakeApi.statesController.hasListener, isTrue);
      expect(fakeApi.clockController.hasListener, isTrue);

      fakeApi.statesController.add(
        const EngineStates(
          playback: PlaybackState.playing,
          network: NetworkState.streaming,
          outputDevice: OutputDeviceState.ready,
        ),
      );
      fakeApi.clockController.add(
        PlaybackClockAnchor(
          positionMs: BigInt.from(8500),
          durationMs: BigInt.from(180000),
          monotonicAnchorMs: BigInt.from(1000),
          isPlaying: true,
          playbackRate: 1.0,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));

      expect(find.text('Playback: playing'), findsOneWidget);
      expect(find.text('Network: streaming'), findsOneWidget);
      expect(find.text('Output: ready'), findsOneWidget);
      expect(
        find.text('Local Ticker interpolates playback at 60 fps'),
        findsOneWidget,
      );

      await tester.tap(find.text('Play'));
      await tester.pump();
      expect(fakeApi.playedBvids, ['BV1YYUazDEca']);
      expect(fakeApi.lastVolume, closeTo(0.8, 0.001));

      await tester.tap(find.text('Pause'));
      await tester.pump();
      expect(fakeApi.pauseCalls, 1);

      await tester.tap(find.text('Stop'));
      await tester.pump();
      expect(fakeApi.stopCalls, 1);

      await tester.tap(find.text('Reduced Motion'));
      await tester.pump();
      expect(
        find.byKey(FluidGlowBackground.fallbackGradientKey),
        findsOneWidget,
      );
      expect(find.byKey(FluidGlowBackground.shaderPaintKey), findsNothing);

      // Tear down app and verify stream subscriptions & session dispose cleanly.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(fakeApi.statesController.hasListener, isFalse);
      expect(fakeApi.clockController.hasListener, isFalse);
      expect(disposed, isTrue);

      await fakeApi.close();
    },
  );

  testWidgets('handles init failure cleanly on transport button taps', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          bridgeSessionProvider.overrideWith((ref) {
            final session = BridgeSession(
              onInit: () async => throw StateError('init boom'),
              onDispose: () {},
            );
            ref.onDispose(() {
              unawaited(session.dispose());
            });
            return session;
          }),
        ],
        child: const BiliBeatsApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.textContaining('Bridge init failed:'), findsOneWidget);

    await tester.tap(find.text('Play'));
    await tester.pump();
    await tester.tap(find.text('Resume'));
    await tester.pump();
    await tester.tap(find.text('Stop'));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
