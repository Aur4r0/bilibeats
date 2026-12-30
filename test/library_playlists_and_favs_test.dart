import 'dart:async';

import 'package:bilibeats/app/app.dart';
import 'package:bilibeats/app/shell_page.dart';
import 'package:bilibeats/core/bridge/api.dart';
import 'package:bilibeats/core/bridge/bridge_session.dart';
import 'package:bilibeats/core/bridge/frb_generated.dart';
import 'package:bilibeats/core/design_system/tokens.dart';
import 'package:bilibeats/core/l10n/generated/app_localizations.dart';
import 'package:bilibeats/core/theme/app_theme.dart';
import 'package:bilibeats/features/auth/qr_login_dialog.dart';
import 'package:bilibeats/features/discover/discover_page.dart';
import 'package:bilibeats/features/library/library_page.dart';
import 'package:bilibeats/features/search/search_page.dart';
import 'package:bilibeats/shared/widgets/add_to_playlist_dialog.dart';
import 'package:bilibeats/shared/widgets/track_row.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Track _track(
  String bvid,
  String cid, {
  String title = 'Midnight City',
  String artist = 'Synth Artist',
  int durationSecs = 215,
  int pageCount = 1,
  String? partTitle,
}) {
  return Track(
    id: TrackId(bvid: bvid, cid: cid),
    title: title,
    artist: Artist(id: '100', name: artist),
    durationSecs: BigInt.from(durationSecs),
    coverUrl: '',
    pageCount: pageCount,
    partTitle: partTitle,
  );
}

Playlist _playlist(
  int id,
  String name, {
  bool isBuiltinLiked = false,
  int trackCount = 0,
}) {
  return Playlist(
    id: id,
    name: name,
    isBuiltinLiked: isBuiltinLiked,
    trackCount: BigInt.from(trackCount),
  );
}

BiliCollection _collection(
  String id,
  String title, {
  CollectionKind kind = CollectionKind.ugcSeason,
  String ownerName = 'UP Master',
  List<Track> tracks = const [],
}) {
  return BiliCollection(
    id: id,
    kind: kind,
    title: title,
    owner: Artist(id: '200', name: ownerName),
    coverUrl: '',
    tracks: tracks,
  );
}

FavFolder _folder(
  int id,
  String title, {
  int mid = 42,
  int mediaCount = 0,
  bool isSeason = false,
}) {
  return FavFolder(
    id: id,
    mid: mid,
    title: title,
    mediaCount: mediaCount,
    isSeason: isSeason,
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
  final List<Track> recent = [];
  final List<BiliCollection> savedCollections = [];
  final List<Playlist> playlists = [
    _playlist(1, 'Liked Songs', isBuiltinLiked: true),
  ];
  final Map<int, List<Track>> tracksByPlaylist = {};
  final List<Track> searchResults = [];
  final List<BiliCollection> collectionResults = [];
  final List<Track> toplist = [];
  final List<Track> regionRcmd = [];
  final List<FavFolder> favFolders = [];
  final Map<int, List<FavItemsPage>> favPagesByFolder = {};

  final List<(List<Track>, int)> playedQueues = [];
  final List<Track> enqueuedTracks = [];
  final List<String> createdPlaylistNames = [];
  final List<(int, String)> renamedPlaylists = [];
  final List<int> deletedPlaylistIds = [];
  final List<(int, Track)> addedToPlaylist = [];
  final List<(int, String, String)> removedFromPlaylist = [];
  final List<(int, int, Track)> movedTracks = [];
  final List<String> removedCollectionIds = [];
  final List<(int, int, int)> fetchedFavCalls = [];

  int _nextPlaylistId = 10;

  Future<List<Track>> Function(int playlistId)? onPlaylistTracks;
  Future<FavItemsPage> Function(FavFolder folder, int page, int pageSize)?
  onFetchFavItems;
  Future<List<FavFolder>> Function(int uid)? onFetchFavFolders;
  Future<BvidLookupResult> Function(String bvid)? onLookupBvid;

  AppPreferences prefs = const AppPreferences(
    themeMode: 'light',
    locale: 'en',
    motionMode: 'immersive',
    audioQuality: AudioQuality.high,
    volume: 0.75,
    playMode: PlayMode.sequential,
  );
  AuthStatus currentAuth = const AuthStatus(loggedIn: false);

  Future<void> close() async {
    await statesController.close();
    await clockController.close();
    await queueController.close();
    await lyricsController.close();
    await authController.close();
    await toastsController.close();
  }

  void _syncPlaylistCount(int playlistId) {
    final idx = playlists.indexWhere((p) => p.id == playlistId);
    if (idx < 0) {
      return;
    }
    final old = playlists[idx];
    final count = tracksByPlaylist[playlistId]?.length ?? 0;
    playlists[idx] = Playlist(
      id: old.id,
      name: old.name,
      isBuiltinLiked: old.isBuiltinLiked,
      trackCount: BigInt.from(count),
    );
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
  }) async {
    playedQueues.add((List<Track>.of(tracks), startIndex.toInt()));
  }

  @override
  Future<void> crateApiEnqueueTrack({required Track track}) async {
    enqueuedTracks.add(track);
  }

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
  }) async => List<Track>.of(searchResults);

  @override
  Future<BvidLookupResult> crateApiLookupBvid({required String bvid}) async {
    final handler = onLookupBvid;
    if (handler != null) {
      return handler(bvid);
    }
    throw UnimplementedError();
  }

  @override
  Future<QrLoginInfo> crateApiStartQrLogin() async => const QrLoginInfo(
    url: 'https://passport.bilibili.com/h5-app/passport/login/scan?t=1',
    qrcodeKey: 'qr-key-test',
  );

  @override
  Future<QrPollResult> crateApiPollQrLogin({required String qrcodeKey}) async =>
      const QrPollResult(
        status: QrPollStatus.waiting,
        auth: AuthStatus(loggedIn: false),
      );

  @override
  Future<AuthStatus> crateApiRestoreSession() async => currentAuth;

  @override
  Future<AuthStatus> crateApiLogout() async {
    currentAuth = const AuthStatus(loggedIn: false);
    authController.add(currentAuth);
    return currentAuth;
  }

  @override
  Future<AuthStatus> crateApiAuthStatus() async => currentAuth;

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
  Future<List<Track>> crateApiListRecent({required BigInt limit}) async =>
      List<Track>.of(recent);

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
    removedCollectionIds.add(collectionId);
    final before = savedCollections.length;
    savedCollections.removeWhere((c) => c.id == collectionId);
    return savedCollections.length != before;
  }

  @override
  Future<List<Playlist>> crateApiListPlaylists() async =>
      List<Playlist>.of(playlists);

  @override
  Future<Playlist> crateApiCreatePlaylist({required String name}) async {
    final trimmed = name.trim();
    createdPlaylistNames.add(trimmed);
    final created = _playlist(_nextPlaylistId++, trimmed);
    playlists.add(created);
    tracksByPlaylist[created.id] = [];
    return created;
  }

  @override
  Future<Playlist> crateApiRenamePlaylist({
    required int playlistId,
    required String newName,
  }) async {
    final trimmed = newName.trim();
    renamedPlaylists.add((playlistId, trimmed));
    final idx = playlists.indexWhere((p) => p.id == playlistId);
    final old = playlists[idx];
    final updated = Playlist(
      id: old.id,
      name: trimmed,
      isBuiltinLiked: old.isBuiltinLiked,
      trackCount: old.trackCount,
    );
    playlists[idx] = updated;
    return updated;
  }

  @override
  Future<void> crateApiDeletePlaylist({required int playlistId}) async {
    deletedPlaylistIds.add(playlistId);
    playlists.removeWhere((p) => p.id == playlistId);
    tracksByPlaylist.remove(playlistId);
  }

  @override
  Future<List<Track>> crateApiPlaylistTracks({required int playlistId}) async {
    final handler = onPlaylistTracks;
    if (handler != null) {
      return handler(playlistId);
    }
    return List<Track>.of(tracksByPlaylist[playlistId] ?? const []);
  }

  @override
  Future<bool> crateApiAddToPlaylist({
    required int playlistId,
    required Track track,
  }) async {
    addedToPlaylist.add((playlistId, track));
    final items = tracksByPlaylist.putIfAbsent(playlistId, () => []);
    if (items.any((t) => t.id == track.id)) {
      return false;
    }
    items.add(track);
    _syncPlaylistCount(playlistId);
    return true;
  }

  @override
  Future<bool> crateApiRemoveFromPlaylist({
    required int playlistId,
    required String bvid,
    required String cid,
  }) async {
    removedFromPlaylist.add((playlistId, bvid, cid));
    final items = tracksByPlaylist[playlistId];
    if (items == null) {
      return false;
    }
    final before = items.length;
    items.removeWhere((t) => t.id.bvid == bvid && t.id.cid == cid);
    _syncPlaylistCount(playlistId);
    return items.length != before;
  }

  @override
  Future<bool> crateApiMoveTrackBetweenPlaylists({
    required int fromId,
    required int toId,
    required Track track,
  }) async {
    movedTracks.add((fromId, toId, track));
    final target = tracksByPlaylist.putIfAbsent(toId, () => []);
    final alreadyInTarget = target.any((t) => t.id == track.id);
    if (!alreadyInTarget) {
      target.add(track);
    }
    tracksByPlaylist[fromId]?.removeWhere((t) => t.id == track.id);
    _syncPlaylistCount(fromId);
    _syncPlaylistCount(toId);
    return !alreadyInTarget;
  }

  @override
  Future<List<Track>> crateApiFetchToplist() async => List<Track>.of(toplist);

  @override
  Future<List<Track>> crateApiFetchRegionRcmd({
    required int page,
    required int count,
  }) async => List<Track>.of(regionRcmd);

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
  }) async => List<BiliCollection>.of(collectionResults);

  @override
  Future<List<FavFolder>> crateApiFetchFavFolders({required int uid}) async {
    final handler = onFetchFavFolders;
    if (handler != null) {
      return handler(uid);
    }
    return List<FavFolder>.of(favFolders);
  }

  @override
  Future<FavItemsPage> crateApiFetchFavItems({
    required FavFolder folder,
    required int page,
    required int pageSize,
  }) async {
    fetchedFavCalls.add((folder.id, page, pageSize));
    final handler = onFetchFavItems;
    if (handler != null) {
      return handler(folder, page, pageSize);
    }
    final pages = favPagesByFolder[folder.id];
    if (pages == null || page < 1 || page > pages.length) {
      return const FavItemsPage(items: [], hasMore: false);
    }
    return pages[page - 1];
  }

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

  @override
  Future<QueueSnapshot> crateApiRestoreQueueSnapshot() async => QueueSnapshot(
    items: const [],
    positionMs: BigInt.zero,
    playMode: PlayMode.sequential,
  );
}

Widget _wrapApp({required _FakeBridgeApi api, required Widget child}) {
  return ProviderScope(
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
    child: child,
  );
}

Widget _wrapHost({
  required _FakeBridgeApi api,
  Locale locale = const Locale('en'),
  required Widget child,
}) {
  return _wrapApp(
    api: api,
    child: MaterialApp(
      theme: BiliBeatsTheme.light(),
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: child),
    ),
  );
}

Future<void> _setSurfaceSize(WidgetTester tester, Size size) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() async {
    await tester.binding.setSurfaceSize(null);
  });
}

void main() {
  group('LibraryPage Local Playlists CRUD', () {
    testWidgets(
      'creates, validates empty name, renames, cancels delete, and confirms delete with zero silent data loss',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final api = _FakeBridgeApi();
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapApp(
            api: api,
            child: const BiliBeatsApp(initialSection: AppSection.library),
          ),
        );
        await tester.pumpAndSettle();

        final l10n = AppLocalizations.of(
          tester.element(find.byType(LibraryPage)),
        );

        await tester.tap(find.byKey(LibraryPage.playlistsTabKey));
        await tester.pumpAndSettle();

        expect(find.text(l10n.libraryPlaylistEmpty), findsOneWidget);

        // Open Create Playlist dialog & validate blank input
        await tester.tap(find.byKey(LibraryPage.newPlaylistButtonKey));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(LibraryPage.playlistNameFieldKey),
          '   ',
        );
        await tester.tap(find.byKey(LibraryPage.playlistDialogConfirmKey));
        await tester.pumpAndSettle();
        expect(find.text(l10n.libraryPlaylistNameEmpty), findsOneWidget);
        expect(api.createdPlaylistNames, isEmpty);

        // Create playlist
        await tester.enterText(
          find.byKey(LibraryPage.playlistNameFieldKey),
          'Late Night Drives',
        );
        await tester.tap(find.byKey(LibraryPage.playlistDialogConfirmKey));
        await tester.pumpAndSettle();
        expect(api.createdPlaylistNames, ['Late Night Drives']);
        expect(find.text('Late Night Drives'), findsWidgets);
        expect(find.text(l10n.libraryPlaylistTracksEmpty), findsOneWidget);

        // Rename playlist
        await tester.tap(find.byKey(LibraryPage.renamePlaylistButtonKey));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(LibraryPage.playlistNameFieldKey),
          'Synthwave Nights',
        );
        await tester.tap(find.byKey(LibraryPage.playlistDialogConfirmKey));
        await tester.pumpAndSettle();
        expect(api.renamedPlaylists, [(10, 'Synthwave Nights')]);
        expect(find.text('Synthwave Nights'), findsWidgets);

        // Delete -> Cancel preserves playlist
        await tester.tap(find.byKey(LibraryPage.deletePlaylistButtonKey));
        await tester.pumpAndSettle();
        expect(find.text(l10n.libraryPlaylistDeleteTitle), findsOneWidget);
        await tester.tap(find.text(l10n.cancel));
        await tester.pumpAndSettle();
        expect(api.deletedPlaylistIds, isEmpty);
        expect(find.text('Synthwave Nights'), findsWidgets);

        // Delete -> Confirm removes playlist
        await tester.tap(find.byKey(LibraryPage.deletePlaylistButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(LibraryPage.playlistDeleteConfirmKey));
        await tester.pumpAndSettle();
        expect(api.deletedPlaylistIds, [10]);
        expect(find.text(l10n.libraryPlaylistEmpty), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'adds tracks via AddToPlaylistDialog (excluding built-in Liked), creates inline playlist, moves and removes tracks, and guards async switch races',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final t1 = _track('BV1tr1', '1', title: 'Track Alpha');
        final t2 = _track('BV1tr2', '2', title: 'Track Beta');
        final api = _FakeBridgeApi()
          ..liked.addAll([t1, t2])
          ..playlists.addAll([
            _playlist(2, 'Chill', trackCount: 1),
            _playlist(3, 'Focus', trackCount: 1),
          ])
          ..tracksByPlaylist[2] = [t1]
          ..tracksByPlaylist[3] = [t2];
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapApp(
            api: api,
            child: const BiliBeatsApp(initialSection: AppSection.library),
          ),
        );
        await tester.pumpAndSettle();

        final l10n = AppLocalizations.of(
          tester.element(find.byType(LibraryPage)),
        );

        // From Liked tab, open AddToPlaylistDialog for Track Beta
        await tester.tap(
          find.descendant(
            of: find.byKey(LibraryPage.trackRowKey(1)),
            matching: find.byKey(TrackRow.addToPlaylistButtonKey),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(AddToPlaylistDialog), findsOneWidget);
        // Built-in Liked playlist must not appear
        expect(
          find.byKey(AddToPlaylistDialog.playlistOptionKey(1)),
          findsNothing,
        );
        expect(
          find.byKey(AddToPlaylistDialog.playlistOptionKey(2)),
          findsOneWidget,
        );

        // Add Track Beta to Chill
        await tester.tap(find.byKey(AddToPlaylistDialog.playlistOptionKey(2)));
        await tester.pumpAndSettle();
        expect(api.addedToPlaylist.last, (2, t2));
        expect(find.text(l10n.playlistAddedToast('Chill')), findsOneWidget);

        // Adding duplicate shows already-in toast
        await tester.tap(
          find.descendant(
            of: find.byKey(LibraryPage.trackRowKey(1)),
            matching: find.byKey(TrackRow.addToPlaylistButtonKey),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(AddToPlaylistDialog.playlistOptionKey(2)));
        await tester.pumpAndSettle();
        expect(
          find.text(l10n.playlistAlreadyInToast('Chill')),
          findsOneWidget,
        );

        // Inline create playlist & add Track Alpha
        await tester.tap(
          find.descendant(
            of: find.byKey(LibraryPage.trackRowKey(0)),
            matching: find.byKey(TrackRow.addToPlaylistButtonKey),
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(AddToPlaylistDialog.createNameFieldKey),
          'Workout',
        );
        await tester.tap(find.byKey(AddToPlaylistDialog.createSubmitButtonKey));
        await tester.pumpAndSettle();
        expect(api.createdPlaylistNames, ['Workout']);
        expect(api.addedToPlaylist.last, (10, t1));

        // Open Playlists tab -> Chill is selected with Track Alpha and Track Beta
        await tester.tap(find.byKey(LibraryPage.playlistsTabKey));
        await tester.pumpAndSettle();
        expect(find.text('Track Alpha'), findsOneWidget);
        expect(find.text('Track Beta'), findsOneWidget);
        final selectedPlaylistText = tester.widget<Text>(
          find.descendant(
            of: find.byKey(LibraryPage.playlistItemKey(2)),
            matching: find.text('Chill'),
          ),
        );
        expect(
          selectedPlaylistText.style?.color,
          BiliBeatsTokens.light.textPrimary,
        );

        // Move Track Alpha from Chill (2) to Focus (3)
        await tester.tap(
          find.descendant(
            of: find.byKey(LibraryPage.playlistTrackRowKey(0)),
            matching: find.byKey(TrackRow.moveToPlaylistButtonKey),
          ),
        );
        await tester.pumpAndSettle();
        // Source playlist (2) excluded
        expect(
          find.byKey(AddToPlaylistDialog.playlistOptionKey(2)),
          findsNothing,
        );
        await tester.tap(find.byKey(AddToPlaylistDialog.playlistOptionKey(3)));
        await tester.pumpAndSettle();
        expect(api.movedTracks, [(2, 3, t1)]);
        expect(find.text('Track Alpha'), findsNothing);
        expect(find.text('Track Beta'), findsOneWidget);

        // Remove Track Beta from Chill
        await tester.tap(
          find.descendant(
            of: find.byKey(LibraryPage.playlistTrackRowKey(0)),
            matching: find.byKey(TrackRow.removeFromPlaylistButtonKey),
          ),
        );
        await tester.pumpAndSettle();
        expect(api.removedFromPlaylist, [(2, 'BV1tr2', '2')]);
        expect(find.text(l10n.libraryPlaylistTracksEmpty), findsOneWidget);

        // Race guard: slow response for Chill must not overwrite Focus tracks
        final chillCompleter = Completer<List<Track>>();
        final focusCompleter = Completer<List<Track>>();
        api.onPlaylistTracks = (id) {
          if (id == 2) return chillCompleter.future;
          if (id == 3) return focusCompleter.future;
          return Future.value(const []);
        };
        await tester.tap(find.byKey(LibraryPage.playlistItemKey(2)));
        await tester.pump();
        await tester.tap(find.byKey(LibraryPage.playlistItemKey(3)));
        await tester.pump();

        focusCompleter.complete([_track('BV1foc', '9', title: 'Focus Fresh')]);
        await tester.pumpAndSettle();
        expect(find.text('Focus Fresh'), findsOneWidget);

        chillCompleter.complete([_track('BV1old', '8', title: 'Stale Chill')]);
        await tester.pumpAndSettle();
        expect(find.text('Focus Fresh'), findsOneWidget);
        expect(find.text('Stale Chill'), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );
  });

  group('LibraryPage Saved Collections', () {
    testWidgets(
      'expands saved collections, plays all/track, opens AddToPlaylistDialog, and unsaves to empty state',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final cTrack1 = _track('BV1c1', '1', title: 'Col Track 1');
        final cTrack2 = _track('BV1c2', '2', title: 'Col Track 2');
        final api = _FakeBridgeApi()
          ..savedCollections.add(
            _collection(
              'season-1',
              'City Pop Anthology',
              tracks: [cTrack1, cTrack2],
            ),
          )
          ..playlists.add(_playlist(2, 'Saved Picks'));
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapApp(
            api: api,
            child: const BiliBeatsApp(initialSection: AppSection.library),
          ),
        );
        await tester.pumpAndSettle();

        final l10n = AppLocalizations.of(
          tester.element(find.byType(LibraryPage)),
        );

        await tester.tap(find.byKey(LibraryPage.collectionsTabKey));
        await tester.pumpAndSettle();
        expect(find.text('City Pop Anthology'), findsOneWidget);
        expect(find.text('Col Track 1'), findsNothing);

        // Play All on card
        await tester.tap(find.byKey(LibraryPage.savedCollectionPlayAllKey(0)));
        await tester.pump();
        expect(api.playedQueues.last.$1, [cTrack1, cTrack2]);
        expect(api.playedQueues.last.$2, 0);

        // Expand & play track 2
        await tester.tap(find.byKey(LibraryPage.savedCollectionExpandKey(0)));
        await tester.pumpAndSettle();
        expect(find.text('Col Track 1'), findsOneWidget);
        expect(find.text('Col Track 2'), findsOneWidget);

        await tester.tap(
          find.byKey(LibraryPage.savedCollectionTrackRowKey(0, 1)),
        );
        await tester.pump();
        expect(api.playedQueues.last.$2, 1);

        // Add track 1 to playlist
        await tester.tap(
          find.descendant(
            of: find.byKey(LibraryPage.savedCollectionTrackRowKey(0, 0)),
            matching: find.byKey(TrackRow.addToPlaylistButtonKey),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(AddToPlaylistDialog), findsOneWidget);
        await tester.tap(find.byKey(AddToPlaylistDialog.playlistOptionKey(2)));
        await tester.pumpAndSettle();
        expect(api.addedToPlaylist.last, (2, cTrack1));

        // Unsave collection
        await tester.tap(find.byKey(LibraryPage.savedCollectionUnsaveKey(0)));
        await tester.pumpAndSettle();
        expect(api.removedCollectionIds, ['season-1']);
        expect(find.text(l10n.libraryCollectionsEmpty), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );
  });

  group('LibraryPage Bilibili Favorite Folders', () {
    testWidgets(
      'shows logged-out prompt and opens QrLoginDialog on Login tap',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final api = _FakeBridgeApi();
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapApp(
            api: api,
            child: const BiliBeatsApp(initialSection: AppSection.library),
          ),
        );
        await tester.pumpAndSettle();

        final l10n = AppLocalizations.of(
          tester.element(find.byType(LibraryPage)),
        );

        await tester.tap(find.byKey(LibraryPage.favsTabKey));
        await tester.pumpAndSettle();
        expect(find.text(l10n.libraryFavsLoginTitle), findsOneWidget);

        await tester.tap(find.byKey(LibraryPage.favsLoginButtonKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byType(QrLoginDialog), findsOneWidget);

        await tester.tap(find.byKey(QrLoginDialog.closeButtonKey));
        await tester.pumpAndSettle();

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'lists folders and seasons, paginates with dedup, plays all, handles retry, and guards folder switch race',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final f1p1 = _track('BV1f1', '1', title: 'Fav One');
        final f1p2 = _track('BV1f2', '2', title: 'Fav Two');
        final f2t1 = _track('BV1s1', '3', title: 'Season Song');
        final api = _FakeBridgeApi()
          ..currentAuth = const AuthStatus(
            loggedIn: true,
            uid: '42',
            username: 'Tester',
          )
          ..favFolders.addAll([
            _folder(101, 'My Favorites', mediaCount: 2, isSeason: false),
            _folder(202, 'Anime OST Season', mediaCount: 1, isSeason: true),
          ])
          ..favPagesByFolder[101] = [
            FavItemsPage(items: [f1p1], hasMore: true),
            FavItemsPage(items: [f1p1, f1p2], hasMore: false),
          ]
          ..favPagesByFolder[202] = [
            FavItemsPage(items: [f2t1], hasMore: false),
          ];
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapApp(
            api: api,
            child: const BiliBeatsApp(initialSection: AppSection.library),
          ),
        );
        await tester.pumpAndSettle();
        api.authController.add(api.currentAuth);
        await tester.pumpAndSettle();

        final l10n = AppLocalizations.of(
          tester.element(find.byType(LibraryPage)),
        );

        await tester.tap(find.byKey(LibraryPage.favsTabKey));
        await tester.pumpAndSettle();

        expect(find.text('My Favorites'), findsWidgets);
        expect(find.text('Anime OST Season'), findsOneWidget);
        expect(find.text(l10n.libraryFavsFolderBadge), findsWidgets);
        expect(find.text(l10n.libraryFavsSeasonBadge), findsOneWidget);
        expect(find.text('Fav One'), findsOneWidget);
        expect(find.byKey(LibraryPage.favLoadMoreKey), findsOneWidget);

        // Load more deduplicates f1p1 and appends f1p2
        await tester.tap(find.byKey(LibraryPage.favLoadMoreKey));
        await tester.pumpAndSettle();
        expect(find.text('Fav One'), findsOneWidget);
        expect(find.text('Fav Two'), findsOneWidget);
        expect(find.byKey(LibraryPage.favLoadMoreKey), findsNothing);
        expect(api.fetchedFavCalls, [(101, 1, 20), (101, 2, 20)]);

        // Play All on fav folder
        await tester.tap(find.byKey(LibraryPage.playAllButtonKey));
        await tester.pump();
        expect(api.playedQueues.last.$1, [f1p1, f1p2]);
        expect(api.playedQueues.last.$2, 0);

        // Error + Retry on switching to season
        var failSeason = true;
        api.onFetchFavItems = (folder, page, pageSize) async {
          if (folder.id == 202 && failSeason) {
            throw const BridgeError(code: 'NET', message: 'fav timeout');
          }
          final pages = api.favPagesByFolder[folder.id] ?? const [];
          return page <= pages.length
              ? pages[page - 1]
              : const FavItemsPage(items: [], hasMore: false);
        };
        await tester.tap(
          find.byKey(LibraryPage.favFolderItemKey(202, isSeason: true)),
        );
        await tester.pumpAndSettle();
        expect(find.text(l10n.errorWithDetail('fav timeout')), findsOneWidget);
        expect(find.byKey(LibraryPage.favItemsRetryKey), findsOneWidget);

        failSeason = false;
        await tester.tap(find.byKey(LibraryPage.favItemsRetryKey));
        await tester.pumpAndSettle();
        expect(find.text('Season Song'), findsOneWidget);
        final selectedFolderText = tester.widget<Text>(
          find.descendant(
            of: find.byKey(LibraryPage.favFolderItemKey(202, isSeason: true)),
            matching: find.byType(Text),
          ).first,
        );
        expect(
          selectedFolderText.style?.color,
          BiliBeatsTokens.light.textPrimary,
        );

        // Race guard across folder switch
        final slowFolder = Completer<FavItemsPage>();
        final fastFolder = Completer<FavItemsPage>();
        api.onFetchFavItems = (folder, page, pageSize) {
          if (folder.id == 101) return slowFolder.future;
          return fastFolder.future;
        };
        await tester.tap(find.byKey(LibraryPage.favFolderItemKey(101)));
        await tester.pump();
        await tester.tap(
          find.byKey(LibraryPage.favFolderItemKey(202, isSeason: true)),
        );
        await tester.pump();

        fastFolder.complete(
          FavItemsPage(
            items: [_track('BV1new', '1', title: 'Fresh Season')],
            hasMore: false,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Fresh Season'), findsOneWidget);

        slowFolder.complete(
          FavItemsPage(
            items: [_track('BV1old', '2', title: 'Stale Folder')],
            hasMore: false,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Fresh Season'), findsOneWidget);
        expect(find.text('Stale Folder'), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'distinguishes regular folder and collected season sharing the same numeric id without duplicate keys',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final api = _FakeBridgeApi()
          ..currentAuth = const AuthStatus(
            loggedIn: true,
            uid: '42',
            username: 'Tester',
          )
          ..favFolders.addAll([
            _folder(777, 'Shared Folder', mediaCount: 1, isSeason: false),
            _folder(777, 'Shared Season', mediaCount: 1, isSeason: true),
          ])
          ..onFetchFavItems = (folder, page, pageSize) async {
            if (folder.isSeason) {
              return FavItemsPage(
                items: [_track('BV1shs', '2', title: 'Season Exclusive')],
                hasMore: false,
              );
            }
            return FavItemsPage(
              items: [_track('BV1shf', '1', title: 'Folder Exclusive')],
              hasMore: false,
            );
          };
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapApp(
            api: api,
            child: const BiliBeatsApp(initialSection: AppSection.library),
          ),
        );
        await tester.pumpAndSettle();
        api.authController.add(api.currentAuth);
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(LibraryPage.favsTabKey));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('Folder Exclusive'), findsOneWidget);

        await tester.tap(
          find.byKey(LibraryPage.favFolderItemKey(777, isSeason: true)),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('Season Exclusive'), findsOneWidget);
        expect(find.text('Folder Exclusive'), findsNothing);

        await tester.tap(
          find.byKey(LibraryPage.favFolderItemKey(777, isSeason: false)),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('Folder Exclusive'), findsOneWidget);
        expect(find.text('Season Exclusive'), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );
  });

  group('AddToPlaylist wiring in SearchPage and DiscoverPage', () {
    testWidgets(
      'opens AddToPlaylistDialog from Search Videos, BV Hero/Episodes, Collections, and Local Library',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final vidTrack = _track('BV1vid1', '1', title: 'Video Hit');
        final ep1 = _track('BV1abcdefghi', '11', title: 'MultiP Video');
        final colTrack = _track('BV1col1', '21', title: 'Col Hit');
        final api = _FakeBridgeApi()
          ..playlists.add(_playlist(2, 'Favorites Mix'))
          ..searchResults.add(vidTrack)
          ..liked.add(vidTrack)
          ..collectionResults.add(
            _collection('c1', 'UP Hits', tracks: [colTrack]),
          )
          ..onLookupBvid = (bvid) async => BvidLookupResult(
            track: ep1,
            pages: [
              PageInfo(
                page: 1,
                cid: '11',
                part_: 'Opening',
                durationSecs: BigInt.from(90),
              ),
              PageInfo(
                page: 2,
                cid: '12',
                part_: 'Ending',
                durationSecs: BigInt.from(120),
              ),
            ],
          );
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapHost(api: api, child: const SearchPage(query: 'synth')),
        );
        await tester.pumpAndSettle();

        // Video result row
        await tester.tap(
          find.descendant(
            of: find.byKey(SearchPage.resultRowKey(0)),
            matching: find.byKey(TrackRow.addToPlaylistButtonKey),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(AddToPlaylistDialog), findsOneWidget);
        await tester.tap(find.byKey(AddToPlaylistDialog.closeButtonKey));
        await tester.pumpAndSettle();

        // Collections expanded track row
        await tester.tap(find.byKey(SearchPage.collectionsTabKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(SearchPage.collectionExpandKey(0)));
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byKey(SearchPage.collectionTrackRowKey(0, 0)),
            matching: find.byKey(TrackRow.addToPlaylistButtonKey),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(AddToPlaylistDialog), findsOneWidget);
        await tester.tap(find.byKey(AddToPlaylistDialog.closeButtonKey));
        await tester.pumpAndSettle();

        // Local Library tab row
        await tester.tap(find.byKey(SearchPage.localTabKey));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(SearchPage.localFilterFieldKey),
          'Video',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byKey(SearchPage.localRowKey(0)),
            matching: find.byKey(TrackRow.addToPlaylistButtonKey),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(AddToPlaylistDialog), findsOneWidget);
        await tester.tap(find.byKey(AddToPlaylistDialog.closeButtonKey));
        await tester.pumpAndSettle();

        // BV Hero & Episode rows
        await tester.pumpWidget(
          _wrapHost(
            api: api,
            child: const SearchPage(
              key: ValueKey('bv-search'),
              query: 'BV1abcdefghi',
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(SearchPage.bvAddToPlaylistButtonKey));
        await tester.pumpAndSettle();
        expect(find.byType(AddToPlaylistDialog), findsOneWidget);
        await tester.tap(find.byKey(AddToPlaylistDialog.closeButtonKey));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(SearchPage.episodeAddToPlaylistKey(1)));
        await tester.pumpAndSettle();
        expect(find.byType(AddToPlaylistDialog), findsOneWidget);
        await tester.tap(find.byKey(AddToPlaylistDialog.closeButtonKey));
        await tester.pumpAndSettle();

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'opens AddToPlaylistDialog from Discover Hot Charts and Music Region cards',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final topTrack = _track('BV1top1', '1', title: 'Top Hit');
        final regTrack = _track('BV1reg1', '2', title: 'Region Pick');
        final api = _FakeBridgeApi()
          ..playlists.add(_playlist(2, 'Discover Picks'))
          ..toplist.add(topTrack)
          ..regionRcmd.add(regTrack);
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapHost(api: api, child: const DiscoverPage()),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.descendant(
            of: find.byKey(DiscoverPage.toplistRowKey(0)),
            matching: find.byKey(TrackRow.addToPlaylistButtonKey),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(AddToPlaylistDialog), findsOneWidget);
        await tester.tap(find.byKey(AddToPlaylistDialog.closeButtonKey));
        await tester.pumpAndSettle();

        await tester.ensureVisible(
          find.byKey(DiscoverPage.regionAddToPlaylistKey(0)),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(DiscoverPage.regionAddToPlaylistKey(0)));
        await tester.pumpAndSettle();
        expect(find.byType(AddToPlaylistDialog), findsOneWidget);
        await tester.tap(find.byKey(AddToPlaylistDialog.closeButtonKey));
        await tester.pumpAndSettle();

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );
  });

  group('Responsive layout check', () {
    for (final size in const [Size(960, 640), Size(1280, 800)]) {
      for (final localeCode in const ['zh', 'en']) {
        testWidgets(
          'LibraryPage renders all 5 tabs and AddToPlaylistDialog cleanly at ${size.width.toInt()}x${size.height.toInt()} in $localeCode',
          (tester) async {
            await _setSurfaceSize(tester, size);
            final track = _track(
              'BV1long',
              '1',
              title: 'A Very Long Track Title For Responsive Overflow Testing',
              artist: 'Composer Name With Extra Length',
              partTitle: 'Part 1 - Live Acoustic Session',
              pageCount: 3,
            );
            final api = _FakeBridgeApi()
              ..prefs = AppPreferences(
                themeMode: 'light',
                locale: localeCode,
                motionMode: 'standard',
                audioQuality: AudioQuality.high,
                volume: 0.75,
                playMode: PlayMode.sequential,
              )
              ..currentAuth = const AuthStatus(
                loggedIn: true,
                uid: '99',
                username: 'ResponsiveUser',
              )
              ..liked.add(track)
              ..recent.add(track)
              ..playlists.add(_playlist(2, 'Long Custom Playlist Name', trackCount: 1))
              ..tracksByPlaylist[2] = [track]
              ..savedCollections.add(
                _collection(
                  'col-r',
                  'A Rather Long Saved Collection Title',
                  tracks: [track],
                ),
              )
              ..favFolders.add(
                _folder(301, 'Favorite Folder Name', mediaCount: 1),
              )
              ..favPagesByFolder[301] = [
                FavItemsPage(items: [track], hasMore: true),
              ];
            addTearDown(api.close);

            await tester.pumpWidget(
              _wrapApp(
                api: api,
                child: const BiliBeatsApp(initialSection: AppSection.library),
              ),
            );
            await tester.pumpAndSettle();
            api.authController.add(api.currentAuth);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);

            // Switch through all 5 tabs
            for (final key in const [
              LibraryPage.playlistsTabKey,
              LibraryPage.collectionsTabKey,
              LibraryPage.favsTabKey,
              LibraryPage.recentTabKey,
              LibraryPage.likedTabKey,
            ]) {
              await tester.tap(find.byKey(key));
              await tester.pumpAndSettle();
              expect(tester.takeException(), isNull);
            }

            // Open AddToPlaylistDialog
            await tester.tap(
              find.descendant(
                of: find.byKey(LibraryPage.trackRowKey(0)),
                matching: find.byKey(TrackRow.addToPlaylistButtonKey),
              ),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);

            await tester.tap(find.byKey(AddToPlaylistDialog.closeButtonKey));
            await tester.pumpAndSettle();
            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pumpAndSettle();
          },
        );
      }
    }

    for (final localeCode in const ['zh', 'en']) {
      testWidgets(
        'LibraryPage stacked empty and error states render overflow-free inside BiliBeatsShell at 960x640 in $localeCode',
        (tester) async {
          await _setSurfaceSize(tester, const Size(960, 640));
          var failPlaylistTracks = false;
          var failFavItems = false;
          final api = _FakeBridgeApi()
            ..prefs = AppPreferences(
              themeMode: 'light',
              locale: localeCode,
              motionMode: 'standard',
              audioQuality: AudioQuality.high,
              volume: 0.75,
              playMode: PlayMode.sequential,
            )
            ..currentAuth = const AuthStatus(
              loggedIn: true,
              uid: '99',
              username: 'ResponsiveUser',
            )
            ..favFolders.add(
              _folder(501, 'Empty Folder', mediaCount: 0),
            )
            ..onPlaylistTracks = (playlistId) async {
              if (failPlaylistTracks) {
                throw const BridgeError(
                  code: 'DB',
                  message: 'playlist read failed',
                );
              }
              return const <Track>[];
            }
            ..onFetchFavItems = (folder, page, pageSize) async {
              if (failFavItems) {
                throw const BridgeError(
                  code: 'NET',
                  message: 'favorite folder request timed out',
                );
              }
              return const FavItemsPage(items: [], hasMore: false);
            };
          addTearDown(api.close);

          await tester.pumpWidget(
            _wrapApp(
              api: api,
              child: const BiliBeatsApp(initialSection: AppSection.library),
            ),
          );
          await tester.pumpAndSettle();
          api.authController.add(api.currentAuth);
          await tester.pumpAndSettle();

          // 1) 0 custom playlists
          await tester.tap(find.byKey(LibraryPage.playlistsTabKey));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          // 2) Empty selected playlist
          await tester.tap(find.byKey(LibraryPage.newPlaylistButtonKey));
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(LibraryPage.playlistNameFieldKey),
            'Empty List',
          );
          await tester.tap(find.byKey(LibraryPage.playlistDialogConfirmKey));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          // 3) Playlist track load error
          failPlaylistTracks = true;
          await tester.tap(find.byKey(LibraryPage.refreshButtonKey));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          // 4) Empty favorite folder
          await tester.tap(find.byKey(LibraryPage.favsTabKey));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          // 5) Favorite items load error
          failFavItems = true;
          await tester.tap(find.byKey(LibraryPage.refreshButtonKey));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
        },
      );
    }
  });
}
