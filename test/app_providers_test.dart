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

  int nextPlaylistId = 2;
  final Map<int, List<Track>> playlistItems = {1: []};
  final List<Playlist> playlists = [
    Playlist(
      id: 1,
      name: '我喜欢的',
      isBuiltinLiked: true,
      trackCount: BigInt.zero,
    ),
  ];
  final List<BiliCollection> savedCollections = [];
  List<Track> toplist = [];
  final Map<int, List<Track>> regionPages = {};
  final List<FavFolder> favFolders = [];
  int fetchFavFoldersCalls = 0;
  int listeningStatsCalls = 0;
  ListeningStats stats = ListeningStats(
    totalListenedMs: BigInt.from(60000),
    totalPlays: BigInt.from(3),
    uniqueTracks: BigInt.from(2),
    weeklyTop: const [],
    allTimeTop: const [],
    annualTags: const [],
    weeklyDailyCounts: U64Array7.init(),
    timeDistributionPct: U8Array4.init(),
  );

  void _syncPlaylistCount(int id) {
    final idx = playlists.indexWhere((p) => p.id == id);
    if (idx < 0) return;
    final p = playlists[idx];
    playlists[idx] = Playlist(
      id: p.id,
      name: p.name,
      isBuiltinLiked: p.isBuiltinLiked,
      trackCount: BigInt.from(playlistItems[id]?.length ?? 0),
    );
  }

  @override
  Future<QueueSnapshot> crateApiRestoreQueueSnapshot() async => QueueSnapshot(
    items: const [],
    positionMs: BigInt.zero,
    playMode: PlayMode.sequential,
  );

  @override
  Future<List<Track>> crateApiFetchToplist() async => List<Track>.of(toplist);

  @override
  Future<List<Track>> crateApiFetchRegionRcmd({
    required int page,
    required int count,
  }) async => List<Track>.of(regionPages[page] ?? const []);

  @override
  Future<List<Track>> crateApiFetchRelatedTracks({
    required String bvid,
  }) async => const [];

  @override
  Future<List<Track>> crateApiStartRoaming({String? seedBvid}) async =>
      const [];

  @override
  Future<List<BiliCollection>> crateApiSearchCollections({
    required String keyword,
    required int page,
  }) async => const [];

  @override
  Future<List<FavFolder>> crateApiFetchFavFolders({required int uid}) async {
    fetchFavFoldersCalls++;
    return List<FavFolder>.of(favFolders);
  }

  @override
  Future<FavItemsPage> crateApiFetchFavItems({
    required FavFolder folder,
    required int page,
    required int pageSize,
  }) async => const FavItemsPage(items: [], hasMore: false);

  @override
  Future<GeetestChallenge> crateApiStartSmsCaptcha() async =>
      throw UnimplementedError();

  @override
  Future<GeetestResult> crateApiRunSmsGeetest({
    required GeetestChallenge challenge,
  }) async => throw UnimplementedError();

  @override
  Future<SmsSendResult> crateApiSendSmsCode({
    required String countryCid,
    required String phone,
    required GeetestChallenge challenge,
    required GeetestResult result,
  }) async => throw UnimplementedError();

  @override
  Future<AuthStatus> crateApiSubmitSmsLogin({
    required String countryCid,
    required String phone,
    required String code,
    required String captchaKey,
  }) async => throw UnimplementedError();

  @override
  Future<List<BiliCollection>> crateApiListSavedCollections() async =>
      List<BiliCollection>.of(savedCollections);

  @override
  Future<bool> crateApiToggleSavedCollection({
    required BiliCollection collection,
  }) async {
    final idx = savedCollections.indexWhere((c) => c.id == collection.id);
    if (idx >= 0) {
      savedCollections.removeAt(idx);
      return false;
    }
    savedCollections.add(collection);
    return true;
  }

  @override
  Future<bool> crateApiRemoveSavedCollection({
    required String collectionId,
  }) async {
    final before = savedCollections.length;
    savedCollections.removeWhere((c) => c.id == collectionId);
    return savedCollections.length != before;
  }

  @override
  Future<List<Playlist>> crateApiListPlaylists() async =>
      List<Playlist>.of(playlists);

  @override
  Future<Playlist> crateApiCreatePlaylist({required String name}) async {
    final id = nextPlaylistId++;
    final pl = Playlist(
      id: id,
      name: name,
      isBuiltinLiked: false,
      trackCount: BigInt.zero,
    );
    playlists.add(pl);
    playlistItems[id] = [];
    return pl;
  }

  @override
  Future<Playlist> crateApiRenamePlaylist({
    required int playlistId,
    required String newName,
  }) async {
    final idx = playlists.indexWhere((p) => p.id == playlistId);
    final old = playlists[idx];
    final next = Playlist(
      id: old.id,
      name: newName,
      isBuiltinLiked: old.isBuiltinLiked,
      trackCount: old.trackCount,
    );
    playlists[idx] = next;
    return next;
  }

  @override
  Future<void> crateApiDeletePlaylist({required int playlistId}) async {
    playlists.removeWhere((p) => p.id == playlistId);
    playlistItems.remove(playlistId);
  }

  @override
  Future<List<Track>> crateApiPlaylistTracks({required int playlistId}) async =>
      List<Track>.of(playlistItems[playlistId] ?? const []);

  @override
  Future<bool> crateApiAddToPlaylist({
    required int playlistId,
    required Track track,
  }) async {
    final list = playlistItems.putIfAbsent(playlistId, () => []);
    if (list.any((t) => t.id == track.id)) return false;
    list.add(track);
    _syncPlaylistCount(playlistId);
    return true;
  }

  @override
  Future<bool> crateApiRemoveFromPlaylist({
    required int playlistId,
    required String bvid,
    required String cid,
  }) async {
    final list = playlistItems[playlistId] ?? [];
    final before = list.length;
    list.removeWhere((t) => t.id.bvid == bvid && t.id.cid == cid);
    _syncPlaylistCount(playlistId);
    return list.length != before;
  }

  @override
  Future<bool> crateApiMoveTrackBetweenPlaylists({
    required int fromId,
    required int toId,
    required Track track,
  }) async {
    final added = await crateApiAddToPlaylist(playlistId: toId, track: track);
    await crateApiRemoveFromPlaylist(
      playlistId: fromId,
      bvid: track.id.bvid,
      cid: track.id.cid,
    );
    return added;
  }

  @override
  Future<int> crateApiSetLyricOffset({
    required String bvid,
    required String cid,
    required int offsetMs,
  }) async => offsetMs.clamp(-10000, 10000);

  @override
  Future<ListeningStats> crateApiGetListeningStats() async {
    listeningStatsCalls++;
    return stats;
  }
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

  test(
    'M2 providers handle playlists, collections, stats, discovery, and favFolders auth changes',
    () async {
      final api = _FakeBridgeApi();
      final t1 = _sampleTrack('BV1M2A', '1', title: 'Alpha');
      final t2 = _sampleTrack('BV1M2B', '2', title: 'Beta');
      final t3 = _sampleTrack('BV1M2C', '3', title: 'Gamma');
      api.toplist = [t1];
      api.regionPages[1] = [t1, t2];
      api.regionPages[2] = [t2, t3];
      api.favFolders.add(
        FavFolder(
          id: 99,
          mid: 42,
          title: 'My Favs',
          mediaCount: 5,
          isSeason: false,
        ),
      );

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

      // Playlists CRUD + move
      final initialPlaylists = await container.read(playlistsProvider.future);
      expect(initialPlaylists.length, 1);
      final plNotifier = container.read(playlistsProvider.notifier);
      final plA = await plNotifier.createPlaylist('A');
      final plB = await plNotifier.createPlaylist('B');
      expect(await plNotifier.addToPlaylist(plA.id, t1), isTrue);
      expect(await plNotifier.moveTrackBetweenPlaylists(plA.id, plB.id, t1), isTrue);
      expect(
        container.read(playlistsProvider).value!.firstWhere((p) => p.id == plA.id).trackCount,
        BigInt.zero,
      );
      expect(
        container.read(playlistsProvider).value!.firstWhere((p) => p.id == plB.id).trackCount,
        BigInt.one,
      );
      await plNotifier.renamePlaylist(plB.id, 'B2');
      expect(
        container.read(playlistsProvider).value!.firstWhere((p) => p.id == plB.id).name,
        'B2',
      );
      await plNotifier.removeFromPlaylist(plB.id, t1.id.bvid, t1.id.cid);
      await plNotifier.deletePlaylist(plB.id);
      expect(
        container.read(playlistsProvider).value!.any((p) => p.id == plB.id),
        isFalse,
      );

      // Saved collections
      final col = BiliCollection(
        id: 'season:7',
        kind: CollectionKind.ugcSeason,
        title: 'Season 7',
        owner: t1.artist,
        coverUrl: t1.coverUrl,
        tracks: [t1],
      );
      final colNotifier = container.read(savedCollectionsProvider.notifier);
      expect(await container.read(savedCollectionsProvider.future), isEmpty);
      expect(await colNotifier.toggleSavedCollection(col), isTrue);
      expect(container.read(savedCollectionsProvider).value, [col]);
      expect(await colNotifier.removeSavedCollection('season:7'), isTrue);
      expect(container.read(savedCollectionsProvider).value, isEmpty);

      // Listening stats
      final stats = await container.read(listeningStatsProvider.future);
      expect(stats.totalPlays, BigInt.from(3));
      await container.read(listeningStatsProvider.notifier).refresh();
      expect(api.listeningStatsCalls, 2);

      // Toplist & RegionRcmd loadMore deduplication
      expect(await container.read(toplistProvider.future), [t1]);
      expect(await container.read(regionRcmdProvider.future), [t1, t2]);
      await container.read(regionRcmdProvider.notifier).loadMore();
      expect(container.read(regionRcmdProvider).value, [t1, t2, t3]);
      await container.read(regionRcmdProvider.notifier).loadMore();
      expect(
        container.read(regionRcmdProvider.notifier).hasMore,
        isFalse,
      );

      // FavFolders reacts to authStatusProvider
      final favSub = container.listen(favFoldersProvider, (_, _) {});
      addTearDown(favSub.close);
      expect(await container.read(favFoldersProvider.future), isEmpty);
      expect(api.fetchFavFoldersCalls, 0);

      final authSub = container.listen(authStatusProvider, (_, _) {});
      addTearDown(authSub.close);
      await Future<void>.delayed(Duration.zero);
      api.authController.add(
        const AuthStatus(loggedIn: true, uid: '42', username: 'U'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(favSub.read().value, api.favFolders);
      expect(api.fetchFavFoldersCalls, 1);

      api.authController.add(const AuthStatus(loggedIn: false));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(favSub.read().value, isEmpty);
    },
  );

  test(
    'RegionRcmdNotifier ignores stale loadMore and overlapping refresh after refresh or invalidate',
    () async {
      final api = _ControlledRegionBridgeApi();
      final tOld1 = _sampleTrack('BV1OLD1', '1', title: 'Old 1');
      final tStale2 = _sampleTrack('BV1STALE2', '2', title: 'Stale 2');
      final tFresh1 = _sampleTrack('BV1FRESH1', '1', title: 'Fresh 1');
      final tFresh2 = _sampleTrack('BV1FRESH2', '2', title: 'Fresh 2');
      final tRebuilt1 = _sampleTrack('BV1REB1', '1', title: 'Rebuilt 1');
      final tRebuilt2 = _sampleTrack('BV1REB2', '2', title: 'Rebuilt 2');
      final tRefreshA = _sampleTrack('BV1REFA', '1', title: 'Refresh A');
      final tRefreshB = _sampleTrack('BV1REFB', '1', title: 'Refresh B');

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

      final sub = container.listen(regionRcmdProvider, (_, _) {});
      addTearDown(sub.close);

      // Initial build (page 1)
      final build1 = await api.nextRequest(1);
      build1.complete([tOld1]);
      expect(await container.read(regionRcmdProvider.future), [tOld1]);

      final notifier = container.read(regionRcmdProvider.notifier);

      // Start stale loadMore (page 2), then refresh (page 1) and start newer loadMore (page 2).
      final staleLoadMoreFuture = notifier.loadMore();
      final stalePage2 = await api.nextRequest(2);
      expect(notifier.isLoadingMore, isTrue);

      final refreshFuture = notifier.refresh();
      final refreshPage1 = await api.nextRequest(1);
      refreshPage1.complete([tFresh1]);
      await refreshFuture;
      expect(container.read(regionRcmdProvider).value, [tFresh1]);
      expect(notifier.isLoadingMore, isFalse);

      final newerLoadMoreFuture = notifier.loadMore();
      final newerPage2 = await api.nextRequest(2);
      expect(notifier.isLoadingMore, isTrue);

      // Resolve stale loadMore (returns empty or stale tracks) -> must be ignored completely,
      // leaving newer loadMore still active (isLoadingMore == true) and hasMore == true.
      stalePage2.complete([tStale2]);
      await staleLoadMoreFuture;
      expect(container.read(regionRcmdProvider).value, [tFresh1]);
      expect(notifier.hasMore, isTrue);
      expect(notifier.isLoadingMore, isTrue);

      // Resolve newer loadMore -> merges cleanly onto refreshed page 1.
      newerPage2.complete([tFresh2]);
      await newerLoadMoreFuture;
      expect(container.read(regionRcmdProvider).value, [tFresh1, tFresh2]);
      expect(notifier.isLoadingMore, isFalse);

      // Start stale loadMore (page 3), then invalidate provider (re-runs build).
      final staleAfterInvalidateFuture = notifier.loadMore();
      final stalePage3 = await api.nextRequest(3);

      container.invalidate(regionRcmdProvider);
      final rebuiltPage1 = await api.nextRequest(1);
      rebuiltPage1.complete([tRebuilt1]);
      expect(await container.read(regionRcmdProvider.future), [tRebuilt1]);

      final rebuiltNotifier = container.read(regionRcmdProvider.notifier);
      stalePage3.complete([]);
      await staleAfterInvalidateFuture;
      expect(container.read(regionRcmdProvider).value, [tRebuilt1]);
      expect(rebuiltNotifier.hasMore, isTrue);

      // Overlapping refresh calls: stale refresh A completes after newer refresh B.
      final refreshAFuture = rebuiltNotifier.refresh();
      final refreshACompleter = await api.nextRequest(1);
      final refreshBFuture = rebuiltNotifier.refresh();
      final refreshBCompleter = await api.nextRequest(1);
      refreshBCompleter.complete([tRefreshB]);
      await refreshBFuture;
      expect(container.read(regionRcmdProvider).value, [tRefreshB]);

      refreshACompleter.complete([tRefreshA]);
      await refreshAFuture;
      expect(container.read(regionRcmdProvider).value, [tRefreshB]);

      // Sanity: next loadMore after refresh B fetches page 2 and merges cleanly.
      final afterRefreshLoadMore = rebuiltNotifier.loadMore();
      final page2AfterRefresh = await api.nextRequest(2);
      page2AfterRefresh.complete([tRebuilt2]);
      await afterRefreshLoadMore;
      expect(container.read(regionRcmdProvider).value, [tRefreshB, tRebuilt2]);
    },
  );
}

class _ControlledRegionBridgeApi extends _FakeBridgeApi {
  final List<(int page, Completer<List<Track>> completer)> _pending = [];

  Future<Completer<List<Track>>> nextRequest(int expectedPage) async {
    for (var i = 0; i < 20; i++) {
      final idx = _pending.indexWhere((entry) => entry.$1 == expectedPage);
      if (idx >= 0) {
        return _pending.removeAt(idx).$2;
      }
      await Future<void>.delayed(Duration.zero);
    }
    throw StateError(
      'No pending fetchRegionRcmd(page: $expectedPage); pending=${_pending.map((e) => e.$1).toList()}',
    );
  }

  @override
  Future<List<Track>> crateApiFetchRegionRcmd({
    required int page,
    required int count,
  }) {
    final completer = Completer<List<Track>>();
    _pending.add((page, completer));
    return completer.future;
  }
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
