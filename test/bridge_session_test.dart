import 'dart:async';

import 'package:bilibeats/core/bridge/api.dart';
import 'package:bilibeats/core/bridge/bridge_session.dart';
import 'package:bilibeats/core/bridge/frb_generated.dart';
import 'package:flutter_test/flutter_test.dart';

class _CountingRustLibApi implements RustLibApi {
  StreamController<BigInt> controller = StreamController<BigInt>.broadcast();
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

  final List<String> events = [];
  int pingCalls = 0;
  int subscribeCalls = 0;
  int statesSubscribeCalls = 0;
  int stopCalls = 0;
  BigInt? lastSeekMs;
  Object? stopError;

  Future<void> reset() async {
    await closeAll();
    controller = StreamController<BigInt>.broadcast();
    statesController = StreamController<EngineStates>.broadcast();
    clockController = StreamController<PlaybackClockAnchor>.broadcast();
    queueController = StreamController<QueueSnapshot>.broadcast();
    lyricsController = StreamController<LyricsDocument?>.broadcast();
    authController = StreamController<AuthStatus>.broadcast();
    toastsController = StreamController<ToastEvent>.broadcast();
    events.clear();
    pingCalls = 0;
    subscribeCalls = 0;
    statesSubscribeCalls = 0;
    stopCalls = 0;
    lastSeekMs = null;
    stopError = null;
  }

  Future<void> closeAll() async {
    await controller.close();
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
  Future<String> crateApiPing({required String input}) async {
    pingCalls++;
    return 'pong: $input';
  }

  @override
  Stream<BigInt> crateApiSubscribeHeartbeat() {
    subscribeCalls++;
    return controller.stream;
  }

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
    events.add('stopPlayback');
    final err = stopError;
    if (err != null) {
      throw err;
    }
  }

  @override
  Future<void> crateApiTogglePause() async {}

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
  Stream<EngineStates> crateApiSubscribeStates() {
    statesSubscribeCalls++;
    return statesController.stream;
  }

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

  @override
  Future<QueueSnapshot> crateApiRestoreQueueSnapshot() async => QueueSnapshot(
    items: const [],
    positionMs: BigInt.zero,
    playMode: PlayMode.sequential,
  );

  @override
  Future<List<Track>> crateApiFetchToplist() async => const [];

  @override
  Future<List<Track>> crateApiFetchRegionRcmd({
    required int page,
    required int count,
  }) async => const [];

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
  Future<List<FavFolder>> crateApiFetchFavFolders({required int uid}) async =>
      const [];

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
  Future<List<BiliCollection>> crateApiListSavedCollections() async => const [];

  @override
  Future<bool> crateApiToggleSavedCollection({
    required BiliCollection collection,
  }) async => false;

  @override
  Future<bool> crateApiRemoveSavedCollection({
    required String collectionId,
  }) async => false;

  @override
  Future<List<Playlist>> crateApiListPlaylists() async => const [];

  @override
  Future<Playlist> crateApiCreatePlaylist({required String name}) async =>
      throw UnimplementedError();

  @override
  Future<Playlist> crateApiRenamePlaylist({
    required int playlistId,
    required String newName,
  }) async => throw UnimplementedError();

  @override
  Future<void> crateApiDeletePlaylist({required int playlistId}) async {}

  @override
  Future<List<Track>> crateApiPlaylistTracks({required int playlistId}) async =>
      const [];

  @override
  Future<bool> crateApiAddToPlaylist({
    required int playlistId,
    required Track track,
  }) async => false;

  @override
  Future<bool> crateApiRemoveFromPlaylist({
    required int playlistId,
    required String bvid,
    required String cid,
  }) async => false;

  @override
  Future<bool> crateApiMoveTrackBetweenPlaylists({
    required int fromId,
    required int toId,
    required Track track,
  }) async => false;

  @override
  Future<int> crateApiSetLyricOffset({
    required String bvid,
    required String cid,
    required int offsetMs,
  }) async => offsetMs;

  @override
  Future<ListeningStats> crateApiGetListeningStats() async => ListeningStats(
    totalListenedMs: BigInt.zero,
    totalPlays: BigInt.zero,
    uniqueTracks: BigInt.zero,
    weeklyTop: const [],
    allTimeTop: const [],
    annualTags: const [],
    weeklyDailyCounts: U64Array7.init(),
    timeDistributionPct: U8Array4.init(),
  );
}

void main() {
  final fakeApi = _CountingRustLibApi();

  setUpAll(() {
    RustLib.initMock(api: fakeApi);
  });

  setUp(() async {
    await fakeApi.reset();
  });

  tearDownAll(() async {
    await fakeApi.closeAll();
  });

  test(
    'dispose during in-flight init disposes runtime once and blocks calls',
    () async {
      final initCompleter = Completer<void>();
      var disposeCalls = 0;

      final session = BridgeSession(
        onInit: () => initCompleter.future,
        onDispose: () => disposeCalls++,
      );

      final pingFuture = session.ping('hello');
      final subFuture = session.subscribeHeartbeat(onData: (_) {});
      final dispose1 = session.dispose();
      final dispose2 = session.dispose();

      var dispose1Done = false;
      unawaited(dispose1.then((_) => dispose1Done = true));
      await Future<void>.delayed(Duration.zero);
      expect(dispose1Done, isFalse);

      initCompleter.complete();

      await expectLater(pingFuture, throwsStateError);
      await expectLater(subFuture, throwsStateError);
      await Future.wait([dispose1, dispose2]);

      expect(disposeCalls, 1);
      expect(session.isInitialized, isFalse);
      expect(session.isDisposed, isTrue);
      expect(fakeApi.pingCalls, 0);
      expect(fakeApi.subscribeCalls, 0);

      await expectLater(session.ping('after'), throwsStateError);
      await expectLater(
        session.subscribeHeartbeat(onData: (_) {}),
        throwsStateError,
      );
    },
  );

  test('dispose cancels tracked subscriptions before returning', () async {
    var disposeCalls = 0;

    final session = BridgeSession(
      onInit: () async {},
      onDispose: () => disposeCalls++,
    );

    await session.subscribeHeartbeat(onData: (_) {});
    expect(fakeApi.controller.hasListener, isTrue);
    expect(session.activeSubscriptionCount, 1);

    await Future.wait([session.dispose(), session.dispose()]);

    expect(fakeApi.controller.hasListener, isFalse);
    expect(session.activeSubscriptionCount, 0);
    expect(disposeCalls, 1);
  });

  test('dispose during failed init does not call onDispose', () async {
    final initCompleter = Completer<void>();
    var disposeCalls = 0;

    final session = BridgeSession(
      onInit: () => initCompleter.future,
      onDispose: () => disposeCalls++,
    );

    final initFuture = session.ensureInitialized();
    final disposeFuture = session.dispose();

    initCompleter.completeError(StateError('boom'));

    await expectLater(initFuture, throwsStateError);
    await disposeFuture;
    expect(disposeCalls, 0);
  });

  test(
    'dispose calls stopPlayback before cancelling streams and disposing runtime',
    () async {
      final session = BridgeSession(
        onInit: () async {},
        onDispose: () => fakeApi.events.add('runtimeDispose'),
      );

      await session.subscribeHeartbeat(onData: (_) {}, onDone: () {});
      await session.dispose();

      expect(fakeApi.stopCalls, 1);
      expect(fakeApi.controller.hasListener, isFalse);
      expect(fakeApi.events, ['stopPlayback', 'runtimeDispose']);
    },
  );

  test('dispose ignores stopPlayback errors and still cleans up', () async {
    fakeApi.stopError = StateError('already stopped');
    var disposeCalls = 0;
    final session = BridgeSession(
      onInit: () async {},
      onDispose: () => disposeCalls++,
    );

    await session.subscribeHeartbeat(onData: (_) {});
    await session.dispose();

    expect(fakeApi.stopCalls, 1);
    expect(fakeApi.controller.hasListener, isFalse);
    expect(disposeCalls, 1);
  });

  test('dispose does not call stopPlayback when never initialized', () async {
    var disposeCalls = 0;
    final session = BridgeSession(
      onInit: () async {},
      onDispose: () => disposeCalls++,
    );

    await session.dispose();

    expect(fakeApi.stopCalls, 0);
    expect(disposeCalls, 0);
  });

  test('seekMs clamps negative values to zero', () async {
    final session = BridgeSession(onInit: () async {}, onDispose: () {});
    await session.seekMs(-250);
    expect(fakeApi.lastSeekMs, BigInt.zero);

    await session.seekMs(4200);
    expect(fakeApi.lastSeekMs, BigInt.from(4200));
    await session.dispose();
  });

  test('new stream subscriptions clean up deterministically on dispose', () async {
    final session = BridgeSession(onInit: () async {}, onDispose: () {});

    await session.subscribeStates(onData: (_) {});
    await session.subscribeClock(onData: (_) {});
    await session.subscribeQueue(onData: (_) {});
    await session.subscribeLyrics(onData: (_) {});
    await session.subscribeAuth(onData: (_) {});
    await session.subscribeToasts(onData: (_) {});

    expect(session.activeSubscriptionCount, 6);
    expect(fakeApi.statesController.hasListener, isTrue);
    expect(fakeApi.clockController.hasListener, isTrue);
    expect(fakeApi.queueController.hasListener, isTrue);
    expect(fakeApi.lyricsController.hasListener, isTrue);
    expect(fakeApi.authController.hasListener, isTrue);
    expect(fakeApi.toastsController.hasListener, isTrue);

    await session.dispose();

    expect(session.activeSubscriptionCount, 0);
    expect(fakeApi.statesController.hasListener, isFalse);
    expect(fakeApi.clockController.hasListener, isFalse);
    expect(fakeApi.queueController.hasListener, isFalse);
    expect(fakeApi.lyricsController.hasListener, isFalse);
    expect(fakeApi.authController.hasListener, isFalse);
    expect(fakeApi.toastsController.hasListener, isFalse);
  });

  test('statesStream cancels upstream subscription cleanly', () async {
    final session = BridgeSession(onInit: () async {}, onDispose: () {});
    final received = <EngineStates>[];
    final sub = session.statesStream().listen(received.add);

    await Future<void>.delayed(Duration.zero);
    expect(session.activeSubscriptionCount, 1);
    expect(fakeApi.statesController.hasListener, isTrue);

    const playing = EngineStates(
      playback: PlaybackState.playing,
      network: NetworkState.streaming,
      outputDevice: OutputDeviceState.ready,
    );
    fakeApi.statesController.add(playing);
    await Future<void>.delayed(Duration.zero);
    expect(received, [playing]);

    await sub.cancel();
    expect(session.activeSubscriptionCount, 0);
    expect(fakeApi.statesController.hasListener, isFalse);

    await session.dispose();
  });

  test('statesStream cancelled during in-flight init never subscribes upstream', () async {
    final initCompleter = Completer<void>();
    final session = BridgeSession(
      onInit: () => initCompleter.future,
      onDispose: () {},
    );

    final sub = session.statesStream().listen((_) {});
    await Future<void>.delayed(Duration.zero);
    await sub.cancel();

    initCompleter.complete();
    await Future<void>.delayed(const Duration(milliseconds: 10));

    expect(fakeApi.statesSubscribeCalls, 0);
    expect(session.activeSubscriptionCount, 0);
    expect(fakeApi.statesController.hasListener, isFalse);

    await session.dispose();
  });
}
