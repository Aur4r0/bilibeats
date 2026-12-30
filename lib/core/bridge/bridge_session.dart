import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'api.dart' as bridge_api;
import 'frb_generated.dart';

final bridgeSessionProvider = Provider<BridgeSession>((ref) {
  final session = BridgeSession();
  ref.onDispose(() {
    unawaited(session.dispose());
  });
  return session;
});

/// Manages the FRB v2 runtime lifecycle and tracks active Rust event streams
/// so every subscription is cancelled deterministically on teardown.
class BridgeSession {
  BridgeSession({
    this.manageRuntime = true,
    this._onInit,
    this._onDispose,
    RustLibApi? api,
  }) : _injectedApi = api;

  final bool manageRuntime;
  final Future<void> Function()? _onInit;
  final void Function()? _onDispose;
  final RustLibApi? _injectedApi;
  final Set<StreamSubscription<Object?>> _subscriptions = {};
  Future<void>? _initFuture;
  Future<void>? _disposeFuture;
  bool _initialized = false;
  bool _runtimeDisposed = false;
  bool _disposed = false;

  bool get isInitialized => _initialized;
  bool get isDisposed => _disposed;
  int get activeSubscriptionCount => _subscriptions.length;

  /// Initializes [RustLib] once. Safe to call repeatedly or concurrently.
  Future<void> ensureInitialized() {
    if (_disposed) {
      throw StateError('BridgeSession has already been disposed');
    }
    return _initFuture ??= _runInit();
  }

  Future<void> _runInit() async {
    try {
      await (_onInit?.call() ?? RustLib.init());
      if (_disposed) {
        _disposeRuntimeOnce();
        return;
      }
      _initialized = true;
    } catch (_) {
      _initFuture = null;
      rethrow;
    }
  }

  void _disposeRuntimeOnce() {
    if (manageRuntime && !_runtimeDisposed) {
      _runtimeDisposed = true;
      _initialized = false;
      (_onDispose ?? RustLib.dispose)();
    }
  }

  void _ensureNotDisposed() {
    if (_disposed) {
      throw StateError('BridgeSession has already been disposed');
    }
  }

  Future<String> ping(String input) async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiPing(input: input) ??
        bridge_api.ping(input: input);
  }

  Future<void> playBvid(String bvid) async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiPlayBvid(bvid: bvid) ??
        bridge_api.playBvid(bvid: bvid);
  }

  Future<void> playTrack(bridge_api.Track track) async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiPlayTrack(track: track) ??
        bridge_api.playTrack(track: track);
  }

  Future<void> playQueue(
    List<bridge_api.Track> tracks, {
    int startIndex = 0,
  }) async {
    await ensureInitialized();
    _ensureNotDisposed();
    final clampedStart = startIndex < 0 ? 0 : startIndex;
    final start = BigInt.from(clampedStart);
    return _injectedApi?.crateApiPlayQueue(tracks: tracks, startIndex: start) ??
        bridge_api.playQueue(tracks: tracks, startIndex: start);
  }

  Future<void> enqueueTrack(bridge_api.Track track) async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiEnqueueTrack(track: track) ??
        bridge_api.enqueueTrack(track: track);
  }

  Future<void> playQueueIndex(int index) async {
    RangeError.checkNotNegative(index, 'index');
    await ensureInitialized();
    _ensureNotDisposed();
    final idx = BigInt.from(index);
    return _injectedApi?.crateApiPlayQueueIndex(index: idx) ??
        bridge_api.playQueueIndex(index: idx);
  }

  Future<void> removeQueueIndex(int index) async {
    RangeError.checkNotNegative(index, 'index');
    await ensureInitialized();
    _ensureNotDisposed();
    final idx = BigInt.from(index);
    return _injectedApi?.crateApiRemoveQueueIndex(index: idx) ??
        bridge_api.removeQueueIndex(index: idx);
  }

  Future<void> clearQueue() async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiClearQueue() ?? bridge_api.clearQueue();
  }

  Future<void> nextTrack() async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiNextTrack() ?? bridge_api.nextTrack();
  }

  Future<void> prevTrack() async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiPrevTrack() ?? bridge_api.prevTrack();
  }

  Future<void> togglePause() async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiTogglePause() ?? bridge_api.togglePause();
  }

  Future<void> seekMs(int positionMs) async {
    await ensureInitialized();
    _ensureNotDisposed();
    final clamped = positionMs < 0 ? 0 : positionMs;
    final pos = BigInt.from(clamped);
    return _injectedApi?.crateApiSeekMs(positionMs: pos) ??
        bridge_api.seekMs(positionMs: pos);
  }

  Future<void> setVolume(double volume) async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiSetVolume(volume: volume) ??
        bridge_api.setVolume(volume: volume);
  }

  Future<void> setPlayMode(bridge_api.PlayMode mode) async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiSetPlayMode(mode: mode) ??
        bridge_api.setPlayMode(mode: mode);
  }

  Future<void> stopPlayback() async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiStopPlayback() ?? bridge_api.stopPlayback();
  }

  Future<bridge_api.QueueSnapshot> restoreQueueSnapshot() async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiRestoreQueueSnapshot() ??
        bridge_api.restoreQueueSnapshot();
  }

  Future<List<bridge_api.Track>> fetchToplist() async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiFetchToplist() ?? bridge_api.fetchToplist();
  }

  Future<List<bridge_api.Track>> fetchRegionRcmd({
    int page = 1,
    int count = 20,
  }) async {
    await ensureInitialized();
    _ensureNotDisposed();
    final clampedPage = page < 1 ? 1 : page;
    final clampedCount = count < 1 ? 1 : count;
    return _injectedApi?.crateApiFetchRegionRcmd(
          page: clampedPage,
          count: clampedCount,
        ) ??
        bridge_api.fetchRegionRcmd(page: clampedPage, count: clampedCount);
  }

  Future<List<bridge_api.Track>> fetchRelatedTracks(String bvid) async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiFetchRelatedTracks(bvid: bvid) ??
        bridge_api.fetchRelatedTracks(bvid: bvid);
  }

  Future<List<bridge_api.Track>> startRoaming({String? seedBvid}) async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiStartRoaming(seedBvid: seedBvid) ??
        bridge_api.startRoaming(seedBvid: seedBvid);
  }

  Future<List<bridge_api.BiliCollection>> searchCollections(
    String keyword, {
    int page = 1,
  }) async {
    await ensureInitialized();
    _ensureNotDisposed();
    final clampedPage = page < 1 ? 1 : page;
    return _injectedApi?.crateApiSearchCollections(
          keyword: keyword,
          page: clampedPage,
        ) ??
        bridge_api.searchCollections(keyword: keyword, page: clampedPage);
  }

  Future<List<bridge_api.FavFolder>> fetchFavFolders(int uid) async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiFetchFavFolders(uid: uid) ??
        bridge_api.fetchFavFolders(uid: uid);
  }

  Future<bridge_api.FavItemsPage> fetchFavItems(
    bridge_api.FavFolder folder, {
    int page = 1,
    int pageSize = 20,
  }) async {
    await ensureInitialized();
    _ensureNotDisposed();
    final clampedPage = page < 1 ? 1 : page;
    final clampedSize = pageSize < 1 ? 1 : pageSize;
    return _injectedApi?.crateApiFetchFavItems(
          folder: folder,
          page: clampedPage,
          pageSize: clampedSize,
        ) ??
        bridge_api.fetchFavItems(
          folder: folder,
          page: clampedPage,
          pageSize: clampedSize,
        );
  }

  Future<bridge_api.GeetestChallenge> startSmsCaptcha() async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiStartSmsCaptcha() ??
        bridge_api.startSmsCaptcha();
  }

  Future<bridge_api.GeetestResult> runSmsGeetest(
    bridge_api.GeetestChallenge challenge,
  ) async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiRunSmsGeetest(challenge: challenge) ??
        bridge_api.runSmsGeetest(challenge: challenge);
  }

  Future<bridge_api.SmsSendResult> sendSmsCode({
    required String countryCid,
    required String phone,
    required bridge_api.GeetestChallenge challenge,
    required bridge_api.GeetestResult result,
  }) async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiSendSmsCode(
          countryCid: countryCid,
          phone: phone,
          challenge: challenge,
          result: result,
        ) ??
        bridge_api.sendSmsCode(
          countryCid: countryCid,
          phone: phone,
          challenge: challenge,
          result: result,
        );
  }

  Future<bridge_api.AuthStatus> submitSmsLogin({
    required String countryCid,
    required String phone,
    required String code,
    required String captchaKey,
  }) async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiSubmitSmsLogin(
          countryCid: countryCid,
          phone: phone,
          code: code,
          captchaKey: captchaKey,
        ) ??
        bridge_api.submitSmsLogin(
          countryCid: countryCid,
          phone: phone,
          code: code,
          captchaKey: captchaKey,
        );
  }

  Future<List<bridge_api.Track>> searchTracks(
    String keyword, {
    int page = 1,
  }) async {
    await ensureInitialized();
    _ensureNotDisposed();
    final clampedPage = page < 1 ? 1 : page;
    return _injectedApi?.crateApiSearchTracks(
          keyword: keyword,
          page: clampedPage,
        ) ??
        bridge_api.searchTracks(keyword: keyword, page: clampedPage);
  }

  Future<bridge_api.BvidLookupResult> lookupBvid(String bvid) async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiLookupBvid(bvid: bvid) ??
        bridge_api.lookupBvid(bvid: bvid);
  }

  Future<bridge_api.QrLoginInfo> startQrLogin() async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiStartQrLogin() ?? bridge_api.startQrLogin();
  }

  Future<bridge_api.QrPollResult> pollQrLogin(String qrcodeKey) async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiPollQrLogin(qrcodeKey: qrcodeKey) ??
        bridge_api.pollQrLogin(qrcodeKey: qrcodeKey);
  }

  Future<bridge_api.AuthStatus> restoreSession() async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiRestoreSession() ??
        bridge_api.restoreSession();
  }

  Future<bridge_api.AuthStatus> logout() async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiLogout() ?? bridge_api.logout();
  }

  Future<bridge_api.AuthStatus> authStatus() async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiAuthStatus() ?? bridge_api.authStatus();
  }

  Future<List<bridge_api.Track>> listLiked() async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiListLiked() ?? bridge_api.listLiked();
  }

  Future<bool> toggleLike(bridge_api.Track track) async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiToggleLike(track: track) ??
        bridge_api.toggleLike(track: track);
  }

  Future<List<bridge_api.Track>> listRecent({int limit = 50}) async {
    await ensureInitialized();
    _ensureNotDisposed();
    final clamped = limit < 0 ? 0 : limit;
    final cap = BigInt.from(clamped);
    return _injectedApi?.crateApiListRecent(limit: cap) ??
        bridge_api.listRecent(limit: cap);
  }

  Future<List<bridge_api.BiliCollection>> listSavedCollections() async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiListSavedCollections() ??
        bridge_api.listSavedCollections();
  }

  Future<bool> toggleSavedCollection(
    bridge_api.BiliCollection collection,
  ) async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiToggleSavedCollection(
          collection: collection,
        ) ??
        bridge_api.toggleSavedCollection(collection: collection);
  }

  Future<bool> removeSavedCollection(String collectionId) async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiRemoveSavedCollection(
          collectionId: collectionId,
        ) ??
        bridge_api.removeSavedCollection(collectionId: collectionId);
  }

  Future<List<bridge_api.Playlist>> listPlaylists() async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiListPlaylists() ?? bridge_api.listPlaylists();
  }

  Future<bridge_api.Playlist> createPlaylist(String name) async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiCreatePlaylist(name: name) ??
        bridge_api.createPlaylist(name: name);
  }

  Future<bridge_api.Playlist> renamePlaylist(
    int playlistId,
    String newName,
  ) async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiRenamePlaylist(
          playlistId: playlistId,
          newName: newName,
        ) ??
        bridge_api.renamePlaylist(playlistId: playlistId, newName: newName);
  }

  Future<void> deletePlaylist(int playlistId) async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiDeletePlaylist(playlistId: playlistId) ??
        bridge_api.deletePlaylist(playlistId: playlistId);
  }

  Future<List<bridge_api.Track>> playlistTracks(int playlistId) async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiPlaylistTracks(playlistId: playlistId) ??
        bridge_api.playlistTracks(playlistId: playlistId);
  }

  Future<bool> addToPlaylist(int playlistId, bridge_api.Track track) async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiAddToPlaylist(
          playlistId: playlistId,
          track: track,
        ) ??
        bridge_api.addToPlaylist(playlistId: playlistId, track: track);
  }

  Future<bool> removeFromPlaylist(
    int playlistId,
    String bvid,
    String cid,
  ) async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiRemoveFromPlaylist(
          playlistId: playlistId,
          bvid: bvid,
          cid: cid,
        ) ??
        bridge_api.removeFromPlaylist(
          playlistId: playlistId,
          bvid: bvid,
          cid: cid,
        );
  }

  Future<bool> moveTrackBetweenPlaylists(
    int fromId,
    int toId,
    bridge_api.Track track,
  ) async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiMoveTrackBetweenPlaylists(
          fromId: fromId,
          toId: toId,
          track: track,
        ) ??
        bridge_api.moveTrackBetweenPlaylists(
          fromId: fromId,
          toId: toId,
          track: track,
        );
  }

  Future<int> setLyricOffset(String bvid, String cid, int offsetMs) async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiSetLyricOffset(
          bvid: bvid,
          cid: cid,
          offsetMs: offsetMs,
        ) ??
        bridge_api.setLyricOffset(bvid: bvid, cid: cid, offsetMs: offsetMs);
  }

  Future<bridge_api.ListeningStats> getListeningStats() async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiGetListeningStats() ??
        bridge_api.getListeningStats();
  }

  Future<bridge_api.LyricsDocument?> currentLyrics() async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiCurrentLyrics() ?? bridge_api.currentLyrics();
  }

  Future<bridge_api.AppPreferences> preferences() async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiPreferences() ?? bridge_api.preferences();
  }

  Future<bridge_api.AppPreferences> updatePreferences(
    bridge_api.AppPreferences prefs,
  ) async {
    await ensureInitialized();
    _ensureNotDisposed();
    return _injectedApi?.crateApiUpdatePreferences(prefs: prefs) ??
        bridge_api.updatePreferences(prefs: prefs);
  }

  /// Registers any stream subscription so [cancelAllSubscriptions] and
  /// [dispose] will cancel it cleanly.
  StreamSubscription<T> trackSubscription<T>(
    StreamSubscription<T> subscription,
  ) {
    if (_disposed) {
      unawaited(subscription.cancel());
      throw StateError('BridgeSession has already been disposed');
    }
    _subscriptions.add(subscription);
    return subscription;
  }

  Future<void> untrackAndCancel(
    StreamSubscription<Object?>? subscription,
  ) async {
    if (subscription == null) {
      return;
    }
    _subscriptions.remove(subscription);
    await subscription.cancel();
  }

  Future<StreamSubscription<T>> _subscribe<T>({
    required Stream<T> Function() openStream,
    required void Function(T event) onData,
    void Function(Object error, StackTrace stackTrace)? onError,
    void Function()? onDone,
  }) async {
    await ensureInitialized();
    _ensureNotDisposed();
    late final StreamSubscription<T> subscription;
    subscription = openStream().listen(
      onData,
      onError: onError,
      onDone: () {
        _subscriptions.remove(subscription);
        onDone?.call();
      },
      cancelOnError: false,
    );
    return trackSubscription(subscription);
  }

  Stream<T> _streamFor<T>(Stream<T> Function() openStream) {
    StreamSubscription<T>? innerSub;
    var cancelled = false;
    late final StreamController<T> controller;
    controller = StreamController<T>(
      onListen: () {
        unawaited(() async {
          try {
            await ensureInitialized();
            if (cancelled || _disposed) {
              if (!controller.isClosed) {
                await controller.close();
              }
              return;
            }
            innerSub = openStream().listen(
              (event) {
                if (!controller.isClosed) {
                  controller.add(event);
                }
              },
              onError: (Object error, StackTrace stackTrace) {
                if (!controller.isClosed) {
                  controller.addError(error, stackTrace);
                }
              },
              onDone: () {
                final sub = innerSub;
                if (sub != null) {
                  _subscriptions.remove(sub);
                }
                if (!controller.isClosed) {
                  unawaited(controller.close());
                }
              },
              cancelOnError: false,
            );
            trackSubscription(innerSub!);
          } catch (error, stackTrace) {
            if (!controller.isClosed) {
              controller.addError(error, stackTrace);
              await controller.close();
            }
          }
        }());
      },
      onCancel: () async {
        cancelled = true;
        final sub = innerSub;
        innerSub = null;
        await untrackAndCancel(sub);
      },
    );
    return controller.stream;
  }

  Stream<bridge_api.EngineStates> statesStream() => _streamFor(
    () =>
        _injectedApi?.crateApiSubscribeStates() ?? bridge_api.subscribeStates(),
  );

  Stream<bridge_api.PlaybackClockAnchor> clockStream() => _streamFor(
    () => _injectedApi?.crateApiSubscribeClock() ?? bridge_api.subscribeClock(),
  );

  Stream<bridge_api.QueueSnapshot> queueStream() => _streamFor(
    () => _injectedApi?.crateApiSubscribeQueue() ?? bridge_api.subscribeQueue(),
  );

  Stream<bridge_api.LyricsDocument?> lyricsStream() => _streamFor(
    () =>
        _injectedApi?.crateApiSubscribeLyrics() ?? bridge_api.subscribeLyrics(),
  );

  Stream<bridge_api.AuthStatus> authStream() => _streamFor(
    () => _injectedApi?.crateApiSubscribeAuth() ?? bridge_api.subscribeAuth(),
  );

  Stream<bridge_api.ToastEvent> toastsStream() => _streamFor(
    () =>
        _injectedApi?.crateApiSubscribeToasts() ?? bridge_api.subscribeToasts(),
  );

  Future<StreamSubscription<BigInt>> subscribeHeartbeat({
    required void Function(BigInt sequence) onData,
    void Function(Object error, StackTrace stackTrace)? onError,
    void Function()? onDone,
  }) {
    return _subscribe(
      openStream: () =>
          _injectedApi?.crateApiSubscribeHeartbeat() ??
          bridge_api.subscribeHeartbeat(),
      onData: onData,
      onError: onError,
      onDone: onDone,
    );
  }

  Future<StreamSubscription<bridge_api.PlaybackClockAnchor>> subscribeClock({
    required void Function(bridge_api.PlaybackClockAnchor anchor) onData,
    void Function(Object error, StackTrace stackTrace)? onError,
    void Function()? onDone,
  }) {
    return _subscribe(
      openStream: () =>
          _injectedApi?.crateApiSubscribeClock() ?? bridge_api.subscribeClock(),
      onData: onData,
      onError: onError,
      onDone: onDone,
    );
  }

  Future<StreamSubscription<bridge_api.EngineStates>> subscribeStates({
    required void Function(bridge_api.EngineStates state) onData,
    void Function(Object error, StackTrace stackTrace)? onError,
    void Function()? onDone,
  }) {
    return _subscribe(
      openStream: () =>
          _injectedApi?.crateApiSubscribeStates() ??
          bridge_api.subscribeStates(),
      onData: onData,
      onError: onError,
      onDone: onDone,
    );
  }

  Future<StreamSubscription<bridge_api.QueueSnapshot>> subscribeQueue({
    required void Function(bridge_api.QueueSnapshot snapshot) onData,
    void Function(Object error, StackTrace stackTrace)? onError,
    void Function()? onDone,
  }) {
    return _subscribe(
      openStream: () =>
          _injectedApi?.crateApiSubscribeQueue() ?? bridge_api.subscribeQueue(),
      onData: onData,
      onError: onError,
      onDone: onDone,
    );
  }

  Future<StreamSubscription<bridge_api.LyricsDocument?>> subscribeLyrics({
    required void Function(bridge_api.LyricsDocument? lyrics) onData,
    void Function(Object error, StackTrace stackTrace)? onError,
    void Function()? onDone,
  }) {
    return _subscribe(
      openStream: () =>
          _injectedApi?.crateApiSubscribeLyrics() ??
          bridge_api.subscribeLyrics(),
      onData: onData,
      onError: onError,
      onDone: onDone,
    );
  }

  Future<StreamSubscription<bridge_api.AuthStatus>> subscribeAuth({
    required void Function(bridge_api.AuthStatus status) onData,
    void Function(Object error, StackTrace stackTrace)? onError,
    void Function()? onDone,
  }) {
    return _subscribe(
      openStream: () =>
          _injectedApi?.crateApiSubscribeAuth() ?? bridge_api.subscribeAuth(),
      onData: onData,
      onError: onError,
      onDone: onDone,
    );
  }

  Future<StreamSubscription<bridge_api.ToastEvent>> subscribeToasts({
    required void Function(bridge_api.ToastEvent event) onData,
    void Function(Object error, StackTrace stackTrace)? onError,
    void Function()? onDone,
  }) {
    return _subscribe(
      openStream: () =>
          _injectedApi?.crateApiSubscribeToasts() ??
          bridge_api.subscribeToasts(),
      onData: onData,
      onError: onError,
      onDone: onDone,
    );
  }

  Future<void> cancelAllSubscriptions() async {
    final active = List<StreamSubscription<Object?>>.of(_subscriptions);
    _subscriptions.clear();
    await Future.wait(active.map((sub) => sub.cancel()));
  }

  Future<void> dispose() {
    _disposed = true;
    return _disposeFuture ??= _runDispose();
  }

  Future<void> _runDispose() async {
    final initFuture = _initFuture;
    if (_initialized) {
      try {
        await (_injectedApi?.crateApiStopPlayback() ??
            bridge_api.stopPlayback());
      } catch (_) {
        // Best-effort shutdown: ignore if already stopped or uninitialized.
      }
    }
    await cancelAllSubscriptions();
    if (initFuture != null) {
      try {
        await initFuture;
      } catch (_) {
        // Init failed, so runtime was never initialized and must not be disposed.
        return;
      }
    }
    if (_initialized) {
      _disposeRuntimeOnce();
    }
  }
}
