import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    as frb;

import 'package:bilibeats/app/app.dart';
import 'package:bilibeats/app/shell_page.dart';
import 'package:bilibeats/core/bridge/api.dart';
import 'package:bilibeats/core/bridge/bridge_session.dart';
import 'package:bilibeats/core/bridge/frb_generated.dart';
import 'package:bilibeats/core/design_system/tokens.dart';
import 'package:bilibeats/core/l10n/generated/app_localizations.dart';
import 'package:bilibeats/core/theme/app_theme.dart';
import 'package:bilibeats/features/auth/qr_login_dialog.dart';
import 'package:bilibeats/features/profile/profile_page.dart';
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
  String coverUrl = '',
}) {
  return Track(
    id: TrackId(bvid: bvid, cid: cid),
    title: title,
    artist: Artist(id: '100', name: artist),
    durationSecs: BigInt.from(durationSecs),
    coverUrl: coverUrl,
    pageCount: 1,
  );
}

U64Array7 _weeklyCounts(List<int> values) {
  assert(values.length == 7);
  final data = frb.Uint64List(7);
  for (var i = 0; i < 7; i++) {
    data[i] = BigInt.from(values[i]);
  }
  return U64Array7(data);
}

U8Array4 _timePct(List<int> values) {
  assert(values.length == 4);
  return U8Array4(frb.Uint8List.fromList(values));
}

ListeningStats _sampleStats({
  int totalMs = 5_400_000, // 1h 30m
  int totalPlays = 42,
  int uniqueTracks = 18,
  List<ListeningRankEntry>? weeklyTop,
  List<ListeningRankEntry>? allTimeTop,
  List<AnnualTag>? annualTags,
  List<int>? weeklyCounts,
  List<int>? timePct,
}) {
  final w1 = _track('BV1wk1', '1', title: 'Weekly Track One', artist: 'Artist W1');
  final w2 = _track('BV1wk2', '2', title: 'Weekly Track Two', artist: 'Artist W2');
  final a1 = _track('BV1all1', '10', title: 'All-Time Track One', artist: 'Artist A1');
  final a2 = _track('BV1all2', '20', title: 'All-Time Track Two', artist: 'Artist A2');
  return ListeningStats(
    totalListenedMs: BigInt.from(totalMs),
    totalPlays: BigInt.from(totalPlays),
    uniqueTracks: BigInt.from(uniqueTracks),
    weeklyTop:
        weeklyTop ??
        [
          ListeningRankEntry(
            track: w1,
            playCount: BigInt.from(12),
            totalListenedMs: BigInt.from(2_400_000),
          ),
          ListeningRankEntry(
            track: w2,
            playCount: BigInt.from(7),
            totalListenedMs: BigInt.from(1_400_000),
          ),
        ],
    allTimeTop:
        allTimeTop ??
        [
          ListeningRankEntry(
            track: a1,
            playCount: BigInt.from(25),
            totalListenedMs: BigInt.from(5_000_000),
          ),
          ListeningRankEntry(
            track: a2,
            playCount: BigInt.from(15),
            totalListenedMs: BigInt.from(3_000_000),
          ),
        ],
    annualTags:
        annualTags ??
        const [
          AnnualTag(label: '夜幕沉浸派', category: 'time'),
          AnnualTag(label: '宝藏音乐探索家', category: 'habit'),
          AnnualTag(label: '旋律常客', category: 'milestone'),
        ],
    weeklyDailyCounts: _weeklyCounts(weeklyCounts ?? [3, 5, 2, 8, 6, 11, 7]),
    timeDistributionPct: _timePct(timePct ?? [10, 25, 30, 35]),
  );
}

ListeningStats _emptyStats() => ListeningStats(
  totalListenedMs: BigInt.zero,
  totalPlays: BigInt.zero,
  uniqueTracks: BigInt.zero,
  weeklyTop: const [],
  allTimeTop: const [],
  annualTags: const [],
  weeklyDailyCounts: _weeklyCounts([0, 0, 0, 0, 0, 0, 0]),
  timeDistributionPct: _timePct([0, 0, 0, 0]),
);

double _contrastRatio(Color fg, Color bg) {
  double linearize(double c) =>
      c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
  double lum(Color c) =>
      0.2126 * linearize(c.r) +
      0.7152 * linearize(c.g) +
      0.0722 * linearize(c.b);
  final l1 = math.max(lum(fg), lum(bg));
  final l2 = math.min(lum(fg), lum(bg));
  return (l1 + 0.05) / (l2 + 0.05);
}

class _FakeBridgeApi implements RustLibApi {
  final statesController = StreamController<EngineStates>.broadcast();
  final clockController = StreamController<PlaybackClockAnchor>.broadcast();
  final queueController = StreamController<QueueSnapshot>.broadcast();
  final lyricsController = StreamController<LyricsDocument?>.broadcast();
  final authController = StreamController<AuthStatus>.broadcast();
  final toastsController = StreamController<ToastEvent>.broadcast();

  final List<Track> liked = [];
  final List<Playlist> playlists = [
    Playlist(
      id: 1,
      name: 'Liked',
      isBuiltinLiked: true,
      trackCount: BigInt.zero,
    ),
    Playlist(
      id: 2,
      name: 'Favorites Mix',
      isBuiltinLiked: false,
      trackCount: BigInt.from(3),
    ),
  ];
  final List<(List<Track>, int)> playedQueues = [];
  final List<Track> enqueuedTracks = [];
  final List<(int, Track)> addedToPlaylists = [];
  final List<String> polledQrKeys = [];
  final List<String> smsCallLog = [];
  int startQrCalls = 0;
  int getStatsCalls = 0;

  ListeningStats stats = _emptyStats();
  Future<ListeningStats> Function()? onGetListeningStats;
  Future<QrLoginInfo> Function()? onStartQrLogin;
  Future<QrPollResult> Function(String qrcodeKey)? onPollQrLogin;
  Future<GeetestChallenge> Function()? onStartSmsCaptcha;
  Future<GeetestResult> Function(GeetestChallenge challenge)? onRunSmsGeetest;
  Future<SmsSendResult> Function(
    String countryCid,
    String phone,
    GeetestChallenge challenge,
    GeetestResult result,
  )?
  onSendSmsCode;
  Future<AuthStatus> Function(
    String countryCid,
    String phone,
    String code,
    String captchaKey,
  )?
  onSubmitSmsLogin;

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
  }) async => const [];

  @override
  Future<BvidLookupResult> crateApiLookupBvid({required String bvid}) async =>
      throw UnimplementedError();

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
      const [];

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
  Future<GeetestChallenge> crateApiStartSmsCaptcha() async {
    smsCallLog.add('startSmsCaptcha');
    final handler = onStartSmsCaptcha;
    if (handler != null) {
      return handler();
    }
    return const GeetestChallenge(
      token: 'secret-token-1',
      gt: 'secret-gt-1',
      challenge: 'secret-challenge-1',
    );
  }

  @override
  Future<GeetestResult> crateApiRunSmsGeetest({
    required GeetestChallenge challenge,
  }) async {
    smsCallLog.add('runSmsGeetest');
    final handler = onRunSmsGeetest;
    if (handler != null) {
      return handler(challenge);
    }
    return GeetestResult(
      challenge: challenge.challenge,
      validate: 'secret-validate-1',
      seccode: 'secret-seccode-1',
    );
  }

  @override
  Future<SmsSendResult> crateApiSendSmsCode({
    required String countryCid,
    required String phone,
    required GeetestChallenge challenge,
    required GeetestResult result,
  }) async {
    smsCallLog.add('sendSmsCode:$countryCid:$phone');
    final handler = onSendSmsCode;
    if (handler != null) {
      return handler(countryCid, phone, challenge, result);
    }
    return const SmsSendResult(captchaKey: 'secret-captcha-key-1');
  }

  @override
  Future<AuthStatus> crateApiSubmitSmsLogin({
    required String countryCid,
    required String phone,
    required String code,
    required String captchaKey,
  }) async {
    smsCallLog.add('submitSmsLogin:$countryCid:$phone:$code:$captchaKey');
    final handler = onSubmitSmsLogin;
    if (handler != null) {
      return handler(countryCid, phone, code, captchaKey);
    }
    const auth = AuthStatus(
      loggedIn: true,
      uid: '88888',
      username: 'SmsUser',
    );
    currentAuth = auth;
    authController.add(auth);
    return auth;
  }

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
  Future<List<Playlist>> crateApiListPlaylists() async =>
      List<Playlist>.of(playlists);

  @override
  Future<Playlist> crateApiCreatePlaylist({required String name}) async {
    final created = Playlist(
      id: playlists.length + 1,
      name: name,
      isBuiltinLiked: false,
      trackCount: BigInt.zero,
    );
    playlists.add(created);
    return created;
  }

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
  }) async {
    addedToPlaylists.add((playlistId, track));
    return true;
  }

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
  Future<ListeningStats> crateApiGetListeningStats() async {
    getStatsCalls++;
    final handler = onGetListeningStats;
    if (handler != null) {
      return handler();
    }
    return stats;
  }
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
  group('ProfilePage', () {
    testWidgets(
      'renders summary stats, 7-day chart, time-of-day distribution, annual tags, and playable Weekly Top 10 / All-Time Top 100',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final stats = _sampleStats();
        final api = _FakeBridgeApi()..stats = stats;
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapApp(
            api: api,
            child: const BiliBeatsApp(initialSection: AppSection.profile),
          ),
        );
        await tester.pumpAndSettle();

        final l10n = AppLocalizations.of(
          tester.element(find.byType(ProfilePage)),
        );

        // Nav item exists and is wired
        expect(
          find.byKey(BiliBeatsShell.navItemKey(AppSection.profile)),
          findsOneWidget,
        );

        // 3 summary stat cards
        expect(
          find.descendant(
            of: find.byKey(ProfilePage.summaryTotalTimeKey),
            matching: find.text(l10n.profileDurationHoursMinutes(1, 30)),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(ProfilePage.summaryTotalPlaysKey),
            matching: find.text('42'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(ProfilePage.summaryUniqueTracksKey),
            matching: find.text('18'),
          ),
          findsOneWidget,
        );

        // 7-day activity chart
        expect(find.byKey(ProfilePage.weeklyChartPaintKey), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(ProfilePage.weeklyChartKey),
            matching: find.text(l10n.profileWeekdayMon),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(ProfilePage.weeklyChartKey),
            matching: find.text(l10n.profileWeekdaySun),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(ProfilePage.weeklyChartKey),
            matching: find.text('11'),
          ),
          findsOneWidget,
        );

        // Time-of-day distribution bar & percentages
        expect(find.byKey(ProfilePage.timeDistributionPaintKey), findsOneWidget);
        expect(find.textContaining('10%'), findsOneWidget);
        expect(find.textContaining('25%'), findsOneWidget);
        expect(find.textContaining('30%'), findsOneWidget);
        expect(find.textContaining('35%'), findsOneWidget);
        expect(find.text(l10n.profileTimeMorning), findsOneWidget);
        expect(find.text(l10n.profileTimeDay), findsOneWidget);
        expect(find.text(l10n.profileTimeEvening), findsOneWidget);
        expect(find.text(l10n.profileTimeNight), findsOneWidget);

        // Annual tags localized in en locale with accessible contrast
        expect(find.byKey(ProfilePage.annualTagsSectionKey), findsOneWidget);
        expect(find.text(l10n.profileTagEveningImmerse), findsOneWidget);
        expect(find.text(l10n.profileTagExplorer), findsOneWidget);
        expect(find.text(l10n.profileTagRegularListener), findsOneWidget);
        expect(find.text('夜幕沉浸派'), findsNothing);
        expect(find.text('宝藏音乐探索家'), findsNothing);
        expect(find.text('旋律常客'), findsNothing);
        final tagText = tester.widget<Text>(
          find.text(l10n.profileTagEveningImmerse),
        );
        expect(
          _contrastRatio(
            tagText.style?.color ?? BiliBeatsTokens.light.textPrimary,
            BiliBeatsTokens.light.bgSurface,
          ),
          greaterThanOrEqualTo(4.5),
        );

        // Weekly Top 10 default tab
        final weeklyTracks = stats.weeklyTop.map((e) => e.track).toList();
        expect(find.text('Weekly Track One'), findsOneWidget);
        expect(find.text('Weekly Track Two'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(ProfilePage.playCountBadgeKey(0)),
            matching: find.text(l10n.profilePlayCount(12)),
          ),
          findsOneWidget,
        );

        // Playing indicator guarded by idle / failed vs playing
        api.queueController.add(
          QueueSnapshot(
            items: weeklyTracks,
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
            of: find.byKey(ProfilePage.rankRowKey(0)),
            matching: find.byKey(TrackRow.playingIndicatorKey),
          ),
          findsOneWidget,
        );

        // Play All on Weekly Top 10
        await tester.ensureVisible(find.byKey(ProfilePage.playAllButtonKey));
        await tester.tap(find.byKey(ProfilePage.playAllButtonKey));
        await tester.pump();
        expect(api.playedQueues.last.$1, weeklyTracks);
        expect(api.playedQueues.last.$2, 0);

        // Tap second row directly
        await tester.ensureVisible(find.byKey(ProfilePage.rankRowKey(1)));
        await tester.tap(find.byKey(ProfilePage.rankRowKey(1)));
        await tester.pump();
        expect(api.playedQueues.last.$1, weeklyTracks);
        expect(api.playedQueues.last.$2, 1);

        // Enqueue first row
        await tester.tap(
          find.descendant(
            of: find.byKey(ProfilePage.rankRowKey(0)),
            matching: find.byKey(TrackRow.enqueueButtonKey),
          ),
        );
        await tester.pump();
        expect(api.enqueuedTracks, [weeklyTracks.first]);

        // Like first row
        await tester.tap(
          find.descendant(
            of: find.byKey(ProfilePage.rankRowKey(0)),
            matching: find.byKey(TrackRow.likeButtonKey),
          ),
        );
        await tester.pumpAndSettle();
        expect(api.liked, [weeklyTracks.first]);

        // Add to playlist opens AddToPlaylistDialog
        await tester.tap(
          find.descendant(
            of: find.byKey(ProfilePage.rankRowKey(0)),
            matching: find.byKey(TrackRow.addToPlaylistButtonKey),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(AddToPlaylistDialog), findsOneWidget);
        await tester.tap(find.byKey(AddToPlaylistDialog.playlistOptionKey(2)));
        await tester.pumpAndSettle();
        expect(api.addedToPlaylists, [(2, weeklyTracks.first)]);

        // Switch to All-Time Top 100
        await tester.ensureVisible(find.byKey(ProfilePage.allTimeTopTabKey));
        await tester.tap(find.byKey(ProfilePage.allTimeTopTabKey));
        await tester.pumpAndSettle();
        final allTimeTracks = stats.allTimeTop.map((e) => e.track).toList();
        expect(find.text('All-Time Track One'), findsOneWidget);
        expect(find.text('All-Time Track Two'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(ProfilePage.playCountBadgeKey(0)),
            matching: find.text(l10n.profilePlayCount(25)),
          ),
          findsOneWidget,
        );

        await tester.ensureVisible(find.byKey(ProfilePage.playAllButtonKey));
        await tester.tap(find.byKey(ProfilePage.playAllButtonKey));
        await tester.pump();
        expect(api.playedQueues.last.$1, allTimeTracks);
        expect(api.playedQueues.last.$2, 0);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'shows empty state when no plays exist and handles error + retry + refresh error',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final api = _FakeBridgeApi();
        var shouldFail = true;
        api.onGetListeningStats = () async {
          if (shouldFail) {
            throw const BridgeError(code: 'DB', message: 'stats unavailable');
          }
          return api.stats;
        };
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapApp(
            api: api,
            child: const BiliBeatsApp(initialSection: AppSection.profile),
          ),
        );
        await tester.pumpAndSettle();

        final l10n = AppLocalizations.of(
          tester.element(find.byType(ProfilePage)),
        );

        // Initial load error uses tokens.errorText and shows Retry button
        final errFinder = find.text(l10n.errorWithDetail('stats unavailable'));
        expect(errFinder, findsOneWidget);
        expect(
          tester.widget<Text>(errFinder).style?.color,
          BiliBeatsTokens.light.errorText,
        );
        expect(find.byKey(ProfilePage.retryButtonKey), findsOneWidget);

        // Retry succeeds -> empty state
        shouldFail = false;
        await tester.tap(find.byKey(ProfilePage.retryButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(ProfilePage.emptyStateKey), findsOneWidget);
        expect(find.text(l10n.profileEmptyTitle), findsOneWidget);
        expect(find.text(l10n.profileEmptyHint), findsOneWidget);

        // Populate stats & refresh
        api.stats = _sampleStats(totalMs: 45_000, totalPlays: 1, uniqueTracks: 1);
        await tester.tap(find.byKey(ProfilePage.refreshButtonKey));
        await tester.pumpAndSettle();
        expect(find.text(l10n.profileDurationLessThanMinute), findsOneWidget);

        // Refresh error surfaces toast while preserving existing dashboard
        shouldFail = true;
        await tester.tap(find.byKey(ProfilePage.refreshButtonKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text(l10n.profileDurationLessThanMinute), findsOneWidget);
        expect(
          find.text(l10n.errorWithDetail('stats unavailable')),
          findsOneWidget,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets('supports profileBuilder override on BiliBeatsShell', (
      tester,
    ) async {
      await _setSurfaceSize(tester, const Size(1280, 800));
      final api = _FakeBridgeApi();
      addTearDown(api.close);

      await tester.pumpWidget(
        _wrapApp(
          api: api,
          child: BiliBeatsApp(
            initialSection: AppSection.profile,
            profileBuilder: (_) => const Center(child: Text('CUSTOM_PROFILE')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('CUSTOM_PROFILE'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });

    for (final locale in const ['en', 'zh']) {
      testWidgets(
        'localizes all 11 fixed annual tags, artist top-fan pattern, and falls back for unknown tags in $locale',
        (tester) async {
          await _setSurfaceSize(tester, const Size(1280, 800));
          final api = _FakeBridgeApi()
            ..prefs = AppPreferences(
              themeMode: locale == 'zh' ? 'light' : 'dark',
              locale: locale,
              motionMode: 'immersive',
              audioQuality: AudioQuality.high,
              volume: 0.7,
              playMode: PlayMode.sequential,
            )
            ..stats = _sampleStats(
              annualTags: const [
                AnnualTag(label: '深夜循环派', category: 'time'),
                AnnualTag(label: '早安元气党', category: 'time'),
                AnnualTag(label: '午后摸鱼听众', category: 'time'),
                AnnualTag(label: '夜幕沉浸派', category: 'time'),
                AnnualTag(label: '单曲循环死忠粉', category: 'habit'),
                AnnualTag(label: '宝藏音乐探索家', category: 'habit'),
                AnnualTag(label: '品味专一听众', category: 'habit'),
                AnnualTag(label: '年度耳机焊死达人', category: 'milestone'),
                AnnualTag(label: '重度音乐依赖', category: 'milestone'),
                AnnualTag(label: '旋律常客', category: 'milestone'),
                AnnualTag(label: '初入乐海', category: 'milestone'),
                AnnualTag(label: 'Miku头号粉丝', category: 'artist'),
                AnnualTag(label: '头号粉丝', category: 'artist'),
                AnnualTag(label: 'Custom Badge', category: 'other'),
              ],
            );
          addTearDown(api.close);

          await tester.pumpWidget(
            _wrapApp(
              api: api,
              child: const BiliBeatsApp(initialSection: AppSection.profile),
            ),
          );
          await tester.pumpAndSettle();

          final l10n = AppLocalizations.of(
            tester.element(find.byType(ProfilePage)),
          );
          for (final expected in [
            l10n.profileTagLateNight,
            l10n.profileTagMorningVibe,
            l10n.profileTagAfternoonChill,
            l10n.profileTagEveningImmerse,
            l10n.profileTagSingleLoop,
            l10n.profileTagExplorer,
            l10n.profileTagFocusedTaste,
            l10n.profileTagHeadphonePro,
            l10n.profileTagHeavyListener,
            l10n.profileTagRegularListener,
            l10n.profileTagNewListener,
            l10n.profileTagTopFan('Miku'),
            '头号粉丝',
            'Custom Badge',
          ]) {
            expect(find.text(expected), findsOneWidget);
          }

          if (locale == 'en') {
            expect(find.text('#1 Miku Fan'), findsOneWidget);
            for (final zhLabel in const [
              '深夜循环派',
              '早安元气党',
              '午后摸鱼听众',
              '夜幕沉浸派',
              '单曲循环死忠粉',
              '宝藏音乐探索家',
              '品味专一听众',
              '年度耳机焊死达人',
              '重度音乐依赖',
              '旋律常客',
              '初入乐海',
              'Miku头号粉丝',
            ]) {
              expect(find.text(zhLabel), findsNothing);
            }
          }

          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
        },
      );
    }
  });

  group('QrLoginDialog SMS tab', () {
    testWidgets(
      'pauses QR polling when switching to SMS tab, runs full SMS flow with 60s cooldown, and returns AuthStatus',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final api = _FakeBridgeApi();
        const smsAuth = AuthStatus(
          loggedIn: true,
          uid: '77777',
          username: 'PhoneTester',
        );
        api.onSubmitSmsLogin = (cid, phone, code, captchaKey) async {
          expect(cid, '86');
          expect(phone, '13800138000');
          expect(code, '123456');
          expect(captchaKey, 'secret-captcha-key-1');
          api.currentAuth = smsAuth;
          api.authController.add(smsAuth);
          return smsAuth;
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
                child: const Text('OPEN_LOGIN'),
              ),
            ),
          ),
        );

        await tester.tap(find.text('OPEN_LOGIN'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final l10n = AppLocalizations.of(
          tester.element(find.byType(QrLoginDialog)),
        );

        // Default tab is QR Code
        expect(find.byKey(QrLoginDialog.qrPaintKey), findsOneWidget);
        expect(api.startQrCalls, 1);

        // Switch to SMS tab -> pauses/cancels QR poll timer
        await tester.tap(find.byKey(QrLoginDialog.smsTabKey));
        await tester.pumpAndSettle();
        expect(find.byKey(QrLoginDialog.smsPhoneFieldKey), findsOneWidget);

        final pollsAfterSwitch = api.polledQrKeys.length;
        await tester.pump(const Duration(seconds: 6));
        expect(api.polledQrKeys.length, pollsAfterSwitch);

        // Country code defaults to 86
        final countryField = tester.widget<TextField>(
          find.byKey(QrLoginDialog.smsCountryFieldKey),
        );
        expect(countryField.controller?.text, '86');

        // Enter phone and send SMS
        await tester.enterText(
          find.byKey(QrLoginDialog.smsPhoneFieldKey),
          '13800138000',
        );
        await tester.tap(find.byKey(QrLoginDialog.smsSendButtonKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(api.smsCallLog, [
          'startSmsCaptcha',
          'runSmsGeetest',
          'sendSmsCode:86:13800138000',
        ]);
        expect(find.text(l10n.authSmsResendCountdown(60)), findsOneWidget);
        expect(find.text(l10n.authSmsCodeSent), findsOneWidget);

        // Cooldown decrements
        await tester.pump(const Duration(seconds: 2));
        expect(find.text(l10n.authSmsResendCountdown(58)), findsOneWidget);

        // Enter SMS code and sign in
        await tester.enterText(
          find.byKey(QrLoginDialog.smsCodeFieldKey),
          '123456',
        );
        await tester.tap(find.byKey(QrLoginDialog.smsSubmitButtonKey));
        await tester.pumpAndSettle();

        expect(find.byType(QrLoginDialog), findsNothing);
        expect(dialogResult, smsAuth);

        // Cooldown & QR timers are cancelled after close
        await tester.pump(const Duration(seconds: 65));
        expect(api.polledQrKeys.length, pollsAfterSwitch);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'restarts QR polling cleanly when switching SMS -> QR tab and cancels cooldown timer on close',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final api = _FakeBridgeApi();
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapDialogHost(
            api: api,
            child: Builder(
              builder: (context) => TextButton(
                onPressed: () => QrLoginDialog.show(context),
                child: const Text('OPEN_LOGIN'),
              ),
            ),
          ),
        );

        await tester.tap(find.text('OPEN_LOGIN'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(api.startQrCalls, 1);

        // Switch to SMS & trigger cooldown
        await tester.tap(find.byKey(QrLoginDialog.smsTabKey));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(QrLoginDialog.smsPhoneFieldKey),
          '13900139000',
        );
        await tester.tap(find.byKey(QrLoginDialog.smsSendButtonKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Switch back to QR -> restarts QR session cleanly
        await tester.tap(find.byKey(QrLoginDialog.qrTabKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(api.startQrCalls, 2);
        expect(find.byKey(QrLoginDialog.qrPaintKey), findsOneWidget);

        // Close dialog cleanly while cooldown timer is still active
        await tester.tap(find.byKey(QrLoginDialog.closeButtonKey));
        await tester.pumpAndSettle();
        expect(find.byType(QrLoginDialog), findsNothing);

        await tester.pump(const Duration(seconds: 65));
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'redacts all SMS/Geetest/QR secrets in error messages, validates inputs, and keeps cooldown alive on submit error',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        const phone = '13812345678';
        const code = '654321';
        const token = 'TOK_SECRET_ABC';
        const gt = 'GT_SECRET_DEF';
        const challenge = 'CHL_SECRET_GHI';
        const validate = 'VAL_SECRET_JKL';
        const seccode = 'SEC_SECRET_MNO';
        const captchaKey = 'CAP_SECRET_PQR';
        const qrKey = 'QR_SECRET_STU';

        final api = _FakeBridgeApi();
        api.onStartQrLogin = () async => const QrLoginInfo(
          url: 'https://passport.bilibili.com/scan?t=9',
          qrcodeKey: qrKey,
        );
        api.onStartSmsCaptcha = () async => const GeetestChallenge(
          token: token,
          gt: gt,
          challenge: challenge,
        );
        api.onRunSmsGeetest = (c) async => GeetestResult(
          challenge: c.challenge,
          validate: validate,
          seccode: seccode,
        );
        var sendAttempt = 0;
        api.onSendSmsCode = (cid, p, c, r) async {
          sendAttempt++;
          if (sendAttempt == 1) {
            throw BridgeError(
              code: 'CAPTCHA',
              message:
                  'failed phone=$p tok=$token gt=$gt chl=$challenge val=$validate sec=$seccode qr=$qrKey',
            );
          }
          return const SmsSendResult(captchaKey: captchaKey);
        };
        api.onSubmitSmsLogin = (cid, p, c, key) async {
          throw BridgeError(
            code: 'AUTH',
            message: 'bad code=$c phone=$p key=$key qr=$qrKey',
          );
        };
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapDialogHost(
            api: api,
            child: Builder(
              builder: (context) => TextButton(
                onPressed: () => QrLoginDialog.show(context),
                child: const Text('OPEN_LOGIN'),
              ),
            ),
          ),
        );

        await tester.tap(find.text('OPEN_LOGIN'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final l10n = AppLocalizations.of(
          tester.element(find.byType(QrLoginDialog)),
        );

        await tester.tap(find.byKey(QrLoginDialog.smsTabKey));
        await tester.pumpAndSettle();

        // Empty phone validation
        await tester.tap(find.byKey(QrLoginDialog.smsSendButtonKey));
        await tester.pump();
        expect(find.text(l10n.authSmsPhoneRequired), findsOneWidget);

        // First send fails and scrubs every secret to <redacted>
        await tester.enterText(
          find.byKey(QrLoginDialog.smsPhoneFieldKey),
          phone,
        );
        await tester.tap(find.byKey(QrLoginDialog.smsSendButtonKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final sendErrorText =
            tester.widget<Text>(find.byKey(QrLoginDialog.smsStatusTextKey)).data!;
        for (final secret in const [
          phone,
          token,
          gt,
          challenge,
          validate,
          seccode,
          qrKey,
        ]) {
          expect(sendErrorText, isNot(contains(secret)));
        }
        for (final secret in const [
          token,
          gt,
          challenge,
          validate,
          seccode,
          qrKey,
        ]) {
          expect(find.textContaining(secret), findsNothing);
        }
        expect(sendErrorText, contains('<redacted>'));
        expect(
          tester.widget<Text>(find.byKey(QrLoginDialog.smsStatusTextKey)).style?.color,
          BiliBeatsTokens.light.errorText,
        );

        // Submit before successful send shows validation message
        await tester.tap(find.byKey(QrLoginDialog.smsSubmitButtonKey));
        await tester.pump();
        expect(find.text(l10n.authSmsNeedSendFirst), findsOneWidget);

        // Second send succeeds -> starts 60s cooldown and uses textPrimary contrast
        await tester.tap(find.byKey(QrLoginDialog.smsSendButtonKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text(l10n.authSmsResendCountdown(60)), findsOneWidget);
        expect(
          tester.widget<Text>(find.byKey(QrLoginDialog.smsStatusTextKey)).style?.color,
          BiliBeatsTokens.light.textPrimary,
        );

        // Empty code validation
        await tester.tap(find.byKey(QrLoginDialog.smsSubmitButtonKey));
        await tester.pump();
        expect(find.text(l10n.authSmsCodeRequired), findsOneWidget);

        // Wrong code fails -> scrubs phone/code/captchaKey/qrKey AND keeps cooldown ticking
        await tester.enterText(find.byKey(QrLoginDialog.smsCodeFieldKey), code);
        await tester.tap(find.byKey(QrLoginDialog.smsSubmitButtonKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final submitErrorText =
            tester.widget<Text>(find.byKey(QrLoginDialog.smsStatusTextKey)).data!;
        for (final secret in const [phone, code, captchaKey, qrKey]) {
          expect(submitErrorText, isNot(contains(secret)));
        }
        for (final secret in const [captchaKey, qrKey]) {
          expect(find.textContaining(secret), findsNothing);
        }
        expect(submitErrorText, contains('<redacted>'));
        await tester.pump(const Duration(seconds: 2));
        expect(find.text(l10n.authSmsResendCountdown(58)), findsOneWidget);

        // Dismiss cleanly
        await tester.tap(find.byKey(QrLoginDialog.closeButtonKey));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'ignores stale in-flight SMS captcha resolution when closed or switched back to QR',
      (tester) async {
        await _setSurfaceSize(tester, const Size(1280, 800));
        final api = _FakeBridgeApi();
        final pendingCaptcha = Completer<GeetestChallenge>();
        api.onStartSmsCaptcha = () => pendingCaptcha.future;
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapDialogHost(
            api: api,
            child: Builder(
              builder: (context) => TextButton(
                onPressed: () => QrLoginDialog.show(context),
                child: const Text('OPEN_LOGIN'),
              ),
            ),
          ),
        );

        await tester.tap(find.text('OPEN_LOGIN'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        await tester.tap(find.byKey(QrLoginDialog.smsTabKey));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(QrLoginDialog.smsPhoneFieldKey),
          '13800138000',
        );
        await tester.tap(find.byKey(QrLoginDialog.smsSendButtonKey));
        await tester.pump();

        // Close dialog mid-flight
        await tester.tap(find.byKey(QrLoginDialog.closeButtonKey));
        await tester.pumpAndSettle();

        pendingCaptcha.complete(
          const GeetestChallenge(token: 't', gt: 'g', challenge: 'c'),
        );
        await tester.pump(const Duration(seconds: 2));
        expect(api.smsCallLog, ['startSmsCaptcha']);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );
  });

  group('Responsive layout without overflow', () {
    for (final size in const [Size(960, 640), Size(1280, 800)]) {
      for (final locale in const ['zh', 'en']) {
        testWidgets(
          'ProfilePage renders overflow-free at ${size.width.toInt()}x${size.height.toInt()} in $locale',
          (tester) async {
            await _setSurfaceSize(tester, size);
            final api = _FakeBridgeApi()
              ..prefs = AppPreferences(
                themeMode: locale == 'zh' ? 'light' : 'dark',
                locale: locale,
                motionMode: 'immersive',
                audioQuality: AudioQuality.high,
                volume: 0.7,
                playMode: PlayMode.sequential,
              )
              ..stats = _sampleStats(
                weeklyTop: [
                  for (var i = 0; i < 4; i++)
                    ListeningRankEntry(
                      track: _track(
                        'BV1p$i',
                        '$i',
                        title:
                            'A Very Long Ranked Song Title #$i That Must Ellipsize Properly',
                        artist: 'Very Long Artist Name #$i',
                      ),
                      playCount: BigInt.from(20 - i),
                      totalListenedMs: BigInt.from(1_000_000),
                    ),
                ],
              );
            addTearDown(api.close);

            await tester.pumpWidget(
              _wrapApp(
                api: api,
                child: const BiliBeatsApp(initialSection: AppSection.profile),
              ),
            );
            await tester.pumpAndSettle();

            expect(tester.takeException(), isNull);
            expect(find.byType(ProfilePage), findsOneWidget);

            // Verify localized annual tag and contrast in both light (zh) and dark (en)
            final l10n = AppLocalizations.of(
              tester.element(find.byType(ProfilePage)),
            );
            final expectedTokens = locale == 'zh'
                ? BiliBeatsTokens.light
                : BiliBeatsTokens.dark;
            final tagText = tester.widget<Text>(
              find.text(l10n.profileTagEveningImmerse),
            );
            if (locale == 'en') {
              expect(find.text('夜幕沉浸派'), findsNothing);
            }
            expect(
              _contrastRatio(
                tagText.style?.color ?? expectedTokens.textPrimary,
                expectedTokens.bgSurface,
              ),
              greaterThanOrEqualTo(4.5),
            );

            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pumpAndSettle();
          },
        );

        testWidgets(
          'QrLoginDialog SMS tab renders overflow-free at ${size.width.toInt()}x${size.height.toInt()} in $locale',
          (tester) async {
            await _setSurfaceSize(tester, size);
            final api = _FakeBridgeApi();
            addTearDown(api.close);

            await tester.pumpWidget(
              _wrapDialogHost(
                api: api,
                locale: Locale(locale),
                theme: locale == 'zh'
                    ? BiliBeatsTheme.light()
                    : BiliBeatsTheme.dark(),
                child: Builder(
                  builder: (context) => TextButton(
                    onPressed: () => QrLoginDialog.show(context),
                    child: const Text('OPEN_LOGIN'),
                  ),
                ),
              ),
            );

            await tester.tap(find.text('OPEN_LOGIN'));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 50));
            await tester.tap(find.byKey(QrLoginDialog.smsTabKey));
            await tester.pumpAndSettle();

            expect(tester.takeException(), isNull);
            expect(find.byKey(QrLoginDialog.smsPhoneFieldKey), findsOneWidget);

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
