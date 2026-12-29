import 'dart:async';

import 'package:bilibeats/core/bridge/api.dart';
import 'package:bilibeats/core/bridge/app_providers.dart';
import 'package:bilibeats/core/bridge/bridge_session.dart';
import 'package:bilibeats/core/bridge/frb_generated.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Track _sampleTrack(String bvid, String cid, {String title = 'Song'}) {
  return Track(
    id: TrackId(bvid: bvid, cid: cid),
    title: title,
    artist: const Artist(id: '42', name: 'Artist'),
    durationSecs: BigInt.from(180),
    coverUrl: 'https://example.com/cover.jpg',
    pageCount: 1,
  );
}

class _FakeBridgeApi implements RustLibApi {
  final statesController = StreamController<EngineStates>.broadcast();
  final clockController = StreamController<PlaybackClockAnchor>.broadcast();
  final queueController = StreamController<QueueSnapshot>.broadcast();
  final lyricsController = StreamController<LyricsDocument?>.broadcast();
  final authController = StreamController<AuthStatus>.broadcast();
  final toastsController = StreamController<ToastEvent>.broadcast();

  final List<Track> liked = [];
  List<Track> recent = [];
  int listRecentCalls = 0;
  Object? listRecentError;
  AppPreferences prefs = const AppPreferences(
    themeMode: 'system',
    locale: 'zh',
    motionMode: 'immersive',
    audioQuality: AudioQuality.high,
    volume: 0.75,
    playMode: PlayMode.sequential,
  );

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
  Future<void> crateApiNextTrack() async {}

  @override
  Future<void> crateApiPrevTrack() async {}

  @override
  Future<void> crateApiTogglePause() async {}

  @override
  Future<void> crateApiSeekMs({required BigInt positionMs}) async {}

  @override
  Future<void> crateApiSetVolume({required double volume}) async {}

  @override
  Future<void> crateApiSetPlayMode({required PlayMode mode}) async {}

  @override
  Future<void> crateApiStopPlayback() async {}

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
  Future<List<Track>> crateApiListLiked() async => List<Track>.of(liked);

  @override
  Future<bool> crateApiToggleLike({required Track track}) async {
    final idx = liked.indexWhere((t) => t.id == track.id);
    if (idx >= 0) {
      liked.removeAt(idx);
      return false;
    }
    liked.add(track);
    return true;
  }

  @override
  Future<List<Track>> crateApiListRecent({required BigInt limit}) async {
    listRecentCalls++;
    final err = listRecentError;
    if (err != null) {
      throw err;
    }
    return List<Track>.of(recent);
  }

  @override
  Future<LyricsDocument?> crateApiCurrentLyrics() async => null;

  @override
  Future<AppPreferences> crateApiPreferences() async => prefs;

  @override
  Future<AppPreferences> crateApiUpdatePreferences({
    required AppPreferences prefs,
  }) async {
    this.prefs = prefs;
    return prefs;
  }

  @override
  Stream<EngineStates> crateApiSubscribeStates() => statesController.stream;

  @override
  Stream<PlaybackClockAnchor> crateApiSubscribeClock() =>
      clockController.stream;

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
  test('stream providers emit updates from BridgeSession streams', () async {
    final api = _FakeBridgeApi();
    late final BridgeSession session;
    final container = ProviderContainer(
      overrides: [
        bridgeSessionProvider.overrideWith((ref) {
          session = BridgeSession(
            api: api,
            onInit: () async {},
            onDispose: () {},
          );
          ref.onDispose(() {
            unawaited(session.dispose());
          });
          return session;
        }),
      ],
    );
    var containerDisposed = false;
    addTearDown(() async {
      if (!containerDisposed) {
        container.dispose();
      }
      await Future<void>.delayed(Duration.zero);
      await api.close();
    });

    final statesSub = container.listen(engineStatesProvider, (_, _) {});
    final clockSub = container.listen(clockAnchorProvider, (_, _) {});
    final queueSub = container.listen(queueSnapshotProvider, (_, _) {});
    final lyricsSub = container.listen(currentLyricsProvider, (_, _) {});
    final authSub = container.listen(authStatusProvider, (_, _) {});
    final toastSub = container.listen(toastStreamProvider, (_, _) {});

    await Future<void>.delayed(Duration.zero);
    expect(session.activeSubscriptionCount, 6);
    expect(api.statesController.hasListener, isTrue);
    expect(api.clockController.hasListener, isTrue);
    expect(api.queueController.hasListener, isTrue);
    expect(api.lyricsController.hasListener, isTrue);
    expect(api.authController.hasListener, isTrue);
    expect(api.toastsController.hasListener, isTrue);

    final track = _sampleTrack('BV1abc', '100', title: 'Hello');
    const expectedState = EngineStates(
      playback: PlaybackState.playing,
      network: NetworkState.streaming,
      outputDevice: OutputDeviceState.ready,
    );
    final expectedClock = PlaybackClockAnchor(
      positionMs: BigInt.from(3000),
      durationMs: BigInt.from(180000),
      monotonicAnchorMs: BigInt.from(500),
      isPlaying: true,
      playbackRate: 1.0,
    );
    final expectedQueue = QueueSnapshot(
      items: [track],
      currentIndex: BigInt.zero,
      positionMs: BigInt.from(3000),
      playMode: PlayMode.loopAll,
    );
    final expectedLyrics = LyricsDocument(
      source: 'LRCLIB',
      lines: [LyricLine(timeMs: BigInt.from(1000), text: 'Line 1', words: [])],
      offsetMs: 0,
    );
    const expectedAuth = AuthStatus(
      loggedIn: true,
      uid: '42',
      username: 'BiliUser',
    );
    const expectedToast = ToastEvent(
      level: ToastLevel.warning,
      code: ToastCode.custom,
      message: 'Network retried',
    );

    api.statesController.add(expectedState);
    api.clockController.add(expectedClock);
    api.queueController.add(expectedQueue);
    api.lyricsController.add(expectedLyrics);
    api.authController.add(expectedAuth);
    api.toastsController.add(expectedToast);

    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(statesSub.read().value, expectedState);
    expect(clockSub.read().value, expectedClock);
    expect(queueSub.read().value, expectedQueue);
    expect(lyricsSub.read().value, expectedLyrics);
    expect(authSub.read().value, expectedAuth);
    expect(toastSub.read().value, expectedToast);

    container.dispose();
    containerDisposed = true;
    await Future<void>.delayed(const Duration(milliseconds: 10));

    expect(session.isDisposed, isTrue);
    expect(session.activeSubscriptionCount, 0);
    expect(api.statesController.hasListener, isFalse);
    expect(api.clockController.hasListener, isFalse);
    expect(api.queueController.hasListener, isFalse);
    expect(api.lyricsController.hasListener, isFalse);
    expect(api.authController.hasListener, isFalse);
    expect(api.toastsController.hasListener, isFalse);
  });

  test(
    'liked, recent, and preferences notifiers mutate and derive state cleanly',
    () async {
      final api = _FakeBridgeApi();
      final t1 = _sampleTrack('BV1one', '1', title: 'One');
      final t2 = _sampleTrack('BV1two', '2', title: 'Two');
      api.recent = [t1];

      final container = ProviderContainer(
        overrides: [
          bridgeSessionProvider.overrideWith((ref) {
            final session = BridgeSession(
              api: api,
              onInit: () async {},
              onDispose: () {},
            );
            ref.onDispose(() {
              unawaited(session.dispose());
            });
            return session;
          }),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await Future<void>.delayed(Duration.zero);
        await api.close();
      });

      final initialLiked = await container.read(likedTracksProvider.future);
      expect(initialLiked, isEmpty);
      expect(container.read(likedIdsProvider), isEmpty);

      final likedNow = await container
          .read(likedTracksProvider.notifier)
          .toggleLike(t1);
      expect(likedNow, isTrue);
      expect(container.read(likedTracksProvider).value, [t1]);
      expect(container.read(likedIdsProvider), {trackIdKey(t1.id)});

      final unlikedNow = await container
          .read(likedTracksProvider.notifier)
          .toggleLike(t1);
      expect(unlikedNow, isFalse);
      expect(container.read(likedIdsProvider), isEmpty);

      final initialRecent = await container.read(recentTracksProvider.future);
      expect(initialRecent, [t1]);

      // Listening to queueSnapshotProvider refreshes recent tracks when active track changes.
      final queueSub = container.listen(queueSnapshotProvider, (_, _) {});
      await Future<void>.delayed(Duration.zero);
      api.recent = [t2, t1];
      api.queueController.add(
        QueueSnapshot(
          items: [t1],
          currentIndex: BigInt.zero,
          positionMs: BigInt.zero,
          playMode: PlayMode.sequential,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      api.queueController.add(
        QueueSnapshot(
          items: [t1, t2],
          currentIndex: BigInt.one,
          positionMs: BigInt.zero,
          playMode: PlayMode.sequential,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(recentTracksProvider).value, [t2, t1]);
      queueSub.close();

      final initialPrefs = await container.read(appPreferencesProvider.future);
      expect(initialPrefs.locale, 'zh');

      const updatedPrefs = AppPreferences(
        themeMode: 'dark',
        locale: 'en',
        motionMode: 'reduced',
        audioQuality: AudioQuality.hiRes,
        volume: 0.5,
        playMode: PlayMode.shuffle,
      );
      final saved = await container
          .read(appPreferencesProvider.notifier)
          .updatePreferences(updatedPrefs);
      expect(saved, updatedPrefs);
      expect(container.read(appPreferencesProvider).value, updatedPrefs);
      expect(api.prefs, updatedPrefs);
    },
  );

  test(
    'RecentTracksNotifier swallows background refresh errors and handles pre-populated queue',
    () async {
      final api = _FakeBridgeApi();
      final t1 = _sampleTrack('BV1init', '1', title: 'Init');
      final t2 = _sampleTrack('BV1next', '2', title: 'Next');
      api.recent = [t1];

      final uncaught = <Object>[];
      await runZonedGuarded(() async {
        final container = ProviderContainer(
          overrides: [
            bridgeSessionProvider.overrideWith((ref) {
              final session = BridgeSession(
                api: api,
                onInit: () async {},
                onDispose: () {},
              );
              ref.onDispose(() {
                unawaited(session.dispose());
              });
              return session;
            }),
          ],
        );

        final queueSub = container.listen(queueSnapshotProvider, (_, _) {});
        await Future<void>.delayed(Duration.zero);

        // Emit initial queue snapshot before recentTracksProvider builds.
        api.queueController.add(
          QueueSnapshot(
            items: [t1],
            currentIndex: BigInt.zero,
            positionMs: BigInt.zero,
            playMode: PlayMode.sequential,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 15));

        final initial = await container.read(recentTracksProvider.future);
        expect(initial, [t1]);
        final callsAfterBuild = api.listRecentCalls;

        // Switching to t2 while listRecent throws must not escape as unhandled.
        api.listRecentError = StateError('transient db error');
        api.queueController.add(
          QueueSnapshot(
            items: [t1, t2],
            currentIndex: BigInt.one,
            positionMs: BigInt.zero,
            playMode: PlayMode.sequential,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(api.listRecentCalls, callsAfterBuild + 1);
        expect(container.read(recentTracksProvider).value, [t1]);

        // Clearing the error and invalidating resets _lastTrackKey cleanly.
        api.listRecentError = null;
        api.recent = [t2, t1];
        container.invalidate(recentTracksProvider);
        expect(await container.read(recentTracksProvider.future), [t2, t1]);

        queueSub.close();
        container.dispose();
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await api.close();
      }, (error, _) => uncaught.add(error));

      expect(uncaught, isEmpty);
    },
  );

  test(
    'AppPreferencesNotifier serializes mutations, preserves volume/playMode, and isolates failures',
    () async {
      final api = _FakeBridgeApi();
      final container = ProviderContainer(
        overrides: [
          bridgeSessionProvider.overrideWith((ref) {
            final session = BridgeSession(
              api: api,
              onInit: () async {},
              onDispose: () {},
            );
            ref.onDispose(() {
              unawaited(session.dispose());
            });
            return session;
          }),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await Future<void>.delayed(Duration.zero);
        await api.close();
      });

      await container.read(appPreferencesProvider.future);
      final notifier = container.read(appPreferencesProvider.notifier);

      await notifier.setVolume(0.32);
      await notifier.setPlayMode(PlayMode.shuffle);
      final patched = await notifier.patchPreferences(
        themeMode: 'dark',
        locale: 'en',
      );

      expect(patched, isNotNull);
      expect(patched!.themeMode, 'dark');
      expect(patched.locale, 'en');
      expect(patched.volume, closeTo(0.32, 0.001));
      expect(patched.playMode, PlayMode.shuffle);
      expect(api.prefs.volume, closeTo(0.32, 0.001));
      expect(api.prefs.playMode, PlayMode.shuffle);

      // Simulate a failing queued update followed by a valid patch.
      final failingApi = _FailingPrefsBridgeApi(initial: api.prefs);
      final failContainer = ProviderContainer(
        overrides: [
          bridgeSessionProvider.overrideWith((ref) {
            final session = BridgeSession(
              api: failingApi,
              onInit: () async {},
              onDispose: () {},
            );
            ref.onDispose(() {
              unawaited(session.dispose());
            });
            return session;
          }),
        ],
      );
      addTearDown(() async {
        failContainer.dispose();
        await Future<void>.delayed(Duration.zero);
        await failingApi.close();
      });

      await failContainer.read(appPreferencesProvider.future);
      final failNotifier = failContainer.read(appPreferencesProvider.notifier);
      failingApi.failNextUpdate = true;

      final f1 = failNotifier.patchPreferences(themeMode: 'light');
      final f2 = failNotifier.patchPreferences(motionMode: 'reduced');
      await expectLater(f1, throwsA(isA<BridgeError>()));
      final second = await f2;
      expect(second!.themeMode, 'dark');
      expect(second.motionMode, 'reduced');
      expect(second.volume, closeTo(0.32, 0.001));
      expect(second.playMode, PlayMode.shuffle);
    },
  );
}

class _FailingPrefsBridgeApi extends _FakeBridgeApi {
  _FailingPrefsBridgeApi({required AppPreferences initial}) {
    prefs = initial;
  }

  bool failNextUpdate = false;

  @override
  Future<AppPreferences> crateApiUpdatePreferences({
    required AppPreferences prefs,
  }) async {
    if (failNextUpdate) {
      failNextUpdate = false;
      throw const BridgeError(code: 'CFG', message: 'disk full');
    }
    return super.crateApiUpdatePreferences(prefs: prefs);
  }
}
