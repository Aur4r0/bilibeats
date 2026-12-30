import 'dart:async';

import 'package:bilibeats/app/app.dart';
import 'package:bilibeats/app/shell_page.dart';
import 'package:bilibeats/core/bridge/api.dart';
import 'package:bilibeats/core/bridge/bridge_session.dart';
import 'package:bilibeats/core/bridge/frb_generated.dart';
import 'package:bilibeats/core/l10n/generated/app_localizations.dart';
import 'package:bilibeats/core/theme/app_theme.dart';
import 'package:bilibeats/features/auth/qr_login_dialog.dart';
import 'package:bilibeats/features/library/library_page.dart';
import 'package:bilibeats/features/settings/settings_page.dart';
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

class _FakeBridgeApi implements RustLibApi {
  final statesController = StreamController<EngineStates>.broadcast();
  final clockController = StreamController<PlaybackClockAnchor>.broadcast();
  final queueController = StreamController<QueueSnapshot>.broadcast();
  final lyricsController = StreamController<LyricsDocument?>.broadcast();
  final authController = StreamController<AuthStatus>.broadcast();
  final toastsController = StreamController<ToastEvent>.broadcast();

  final List<Track> liked = [];
  final List<Track> recent = [];
  final List<(List<Track>, int)> playedQueues = [];
  final List<Track> enqueuedTracks = [];
  final List<String> polledQrKeys = [];
  final List<AppPreferences> updatedPrefs = [];
  int listLikedCalls = 0;
  int listRecentCalls = 0;
  int startQrCalls = 0;
  int logoutCalls = 0;

  Future<List<Track>> Function()? onListLiked;
  Future<List<Track>> Function()? onListRecent;
  Future<void> Function(List<Track> tracks, int startIndex)? onPlayQueue;
  Future<void> Function(Track track)? onEnqueueTrack;
  Future<bool> Function(Track track)? onToggleLike;
  Future<QrLoginInfo> Function()? onStartQrLogin;
  Future<QrPollResult> Function(String qrcodeKey)? onPollQrLogin;
  Future<AuthStatus> Function()? onLogout;
  Future<AppPreferences> Function()? onPreferences;
  Future<AppPreferences> Function(AppPreferences prefs)? onUpdatePreferences;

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
    final handler = onPlayQueue;
    if (handler != null) {
      await handler(tracks, startIndex.toInt());
      return;
    }
    playedQueues.add((List<Track>.of(tracks), startIndex.toInt()));
  }

  @override
  Future<void> crateApiEnqueueTrack({required Track track}) async {
    final handler = onEnqueueTrack;
    if (handler != null) {
      await handler(track);
      return;
    }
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
  }) async => const [];

  @override
  Future<BvidLookupResult> crateApiLookupBvid({required String bvid}) async {
    throw UnimplementedError();
  }

  @override
  Future<QrLoginInfo> crateApiStartQrLogin() async {
    startQrCalls++;
    final handler = onStartQrLogin;
    if (handler != null) {
      return handler();
    }
    return const QrLoginInfo(
      url: 'https://passport.bilibili.com/h5-app/passport/login/scan?navhide=1',
      qrcodeKey: 'secret-qr-key-initial',
    );
  }

  @override
  Future<QrPollResult> crateApiPollQrLogin({required String qrcodeKey}) async {
    polledQrKeys.add(qrcodeKey);
    final handler = onPollQrLogin;
    if (handler != null) {
      return handler(qrcodeKey);
    }
    return const QrPollResult(
      status: QrPollStatus.waiting,
      auth: AuthStatus(loggedIn: false),
    );
  }

  @override
  Future<AuthStatus> crateApiRestoreSession() async => currentAuth;

  @override
  Future<AuthStatus> crateApiLogout() async {
    logoutCalls++;
    final handler = onLogout;
    if (handler != null) {
      return handler();
    }
    currentAuth = const AuthStatus(loggedIn: false);
    authController.add(currentAuth);
    return currentAuth;
  }

  @override
  Future<AuthStatus> crateApiAuthStatus() async => currentAuth;

  @override
  Future<List<Track>> crateApiListLiked() async {
    listLikedCalls++;
    final handler = onListLiked;
    if (handler != null) {
      return handler();
    }
    return List<Track>.of(liked);
  }

  @override
  Future<bool> crateApiToggleLike({required Track track}) async {
    final handler = onToggleLike;
    if (handler != null) {
      return handler(track);
    }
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
    final handler = onListRecent;
    if (handler != null) {
      return handler();
    }
    return List<Track>.of(recent);
  }

  @override
  Future<LyricsDocument?> crateApiCurrentLyrics() async => null;

  @override
  Future<AppPreferences> crateApiPreferences() async {
    final handler = onPreferences;
    if (handler != null) {
      return handler();
    }
    return prefs;
  }

  @override
  Future<AppPreferences> crateApiUpdatePreferences({
    required AppPreferences prefs,
  }) async {
    final handler = onUpdatePreferences;
    if (handler != null) {
      final saved = await handler(prefs);
      this.prefs = saved;
      updatedPrefs.add(saved);
      return saved;
    }
    this.prefs = prefs;
    updatedPrefs.add(prefs);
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

Widget _wrapDialogHost({
  required _FakeBridgeApi api,
  Locale locale = const Locale('en'),
  ThemeData? theme,
  required Widget child,
}) {
  return _wrapApp(
    api: api,
    child: MaterialApp(
      theme: theme ?? BiliBeatsTheme.light(),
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
  group('LibraryPage', () {
    testWidgets(
      'displays Liked Songs and Recent Plays tabs, plays all/row, enqueues, toggles like, and guards playing indicator',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final liked1 = _track('BV1like1', '1', title: 'Liked One', artist: 'A1');
        final liked2 = _track('BV1like2', '2', title: 'Liked Two', artist: 'A2');
        final recent1 = _track('BV1rec1', '10', title: 'Recent One', artist: 'R1');
        final recent2 = _track('BV1rec2', '20', title: 'Recent Two', artist: 'R2');

        final api = _FakeBridgeApi()
          ..liked.addAll([liked1, liked2])
          ..recent.addAll([recent1, recent2]);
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

        // Liked tab is default
        expect(find.text('Liked One'), findsOneWidget);
        expect(find.text('Liked Two'), findsOneWidget);
        expect(find.text(l10n.libraryTrackCount(2)), findsOneWidget);

        // Active playing indicator hidden when idle/failed
        api.queueController.add(
          QueueSnapshot(
            items: [liked1, liked2],
            currentIndex: BigInt.zero,
            positionMs: BigInt.zero,
            playMode: PlayMode.sequential,
          ),
        );
        api.statesController.add(
          const EngineStates(
            playback: PlaybackState.idle,
            network: NetworkState.disconnected,
            outputDevice: OutputDeviceState.ready,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(TrackRow.playingIndicatorKey), findsNothing);

        api.statesController.add(
          const EngineStates(
            playback: PlaybackState.failed,
            network: NetworkState.exhausted,
            outputDevice: OutputDeviceState.ready,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(TrackRow.playingIndicatorKey), findsNothing);

        // Visible when playing
        api.statesController.add(
          const EngineStates(
            playback: PlaybackState.playing,
            network: NetworkState.streaming,
            outputDevice: OutputDeviceState.ready,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(LibraryPage.trackRowKey(0)),
            matching: find.byKey(TrackRow.playingIndicatorKey),
          ),
          findsOneWidget,
        );

        // Play All on Liked tab
        await tester.tap(find.byKey(LibraryPage.playAllButtonKey));
        await tester.pump();
        expect(api.playedQueues.last.$1, [liked1, liked2]);
        expect(api.playedQueues.last.$2, 0);

        // Tap second row directly
        await tester.tap(find.byKey(LibraryPage.trackRowKey(1)));
        await tester.pump();
        expect(api.playedQueues.last.$1, [liked1, liked2]);
        expect(api.playedQueues.last.$2, 1);

        // Enqueue first row
        await tester.tap(
          find.descendant(
            of: find.byKey(LibraryPage.trackRowKey(0)),
            matching: find.byKey(TrackRow.enqueueButtonKey),
          ),
        );
        await tester.pump();
        expect(api.enqueuedTracks, [liked1]);

        // Unlike second row
        await tester.tap(
          find.descendant(
            of: find.byKey(LibraryPage.trackRowKey(1)),
            matching: find.byKey(TrackRow.likeButtonKey),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Liked Two'), findsNothing);
        expect(find.text(l10n.libraryTrackCount(1)), findsOneWidget);

        // Switch to Recent Plays tab
        await tester.tap(find.byKey(LibraryPage.recentTabKey));
        await tester.pumpAndSettle();
        expect(find.text('Recent One'), findsOneWidget);
        expect(find.text('Recent Two'), findsOneWidget);
        expect(find.text(l10n.libraryTrackCount(2)), findsOneWidget);

        // Play All on Recent tab
        await tester.tap(find.byKey(LibraryPage.playAllButtonKey));
        await tester.pump();
        expect(api.playedQueues.last.$1, [recent1, recent2]);
        expect(api.playedQueues.last.$2, 0);

        // Row tap on Recent tab
        await tester.tap(find.byKey(LibraryPage.trackRowKey(1)));
        await tester.pump();
        expect(api.playedQueues.last.$1, [recent1, recent2]);
        expect(api.playedQueues.last.$2, 1);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'shows empty states and handles refresh, retry, and command error toasts',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final api = _FakeBridgeApi();
        var failLikedLoad = true;
        api.onListLiked = () async {
          if (failLikedLoad) {
            throw const BridgeError(code: 'DB', message: 'db locked');
          }
          return List<Track>.of(api.liked);
        };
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

        // Initial load error with Retry button
        expect(find.text(l10n.errorWithDetail('db locked')), findsOneWidget);
        expect(find.byKey(LibraryPage.retryButtonKey), findsOneWidget);

        // Retry succeeds -> Liked empty state
        failLikedLoad = false;
        await tester.tap(find.byKey(LibraryPage.retryButtonKey));
        await tester.pumpAndSettle();
        expect(find.text(l10n.libraryLikedEmpty), findsOneWidget);
        expect(find.text(l10n.libraryLikedEmptyHint), findsOneWidget);

        // Recent empty state
        await tester.tap(find.byKey(LibraryPage.recentTabKey));
        await tester.pumpAndSettle();
        expect(find.text(l10n.libraryRecentEmpty), findsOneWidget);
        expect(find.text(l10n.libraryRecentEmptyHint), findsOneWidget);

        // Populate liked & refresh
        final track = _track('BV1ref1', '1', title: 'Refreshed Track');
        api.liked.add(track);
        await tester.tap(find.byKey(LibraryPage.likedTabKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(LibraryPage.refreshButtonKey));
        await tester.pumpAndSettle();
        expect(find.text('Refreshed Track'), findsOneWidget);

        // Refresh error surfaces toast while preserving existing list
        failLikedLoad = true;
        await tester.tap(find.byKey(LibraryPage.refreshButtonKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('Refreshed Track'), findsOneWidget);
        expect(find.text(l10n.errorWithDetail('db locked')), findsOneWidget);

        // Play All failure surfaces toast
        api.onPlayQueue = (_, _) async {
          throw const BridgeError(code: 'PLAY', message: 'audio failed');
        };
        await tester.tap(find.byKey(LibraryPage.playAllButtonKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text(l10n.errorWithDetail('audio failed')), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );
  });

  group('QrLoginDialog', () {
    testWidgets(
      'renders pure-Dart QR CustomPaint without exposing qrcodeKey and transitions Waiting -> Scanned -> Confirmed',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        const secretKey = 'SUPER-SECRET-QR-KEY-999';
        const loggedInAuth = AuthStatus(
          loggedIn: true,
          uid: '424242',
          username: 'BiliTester',
        );
        final api = _FakeBridgeApi();
        var pollCount = 0;
        api.onStartQrLogin = () async => const QrLoginInfo(
          url: 'https://passport.bilibili.com/h5-app/passport/login/scan?t=1',
          qrcodeKey: secretKey,
        );
        api.onPollQrLogin = (key) async {
          pollCount++;
          if (pollCount == 1) {
            return const QrPollResult(
              status: QrPollStatus.waiting,
              auth: AuthStatus(loggedIn: false),
            );
          }
          if (pollCount == 2) {
            return const QrPollResult(
              status: QrPollStatus.scanned,
              auth: AuthStatus(loggedIn: false),
            );
          }
          api.currentAuth = loggedInAuth;
          api.authController.add(loggedInAuth);
          return const QrPollResult(
            status: QrPollStatus.success,
            auth: loggedInAuth,
          );
        };
        addTearDown(api.close);

        AuthStatus? dialogResult;
        await tester.pumpWidget(
          _wrapDialogHost(
            api: api,
            child: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  dialogResult = await QrLoginDialog.show(context);
                },
                child: const Text('OPEN_QR'),
              ),
            ),
          ),
        );

        await tester.tap(find.text('OPEN_QR'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final l10n = AppLocalizations.of(
          tester.element(find.byType(QrLoginDialog)),
        );

        // QR CustomPaint rendered & secret qrcodeKey is never exposed in UI text
        expect(find.byKey(QrLoginDialog.qrPaintKey), findsOneWidget);
        expect(find.byType(CustomPaint), findsWidgets);
        expect(find.textContaining(secretKey), findsNothing);
        expect(find.text(l10n.authStatusWaiting), findsOneWidget);

        // Poll 1 -> still Waiting
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        expect(api.polledQrKeys, [secretKey]);
        expect(find.text(l10n.authStatusWaiting), findsOneWidget);

        // Poll 2 -> Scanned
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        expect(api.polledQrKeys, [secretKey, secretKey]);
        expect(find.text(l10n.authStatusScanned), findsOneWidget);

        // Poll 3 -> Confirmed (stops polling & auto-closes)
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        expect(api.polledQrKeys.length, 3);
        expect(find.text(l10n.authStatusSuccess), findsOneWidget);

        // Advance past auto-close delay
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
        expect(find.byType(QrLoginDialog), findsNothing);
        expect(dialogResult, loggedInAuth);

        // Timer must be cancelled: waiting another 6s causes zero extra polls
        await tester.pump(const Duration(seconds: 6));
        expect(api.polledQrKeys.length, 3);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'transitions Waiting -> Expired -> Refresh and resumes polling with fresh key',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final api = _FakeBridgeApi();
        var sessionNum = 0;
        api.onStartQrLogin = () async {
          sessionNum++;
          return QrLoginInfo(
            url: 'https://passport.bilibili.com/scan?s=$sessionNum',
            qrcodeKey: 'qr-key-$sessionNum',
          );
        };
        api.onPollQrLogin = (key) async {
          if (key == 'qr-key-1') {
            return const QrPollResult(
              status: QrPollStatus.expired,
              auth: AuthStatus(loggedIn: false),
            );
          }
          return const QrPollResult(
            status: QrPollStatus.waiting,
            auth: AuthStatus(loggedIn: false),
          );
        };
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapDialogHost(
            api: api,
            child: Builder(
              builder: (context) => TextButton(
                onPressed: () => QrLoginDialog.show(context),
                child: const Text('OPEN_QR'),
              ),
            ),
          ),
        );

        await tester.tap(find.text('OPEN_QR'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final l10n = AppLocalizations.of(
          tester.element(find.byType(QrLoginDialog)),
        );

        // First poll expires QR and stops timer
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        expect(find.text(l10n.authStatusExpired), findsOneWidget);
        expect(find.byKey(QrLoginDialog.refreshButtonKey), findsOneWidget);

        // No extra polls while expired
        await tester.pump(const Duration(seconds: 6));
        expect(api.polledQrKeys, ['qr-key-1']);

        // Tap Refresh -> fetches new QR & resumes polling
        await tester.tap(find.byKey(QrLoginDialog.refreshButtonKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(api.startQrCalls, 2);
        expect(find.text(l10n.authStatusWaiting), findsOneWidget);

        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        expect(api.polledQrKeys, ['qr-key-1', 'qr-key-2']);

        // Dismiss cleanly
        await tester.tap(find.byKey(QrLoginDialog.closeButtonKey));
        await tester.pumpAndSettle();
        expect(find.byType(QrLoginDialog), findsNothing);

        await tester.pump(const Duration(seconds: 6));
        expect(api.polledQrKeys.length, 2);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'handles start/poll errors with qrcodeKey redaction, Retry recovery, unknown status, and mid-poll dismissal',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        const leakedKey = 'SECRET-KEY-IN-ERROR-123';
        final api = _FakeBridgeApi();
        var startAttempt = 0;
        final pendingPoll = Completer<QrPollResult>();
        api.onStartQrLogin = () async {
          startAttempt++;
          if (startAttempt == 1) {
            throw const BridgeError(code: 'NET', message: 'offline');
          }
          return QrLoginInfo(
            url: 'https://passport.bilibili.com/scan?a=$startAttempt',
            qrcodeKey: leakedKey,
          );
        };
        api.onPollQrLogin = (key) async {
          if (startAttempt == 2) {
            throw const BridgeError(
              code: 'NET',
              message: 'failed for $leakedKey',
            );
          }
          if (startAttempt == 3) {
            return const QrPollResult(
              status: QrPollStatus.unknown,
              auth: AuthStatus(loggedIn: false),
            );
          }
          return pendingPoll.future;
        };
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapDialogHost(
            api: api,
            child: Builder(
              builder: (context) => TextButton(
                onPressed: () => QrLoginDialog.show(context),
                child: const Text('OPEN_QR'),
              ),
            ),
          ),
        );

        await tester.tap(find.text('OPEN_QR'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final l10n = AppLocalizations.of(
          tester.element(find.byType(QrLoginDialog)),
        );

        // Start error + Retry
        expect(find.text(l10n.errorWithDetail('offline')), findsOneWidget);
        await tester.tap(find.byKey(QrLoginDialog.retryButtonKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text(l10n.authStatusWaiting), findsOneWidget);

        // Poll error redacts qrcodeKey + stops polling
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        expect(find.textContaining(leakedKey), findsNothing);
        expect(find.byKey(QrLoginDialog.retryButtonKey), findsOneWidget);

        // Retry -> unknown status stops polling & shows Refresh
        await tester.tap(find.byKey(QrLoginDialog.retryButtonKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        expect(find.text(l10n.authStatusUnknown), findsOneWidget);
        expect(find.byKey(QrLoginDialog.refreshButtonKey), findsOneWidget);

        // Refresh -> start pending poll -> dismiss mid-poll cleanly
        await tester.tap(find.byKey(QrLoginDialog.refreshButtonKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(seconds: 2));
        final pollsBeforeClose = api.polledQrKeys.length;

        await tester.tap(find.byKey(QrLoginDialog.closeButtonKey));
        await tester.pumpAndSettle();
        expect(find.byType(QrLoginDialog), findsNothing);

        // Completing the stale in-flight poll after dispose must not throw or reschedule
        pendingPoll.complete(
          const QrPollResult(
            status: QrPollStatus.waiting,
            auth: AuthStatus(loggedIn: false),
          ),
        );
        await tester.pump(const Duration(seconds: 6));
        expect(api.polledQrKeys.length, pollsBeforeClose);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'ignores stale start/poll resolutions during close animation and double-tap close does not pop underlying route',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final api = _FakeBridgeApi();
        final pendingStart = Completer<QrLoginInfo>();
        final pendingPoll = Completer<QrPollResult>();
        var startCount = 0;
        api.onStartQrLogin = () {
          startCount++;
          if (startCount == 1) {
            return pendingStart.future;
          }
          return Future.value(
            const QrLoginInfo(
              url: 'https://passport.bilibili.com/scan?s=2',
              qrcodeKey: 'qr-key-closing-poll',
            ),
          );
        };
        api.onPollQrLogin = (_) => pendingPoll.future;
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapDialogHost(
            api: api,
            child: Builder(
              builder: (context) => TextButton(
                key: const ValueKey<String>('host_open_qr'),
                onPressed: () => QrLoginDialog.show(context),
                child: const Text('OPEN_QR'),
              ),
            ),
          ),
        );

        // Case A: Close during in-flight startQrLogin, then resolve while pop animates.
        await tester.tap(find.byKey(const ValueKey<String>('host_open_qr')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        await tester.tap(find.byKey(QrLoginDialog.closeButtonKey));
        // Rapid second tap during closing animation must be ignored.
        await tester.tap(
          find.byKey(QrLoginDialog.closeButtonKey),
          warnIfMissed: false,
        );
        await tester.pump(const Duration(milliseconds: 50));

        pendingStart.complete(
          const QrLoginInfo(
            url: 'https://passport.bilibili.com/scan?s=1',
            qrcodeKey: 'qr-key-closing-start',
          ),
        );
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 6));

        expect(find.byKey(const ValueKey<String>('host_open_qr')), findsOneWidget);
        expect(find.byType(QrLoginDialog), findsNothing);
        expect(api.polledQrKeys, isEmpty);

        // Case B: Close during in-flight pollQrLogin, then resolve with success while pop animates.
        await tester.tap(find.byKey(const ValueKey<String>('host_open_qr')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        expect(api.polledQrKeys, ['qr-key-closing-poll']);

        await tester.tap(find.byKey(QrLoginDialog.closeButtonKey));
        await tester.tap(
          find.byKey(QrLoginDialog.closeButtonKey),
          warnIfMissed: false,
        );
        await tester.pump(const Duration(milliseconds: 50));

        pendingPoll.complete(
          const QrPollResult(
            status: QrPollStatus.success,
            auth: AuthStatus(loggedIn: true, uid: '9', username: 'LateUser'),
          ),
        );
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 6));

        expect(find.byKey(const ValueKey<String>('host_open_qr')), findsOneWidget);
        expect(find.byType(QrLoginDialog), findsNothing);
        expect(api.polledQrKeys, ['qr-key-closing-poll']);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );
  });

  group('SettingsPage', () {
    testWidgets(
      'persists theme, locale, motion mode, and audio quality (no Dolby) via AppPreferences',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final api = _FakeBridgeApi();
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapApp(
            api: api,
            child: const BiliBeatsApp(initialSection: AppSection.settings),
          ),
        );
        await tester.pumpAndSettle();

        final l10nEn = AppLocalizations.of(
          tester.element(find.byType(SettingsPage)),
        );

        // No Dolby option anywhere
        expect(find.textContaining('Dolby'), findsNothing);
        expect(find.textContaining('杜比'), findsNothing);
        expect(
          find.byKey(SettingsPage.qualityOptionKey(AudioQuality.standard)),
          findsOneWidget,
        );
        expect(
          find.byKey(SettingsPage.qualityOptionKey(AudioQuality.high)),
          findsOneWidget,
        );
        expect(
          find.byKey(SettingsPage.qualityOptionKey(AudioQuality.hiRes)),
          findsOneWidget,
        );

        // About section renders version
        expect(find.text(SettingsPage.appVersion), findsOneWidget);
        expect(find.text(l10nEn.settingsAboutDescription), findsOneWidget);

        // Theme: dark -> system -> light
        await tester.tap(find.byKey(SettingsPage.themeOptionKey('dark')));
        await tester.pumpAndSettle();
        expect(api.prefs.themeMode, 'dark');
        expect(
          tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
          ThemeMode.dark,
        );

        await tester.tap(find.byKey(SettingsPage.themeOptionKey('system')));
        await tester.pumpAndSettle();
        expect(api.prefs.themeMode, 'system');
        expect(
          tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
          ThemeMode.system,
        );

        // Motion: standard -> reduced -> immersive
        await tester.tap(find.byKey(SettingsPage.motionOptionKey('standard')));
        await tester.pumpAndSettle();
        expect(api.prefs.motionMode, 'standard');

        await tester.tap(find.byKey(SettingsPage.motionOptionKey('reduced')));
        await tester.pumpAndSettle();
        expect(api.prefs.motionMode, 'reduced');

        // Quality: hiRes -> standard
        await tester.tap(
          find.byKey(SettingsPage.qualityOptionKey(AudioQuality.hiRes)),
        );
        await tester.pumpAndSettle();
        expect(api.prefs.audioQuality, AudioQuality.hiRes);

        await tester.tap(
          find.byKey(SettingsPage.qualityOptionKey(AudioQuality.standard)),
        );
        await tester.pumpAndSettle();
        expect(api.prefs.audioQuality, AudioQuality.standard);

        // Locale: zh -> system
        await tester.tap(find.byKey(SettingsPage.localeOptionKey('zh')));
        await tester.pumpAndSettle();
        expect(api.prefs.locale, 'zh');
        expect(
          tester.widget<MaterialApp>(find.byType(MaterialApp)).locale,
          const Locale('zh'),
        );
        expect(find.textContaining('杜比'), findsNothing);

        await tester.tap(find.byKey(SettingsPage.localeOptionKey('system')));
        await tester.pumpAndSettle();
        expect(api.prefs.locale, 'system');
        expect(
          tester.widget<MaterialApp>(find.byType(MaterialApp)).locale,
          isNull,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'supports login dialog when logged out, displays account/degraded status + logout when logged in, and surfaces update errors',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final api = _FakeBridgeApi();
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapApp(
            api: api,
            child: const BiliBeatsApp(initialSection: AppSection.settings),
          ),
        );
        await tester.pumpAndSettle();

        final l10n = AppLocalizations.of(
          tester.element(find.byType(SettingsPage)),
        );

        // Logged out -> open QR login dialog
        await tester.tap(find.byKey(SettingsPage.loginButtonKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byType(QrLoginDialog), findsOneWidget);
        await tester.tap(find.byKey(QrLoginDialog.closeButtonKey));
        await tester.pumpAndSettle();

        // Emit logged-in degraded session
        api.authController.add(
          const AuthStatus(
            loggedIn: true,
            uid: '88888',
            username: 'Audiophile',
            degradedReason: 'keyring unavailable',
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text(l10n.authLoggedInAs('Audiophile')), findsOneWidget);
        expect(find.text(l10n.authUidLabel('88888')), findsOneWidget);
        expect(find.text(l10n.authDegradedNotice), findsOneWidget);

        // Logout calls bridge logout
        await tester.tap(find.byKey(SettingsPage.logoutButtonKey));
        await tester.pumpAndSettle();
        expect(api.logoutCalls, 1);
        expect(find.byKey(SettingsPage.loginButtonKey), findsOneWidget);

        // Preference persistence error surfaces toast
        api.onUpdatePreferences = (_) async {
          throw const BridgeError(code: 'CFG', message: 'read-only fs');
        };
        await tester.tap(find.byKey(SettingsPage.themeOptionKey('dark')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text(l10n.errorWithDetail('read-only fs')), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'blocks preference writes while prefs are loading or errored and recovers on Retry',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final api = _FakeBridgeApi();
        final prefsCompleter = Completer<AppPreferences>();
        var firstCall = true;
        var failPrefs = true;
        api.onPreferences = () async {
          if (firstCall) {
            firstCall = false;
            return prefsCompleter.future;
          }
          if (failPrefs) {
            throw const BridgeError(code: 'CFG', message: 'config unreadable');
          }
          return api.prefs;
        };
        api.prefs = const AppPreferences(
          themeMode: 'light',
          locale: 'en',
          motionMode: 'standard',
          audioQuality: AudioQuality.standard,
          volume: 0.33,
          playMode: PlayMode.shuffle,
        );
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapApp(
            api: api,
            child: const BiliBeatsApp(initialSection: AppSection.settings),
          ),
        );
        await tester.pump();

        // While initial prefs load is in flight, tapping pills must NOT write defaults.
        await tester.tap(find.byKey(SettingsPage.themeOptionKey('dark')));
        await tester.tap(find.byKey(SettingsPage.motionOptionKey('reduced')));
        await tester.tap(
          find.byKey(SettingsPage.qualityOptionKey(AudioQuality.hiRes)),
        );
        await tester.pump();
        expect(api.updatedPrefs, isEmpty);

        // Fail initial load -> retry appears and pills remain blocked.
        prefsCompleter.completeError(
          const BridgeError(code: 'CFG', message: 'config unreadable'),
        );
        await tester.pumpAndSettle();
        final l10n = AppLocalizations.of(
          tester.element(find.byType(SettingsPage)),
        );
        expect(
          find.text(l10n.errorWithDetail('config unreadable')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(SettingsPage.themeOptionKey('dark')));
        await tester.pump();
        expect(api.updatedPrefs, isEmpty);

        // Retry succeeds -> updates now work and preserve volume & playMode.
        failPrefs = false;
        await tester.tap(find.text(l10n.retry));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(SettingsPage.themeOptionKey('dark')));
        await tester.pumpAndSettle();
        expect(api.updatedPrefs.length, 1);
        expect(api.updatedPrefs.single.themeMode, 'dark');
        expect(api.updatedPrefs.single.volume, closeTo(0.33, 0.001));
        expect(api.updatedPrefs.single.playMode, PlayMode.shuffle);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'serializes rapid multi-field settings updates without reverting earlier fields or volume/playMode',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final api = _FakeBridgeApi()
          ..prefs = const AppPreferences(
            themeMode: 'light',
            locale: 'en',
            motionMode: 'immersive',
            audioQuality: AudioQuality.standard,
            volume: 0.42,
            playMode: PlayMode.loopOne,
          );
        final firstWrite = Completer<AppPreferences>();
        var writeCount = 0;
        api.onUpdatePreferences = (prefs) async {
          writeCount++;
          if (writeCount == 1) {
            return firstWrite.future;
          }
          return prefs;
        };
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapApp(
            api: api,
            child: const BiliBeatsApp(initialSection: AppSection.settings),
          ),
        );
        await tester.pumpAndSettle();

        // Fire three rapid updates on distinct fields before the first IPC completes.
        await tester.tap(find.byKey(SettingsPage.themeOptionKey('dark')));
        await tester.tap(find.byKey(SettingsPage.motionOptionKey('reduced')));
        await tester.tap(
          find.byKey(SettingsPage.qualityOptionKey(AudioQuality.hiRes)),
        );
        await tester.pump();

        expect(writeCount, 1);

        firstWrite.complete(
          const AppPreferences(
            themeMode: 'dark',
            locale: 'en',
            motionMode: 'immersive',
            audioQuality: AudioQuality.standard,
            volume: 0.42,
            playMode: PlayMode.loopOne,
          ),
        );
        await tester.pumpAndSettle();

        expect(api.updatedPrefs.length, 3);
        expect(api.prefs.themeMode, 'dark');
        expect(api.prefs.motionMode, 'reduced');
        expect(api.prefs.audioQuality, AudioQuality.hiRes);
        expect(api.prefs.volume, closeTo(0.42, 0.001));
        expect(api.prefs.playMode, PlayMode.loopOne);

        // If the first rapid update fails, the second must not carry the failed value.
        final failingWrite = Completer<AppPreferences>();
        var round2Count = 0;
        api.onUpdatePreferences = (prefs) async {
          round2Count++;
          if (round2Count == 1) {
            return failingWrite.future;
          }
          return prefs;
        };
        await tester.tap(find.byKey(SettingsPage.themeOptionKey('light')));
        await tester.tap(find.byKey(SettingsPage.motionOptionKey('standard')));
        await tester.pump();

        failingWrite.completeError(
          const BridgeError(code: 'CFG', message: 'disk full'),
        );
        await tester.pumpAndSettle();

        expect(api.prefs.themeMode, 'dark');
        expect(api.prefs.motionMode, 'standard');
        expect(api.prefs.audioQuality, AudioQuality.hiRes);
        expect(api.prefs.volume, closeTo(0.42, 0.001));
        expect(api.prefs.playMode, PlayMode.loopOne);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'renders plain profileLoggedIn label when logged-in username is null or blank in SettingsPage and AccountDialog',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final api = _FakeBridgeApi();
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapApp(
            api: api,
            child: const BiliBeatsApp(initialSection: AppSection.settings),
          ),
        );
        await tester.pumpAndSettle();

        final l10n = AppLocalizations.of(
          tester.element(find.byType(SettingsPage)),
        );

        for (final username in <String?>[null, '   ']) {
          api.authController.add(
            AuthStatus(loggedIn: true, uid: '555', username: username),
          );
          await tester.pumpAndSettle();

          expect(
            find.text(l10n.authLoggedInAs(l10n.profileLoggedIn)),
            findsNothing,
          );
          expect(
            find.descendant(
              of: find.byType(SettingsPage),
              matching: find.text(l10n.profileLoggedIn),
            ),
            findsOneWidget,
          );

          await tester.tap(find.byKey(BiliBeatsShell.authChipKey));
          await tester.pumpAndSettle();

          expect(
            find.text(l10n.authLoggedInAs(l10n.profileLoggedIn)),
            findsNothing,
          );
          expect(
            find.descendant(
              of: find.byType(Dialog),
              matching: find.text(l10n.profileLoggedIn),
            ),
            findsOneWidget,
          );

          await tester.tap(find.byKey(BiliBeatsShell.accountCloseKey));
          await tester.pumpAndSettle();
        }

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );
  });

  group('Shell wiring & responsive layouts', () {
    testWidgets(
      'mounts LibraryPage and SettingsPage by default and wires sidebar auth chip to QR dialog and logout',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final api = _FakeBridgeApi();
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapApp(api: api, child: const BiliBeatsApp()),
        );
        await tester.pumpAndSettle();

        // Default Library & Settings tabs
        await tester.tap(find.byKey(BiliBeatsShell.navItemKey(AppSection.library)));
        await tester.pumpAndSettle();
        expect(find.byType(LibraryPage), findsOneWidget);

        await tester.tap(
          find.byKey(BiliBeatsShell.navItemKey(AppSection.settings)),
        );
        await tester.pumpAndSettle();
        expect(find.byType(SettingsPage), findsOneWidget);

        // Sidebar auth chip opens QrLoginDialog when logged out
        await tester.tap(find.byKey(BiliBeatsShell.authChipKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byType(QrLoginDialog), findsOneWidget);
        await tester.tap(find.byKey(QrLoginDialog.closeButtonKey));
        await tester.pumpAndSettle();

        // Sidebar auth chip opens account dialog with Sign Out when logged in
        api.authController.add(
          const AuthStatus(
            loggedIn: true,
            uid: '12345',
            username: 'ShellUser',
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(BiliBeatsShell.authChipKey));
        await tester.pumpAndSettle();
        expect(find.byKey(BiliBeatsShell.accountLogoutKey), findsOneWidget);

        await tester.tap(find.byKey(BiliBeatsShell.accountLogoutKey));
        await tester.pumpAndSettle();
        expect(api.logoutCalls, 1);
        expect(find.byKey(BiliBeatsShell.accountLogoutKey), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    for (final size in const [Size(960, 640), Size(1280, 800)]) {
      for (final locale in const ['zh', 'en']) {
        testWidgets(
          'LibraryPage, SettingsPage, and QrLoginDialog render overflow-free at ${size.width.toInt()}x${size.height.toInt()} in $locale',
          (tester) async {
            await _setSurfaceSize(tester, size);
            final api = _FakeBridgeApi()
              ..prefs = AppPreferences(
                themeMode: locale == 'zh' ? 'light' : 'dark',
                locale: locale,
                motionMode: 'standard',
                audioQuality: AudioQuality.hiRes,
                volume: 0.7,
                playMode: PlayMode.sequential,
              )
              ..liked.add(
                _track(
                  'BV1ovf1',
                  '1',
                  title:
                      'A Very Long Library Track Title To Verify Clean Ellipsis Without Overflow',
                  artist: 'Very Long Ensemble Name Across Many Characters',
                ),
              );
            addTearDown(api.close);

            await tester.pumpWidget(
              _wrapApp(
                api: api,
                child: const BiliBeatsApp(initialSection: AppSection.library),
              ),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);

            await tester.tap(
              find.byKey(BiliBeatsShell.navItemKey(AppSection.settings)),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);

            await tester.tap(find.byKey(BiliBeatsShell.authChipKey));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 50));
            expect(find.byType(QrLoginDialog), findsOneWidget);
            expect(tester.takeException(), isNull);

            await tester.tap(find.byKey(QrLoginDialog.closeButtonKey));
            await tester.pumpAndSettle();

            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pumpAndSettle();
          },
        );
      }
    }
  });
}
