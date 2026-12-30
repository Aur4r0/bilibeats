import 'dart:async';

import 'package:bilibeats/app/app.dart';
import 'package:bilibeats/app/shell_page.dart';
import 'package:bilibeats/core/bridge/api.dart';
import 'package:bilibeats/core/bridge/bridge_session.dart';
import 'package:bilibeats/core/bridge/frb_generated.dart';
import 'package:bilibeats/core/l10n/generated/app_localizations.dart';
import 'package:bilibeats/core/theme/app_theme.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    as frb;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Track _track(
  String bvid,
  String cid, {
  String title = 'Midnight City',
  String artist = 'Synth Artist',
  int durationSecs = 215,
}) {
  return Track(
    id: TrackId(bvid: bvid, cid: cid),
    title: title,
    artist: Artist(id: '100', name: artist),
    durationSecs: BigInt.from(durationSecs),
    coverUrl: '',
    pageCount: 1,
  );
}

class _ShortcutFakeApi implements RustLibApi {
  final statesController = StreamController<EngineStates>.broadcast();
  final clockController = StreamController<PlaybackClockAnchor>.broadcast();
  final queueController = StreamController<QueueSnapshot>.broadcast();
  final lyricsController = StreamController<LyricsDocument?>.broadcast();
  final authController = StreamController<AuthStatus>.broadcast();
  final toastsController = StreamController<ToastEvent>.broadcast();

  QueueSnapshot savedSnapshot = QueueSnapshot(
    items: const [],
    positionMs: BigInt.zero,
    playMode: PlayMode.sequential,
  );
  QueueSnapshot? currentQueue;

  int togglePauseCalls = 0;
  int nextCalls = 0;
  int prevCalls = 0;
  int playTrackCalls = 0;
  int playQueueCalls = 0;
  int playQueueIndexCalls = 0;
  int restoreSessionCalls = 0;
  int restoreQueueCalls = 0;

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
    playTrackCalls++;
  }

  @override
  Future<void> crateApiPlayQueue({
    required List<Track> tracks,
    required BigInt startIndex,
  }) async {
    playQueueCalls++;
  }

  @override
  Future<void> crateApiEnqueueTrack({required Track track}) async {}

  @override
  Future<void> crateApiPlayQueueIndex({required BigInt index}) async {
    playQueueIndexCalls++;
  }

  @override
  Future<void> crateApiRemoveQueueIndex({required BigInt index}) async {}

  @override
  Future<void> crateApiClearQueue() async {}

  @override
  Future<void> crateApiNextTrack() async {
    nextCalls++;
  }

  @override
  Future<void> crateApiPrevTrack() async {
    prevCalls++;
  }

  @override
  Future<void> crateApiTogglePause() async {
    togglePauseCalls++;
  }

  @override
  Future<void> crateApiSeekMs({required BigInt positionMs}) async {}

  @override
  Future<void> crateApiSetVolume({required double volume}) async {}

  @override
  Future<void> crateApiSetPlayMode({required PlayMode mode}) async {}

  @override
  Future<void> crateApiStopPlayback() async {}

  @override
  Future<QueueSnapshot> crateApiRestoreQueueSnapshot() async {
    restoreQueueCalls++;
    currentQueue = savedSnapshot;
    queueController.add(savedSnapshot);
    return savedSnapshot;
  }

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
  Future<List<FavFolder>> crateApiFetchFavFolders({
    required int uid,
  }) async => const [];

  @override
  Future<FavItemsPage> crateApiFetchFavItems({
    required FavFolder folder,
    required int page,
    required int pageSize,
  }) async => const FavItemsPage(items: [], hasMore: false);

  @override
  Future<QrLoginInfo> crateApiStartQrLogin() async =>
      const QrLoginInfo(url: 'https://example.com/qr', qrcodeKey: 'k');

  @override
  Future<QrPollResult> crateApiPollQrLogin({
    required String qrcodeKey,
  }) async => const QrPollResult(
    status: QrPollStatus.waiting,
    auth: AuthStatus(loggedIn: false),
  );

  @override
  Future<GeetestChallenge> crateApiStartSmsCaptcha() async =>
      const GeetestChallenge(gt: 'g', challenge: 'c', token: 't');

  @override
  Future<GeetestResult> crateApiRunSmsGeetest({
    required GeetestChallenge challenge,
  }) async => const GeetestResult(challenge: 'c', validate: 'v', seccode: 's');

  @override
  Future<SmsSendResult> crateApiSendSmsCode({
    required String countryCid,
    required String phone,
    required GeetestChallenge challenge,
    required GeetestResult result,
  }) async => const SmsSendResult(captchaKey: 'ck');

  @override
  Future<AuthStatus> crateApiSubmitSmsLogin({
    required String countryCid,
    required String phone,
    required String code,
    required String captchaKey,
  }) async => const AuthStatus(loggedIn: false);

  @override
  Future<AuthStatus> crateApiRestoreSession() async {
    restoreSessionCalls++;
    return const AuthStatus(loggedIn: false);
  }

  @override
  Future<AuthStatus> crateApiLogout() async =>
      const AuthStatus(loggedIn: false);

  @override
  Future<AuthStatus> crateApiAuthStatus() async =>
      const AuthStatus(loggedIn: false);

  @override
  Future<List<Track>> crateApiListLiked() async => const [];

  @override
  Future<bool> crateApiToggleLike({required Track track}) async => true;

  @override
  Future<List<Track>> crateApiListRecent({required BigInt limit}) async =>
      const [];

  @override
  Future<List<BiliCollection>> crateApiListSavedCollections() async =>
      const [];

  @override
  Future<bool> crateApiToggleSavedCollection({
    required BiliCollection collection,
  }) async => true;

  @override
  Future<bool> crateApiRemoveSavedCollection({
    required String collectionId,
  }) async => true;

  @override
  Future<List<Playlist>> crateApiListPlaylists() async => const [];

  @override
  Future<Playlist> crateApiCreatePlaylist({required String name}) async =>
      Playlist(
        id: 1,
        name: name,
        isBuiltinLiked: false,
        trackCount: BigInt.zero,
      );

  @override
  Future<Playlist> crateApiRenamePlaylist({
    required int playlistId,
    required String newName,
  }) async => Playlist(
    id: playlistId,
    name: newName,
    isBuiltinLiked: false,
    trackCount: BigInt.zero,
  );

  @override
  Future<void> crateApiDeletePlaylist({
    required int playlistId,
  }) async {}

  @override
  Future<List<Track>> crateApiPlaylistTracks({
    required int playlistId,
  }) async => const [];

  @override
  Future<bool> crateApiAddToPlaylist({
    required int playlistId,
    required Track track,
  }) async => true;

  @override
  Future<bool> crateApiRemoveFromPlaylist({
    required int playlistId,
    required String bvid,
    required String cid,
  }) async => true;

  @override
  Future<bool> crateApiMoveTrackBetweenPlaylists({
    required int fromId,
    required int toId,
    required Track track,
  }) async => true;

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
    weeklyDailyCounts: U64Array7(frb.Uint64List(7)),
    timeDistributionPct: U8Array4(frb.Uint8List(4)),
  );

  @override
  Future<LyricsDocument?> crateApiCurrentLyrics() async => null;

  @override
  Future<AppPreferences> crateApiPreferences() async => const AppPreferences(
    themeMode: 'light',
    locale: 'en',
    motionMode: 'standard',
    audioQuality: AudioQuality.high,
    volume: 0.7,
    playMode: PlayMode.sequential,
  );

  @override
  Future<AppPreferences> crateApiUpdatePreferences({
    required AppPreferences prefs,
  }) async => prefs;

  @override
  Stream<EngineStates> crateApiSubscribeStates() => statesController.stream;

  @override
  Stream<PlaybackClockAnchor> crateApiSubscribeClock() =>
      clockController.stream;

  @override
  Stream<QueueSnapshot> crateApiSubscribeQueue() async* {
    if (currentQueue != null) {
      yield currentQueue!;
    }
    yield* queueController.stream;
  }

  @override
  Stream<LyricsDocument?> crateApiSubscribeLyrics() =>
      lyricsController.stream;

  @override
  Stream<AuthStatus> crateApiSubscribeAuth() => authController.stream;

  @override
  Stream<ToastEvent> crateApiSubscribeToasts() => toastsController.stream;
}

Future<void> _sendCombo(
  WidgetTester tester,
  LogicalKeyboardKey modifier,
  LogicalKeyboardKey key,
) async {
  await tester.sendKeyDownEvent(modifier);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(modifier);
  await tester.pumpAndSettle();
}

void main() {
  late _ShortcutFakeApi api;

  setUp(() {
    api = _ShortcutFakeApi();
  });

  tearDown(() async {
    await api.close();
  });

  Widget wrapWithSession(Widget child) {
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

  Future<void> unmountApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  }

  testWidgets('Space/L/Q/Ctrl+Arrows trigger playback and overlay shortcuts outside text fields', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      wrapWithSession(
        MaterialApp(
          theme: BiliBeatsTheme.light(),
          darkTheme: BiliBeatsTheme.dark(),
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: BiliBeatsShell(
            discoverBuilder: (_) => const Center(child: Text('discover_view')),
            searchBuilder: (_, q) => Center(child: Text('search_view:$q')),
            libraryBuilder: (_) => const Center(child: Text('library_view')),
            profileBuilder: (_) => const Center(child: Text('profile_view')),
            settingsBuilder: (_) => const Center(child: Text('settings_view')),
            lyricsOverlayBuilder: (_, onClose) => Center(
              child: TextButton(
                onPressed: onClose,
                child: const Text('lyrics_overlay_view'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(api.togglePauseCalls, 1);

    await _sendCombo(
      tester,
      LogicalKeyboardKey.controlLeft,
      LogicalKeyboardKey.arrowRight,
    );
    expect(api.nextCalls, 1);

    await _sendCombo(
      tester,
      LogicalKeyboardKey.metaLeft,
      LogicalKeyboardKey.arrowRight,
    );
    expect(api.nextCalls, 2);

    await _sendCombo(
      tester,
      LogicalKeyboardKey.controlLeft,
      LogicalKeyboardKey.arrowLeft,
    );
    expect(api.prevCalls, 1);

    await _sendCombo(
      tester,
      LogicalKeyboardKey.metaLeft,
      LogicalKeyboardKey.arrowLeft,
    );
    expect(api.prevCalls, 2);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
    await tester.pumpAndSettle();
    expect(find.text('lyrics_overlay_view'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
    await tester.pumpAndSettle();
    expect(find.text('lyrics_overlay_view'), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('shell_queue_drawer_open')),
      findsOneWidget,
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('shell_queue_drawer_open')),
      findsNothing,
    );

    await unmountApp(tester);
  });

  testWidgets('Shortcuts are ignored while focused inside search or SMS TextFields', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final smsController = TextEditingController();
    addTearDown(smsController.dispose);

    await tester.pumpWidget(
      wrapWithSession(
        MaterialApp(
          theme: BiliBeatsTheme.light(),
          darkTheme: BiliBeatsTheme.dark(),
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: BiliBeatsShell(
            discoverBuilder: (_) => const Center(child: Text('discover_view')),
            profileBuilder: (_) => Center(
              child: TextField(
                key: const ValueKey<String>('profile_sms_input'),
                controller: smsController,
              ),
            ),
            lyricsOverlayBuilder: (_, onClose) => Center(
              child: TextButton(
                onPressed: onClose,
                child: const Text('lyrics_overlay_view'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Focus top-bar Search TextField.
    await tester.tap(find.byKey(BiliBeatsShell.searchFieldKey));
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
    await _sendCombo(
      tester,
      LogicalKeyboardKey.controlLeft,
      LogicalKeyboardKey.arrowRight,
    );
    await _sendCombo(
      tester,
      LogicalKeyboardKey.controlLeft,
      LogicalKeyboardKey.arrowLeft,
    );
    await tester.pumpAndSettle();

    expect(api.togglePauseCalls, 0);
    expect(api.nextCalls, 0);
    expect(api.prevCalls, 0);
    expect(find.text('lyrics_overlay_view'), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('shell_queue_drawer_open')),
      findsNothing,
    );

    // Switch to Profile and focus SMS TextField.
    await tester.tap(find.byKey(BiliBeatsShell.navItemKey(AppSection.profile)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('profile_sms_input')));
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
    await _sendCombo(
      tester,
      LogicalKeyboardKey.metaLeft,
      LogicalKeyboardKey.arrowRight,
    );
    await _sendCombo(
      tester,
      LogicalKeyboardKey.metaLeft,
      LogicalKeyboardKey.arrowLeft,
    );
    await tester.pumpAndSettle();

    expect(api.togglePauseCalls, 0);
    expect(api.nextCalls, 0);
    expect(api.prevCalls, 0);
    expect(find.text('lyrics_overlay_view'), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('shell_queue_drawer_open')),
      findsNothing,
    );

    await unmountApp(tester);
  });

  testWidgets('Ctrl+F and Cmd+F close LyricsOverlay and focus search bar', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      wrapWithSession(
        MaterialApp(
          theme: BiliBeatsTheme.light(),
          darkTheme: BiliBeatsTheme.dark(),
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: BiliBeatsShell(
            discoverBuilder: (_) => const Center(child: Text('discover_view')),
            searchBuilder: (_, q) => Center(child: Text('search_view:$q')),
            libraryBuilder: (_) => const Center(child: Text('library_view')),
            lyricsOverlayBuilder: (_, onClose) => Center(
              child: TextButton(
                onPressed: onClose,
                child: const Text('lyrics_overlay_view'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Open lyrics via L, then press Ctrl+F.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
    await tester.pumpAndSettle();
    expect(find.text('lyrics_overlay_view'), findsOneWidget);

    await _sendCombo(
      tester,
      LogicalKeyboardKey.controlLeft,
      LogicalKeyboardKey.keyF,
    );
    expect(find.text('lyrics_overlay_view'), findsNothing);
    expect(find.text('search_view:'), findsOneWidget);
    final searchField = tester.widget<TextField>(
      find.byKey(BiliBeatsShell.searchFieldKey),
    );
    expect(searchField.focusNode?.hasFocus, isTrue);

    // Switch to Library (unfocusing search bar), open lyrics via L, then press Cmd+F.
    await tester.tap(find.byKey(BiliBeatsShell.navItemKey(AppSection.library)));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
    await tester.pumpAndSettle();
    expect(find.text('lyrics_overlay_view'), findsOneWidget);

    await _sendCombo(
      tester,
      LogicalKeyboardKey.metaLeft,
      LogicalKeyboardKey.keyF,
    );
    expect(find.text('lyrics_overlay_view'), findsNothing);
    expect(find.text('search_view:'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(BiliBeatsShell.searchFieldKey))
          .focusNode
          ?.hasFocus,
      isTrue,
    );

    await unmountApp(tester);
  });

  testWidgets('Esc closes LyricsOverlay before QueueDrawer even when focus came from excluded subtree', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      wrapWithSession(
        MaterialApp(
          theme: BiliBeatsTheme.light(),
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: BiliBeatsShell(
            discoverBuilder: (_) => Center(
              child: ElevatedButton(
                onPressed: () {},
                child: const Text('discover_btn'),
              ),
            ),
            lyricsOverlayBuilder: (_, onClose) => const Center(
              child: Text('lyrics_overlay_view'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Space must not hijack a focused button.
    final btnElement = tester.element(find.text('discover_btn'));
    Focus.of(btnElement).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(api.togglePauseCalls, 0);

    // Open queue then lyrics while discover_btn holds focus inside ExcludeFocus.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
    await tester.pumpAndSettle();
    expect(find.text('lyrics_overlay_view'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('shell_queue_drawer_open')),
      findsOneWidget,
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('lyrics_overlay_view'), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('shell_queue_drawer_open')),
      findsOneWidget,
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('shell_queue_drawer_open')),
      findsNothing,
    );

    await unmountApp(tester);
  });

  testWidgets('BiliBeatsApp restores saved queue snapshot on startup without auto-playing and navigates all 5 tabs', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final restoredTrack = _track('BV1saved', '111', title: 'Restored Song');
    api.savedSnapshot = QueueSnapshot(
      items: [restoredTrack],
      currentIndex: BigInt.zero,
      positionMs: BigInt.from(42_000),
      playMode: PlayMode.loopAll,
    );

    await tester.pumpWidget(
      wrapWithSession(
        BiliBeatsApp(
          discoverBuilder: (_) => const Center(child: Text('tab_discover')),
          searchBuilder: (_, _) => const Center(child: Text('tab_search')),
          libraryBuilder: (_) => const Center(child: Text('tab_library')),
          profileBuilder: (_) => const Center(child: Text('tab_profile')),
          settingsBuilder: (_) => const Center(child: Text('tab_settings')),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(api.restoreSessionCalls, 1);
    expect(api.restoreQueueCalls, 1);
    expect(api.playTrackCalls, 0);
    expect(api.playQueueCalls, 0);
    expect(api.playQueueIndexCalls, 0);
    expect(api.togglePauseCalls, 0);
    expect(find.text('Restored Song'), findsOneWidget);

    for (final entry in <(AppSection, String)>[
      (AppSection.discover, 'tab_discover'),
      (AppSection.search, 'tab_search'),
      (AppSection.library, 'tab_library'),
      (AppSection.profile, 'tab_profile'),
      (AppSection.settings, 'tab_settings'),
    ]) {
      await tester.tap(find.byKey(BiliBeatsShell.navItemKey(entry.$1)));
      await tester.pumpAndSettle();
      expect(find.text(entry.$2), findsOneWidget);
    }

    await unmountApp(tester);
  });

  testWidgets(
    'Switching sidebar tabs unfocuses inline tab TextField so Space/L/Q fire immediately',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final inlineFocusNode = FocusNode(debugLabel: 'inline_filter_focus');
      final inlineController = TextEditingController();
      addTearDown(inlineFocusNode.dispose);
      addTearDown(inlineController.dispose);

      await tester.pumpWidget(
        wrapWithSession(
          MaterialApp(
            theme: BiliBeatsTheme.light(),
            darkTheme: BiliBeatsTheme.dark(),
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: BiliBeatsShell(
              initialSection: AppSection.search,
              searchBuilder: (_, _) => Center(
                child: TextField(
                  key: const ValueKey<String>('inline_search_local_filter'),
                  controller: inlineController,
                  focusNode: inlineFocusNode,
                ),
              ),
              libraryBuilder: (_) => const Center(child: Text('library_tab')),
              lyricsOverlayBuilder: (_, onClose) => const Center(
                child: Text('lyrics_overlay_view'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Focus the inline TextField inside Search tab's IndexedStack slot.
      await tester.tap(
        find.byKey(const ValueKey<String>('inline_search_local_filter')),
      );
      await tester.pumpAndSettle();
      expect(inlineFocusNode.hasFocus, isTrue);

      // Shortcuts must remain suppressed while the inline field is focused.
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(api.togglePauseCalls, 0);

      // Switch to Library via sidebar without clicking anything else.
      await tester.tap(
        find.byKey(BiliBeatsShell.navItemKey(AppSection.library)),
      );
      await tester.pumpAndSettle();
      expect(find.text('library_tab'), findsOneWidget);
      expect(inlineFocusNode.hasFocus, isFalse);

      // Space, L, and Q must all fire immediately on the new tab.
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(api.togglePauseCalls, 1);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('shell_queue_drawer_open')),
        findsOneWidget,
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
      await tester.pumpAndSettle();
      expect(find.text('lyrics_overlay_view'), findsOneWidget);

      await unmountApp(tester);
    },
  );
}
