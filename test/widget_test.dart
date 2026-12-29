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
  StreamController<EngineStates> statesController =
      StreamController<EngineStates>.broadcast();
  StreamController<PlaybackClockAnchor> clockController =
      StreamController<PlaybackClockAnchor>.broadcast();
  final List<String> playedBvids = [];
  int pauseCalls = 0;
  int stopCalls = 0;
  double? lastVolume;
  BigInt? lastSeekMs;
  Completer<void>? playCompleter;

  Future<void> reset() async {
    await statesController.close();
    await clockController.close();
    statesController = StreamController<EngineStates>.broadcast();
    clockController = StreamController<PlaybackClockAnchor>.broadcast();
    playedBvids.clear();
    pauseCalls = 0;
    stopCalls = 0;
    lastVolume = null;
    lastSeekMs = null;
    playCompleter = null;
  }

  @override
  Future<void> crateApiInitApp() async {}

  @override
  Future<String> crateApiPing({required String input}) async => 'pong: $input';

  @override
  Stream<BigInt> crateApiSubscribeHeartbeat() => const Stream.empty();

  @override
  Future<void> crateApiPlayBvid({required String bvid}) async {
    playedBvids.add(bvid);
    final completer = playCompleter;
    if (completer != null) {
      await completer.future;
    }
  }

  @override
  Future<void> crateApiPlayTrack({required Track track}) async {}

  @override
  Future<void> crateApiPlayQueue({
    required List<Track> tracks,
    required BigInt startIndex,
  }) async {}

  @override
  Future<void> crateApiEnqueueTrack({required Track track}) async {}

  @override
  Future<void> crateApiPlayQueueIndex({required BigInt index}) async {}

  @override
  Future<void> crateApiRemoveQueueIndex({required BigInt index}) async {}

  @override
  Future<void> crateApiClearQueue() async {}

  @override
  Future<void> crateApiNextTrack() async {}

  @override
  Future<void> crateApiPrevTrack() async {}

  @override
  Future<void> crateApiSeekMs({required BigInt positionMs}) async {
    lastSeekMs = positionMs;
  }

  @override
  Future<void> crateApiSetVolume({required double volume}) async {
    lastVolume = volume;
  }

  @override
  Future<void> crateApiSetPlayMode({required PlayMode mode}) async {}

  @override
  Future<void> crateApiStopPlayback() async {
    stopCalls++;
  }

  @override
  Future<void> crateApiTogglePause() async {
    pauseCalls++;
  }

  @override
  Future<List<Track>> crateApiSearchTracks({
    required String keyword,
    required int page,
  }) async => const [];

  @override
  Future<BvidLookupResult> crateApiLookupBvid({required String bvid}) async {
    throw UnimplementedError();
  }

  @override
  Future<QrLoginInfo> crateApiStartQrLogin() async {
    throw UnimplementedError();
  }

  @override
  Future<QrPollResult> crateApiPollQrLogin({required String qrcodeKey}) async {
    throw UnimplementedError();
  }

  @override
  Future<AuthStatus> crateApiRestoreSession() async =>
      const AuthStatus(loggedIn: false);

  @override
  Future<AuthStatus> crateApiLogout() async =>
      const AuthStatus(loggedIn: false);

  @override
  Future<AuthStatus> crateApiAuthStatus() async =>
      const AuthStatus(loggedIn: false);

  @override
  Future<List<Track>> crateApiListLiked() async => const [];

  @override
  Future<bool> crateApiToggleLike({required Track track}) async => false;

  @override
  Future<List<Track>> crateApiListRecent({required BigInt limit}) async =>
      const [];

  @override
  Future<LyricsDocument?> crateApiCurrentLyrics() async => null;

  @override
  Future<AppPreferences> crateApiPreferences() async => const AppPreferences(
    themeMode: 'system',
    locale: 'system',
    motionMode: 'immersive',
    audioQuality: AudioQuality.high,
    volume: 1.0,
    playMode: PlayMode.sequential,
  );

  @override
  Future<AppPreferences> crateApiUpdatePreferences({
    required AppPreferences prefs,
  }) async => prefs;

  @override
  Stream<PlaybackClockAnchor> crateApiSubscribeClock() => clockController.stream;

  @override
  Stream<EngineStates> crateApiSubscribeStates() => statesController.stream;

  @override
  Stream<QueueSnapshot> crateApiSubscribeQueue() => const Stream.empty();

  @override
  Stream<LyricsDocument?> crateApiSubscribeLyrics() => const Stream.empty();

  @override
  Stream<AuthStatus> crateApiSubscribeAuth() => const Stream.empty();

  @override
  Stream<ToastEvent> crateApiSubscribeToasts() => const Stream.empty();

  Future<void> close() async {
    await statesController.close();
    await clockController.close();
  }
}

void main() {
  final fakeApi = _FakeRustLibApi();

  setUpAll(() {
    RustLib.initMock(api: fakeApi);
  });

  setUp(() async {
    await fakeApi.reset();
  });

  tearDownAll(() async {
    await fakeApi.close();
  });

  testWidgets(
    'mounts M0HarnessPage, updates state/clock streams, toggles shader, and disposes cleanly',
    (WidgetTester tester) async {
      var disposed = false;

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

  testWidgets(
    'dispatches seekMs while play command is in-flight and disables slider on zero duration',
    (WidgetTester tester) async {
      fakeApi.playCompleter = Completer<void>();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            bridgeSessionProvider.overrideWith((ref) {
              final session = BridgeSession(
                onInit: () async {},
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

      fakeApi.clockController.add(
        PlaybackClockAnchor(
          positionMs: BigInt.from(1000),
          durationMs: BigInt.from(100000),
          monotonicAnchorMs: BigInt.from(1000),
          isPlaying: true,
          playbackRate: 1.0,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));

      // Keep Play in-flight so _commandBusy is true.
      await tester.tap(find.text('Play'));
      await tester.pump();
      expect(fakeApi.playedBvids, ['BV1YYUazDEca']);

      final seekSlider = tester.widget<Slider>(find.byType(Slider).first);
      expect(seekSlider.onChangeEnd, isNotNull);

      seekSlider.onChangeStart!(20000);
      seekSlider.onChanged!(45000);
      seekSlider.onChangeEnd!(45000);
      await tester.pump();

      expect(fakeApi.lastSeekMs, BigInt.from(45000));

      // A zero-duration anchor resets drag state and disables the seek slider.
      seekSlider.onChangeStart!(50000);
      await tester.pump();
      fakeApi.clockController.add(
        PlaybackClockAnchor(
          positionMs: BigInt.zero,
          durationMs: BigInt.zero,
          monotonicAnchorMs: BigInt.from(2000),
          isPlaying: false,
          playbackRate: 1.0,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));

      final disabledSlider = tester.widget<Slider>(find.byType(Slider).first);
      expect(disabledSlider.onChangeStart, isNull);
      expect(disabledSlider.onChanged, isNull);
      expect(disabledSlider.onChangeEnd, isNull);

      fakeApi.playCompleter!.complete();
      await tester.pump();
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );
}
