import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'api.dart';
import 'bridge_session.dart';

/// Canonical deduplication key combining `bvid` and `cid`.
String trackIdKey(TrackId id) => '${id.bvid}:${id.cid}';

final engineStatesProvider = StreamProvider<EngineStates>((ref) {
  return ref.watch(bridgeSessionProvider).statesStream();
});

final clockAnchorProvider = StreamProvider<PlaybackClockAnchor>((ref) {
  return ref.watch(bridgeSessionProvider).clockStream();
});

final queueSnapshotProvider = StreamProvider<QueueSnapshot>((ref) {
  return ref.watch(bridgeSessionProvider).queueStream();
});

final currentLyricsProvider = StreamProvider<LyricsDocument?>((ref) {
  return ref.watch(bridgeSessionProvider).lyricsStream();
});

final authStatusProvider = StreamProvider<AuthStatus>((ref) {
  return ref.watch(bridgeSessionProvider).authStream();
});

final toastStreamProvider = StreamProvider<ToastEvent>((ref) {
  return ref.watch(bridgeSessionProvider).toastsStream();
});

class LikedTracksNotifier extends AsyncNotifier<List<Track>> {
  @override
  Future<List<Track>> build() {
    return ref.watch(bridgeSessionProvider).listLiked();
  }

  Future<bool> toggleLike(Track track) async {
    final session = ref.read(bridgeSessionProvider);
    final liked = await session.toggleLike(track);
    final updated = await session.listLiked();
    if (ref.mounted) {
      state = AsyncData(updated);
    }
    return liked;
  }

  Future<void> refresh() async {
    final session = ref.read(bridgeSessionProvider);
    final tracks = await session.listLiked();
    if (!ref.mounted) {
      return;
    }
    state = AsyncData(tracks);
  }
}

final likedTracksProvider =
    AsyncNotifierProvider<LikedTracksNotifier, List<Track>>(
      LikedTracksNotifier.new,
    );

final likedIdsProvider = Provider<Set<String>>((ref) {
  final tracks = ref.watch(likedTracksProvider).value;
  if (tracks == null) {
    return const <String>{};
  }
  return {for (final track in tracks) trackIdKey(track.id)};
});

class RecentTracksNotifier extends AsyncNotifier<List<Track>> {
  String? _lastTrackKey;

  String? _currentTrackKey(QueueSnapshot? snapshot) {
    if (snapshot == null) {
      return null;
    }
    final idx = snapshot.currentIndex?.toInt();
    if (idx == null || idx < 0 || idx >= snapshot.items.length) {
      return null;
    }
    return trackIdKey(snapshot.items[idx].id);
  }

  Future<void> _refreshSafely() async {
    if (!ref.mounted) {
      return;
    }
    final session = ref.read(bridgeSessionProvider);
    if (session.isDisposed) {
      return;
    }
    try {
      await refresh();
    } on Object {
      // Queue-driven background refreshes are best-effort; swallow teardown
      // (StateError) and transient backend errors so they cannot escape as
      // unhandled async zone exceptions.
    }
  }

  @override
  Future<List<Track>> build() {
    _lastTrackKey = _currentTrackKey(ref.read(queueSnapshotProvider).value);
    ref.listen<AsyncValue<QueueSnapshot>>(queueSnapshotProvider, (prev, next) {
      final snapshot = next.value;
      if (snapshot == null) {
        return;
      }
      final key = _currentTrackKey(snapshot);
      if (key == null) {
        _lastTrackKey = null;
        return;
      }
      if (key != _lastTrackKey) {
        final hadPrevious = _lastTrackKey != null;
        _lastTrackKey = key;
        if (hadPrevious || prev?.hasValue == true) {
          unawaited(_refreshSafely());
        }
      }
    });
    return ref.watch(bridgeSessionProvider).listRecent();
  }

  Future<void> refresh({int limit = 50}) async {
    final session = ref.read(bridgeSessionProvider);
    final tracks = await session.listRecent(limit: limit);
    if (!ref.mounted) {
      return;
    }
    state = AsyncData(tracks);
  }
}

final recentTracksProvider =
    AsyncNotifierProvider<RecentTracksNotifier, List<Track>>(
      RecentTracksNotifier.new,
    );

class AppPreferencesNotifier extends AsyncNotifier<AppPreferences> {
  Future<void> _queue = Future<void>.value();

  @override
  Future<AppPreferences> build() {
    return ref.watch(bridgeSessionProvider).preferences();
  }

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _queue = _queue.then((_) async {
      try {
        completer.complete(await action());
      } on Object catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  Future<AppPreferences> updatePreferences(AppPreferences prefs) {
    return _enqueue(() async {
      final session = ref.read(bridgeSessionProvider);
      final saved = await session.updatePreferences(prefs);
      if (ref.mounted) {
        state = AsyncData(saved);
      }
      return saved;
    });
  }

  Future<AppPreferences?> patchPreferences({
    String? themeMode,
    String? locale,
    String? motionMode,
    AudioQuality? audioQuality,
    double? volume,
    PlayMode? playMode,
  }) {
    return _enqueue(() async {
      final current = state.value;
      if (current == null) {
        return null;
      }
      final next = AppPreferences(
        themeMode: themeMode ?? current.themeMode,
        locale: locale ?? current.locale,
        motionMode: motionMode ?? current.motionMode,
        audioQuality: audioQuality ?? current.audioQuality,
        volume: volume ?? current.volume,
        playMode: playMode ?? current.playMode,
      );
      final session = ref.read(bridgeSessionProvider);
      final saved = await session.updatePreferences(next);
      if (ref.mounted) {
        state = AsyncData(saved);
      }
      return saved;
    });
  }

  Future<void> setVolume(double volume) {
    final clamped = volume.clamp(0.0, 1.0);
    return _enqueue(() async {
      final session = ref.read(bridgeSessionProvider);
      await session.setVolume(clamped);
      final current = state.value;
      if (ref.mounted && current != null) {
        state = AsyncData(
          AppPreferences(
            themeMode: current.themeMode,
            locale: current.locale,
            motionMode: current.motionMode,
            audioQuality: current.audioQuality,
            volume: clamped,
            playMode: current.playMode,
          ),
        );
      }
    });
  }

  Future<void> setPlayMode(PlayMode mode) {
    return _enqueue(() async {
      final session = ref.read(bridgeSessionProvider);
      await session.setPlayMode(mode);
      final current = state.value;
      if (ref.mounted && current != null) {
        state = AsyncData(
          AppPreferences(
            themeMode: current.themeMode,
            locale: current.locale,
            motionMode: current.motionMode,
            audioQuality: current.audioQuality,
            volume: current.volume,
            playMode: mode,
          ),
        );
      }
    });
  }

  Future<void> refresh() {
    return _enqueue(() async {
      final session = ref.read(bridgeSessionProvider);
      final prefs = await session.preferences();
      if (!ref.mounted) {
        return;
      }
      state = AsyncData(prefs);
    });
  }
}

final appPreferencesProvider =
    AsyncNotifierProvider<AppPreferencesNotifier, AppPreferences>(
      AppPreferencesNotifier.new,
    );

class PlaylistsNotifier extends AsyncNotifier<List<Playlist>> {
  @override
  Future<List<Playlist>> build() {
    return ref.watch(bridgeSessionProvider).listPlaylists();
  }

  Future<void> refresh() async {
    final session = ref.read(bridgeSessionProvider);
    final playlists = await session.listPlaylists();
    if (!ref.mounted) {
      return;
    }
    state = AsyncData(playlists);
  }

  Future<Playlist> createPlaylist(String name) async {
    final session = ref.read(bridgeSessionProvider);
    final created = await session.createPlaylist(name);
    await refresh();
    return created;
  }

  Future<Playlist> renamePlaylist(int playlistId, String newName) async {
    final session = ref.read(bridgeSessionProvider);
    final renamed = await session.renamePlaylist(playlistId, newName);
    await refresh();
    return renamed;
  }

  Future<void> deletePlaylist(int playlistId) async {
    final session = ref.read(bridgeSessionProvider);
    await session.deletePlaylist(playlistId);
    await refresh();
  }

  Future<bool> addToPlaylist(int playlistId, Track track) async {
    final session = ref.read(bridgeSessionProvider);
    final added = await session.addToPlaylist(playlistId, track);
    if (playlistId == 1) {
      ref.invalidate(likedTracksProvider);
    }
    await refresh();
    return added;
  }

  Future<bool> removeFromPlaylist(int playlistId, String bvid, String cid) async {
    final session = ref.read(bridgeSessionProvider);
    final removed = await session.removeFromPlaylist(playlistId, bvid, cid);
    if (playlistId == 1) {
      ref.invalidate(likedTracksProvider);
    }
    await refresh();
    return removed;
  }

  Future<bool> moveTrackBetweenPlaylists(
    int fromId,
    int toId,
    Track track,
  ) async {
    final session = ref.read(bridgeSessionProvider);
    final moved = await session.moveTrackBetweenPlaylists(fromId, toId, track);
    if (fromId == 1 || toId == 1) {
      ref.invalidate(likedTracksProvider);
    }
    await refresh();
    return moved;
  }
}

final playlistsProvider =
    AsyncNotifierProvider<PlaylistsNotifier, List<Playlist>>(
      PlaylistsNotifier.new,
    );

class SavedCollectionsNotifier extends AsyncNotifier<List<BiliCollection>> {
  @override
  Future<List<BiliCollection>> build() {
    return ref.watch(bridgeSessionProvider).listSavedCollections();
  }

  Future<void> refresh() async {
    final session = ref.read(bridgeSessionProvider);
    final items = await session.listSavedCollections();
    if (!ref.mounted) {
      return;
    }
    state = AsyncData(items);
  }

  Future<bool> toggleSavedCollection(BiliCollection collection) async {
    final session = ref.read(bridgeSessionProvider);
    final saved = await session.toggleSavedCollection(collection);
    await refresh();
    return saved;
  }

  Future<bool> removeSavedCollection(String collectionId) async {
    final session = ref.read(bridgeSessionProvider);
    final removed = await session.removeSavedCollection(collectionId);
    await refresh();
    return removed;
  }
}

final savedCollectionsProvider =
    AsyncNotifierProvider<SavedCollectionsNotifier, List<BiliCollection>>(
      SavedCollectionsNotifier.new,
    );

class ListeningStatsNotifier extends AsyncNotifier<ListeningStats> {
  @override
  Future<ListeningStats> build() {
    return ref.watch(bridgeSessionProvider).getListeningStats();
  }

  Future<void> refresh() async {
    final session = ref.read(bridgeSessionProvider);
    final stats = await session.getListeningStats();
    if (!ref.mounted) {
      return;
    }
    state = AsyncData(stats);
  }
}

final listeningStatsProvider =
    AsyncNotifierProvider<ListeningStatsNotifier, ListeningStats>(
      ListeningStatsNotifier.new,
    );

class ToplistNotifier extends AsyncNotifier<List<Track>> {
  @override
  Future<List<Track>> build() {
    return ref.watch(bridgeSessionProvider).fetchToplist();
  }

  Future<void> refresh() async {
    final session = ref.read(bridgeSessionProvider);
    final tracks = await session.fetchToplist();
    if (!ref.mounted) {
      return;
    }
    state = AsyncData(tracks);
  }
}

final toplistProvider = AsyncNotifierProvider<ToplistNotifier, List<Track>>(
  ToplistNotifier.new,
);

class RegionRcmdNotifier extends AsyncNotifier<List<Track>> {
  int _generation = 0;
  int _nextPage = 1;
  bool _hasMore = true;
  bool _loadingMore = false;
  bool _refreshing = false;

  bool get hasMore => _hasMore;
  bool get isLoadingMore => _loadingMore;

  @override
  Future<List<Track>> build() async {
    final gen = ++_generation;
    _nextPage = 1;
    _hasMore = true;
    _loadingMore = false;
    _refreshing = false;
    final tracks = await ref
        .watch(bridgeSessionProvider)
        .fetchRegionRcmd(page: 1, count: 20);
    if (gen == _generation && ref.mounted) {
      _nextPage = 2;
      _hasMore = tracks.isNotEmpty;
    }
    return tracks;
  }

  Future<void> refresh() async {
    final gen = ++_generation;
    _loadingMore = false;
    _refreshing = true;
    try {
      final session = ref.read(bridgeSessionProvider);
      final tracks = await session.fetchRegionRcmd(page: 1, count: 20);
      if (!ref.mounted || gen != _generation) {
        return;
      }
      _nextPage = 2;
      _hasMore = tracks.isNotEmpty;
      _loadingMore = false;
      state = AsyncData(tracks);
    } finally {
      if (gen == _generation) {
        _refreshing = false;
      }
    }
  }

  Future<void> loadMore() async {
    if (!_hasMore || _loadingMore || _refreshing) {
      return;
    }
    final gen = _generation;
    _loadingMore = true;
    try {
      final session = ref.read(bridgeSessionProvider);
      final nextBatch = await session.fetchRegionRcmd(
        page: _nextPage,
        count: 20,
      );
      if (!ref.mounted || gen != _generation) {
        return;
      }
      if (nextBatch.isEmpty) {
        _hasMore = false;
        return;
      }
      _nextPage++;
      final existing = state.value ?? const <Track>[];
      final seen = <String>{for (final t in existing) trackIdKey(t.id)};
      final merged = List<Track>.of(existing);
      for (final track in nextBatch) {
        if (seen.add(trackIdKey(track.id))) {
          merged.add(track);
        }
      }
      state = AsyncData(merged);
    } finally {
      if (gen == _generation) {
        _loadingMore = false;
      }
    }
  }
}

final regionRcmdProvider =
    AsyncNotifierProvider<RegionRcmdNotifier, List<Track>>(
      RegionRcmdNotifier.new,
    );

class FavFoldersNotifier extends AsyncNotifier<List<FavFolder>> {
  @override
  Future<List<FavFolder>> build() async {
    final auth = ref.watch(authStatusProvider).value;
    final session = ref.watch(bridgeSessionProvider);
    if (auth == null || !auth.loggedIn) {
      return const <FavFolder>[];
    }
    final uid = int.tryParse(auth.uid?.trim() ?? '');
    if (uid == null || uid <= 0) {
      return const <FavFolder>[];
    }
    return session.fetchFavFolders(uid);
  }

  Future<void> refresh() async {
    final auth = ref.read(authStatusProvider).value;
    if (auth == null || !auth.loggedIn) {
      if (ref.mounted) {
        state = const AsyncData(<FavFolder>[]);
      }
      return;
    }
    final uid = int.tryParse(auth.uid?.trim() ?? '');
    if (uid == null || uid <= 0) {
      if (ref.mounted) {
        state = const AsyncData(<FavFolder>[]);
      }
      return;
    }
    final session = ref.read(bridgeSessionProvider);
    final folders = await session.fetchFavFolders(uid);
    if (!ref.mounted) {
      return;
    }
    state = AsyncData(folders);
  }
}

final favFoldersProvider =
    AsyncNotifierProvider<FavFoldersNotifier, List<FavFolder>>(
      FavFoldersNotifier.new,
    );
