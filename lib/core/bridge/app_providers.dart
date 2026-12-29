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
