import 'dart:async';

import 'package:bilibeats/app/app.dart';
import 'package:bilibeats/app/shell_page.dart';
import 'package:bilibeats/core/bridge/api.dart';
import 'package:bilibeats/core/bridge/bridge_session.dart';
import 'package:bilibeats/core/bridge/frb_generated.dart';
import 'package:bilibeats/core/design_system/tokens.dart';
import 'package:bilibeats/core/l10n/generated/app_localizations.dart';
import 'package:bilibeats/features/discover/discover_page.dart';
import 'package:bilibeats/features/search/search_page.dart';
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
  String coverUrl = '',
  int pageCount = 1,
  String? partTitle,
}) {
  return Track(
    id: TrackId(bvid: bvid, cid: cid),
    title: title,
    artist: Artist(id: '100', name: artist),
    durationSecs: BigInt.from(durationSecs),
    coverUrl: coverUrl,
    pageCount: pageCount,
    partTitle: partTitle,
  );
}

BiliCollection _collection(
  String id, {
  CollectionKind kind = CollectionKind.ugcSeason,
  String title = 'Synthwave Anthology',
  String owner = 'Curator UP',
  String coverUrl = '',
  List<Track> tracks = const [],
}) {
  return BiliCollection(
    id: id,
    kind: kind,
    title: title,
    owner: Artist(id: 'up_$id', name: owner),
    coverUrl: coverUrl,
    tracks: tracks,
  );
}

class _FakeBridgeApi implements RustLibApi {
  final statesController = StreamController<EngineStates>.broadcast();
  final clockController = StreamController<PlaybackClockAnchor>.broadcast();
  final queueController = StreamController<QueueSnapshot>.broadcast();
  final lyricsController = StreamController<LyricsDocument?>.broadcast();
  final authController = StreamController<AuthStatus>.broadcast();
  final toastsController = StreamController<ToastEvent>.broadcast();

  Future<List<Track>> Function()? onFetchToplist;
  Future<List<Track>> Function(int page, int count)? onFetchRegionRcmd;
  Future<List<Track>> Function(String? seedBvid)? onStartRoaming;
  Future<List<Track>> Function(String keyword, int page)? onSearch;
  Future<List<BiliCollection>> Function(String keyword, int page)?
  onSearchCollections;
  Future<bool> Function(BiliCollection collection)? onToggleSavedCollection;
  Future<List<Track>> Function()? onListLiked;
  Future<List<Track>> Function()? onListRecent;
  Future<List<Playlist>> Function()? onListPlaylists;
  Future<List<Track>> Function(int playlistId)? onPlaylistTracks;

  int toplistCalls = 0;
  final List<int> playlistTracksCalls = [];
  final List<(int, int)> regionCalls = [];
  final List<String?> roamingCalls = [];
  final List<(String, int)> searchCalls = [];
  final List<(String, int)> collectionSearchCalls = [];
  final List<Track> playedTracks = [];
  final List<(List<Track>, int)> playedQueues = [];
  final List<Track> enqueuedTracks = [];
  final List<Track> liked = [];
  final List<Track> recent = [];
  final List<BiliCollection> savedCollections = [];

  AppPreferences prefs = const AppPreferences(
    themeMode: 'light',
    locale: 'en',
    motionMode: 'immersive',
    audioQuality: AudioQuality.high,
    volume: 0.8,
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
  Future<void> crateApiPlayTrack({required Track track}) async {
    playedTracks.add(track);
  }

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
  }) async {
    searchCalls.add((keyword, page));
    return onSearch?.call(keyword, page) ?? const [];
  }

  @override
  Future<BvidLookupResult> crateApiLookupBvid({required String bvid}) async {
    throw UnimplementedError();
  }

  @override
  Future<QrLoginInfo> crateApiStartQrLogin() async =>
      throw UnimplementedError();

  @override
  Future<QrPollResult> crateApiPollQrLogin({required String qrcodeKey}) async =>
      throw UnimplementedError();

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
  Future<List<Track>> crateApiListLiked() async {
    if (onListLiked != null) {
      return onListLiked!();
    }
    return List<Track>.of(liked);
  }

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
    if (onListRecent != null) {
      return onListRecent!();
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

  @override
  Future<QueueSnapshot> crateApiRestoreQueueSnapshot() async => QueueSnapshot(
    items: const [],
    positionMs: BigInt.zero,
    playMode: PlayMode.sequential,
  );

  @override
  Future<List<Track>> crateApiFetchToplist() async {
    toplistCalls++;
    return onFetchToplist?.call() ?? const [];
  }

  @override
  Future<List<Track>> crateApiFetchRegionRcmd({
    required int page,
    required int count,
  }) async {
    regionCalls.add((page, count));
    return onFetchRegionRcmd?.call(page, count) ?? const [];
  }

  @override
  Future<List<Track>> crateApiFetchRelatedTracks({
    required String bvid,
  }) async => const [];

  @override
  Future<List<Track>> crateApiStartRoaming({String? seedBvid}) async {
    roamingCalls.add(seedBvid);
    return onStartRoaming?.call(seedBvid) ?? const [];
  }

  @override
  Future<List<BiliCollection>> crateApiSearchCollections({
    required String keyword,
    required int page,
  }) async {
    collectionSearchCalls.add((keyword, page));
    return onSearchCollections?.call(keyword, page) ?? const [];
  }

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
  Future<List<BiliCollection>> crateApiListSavedCollections() async =>
      List<BiliCollection>.of(savedCollections);

  @override
  Future<bool> crateApiToggleSavedCollection({
    required BiliCollection collection,
  }) async {
    if (onToggleSavedCollection != null) {
      return onToggleSavedCollection!(collection);
    }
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
  Future<List<Playlist>> crateApiListPlaylists() async {
    if (onListPlaylists != null) {
      return onListPlaylists!();
    }
    return const [];
  }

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
  Future<List<Track>> crateApiPlaylistTracks({required int playlistId}) async {
    playlistTracksCalls.add(playlistId);
    if (onPlaylistTracks != null) {
      return onPlaylistTracks!(playlistId);
    }
    return const [];
  }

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

Widget _wrapWithApi({required _FakeBridgeApi api, required Widget child}) {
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

Future<void> _setSurfaceSize(WidgetTester tester, Size size) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() async {
    await tester.binding.setSurfaceSize(null);
  });
}

Future<void> _submitTopBarSearch(WidgetTester tester, String query) async {
  await tester.enterText(find.byKey(BiliBeatsShell.searchFieldKey), query);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pump();
  await tester.pumpAndSettle();
}

void main() {
  group('DiscoverPage & Shell default navigation', () {
    testWidgets(
      'opens Discover as default shell section, supports discoverBuilder override, and navigates to Search on submit',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final api = _FakeBridgeApi();
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapWithApi(
            api: api,
            child: BiliBeatsApp(
              discoverBuilder: (_) => const Center(child: Text('CUSTOM_DISCOVER')),
              searchBuilder: (_, q) => Center(child: Text('SEARCH_VIEW:$q')),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(AppSection.values.first, AppSection.discover);
        expect(find.text('CUSTOM_DISCOVER'), findsOneWidget);
        expect(
          find.byKey(BiliBeatsShell.navItemKey(AppSection.discover)),
          findsOneWidget,
        );

        await _submitTopBarSearch(tester, 'city pop');
        expect(find.text('SEARCH_VIEW:city pop'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'renders Hot Charts and Music Region, handles Play All, row actions, active indicator guard, pagination, and Refresh',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final c1 = _track('BV1top1111111', '1', title: 'Chart Song One');
        final c2 = _track('BV1top2222222', '2', title: 'Chart Song Two');
        final r1 = _track('BV1reg1111111', '1', title: 'Region Pick One');
        final r2 = _track('BV1reg2222222', '2', title: 'Region Pick Two');
        final r3 = _track('BV1reg3333333', '3', title: 'Region Pick Three');
        var failRegionLoadMoreOnce = true;

        final api = _FakeBridgeApi()
          ..onFetchToplist = () async {
            return [c1, c2];
          }
          ..onFetchRegionRcmd = (page, count) async {
            if (page == 1) {
              return [r1, r2];
            }
            if (page == 2) {
              if (failRegionLoadMoreOnce) {
                failRegionLoadMoreOnce = false;
                throw const BridgeError(code: 'NET', message: 'region timeout');
              }
              return [r1, r3]; // r1 duplicate must be deduplicated
            }
            return const [];
          };
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapWithApi(api: api, child: const BiliBeatsApp()),
        );
        await tester.pumpAndSettle();

        expect(find.byType(DiscoverPage), findsOneWidget);
        expect(find.text('Chart Song One'), findsOneWidget);
        expect(find.text('Chart Song Two'), findsOneWidget);
        expect(find.text('Region Pick One'), findsOneWidget);
        expect(find.text('Region Pick Two'), findsOneWidget);

        // Hot Charts Play All & row click.
        await tester.tap(find.byKey(DiscoverPage.toplistPlayAllKey));
        await tester.pump();
        expect(api.playedQueues.last.$1, [c1, c2]);
        expect(api.playedQueues.last.$2, 0);

        await tester.tap(find.byKey(DiscoverPage.toplistRowKey(1)));
        await tester.pump();
        expect(api.playedQueues.last.$2, 1);

        // Active indicator guard: requires live non-idle/non-failed state.
        api.queueController.add(
          QueueSnapshot(
            items: [c1, c2],
            currentIndex: BigInt.one,
            positionMs: BigInt.zero,
            playMode: PlayMode.sequential,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TrackRow>(find.byKey(DiscoverPage.toplistRowKey(1)))
              .isPlaying,
          isFalse,
        );

        api.statesController.add(
          const EngineStates(
            playback: PlaybackState.playing,
            network: NetworkState.streaming,
            outputDevice: OutputDeviceState.ready,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TrackRow>(find.byKey(DiscoverPage.toplistRowKey(1)))
              .isPlaying,
          isTrue,
        );

        api.statesController.add(
          const EngineStates(
            playback: PlaybackState.failed,
            network: NetworkState.disconnected,
            outputDevice: OutputDeviceState.ready,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TrackRow>(find.byKey(DiscoverPage.toplistRowKey(1)))
              .isPlaying,
          isFalse,
        );

        // Music Region Play All, enqueue, like, Load More error -> retry -> empty hide.
        final l10n = AppLocalizations.of(
          tester.element(find.byType(DiscoverPage)),
        );
        await tester.ensureVisible(find.byKey(DiscoverPage.regionPlayAllKey));
        await tester.tap(find.byKey(DiscoverPage.regionPlayAllKey));
        await tester.pump();
        expect(api.playedQueues.last.$1, [r1, r2]);
        expect(api.playedQueues.last.$2, 0);

        await tester.ensureVisible(find.byKey(DiscoverPage.regionEnqueueKey(0)));
        await tester.tap(find.byKey(DiscoverPage.regionEnqueueKey(0)));
        await tester.tap(find.byKey(DiscoverPage.regionLikeKey(0)));
        await tester.pumpAndSettle();
        expect(api.enqueuedTracks, [r1]);
        expect(api.liked, [r1]);

        await tester.ensureVisible(find.byKey(DiscoverPage.regionLoadMoreKey));
        await tester.tap(find.byKey(DiscoverPage.regionLoadMoreKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text(l10n.errorWithDetail('region timeout')), findsOneWidget);
        expect(find.text('Region Pick Two'), findsOneWidget);

        // Dismiss floating toast banner so it doesn't sit over the bottom button.
        await tester.tap(find.byKey(BiliBeatsShell.toastCloseKey));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(DiscoverPage.regionLoadMoreKey));
        await tester.pumpAndSettle();
        expect(find.text('Region Pick Three'), findsOneWidget);
        expect(find.text('Region Pick One'), findsOneWidget);

        final discoverScrollable = find.descendant(
          of: find.byType(DiscoverPage),
          matching: find.byType(Scrollable),
        );
        await tester.scrollUntilVisible(
          find.byKey(DiscoverPage.regionLoadMoreKey),
          200,
          scrollable: discoverScrollable,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(DiscoverPage.regionLoadMoreKey));
        await tester.pumpAndSettle();
        expect(find.byKey(DiscoverPage.regionLoadMoreKey), findsNothing);

        // Refresh button reloads both toplist and region page 1.
        final beforeToplist = api.toplistCalls;
        await tester.scrollUntilVisible(
          find.byKey(DiscoverPage.refreshButtonKey),
          -200,
          scrollable: discoverScrollable,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(DiscoverPage.refreshButtonKey));
        await tester.pumpAndSettle();
        expect(api.toplistCalls, beforeToplist + 1);
        expect(api.regionCalls.last, (1, 20));
        await tester.scrollUntilVisible(
          find.byKey(DiscoverPage.regionLoadMoreKey),
          200,
          scrollable: discoverScrollable,
        );
        await tester.pumpAndSettle();
        expect(find.byKey(DiscoverPage.regionLoadMoreKey), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'Infinite Roaming hero seeds from current track or null, shows loading state, and toasts on empty/error',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final c1 = _track('BV1seed000001', '1', title: 'Seed Track');
        Completer<List<Track>>? roamCompleter;
        var mode = 'success';

        final api = _FakeBridgeApi()
          ..onFetchToplist = () async {
            return [c1];
          }
          ..onStartRoaming = (seedBvid) async {
            final pending = roamCompleter;
            if (pending != null) {
              return pending.future;
            }
            if (mode == 'empty') {
              return const [];
            }
            if (mode == 'error') {
              throw const BridgeError(code: 'UPSTREAM', message: 'roam failed');
            }
            return [_track('BV1roam000001', '1', title: 'Roamed Track')];
          };
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapWithApi(api: api, child: const BiliBeatsApp()),
        );
        await tester.pumpAndSettle();

        final l10n = AppLocalizations.of(
          tester.element(find.byType(DiscoverPage)),
        );

        // Queue empty -> null seed, verify loading state while in flight.
        roamCompleter = Completer<List<Track>>();
        await tester.tap(find.byKey(DiscoverPage.roamingButtonKey));
        await tester.pump();
        expect(api.roamingCalls, [null]);
        expect(find.text(l10n.discoverRoamingStarting), findsOneWidget);

        roamCompleter.complete([
          _track('BV1roam000001', '1', title: 'Roamed Track'),
        ]);
        roamCompleter = null;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text(l10n.discoverRoamingStarted(1)), findsOneWidget);

        // With current queue track -> seeds from currentTrack.id.bvid and
        // seed pill uses high-contrast textPrimary in both light and dark themes.
        api.queueController.add(
          QueueSnapshot(
            items: [c1],
            currentIndex: BigInt.zero,
            positionMs: BigInt.zero,
            playMode: PlayMode.sequential,
          ),
        );
        await tester.pumpAndSettle();

        final lightSeedPill = tester.widget<Text>(
          find.text(l10n.discoverRoamingSeedLabel('Seed Track')),
        );
        expect(lightSeedPill.style?.color, BiliBeatsTokens.light.textPrimary);

        await tester.tap(find.byKey(BiliBeatsShell.themeToggleKey));
        await tester.pumpAndSettle();
        final darkSeedPill = tester.widget<Text>(
          find.text(l10n.discoverRoamingSeedLabel('Seed Track')),
        );
        expect(darkSeedPill.style?.color, BiliBeatsTokens.dark.textPrimary);

        mode = 'empty';
        await tester.tap(find.byKey(DiscoverPage.roamingButtonKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(api.roamingCalls.last, 'BV1seed000001');
        expect(find.text(l10n.discoverRoamingEmpty), findsOneWidget);

        // Error case shows error toast.
        mode = 'error';
        await tester.tap(find.byKey(DiscoverPage.roamingButtonKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text(l10n.errorWithDetail('roam failed')), findsOneWidget);

        // Roam directly from a Hot Chart row.
        mode = 'success';
        await tester.tap(find.byKey(DiscoverPage.toplistRoamKey(0)));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(api.roamingCalls.last, 'BV1seed000001');
        expect(find.text(l10n.discoverRoamingStarted(1)), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'shows inline error + Retry for failed Hot Charts and Music Region initial loads',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        var failToplist = true;
        var failRegion = true;

        final api = _FakeBridgeApi()
          ..onFetchToplist = () async {
            if (failToplist) {
              throw const BridgeError(code: 'ERR', message: 'toplist down');
            }
            return [_track('BV1topok00001', '1', title: 'Toplist Back')];
          }
          ..onFetchRegionRcmd = (page, count) async {
            if (failRegion) {
              throw const BridgeError(code: 'ERR', message: 'region down');
            }
            return [_track('BV1regok00001', '1', title: 'Region Back')];
          };
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapWithApi(api: api, child: const BiliBeatsApp()),
        );
        await tester.pumpAndSettle();

        final l10n = AppLocalizations.of(
          tester.element(find.byType(DiscoverPage)),
        );
        expect(find.text(l10n.errorWithDetail('toplist down')), findsOneWidget);
        expect(find.text(l10n.errorWithDetail('region down')), findsOneWidget);

        failToplist = false;
        await tester.tap(find.byKey(DiscoverPage.toplistRetryKey));
        await tester.pumpAndSettle();
        expect(find.text('Toplist Back'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.byKey(DiscoverPage.regionRetryKey),
          200,
          scrollable: find.descendant(
            of: find.byType(DiscoverPage),
            matching: find.byType(Scrollable),
          ),
        );
        await tester.pumpAndSettle();
        failRegion = false;
        await tester.tap(find.byKey(DiscoverPage.regionRetryKey));
        await tester.pumpAndSettle();

        expect(find.text('Toplist Back'), findsOneWidget);
        expect(find.text('Region Back'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );
  });

  group('SearchPage UP Collections & Local Library tabs', () {
    testWidgets(
      'UP Collections tab searches, paginates with dedupe, expands tracks, toggles Save, and plays all',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final t1 = _track('BV1col1000001', '1', title: 'Episode One');
        final t2 = _track('BV1col1000002', '2', title: 'Episode Two');
        final col1 = _collection(
          'season_1',
          kind: CollectionKind.ugcSeason,
          title: 'Night Drive Season',
          owner: 'DJ Nova',
          tracks: [t1, t2],
        );
        final col2 = _collection(
          'multip_2',
          kind: CollectionKind.multiP,
          title: 'Piano Sessions Multi-P',
          owner: 'Pianist Lin',
          tracks: [_track('BV1col2000001', '1', title: 'Prelude')],
        );

        final api = _FakeBridgeApi()
          ..onSearch = (kw, page) async {
            return <Track>[];
          }
          ..onSearchCollections = (kw, page) async {
            if (page == 1) {
              return [col1];
            }
            if (page == 2) {
              return [col1, col2];
            }
            return const [];
          };
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapWithApi(
            api: api,
            child: const BiliBeatsApp(initialSection: AppSection.search),
          ),
        );
        await tester.pumpAndSettle();

        await _submitTopBarSearch(tester, 'night');
        await tester.tap(find.byKey(SearchPage.collectionsTabKey));
        await tester.pumpAndSettle();

        expect(api.collectionSearchCalls, [('night', 1)]);
        expect(find.text('Night Drive Season'), findsOneWidget);
        expect(find.text('Episode One'), findsNothing);

        final modeL10n = AppLocalizations.of(
          tester.element(find.byType(SearchPage)),
        );
        final selectedPillText = tester.widget<Text>(
          find.descendant(
            of: find.byKey(SearchPage.collectionsTabKey),
            matching: find.text(modeL10n.searchTabCollections),
          ),
        );
        expect(selectedPillText.style?.color, BiliBeatsTokens.light.textPrimary);
        final kindBadgeText = tester.widget<Text>(
          find.text(modeL10n.searchCollectionKindSeason),
        );
        expect(kindBadgeText.style?.color, BiliBeatsTokens.light.textPrimary);

        // Expand collection tracks and play track 2.
        await tester.tap(find.byKey(SearchPage.collectionExpandKey(0)));
        await tester.pumpAndSettle();
        expect(find.text('Episode One'), findsOneWidget);
        expect(find.text('Episode Two'), findsOneWidget);

        await tester.tap(find.byKey(SearchPage.collectionTrackRowKey(0, 1)));
        await tester.pump();
        expect(api.playedQueues.last.$1, [t1, t2]);
        expect(api.playedQueues.last.$2, 1);

        // Play All starts at index 0.
        await tester.tap(find.byKey(SearchPage.collectionPlayAllKey(0)));
        await tester.pump();
        expect(api.playedQueues.last.$1, [t1, t2]);
        expect(api.playedQueues.last.$2, 0);

        // Save then Unsave collection.
        final l10n = AppLocalizations.of(tester.element(find.byType(SearchPage)));
        await tester.tap(find.byKey(SearchPage.collectionSaveKey(0)));
        await tester.pumpAndSettle();
        expect(api.savedCollections, [col1]);
        expect(find.text(l10n.searchCollectionSaved), findsOneWidget);

        await tester.tap(find.byKey(SearchPage.collectionSaveKey(0)));
        await tester.pumpAndSettle();
        expect(api.savedCollections, isEmpty);

        // Load More appends col2 and deduplicates col1; empty page 3 hides button.
        await tester.ensureVisible(find.byKey(SearchPage.collectionsLoadMoreKey));
        await tester.tap(find.byKey(SearchPage.collectionsLoadMoreKey));
        await tester.pumpAndSettle();
        expect(find.text('Night Drive Season'), findsOneWidget);
        expect(find.text('Piano Sessions Multi-P'), findsOneWidget);

        await tester.ensureVisible(find.byKey(SearchPage.collectionsLoadMoreKey));
        await tester.tap(find.byKey(SearchPage.collectionsLoadMoreKey));
        await tester.pumpAndSettle();
        expect(find.byKey(SearchPage.collectionsLoadMoreKey), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'UP Collections tab ignores stale slower response when a newer query resolves first',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final firstCompleter = Completer<List<BiliCollection>>();
        final secondCompleter = Completer<List<BiliCollection>>();
        final api = _FakeBridgeApi()
          ..onSearchCollections = (kw, page) {
            if (kw == 'alpha') {
              return firstCompleter.future;
            }
            return secondCompleter.future;
          };
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapWithApi(
            api: api,
            child: const BiliBeatsApp(initialSection: AppSection.search),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(SearchPage.collectionsTabKey));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(BiliBeatsShell.searchFieldKey),
          'alpha',
        );
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pump();

        await tester.enterText(
          find.byKey(BiliBeatsShell.searchFieldKey),
          'beta',
        );
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pump();

        secondCompleter.complete([
          _collection('fresh', title: 'Fresh Beta Collection'),
        ]);
        await tester.pumpAndSettle();
        expect(find.text('Fresh Beta Collection'), findsOneWidget);

        firstCompleter.complete([
          _collection('stale', title: 'Stale Alpha Collection'),
        ]);
        await tester.pumpAndSettle();
        expect(find.text('Fresh Beta Collection'), findsOneWidget);
        expect(find.text('Stale Alpha Collection'), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'Local Library tab filters liked and recent tracks instantaneously with deduplication',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final shared = _track(
          'BV1loc1000001',
          '1',
          title: 'Tokyo Lights',
          artist: 'City Band',
        );
        final likedOnly = _track(
          'BV1loc2000002',
          '2',
          title: 'Moonlight Sonata',
          artist: 'Classical Ensemble',
          partTitle: 'First Movement',
        );
        final recentOnly = _track(
          'BV1loc3000003',
          '3',
          title: 'Rainy Kyoto',
          artist: 'Acoustic Trio',
        );

        final api = _FakeBridgeApi()
          ..liked.addAll([shared, likedOnly])
          ..recent.addAll([shared, recentOnly]);
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapWithApi(
            api: api,
            child: const BiliBeatsApp(initialSection: AppSection.search),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(SearchPage.localTabKey));
        await tester.pumpAndSettle();

        final l10n = AppLocalizations.of(tester.element(find.byType(SearchPage)));
        expect(find.text(l10n.searchLocalEmpty), findsOneWidget);

        // Filter by artist (case-insensitive) -> matches shared once.
        await tester.enterText(
          find.byKey(SearchPage.localFilterFieldKey),
          'city band',
        );
        await tester.pumpAndSettle();
        expect(find.text('Tokyo Lights'), findsOneWidget);
        expect(find.text('Moonlight Sonata'), findsNothing);
        expect(find.text('Rainy Kyoto'), findsNothing);

        // Filter by partTitle -> matches likedOnly.
        await tester.enterText(
          find.byKey(SearchPage.localFilterFieldKey),
          'first movement',
        );
        await tester.pumpAndSettle();
        expect(find.text('Moonlight Sonata'), findsOneWidget);
        expect(find.text('Tokyo Lights'), findsNothing);

        // Filter by BV ID -> matches recentOnly.
        await tester.enterText(
          find.byKey(SearchPage.localFilterFieldKey),
          'bv1loc3000003',
        );
        await tester.pumpAndSettle();
        expect(find.text('Rainy Kyoto'), findsOneWidget);

        await tester.tap(find.byKey(SearchPage.localPlayAllKey));
        await tester.pump();
        expect(api.playedQueues.last.$1, [recentOnly]);
        expect(api.playedQueues.last.$2, 0);

        // No matches state.
        await tester.enterText(
          find.byKey(SearchPage.localFilterFieldKey),
          'does-not-exist-999',
        );
        await tester.pumpAndSettle();
        expect(find.text(l10n.searchLocalNoResults), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'Local Library tab includes custom playlist tracks (deduplicated) and skips builtin liked playlist',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final shared = _track(
          'BV1plshared01',
          '1',
          title: 'Shared Echo',
          artist: 'Echo Artist',
        );
        final playlistOnly = _track(
          'BV1plonly0002',
          '2',
          title: 'Starlight Drive',
          artist: 'Night Synth',
        );

        final api = _FakeBridgeApi()
          ..liked.add(shared)
          ..onListPlaylists = () async {
            return [
              Playlist(
                id: 1,
                name: 'Liked',
                isBuiltinLiked: true,
                trackCount: BigInt.one,
              ),
              Playlist(
                id: 42,
                name: 'Road Trip',
                isBuiltinLiked: false,
                trackCount: BigInt.two,
              ),
            ];
          }
          ..onPlaylistTracks = (id) async {
            if (id == 42) {
              return [shared, playlistOnly];
            }
            return const [];
          };
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapWithApi(
            api: api,
            child: const BiliBeatsApp(initialSection: AppSection.search),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(SearchPage.localTabKey));
        await tester.pumpAndSettle();

        // Only custom playlist 42 is fetched (builtin liked playlist 1 is skipped).
        expect(api.playlistTracksCalls, [42]);

        // Playlist-only track is found via instant filter.
        await tester.enterText(
          find.byKey(SearchPage.localFilterFieldKey),
          'starlight',
        );
        await tester.pumpAndSettle();
        expect(find.text('Starlight Drive'), findsOneWidget);

        // Shared track across liked and custom playlist is deduplicated to 1 row.
        await tester.enterText(
          find.byKey(SearchPage.localFilterFieldKey),
          'shared echo',
        );
        await tester.pumpAndSettle();
        expect(find.text('Shared Echo'), findsOneWidget);
        expect(find.byType(TrackRow), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'Local Library tab surfaces partial error banner with Retry when any source fails',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final likedTrack = _track(
          'BV1errlike001',
          '1',
          title: 'Recovered Liked Song',
          artist: 'Liked Artist',
        );
        final recentTrack = _track(
          'BV1errrec0002',
          '2',
          title: 'Healthy Recent Song',
          artist: 'Recent Artist',
        );
        final playlistTrack = _track(
          'BV1errpl00003',
          '3',
          title: 'Recovered Playlist Song',
          artist: 'Playlist Artist',
        );

        var failLiked = true;
        var failPlaylistTracks = false;

        final api = _FakeBridgeApi()
          ..onListLiked = () async {
            if (failLiked) {
              throw const BridgeError(code: 'DB', message: 'liked db down');
            }
            return [likedTrack];
          }
          ..onListRecent = () async {
            return [recentTrack];
          }
          ..onListPlaylists = () async {
            return [
              Playlist(
                id: 7,
                name: 'Focus',
                isBuiltinLiked: false,
                trackCount: BigInt.one,
              ),
            ];
          }
          ..onPlaylistTracks = (id) async {
            if (failPlaylistTracks) {
              throw const BridgeError(
                code: 'DB',
                message: 'playlist read failed',
              );
            }
            return [playlistTrack];
          };
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapWithApi(
            api: api,
            child: const BiliBeatsApp(initialSection: AppSection.search),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(SearchPage.localTabKey));
        await tester.pumpAndSettle();

        final l10n = AppLocalizations.of(tester.element(find.byType(SearchPage)));

        // Even while recent succeeds, liked failure displays partial error banner.
        expect(find.byKey(SearchPage.localPartialErrorKey), findsOneWidget);
        expect(
          find.text(l10n.searchLocalPartialError('liked db down')),
          findsOneWidget,
        );
        final errText = tester.widget<Text>(
          find.text(l10n.searchLocalPartialError('liked db down')),
        );
        expect(errText.style?.color, BiliBeatsTokens.light.errorText);

        // Healthy recent source remains filterable while banner stays visible.
        await tester.enterText(
          find.byKey(SearchPage.localFilterFieldKey),
          'healthy recent',
        );
        await tester.pumpAndSettle();
        expect(find.text('Healthy Recent Song'), findsOneWidget);
        expect(find.byKey(SearchPage.localPartialErrorKey), findsOneWidget);

        // Retrying liked clears the banner and reveals liked track.
        failLiked = false;
        await tester.tap(find.byKey(SearchPage.localRetryKey));
        await tester.pumpAndSettle();
        expect(find.byKey(SearchPage.localPartialErrorKey), findsNothing);

        await tester.enterText(
          find.byKey(SearchPage.localFilterFieldKey),
          'recovered liked',
        );
        await tester.pumpAndSettle();
        expect(find.text('Recovered Liked Song'), findsOneWidget);

        // Verify custom playlist track failure also surfaces banner and recovers on Retry.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();

        failPlaylistTracks = true;
        await tester.pumpWidget(
          _wrapWithApi(
            api: api,
            child: const BiliBeatsApp(initialSection: AppSection.search),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(SearchPage.localTabKey));
        await tester.pumpAndSettle();

        expect(find.byKey(SearchPage.localPartialErrorKey), findsOneWidget);
        expect(
          find.text(l10n.searchLocalPartialError('playlist read failed')),
          findsOneWidget,
        );

        failPlaylistTracks = false;
        await tester.tap(find.byKey(SearchPage.localRetryKey));
        await tester.pumpAndSettle();
        expect(find.byKey(SearchPage.localPartialErrorKey), findsNothing);

        await tester.enterText(
          find.byKey(SearchPage.localFilterFieldKey),
          'recovered playlist',
        );
        await tester.pumpAndSettle();
        expect(find.text('Recovered Playlist Song'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'Local Library tab shows partial error banner when all 3 local sources fail while retaining healthy playlist tracks',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final healthyTrack = _track(
          'BV1allerr0001',
          '1',
          title: 'Survived Playlist Track',
          artist: 'Healthy Artist',
        );

        final api = _FakeBridgeApi()
          ..onListLiked = () async {
            throw const BridgeError(code: 'DB', message: 'liked unavailable');
          }
          ..onListRecent = () async {
            throw const BridgeError(code: 'DB', message: 'recent unavailable');
          }
          ..onListPlaylists = () async {
            return [
              Playlist(
                id: 11,
                name: 'Healthy Mix',
                isBuiltinLiked: false,
                trackCount: BigInt.one,
              ),
              Playlist(
                id: 12,
                name: 'Broken Mix',
                isBuiltinLiked: false,
                trackCount: BigInt.one,
              ),
            ];
          }
          ..onPlaylistTracks = (id) async {
            if (id == 11) {
              return [healthyTrack];
            }
            throw const BridgeError(code: 'DB', message: 'playlist 12 failed');
          };
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapWithApi(
            api: api,
            child: const BiliBeatsApp(initialSection: AppSection.search),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(SearchPage.localTabKey));
        await tester.pumpAndSettle();

        expect(find.byKey(SearchPage.localPartialErrorKey), findsOneWidget);
        expect(find.byKey(SearchPage.localRetryKey), findsOneWidget);

        await tester.enterText(
          find.byKey(SearchPage.localFilterFieldKey),
          'survived',
        );
        await tester.pumpAndSettle();
        expect(find.text('Survived Playlist Track'), findsOneWidget);
        expect(find.byKey(SearchPage.localPartialErrorKey), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'Local Library tab shows partial error banner when liked and recent fail while playlists succeed empty',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        var failLikedAndRecent = true;
        final recoveredTrack = _track(
          'BV1recempty01',
          '1',
          title: 'Recovered Liked Song',
          artist: 'Recovered Artist',
        );

        final api = _FakeBridgeApi()
          ..onListLiked = () async {
            if (failLikedAndRecent) {
              throw const BridgeError(code: 'DB', message: 'liked unavailable');
            }
            return [recoveredTrack];
          }
          ..onListRecent = () async {
            if (failLikedAndRecent) {
              throw const BridgeError(
                code: 'DB',
                message: 'recent unavailable',
              );
            }
            return const [];
          }
          ..onListPlaylists = () async => const [];
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapWithApi(
            api: api,
            child: const BiliBeatsApp(initialSection: AppSection.search),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(SearchPage.localTabKey));
        await tester.pumpAndSettle();

        expect(find.byKey(SearchPage.localPartialErrorKey), findsOneWidget);
        expect(find.byKey(SearchPage.localRetryKey), findsOneWidget);

        failLikedAndRecent = false;
        await tester.tap(find.byKey(SearchPage.localRetryKey));
        await tester.pumpAndSettle();

        expect(find.byKey(SearchPage.localPartialErrorKey), findsNothing);
        await tester.enterText(
          find.byKey(SearchPage.localFilterFieldKey),
          'recovered',
        );
        await tester.pumpAndSettle();
        expect(find.text('Recovered Liked Song'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );
  });

  group('Responsive layout without overflow', () {
    for (final size in const [Size(960, 640), Size(1280, 800)]) {
      for (final locale in const ['zh', 'en']) {
        testWidgets(
          'DiscoverPage and SearchPage tabs render overflow-free at ${size.width.toInt()}x${size.height.toInt()} in $locale',
          (tester) async {
            await _setSurfaceSize(tester, size);
            final longTrack = _track(
              'BV1long000001',
              '1',
              title:
                  'An Extraordinarily Long Symphonic Track Title That Must Ellipsize Cleanly',
              artist: 'Very Long Orchestra Ensemble Name For Testing',
              pageCount: 4,
              partTitle: 'First Movement With A Very Long Subtitle',
            );
            final longCollection = _collection(
              'col_long',
              title:
                  'Extraordinarily Long Collection Title For Overflow Verification',
              owner: 'Very Long Uploader Name For Testing',
              tracks: [longTrack],
            );

            final api = _FakeBridgeApi()
              ..prefs = AppPreferences(
                themeMode: locale == 'zh' ? 'light' : 'dark',
                locale: locale,
                motionMode: 'immersive',
                audioQuality: AudioQuality.high,
                volume: 0.7,
                playMode: PlayMode.sequential,
              )
              ..onFetchToplist = () async {
                return [longTrack];
              }
              ..onFetchRegionRcmd = (page, count) async {
                return [longTrack];
              }
              ..onSearch = (kw, page) async {
                return [longTrack];
              }
              ..onSearchCollections = (kw, page) async {
                return [longCollection];
              }
              ..liked.add(longTrack);
            addTearDown(api.close);

            await tester.pumpWidget(
              _wrapWithApi(api: api, child: const BiliBeatsApp()),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);

            // Switch to Search -> UP Collections expanded.
            await _submitTopBarSearch(tester, 'symphony');
            await tester.tap(find.byKey(SearchPage.collectionsTabKey));
            await tester.pumpAndSettle();
            await tester.tap(find.byKey(SearchPage.collectionExpandKey(0)));
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);

            // Switch to Local Library.
            await tester.tap(find.byKey(SearchPage.localTabKey));
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);

            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pumpAndSettle();
          },
        );
      }
    }
  });
}
