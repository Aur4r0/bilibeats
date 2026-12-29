import 'dart:async';

import 'package:bilibeats/app/shell_page.dart';
import 'package:bilibeats/core/bridge/api.dart';
import 'package:bilibeats/core/bridge/bridge_session.dart';
import 'package:bilibeats/core/bridge/frb_generated.dart';
import 'package:bilibeats/features/lyrics/lyrics_overlay.dart';
import 'package:bilibeats/main.dart';
import 'package:bilibeats/shared/widgets/player_bar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _FakeRustLibApi implements RustLibApi {
  StreamController<EngineStates> statesController =
      StreamController<EngineStates>.broadcast();
  StreamController<PlaybackClockAnchor> clockController =
      StreamController<PlaybackClockAnchor>.broadcast();
  StreamController<QueueSnapshot> queueController =
      StreamController<QueueSnapshot>.broadcast();
  StreamController<LyricsDocument?> lyricsController =
      StreamController<LyricsDocument?>.broadcast();
  StreamController<AuthStatus> authController =
      StreamController<AuthStatus>.broadcast();
  StreamController<ToastEvent> toastsController =
      StreamController<ToastEvent>.broadcast();

  int restoreSessionCalls = 0;
  Object? restoreSessionError;
  int togglePauseCalls = 0;
  int nextCalls = 0;
  int prevCalls = 0;
  int stopCalls = 0;
  BigInt? lastSeekMs;

  Future<void> reset() async {
    await close();
    statesController = StreamController<EngineStates>.broadcast();
    clockController = StreamController<PlaybackClockAnchor>.broadcast();
    queueController = StreamController<QueueSnapshot>.broadcast();
    lyricsController = StreamController<LyricsDocument?>.broadcast();
    authController = StreamController<AuthStatus>.broadcast();
    toastsController = StreamController<ToastEvent>.broadcast();
    restoreSessionCalls = 0;
    restoreSessionError = null;
    togglePauseCalls = 0;
    nextCalls = 0;
    prevCalls = 0;
    stopCalls = 0;
    lastSeekMs = null;
  }

  Future<void> close() async {
    await statesController.close();
    await clockController.close();
    await queueController.close();
    await lyricsController.close();
    await authController.close();
    await toastsController.close();
  }

  @override
  Future<void> crateApiInitApp() async {}

  @override
  Future<String> crateApiPing({required String input}) async => 'pong: $input';

  @override
  Stream<BigInt> crateApiSubscribeHeartbeat() => const Stream.empty();

  @override
  Future<void> crateApiPlayBvid({required String bvid}) async {}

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
  Future<void> crateApiNextTrack() async {
    nextCalls++;
  }

  @override
  Future<void> crateApiPrevTrack() async {
    prevCalls++;
  }

  @override
  Future<void> crateApiSeekMs({required BigInt positionMs}) async {
    lastSeekMs = positionMs;
  }

  @override
  Future<void> crateApiSetVolume({required double volume}) async {}

  @override
  Future<void> crateApiSetPlayMode({required PlayMode mode}) async {}

  @override
  Future<void> crateApiStopPlayback() async {
    stopCalls++;
  }

  @override
  Future<void> crateApiTogglePause() async {
    togglePauseCalls++;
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
  Future<AuthStatus> crateApiRestoreSession() async {
    restoreSessionCalls++;
    final error = restoreSessionError;
    if (error != null) {
      throw error;
    }
    return const AuthStatus(loggedIn: false);
  }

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
    themeMode: 'dark',
    locale: 'en',
    motionMode: 'reduced',
    audioQuality: AudioQuality.high,
    volume: 0.8,
    playMode: PlayMode.sequential,
  );

  @override
  Future<AppPreferences> crateApiUpdatePreferences({
    required AppPreferences prefs,
  }) async => prefs;

  @override
  Stream<PlaybackClockAnchor> crateApiSubscribeClock() =>
      clockController.stream;

  @override
  Stream<EngineStates> crateApiSubscribeStates() => statesController.stream;

  @override
  Stream<QueueSnapshot> crateApiSubscribeQueue() => queueController.stream;

  @override
  Stream<LyricsDocument?> crateApiSubscribeLyrics() => lyricsController.stream;

  @override
  Stream<AuthStatus> crateApiSubscribeAuth() => authController.stream;

  @override
  Stream<ToastEvent> crateApiSubscribeToasts() => toastsController.stream;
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
    'mounts BiliBeatsApp shell, triggers restoreSession, opens LyricsOverlay, and disposes cleanly',
    (WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      var disposed = false;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            bridgeSessionProvider.overrideWith((ref) {
              final session = BridgeSession(
                api: fakeApi,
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
      await tester.pumpAndSettle();

      expect(find.byType(BiliBeatsShell), findsOneWidget);
      expect(find.byType(PlayerBar), findsOneWidget);
      expect(fakeApi.restoreSessionCalls, 1);
      expect(fakeApi.statesController.hasListener, isTrue);
      expect(fakeApi.clockController.hasListener, isTrue);
      expect(fakeApi.lyricsController.hasListener, isTrue);

      await tester.tap(find.byKey(PlayerBar.lyricsButtonKey));
      await tester.pumpAndSettle();
      expect(find.byType(LyricsOverlay), findsOneWidget);

      await tester.tap(find.byKey(LyricsOverlay.closeButtonKey));
      await tester.pumpAndSettle();
      expect(find.byType(LyricsOverlay), findsNothing);

      // Tear down app and verify stream subscriptions & session dispose cleanly.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(fakeApi.statesController.hasListener, isFalse);
      expect(fakeApi.clockController.hasListener, isFalse);
      expect(fakeApi.lyricsController.hasListener, isFalse);
      expect(disposed, isTrue);
    },
  );

  testWidgets(
    'handles startup restoreSession failure without crashing or unhandled errors',
    (WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      fakeApi.restoreSessionError = const BridgeError(
        code: 'network',
        message: 'offline',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            bridgeSessionProvider.overrideWith((ref) {
              final session = BridgeSession(
                api: fakeApi,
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
      await tester.pumpAndSettle();

      expect(find.byType(BiliBeatsShell), findsOneWidget);
      expect(fakeApi.restoreSessionCalls, 1);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets('handles bridge init failure cleanly without crashing', (
    WidgetTester tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          bridgeSessionProvider.overrideWith((ref) {
            final session = BridgeSession(
              api: fakeApi,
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

    expect(find.byType(BiliBeatsShell), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}
