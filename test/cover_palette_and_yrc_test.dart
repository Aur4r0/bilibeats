import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' show FragmentProgram;

import 'package:bilibeats/core/bridge/api.dart';
import 'package:bilibeats/core/bridge/bridge_session.dart';
import 'package:bilibeats/core/bridge/frb_generated.dart';
import 'package:bilibeats/core/design_system/tokens.dart';
import 'package:bilibeats/core/l10n/generated/app_localizations.dart';
import 'package:bilibeats/core/theme/app_theme.dart';
import 'package:bilibeats/features/lyrics/lyrics_overlay.dart';
import 'package:bilibeats/shared/shaders/cover_palette.dart';
import 'package:bilibeats/shared/shaders/fluid_glow_background.dart';
import 'package:bilibeats/shared/utils/lyrics_clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Uint8List _solidRgba(int size, int r, int g, int b, {int a = 255}) {
  final bytes = Uint8List(size * size * 4);
  for (var i = 0; i < size * size; i++) {
    final o = i * 4;
    bytes[o] = r;
    bytes[o + 1] = g;
    bytes[o + 2] = b;
    bytes[o + 3] = a;
  }
  return bytes;
}

Uint8List _quadrantRgba(int size, List<List<int>> quadrants) {
  final bytes = Uint8List(size * size * 4);
  final half = size ~/ 2;
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      final q = (y >= half ? 2 : 0) + (x >= half ? 1 : 0);
      final c = quadrants[q];
      final o = (y * size + x) * 4;
      bytes[o] = c[0];
      bytes[o + 1] = c[1];
      bytes[o + 2] = c[2];
      bytes[o + 3] = 255;
    }
  }
  return bytes;
}

double _contrastRatio(Color a, Color b) {
  final l1 = a.computeLuminance();
  final l2 = b.computeLuminance();
  final bright = l1 > l2 ? l1 : l2;
  final dark = l1 > l2 ? l2 : l1;
  return (bright + 0.05) / (dark + 0.05);
}

Track _track({
  String bvid = 'BV1yrc',
  String cid = '202',
  String title = 'Neon Pulse',
  String artist = 'Synth Artist',
  String coverUrl = '//i0.hdslb.com/bfs/archive/neon.jpg',
}) {
  return Track(
    id: TrackId(bvid: bvid, cid: cid),
    title: title,
    artist: Artist(id: '99', name: artist),
    durationSecs: BigInt.from(200),
    coverUrl: coverUrl,
    pageCount: 1,
  );
}

LyricsDocument _yrcLyrics({int offsetMs = 0}) {
  return LyricsDocument(
    source: 'netease',
    offsetMs: offsetMs,
    lines: [
      LyricLine(
        timeMs: BigInt.from(1000),
        text: 'Hello world!',
        translation: '你好世界！',
        words: [
          LyricWord(
            startMs: BigInt.from(1000),
            durationMs: BigInt.from(1000),
            text: 'Hello ',
          ),
          LyricWord(
            startMs: BigInt.from(2500),
            durationMs: BigInt.from(1000),
            text: 'world',
          ),
          LyricWord(
            startMs: BigInt.from(3500),
            durationMs: BigInt.zero,
            text: '!',
          ),
        ],
      ),
      LyricLine(
        timeMs: BigInt.from(5000),
        text: 'Second line',
        words: const [],
      ),
    ],
  );
}

class _FakeBridgeApi implements RustLibApi {
  final statesController = StreamController<EngineStates>.broadcast();
  final clockController = StreamController<PlaybackClockAnchor>.broadcast();
  final queueController = StreamController<QueueSnapshot>.broadcast();
  final lyricsController = StreamController<LyricsDocument?>.broadcast();
  final authController = StreamController<AuthStatus>.broadcast();
  final toastsController = StreamController<ToastEvent>.broadcast();

  AppPreferences prefs = const AppPreferences(
    themeMode: 'dark',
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
  Future<String> crateApiPing({required String input}) async => 'pong';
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
  Future<BvidLookupResult> crateApiLookupBvid({required String bvid}) async =>
      throw UnimplementedError();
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
  Future<List<Track>> crateApiListLiked() async => const [];
  @override
  Future<bool> crateApiToggleLike({required Track track}) async => false;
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

Widget _wrapOverlay({
  required _FakeBridgeApi api,
  required Widget child,
  Key? scopeKey,
}) {
  return ProviderScope(
    key: scopeKey,
    overrides: [
      bridgeSessionProvider.overrideWith((ref) {
        final session = BridgeSession(
          api: api,
          onInit: () async {},
          onDispose: () {},
        );
        ref.onDispose(() => unawaited(session.dispose()));
        return session;
      }),
    ],
    child: MaterialApp(
      theme: BiliBeatsTheme.dark(),
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: child),
    ),
  );
}

void main() {
  group('karaokeWordProgress', () {
    test(
      'matches Rust karaoke_lit_char_count for YRC words, gaps, zero duration, and emoji',
      () {
        final line = _yrcLyrics().lines.first; // "Hello world!" (12 chars)

        final before = karaokeWordProgress(line, 500);
        expect(before.litCharCount, 0);
        expect(before.totalCharCount, 12);
        expect(before.lineFraction, 0.0);
        expect(before.wordFractions, [0.0, 0.0, 0.0]);

        final neg = karaokeWordProgress(line, -100);
        expect(neg.litCharCount, 0);
        expect(neg.lineFraction, 0.0);

        final midWord0 = karaokeWordProgress(line, 1500);
        // "Hello " has 6 runes; ceil(0.5 * 6) = 3.
        expect(midWord0.litCharCount, 3);
        expect(midWord0.wordFractions[0], closeTo(0.5, 1e-6));
        expect(midWord0.wordFractions[1], 0.0);
        expect(midWord0.wordFractions[2], 0.0);
        expect(midWord0.lineFraction, greaterThan(0.0));
        expect(midWord0.lineFraction, lessThan(0.5));

        final gap = karaokeWordProgress(line, 2200);
        expect(gap.litCharCount, 6);
        expect(gap.wordFractions, [1.0, 0.0, 0.0]);
        expect(gap.lineFraction, closeTo(0.5, 1e-6));

        final midWord1 = karaokeWordProgress(line, 2700);
        // "world" has 5 runes; frac = 200/1000 = 0.2; ceil(0.2 * 5) = 1.
        expect(midWord1.litCharCount, 7);
        expect(midWord1.wordFractions[0], 1.0);
        expect(midWord1.wordFractions[1], closeTo(0.2, 1e-6));
        expect(midWord1.wordFractions[2], 0.0);

        final zeroDur = karaokeWordProgress(line, 3500);
        expect(zeroDur.litCharCount, 12);
        expect(zeroDur.wordFractions, [1.0, 1.0, 1.0]);
        expect(zeroDur.lineFraction, 1.0);

        // Surrogate-pair emoji counts as 1 Unicode scalar value matching Rust.
        final emojiLine = LyricLine(
          timeMs: BigInt.zero,
          text: '🎵歌',
          words: [
            LyricWord(
              startMs: BigInt.zero,
              durationMs: BigInt.from(1000),
              text: '🎵歌',
            ),
          ],
        );
        final emojiMid = karaokeWordProgress(emojiLine, 500);
        expect(emojiMid.totalCharCount, 2);
        expect(emojiMid.litCharCount, 1);
      },
    );

    test('computes smooth LRC line fallback without NaN or underflow', () {
      final line = LyricLine(
        timeMs: BigInt.from(2000),
        text: 'Ten chars!',
        words: const [],
      );
      expect(karaokeWordProgress(line, 1000).litCharCount, 0);
      expect(karaokeWordProgress(line, 1000).lineFraction, 0.0);
      expect(karaokeWordProgress(line, 1000).wordFractions, isEmpty);

      final mid = karaokeWordProgress(
        line,
        4300,
        nextLineTimeMs: 7000,
      );
      // rawSpan = 5000, activeSpan = 4600, elapsed = 2300 => 0.5 -> 5 chars.
      expect(mid.lineFraction, closeTo(0.5, 1e-6));
      expect(mid.litCharCount, 5);

      final end = karaokeWordProgress(line, 9000, nextLineTimeMs: 7000);
      expect(end.lineFraction, 1.0);
      expect(end.litCharCount, 10);

      final empty = LyricLine(
        timeMs: BigInt.zero,
        text: '',
        words: const [],
      );
      final emptyProg = karaokeWordProgress(empty, 500);
      expect(emptyProg.litCharCount, 0);
      expect(emptyProg.totalCharCount, 0);
      expect(emptyProg.lineFraction, 0.0);
    });
  });

  group('CoverPaletteExtractor', () {
    test('normalizes protocol-relative URLs and skips empty URLs', () async {
      final requested = <String>[];
      final extractor = CoverPaletteExtractor(
        rgbaLoader: (url) async {
          requested.add(url);
          return _solidRgba(8, 220, 40, 80);
        },
      );

      final empty = await extractor.extract('   ');
      expect(empty, CoverPaletteExtractor.defaultPalette());
      expect(requested, isEmpty);

      final p = await extractor.extract('  //i0.hdslb.com/a.jpg  ');
      expect(p, hasLength(4));
      expect(requested, ['https://i0.hdslb.com/a.jpg']);
    });

    test(
      'extracts 4 dark atmospheric colors with legible contrast for white text',
      () async {
        final extractor = CoverPaletteExtractor(
          rgbaLoader: (_) async => _quadrantRgba(8, const [
            [250, 250, 80], // Bright yellow (high luminance before clamping)
            [80, 240, 220], // Bright cyan
            [255, 60, 120], // Vibrant magenta-red
            [110, 70, 250], // Violet
          ]),
        );

        final palette = await extractor.extract('https://i0.hdslb.com/bright.jpg');
        expect(palette, hasLength(4));
        expect(palette.toSet().length, greaterThanOrEqualTo(3));

        const whiteLyric = Color(0xFFF5F5F7);
        for (final color in palette) {
          expect(_contrastRatio(color, whiteLyric), greaterThanOrEqualTo(4.5));
        }
      },
    );

    test(
      'caches by normalized URL, deduplicates in-flight loads, and evicts LRU',
      () async {
        var calls = 0;
        final gate = Completer<Uint8List?>();
        final extractor = CoverPaletteExtractor(
          maxCacheEntries: 2,
          rgbaLoader: (url) {
            calls++;
            if (url.endsWith('/first.jpg')) {
              return gate.future;
            }
            if (url.endsWith('/second.jpg')) {
              return Future.value(_solidRgba(4, 20, 80, 200));
            }
            return Future.value(_solidRgba(4, 40, 180, 90));
          },
        );

        final f1 = extractor.extract('https://i0.hdslb.com/first.jpg');
        final f2 = extractor.extract('//i0.hdslb.com/first.jpg');
        gate.complete(_solidRgba(4, 200, 40, 60));
        final p1 = await f1;
        final p2 = await f2;
        expect(calls, 1);
        expect(p1, p2);

        // Cache hit does not invoke loader again.
        await extractor.extract('https://i0.hdslb.com/first.jpg');
        expect(calls, 1);

        // Insert second, touch first (MRU), insert third -> evicts second.
        await extractor.extract('https://i0.hdslb.com/second.jpg');
        await extractor.extract('https://i0.hdslb.com/first.jpg');
        await extractor.extract('https://i0.hdslb.com/third.jpg');
        expect(calls, 3);

        await extractor.extract('https://i0.hdslb.com/first.jpg');
        expect(calls, 3); // Still cached.

        await extractor.extract('https://i0.hdslb.com/second.jpg');
        expect(calls, 4); // Evicted, reloaded.
      },
    );

    test('falls back to theme tokens on null, corrupt bytes, or throw without caching failure', () async {
      var attempts = 0;
      final extractor = CoverPaletteExtractor(
        rgbaLoader: (_) async {
          attempts++;
          if (attempts == 1) return null;
          if (attempts == 2) return Uint8List(3); // Corrupt non-RGBA multiple.
          if (attempts == 3) throw StateError('decode boom');
          return _solidRgba(4, 15, 160, 180);
        },
      );

      final fallback = CoverPaletteExtractor.defaultPalette(BiliBeatsTokens.dark);
      expect(await extractor.extract('https://i0.hdslb.com/flaky.jpg'), fallback);
      expect(await extractor.extract('https://i0.hdslb.com/flaky.jpg'), fallback);
      expect(await extractor.extract('https://i0.hdslb.com/flaky.jpg'), fallback);

      final recovered = await extractor.extract('https://i0.hdslb.com/flaky.jpg');
      expect(attempts, 4);
      expect(recovered, isNot(equals(fallback)));
    });
  });

  group('LyricsOverlay YRC karaoke & dynamic cover palette', () {
    testWidgets(
      'drives smooth YRC word-by-word sweep in immersive/standard and disables ShaderMask in reduced mode',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(960, 640));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final api = _FakeBridgeApi();
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapOverlay(
            api: api,
            child: LyricsOverlay(onClose: () {}),
          ),
        );
        await tester.pump();

        api.queueController.add(
          QueueSnapshot(
            items: [_track()],
            currentIndex: BigInt.zero,
            positionMs: BigInt.zero,
            playMode: PlayMode.sequential,
          ),
        );
        api.lyricsController.add(_yrcLyrics());
        api.statesController.add(
          const EngineStates(
            playback: PlaybackState.playing,
            network: NetworkState.streaming,
            outputDevice: OutputDeviceState.ready,
          ),
        );
        api.clockController.add(
          PlaybackClockAnchor(
            positionMs: BigInt.from(1500),
            durationMs: BigInt.from(200000),
            monotonicAnchorMs: BigInt.zero,
            isPlaying: true,
            playbackRate: 1.0,
          ),
        );
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));

        // Word 0 ("Hello ") is mid-sweep at 1500ms (0.5).
        final word0 = tester.widget<KaraokeWordText>(
          find.byKey(LyricsOverlay.karaokeWordKey(0, 0)),
        );
        expect(word0.fraction, closeTo(0.5, 0.08));
        expect(find.byType(ShaderMask), findsOneWidget);

        final word1 = tester.widget<KaraokeWordText>(
          find.byKey(LyricsOverlay.karaokeWordKey(0, 1)),
        );
        expect(word1.fraction, 0.0);

        // Advance 1500ms -> ~3000ms: word 0 fully lit, word 1 mid-sweep.
        await tester.pump(const Duration(milliseconds: 1500));
        final word0After = tester.widget<KaraokeWordText>(
          find.byKey(LyricsOverlay.karaokeWordKey(0, 0)),
        );
        final word1After = tester.widget<KaraokeWordText>(
          find.byKey(LyricsOverlay.karaokeWordKey(0, 1)),
        );
        expect(word0After.fraction, 1.0);
        expect(word1After.fraction, closeTo(0.5, 0.08));
        expect(find.byType(ShaderMask), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Reduced motion renders plain highlighted Text with zero ShaderMask.
        final apiReduced = _FakeBridgeApi()
          ..prefs = const AppPreferences(
            themeMode: 'dark',
            locale: 'en',
            motionMode: 'reduced',
            audioQuality: AudioQuality.high,
            volume: 0.8,
            playMode: PlayMode.sequential,
          );
        addTearDown(apiReduced.close);

        await tester.pumpWidget(
          _wrapOverlay(
            scopeKey: const ValueKey<String>('scope_yrc_reduced'),
            api: apiReduced,
            child: LyricsOverlay(onClose: () {}),
          ),
        );
        await tester.pump();
        await tester.pump();

        apiReduced.queueController.add(
          QueueSnapshot(
            items: [_track()],
            currentIndex: BigInt.zero,
            positionMs: BigInt.zero,
            playMode: PlayMode.sequential,
          ),
        );
        apiReduced.lyricsController.add(_yrcLyrics());
        apiReduced.clockController.add(
          PlaybackClockAnchor(
            positionMs: BigInt.from(1500),
            durationMs: BigInt.from(200000),
            monotonicAnchorMs: BigInt.zero,
            isPlaying: false,
            playbackRate: 1.0,
          ),
        );
        await tester.pump();
        await tester.pump();

        expect(find.byType(KaraokeWordText), findsNothing);
        expect(find.byType(ShaderMask), findsNothing);
        expect(find.text('Hello world!'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'applies dynamic cover palette in immersive mode, ignores stale loads, and falls back in standard mode',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final program = await FragmentProgram.fromAsset('shaders/fluid_glow.frag');
        final firstGate = Completer<Uint8List?>();
        final extractor = CoverPaletteExtractor(
          rgbaLoader: (url) {
            if (url.endsWith('/first.jpg')) return firstGate.future;
            return Future.value(_solidRgba(4, 20, 170, 220));
          },
        );
        final api = _FakeBridgeApi();
        addTearDown(api.close);

        await tester.pumpWidget(
          _wrapOverlay(
            api: api,
            child: LyricsOverlay(
              onClose: () {},
              glowProgramOverride: program,
              paletteExtractor: extractor,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final defaultPalette = CoverPaletteExtractor.defaultPalette(
          BiliBeatsTokens.dark,
        );
        FluidGlowBackground glow() =>
            tester.widget<FluidGlowBackground>(find.byType(FluidGlowBackground));
        expect(glow().palette, defaultPalette);

        // Emit track 1 (slow extraction), then quickly switch to track 2 (fast extraction).
        api.queueController.add(
          QueueSnapshot(
            items: [
              _track(
                bvid: 'BV1first',
                coverUrl: 'https://i0.hdslb.com/first.jpg',
              ),
            ],
            currentIndex: BigInt.zero,
            positionMs: BigInt.zero,
            playMode: PlayMode.sequential,
          ),
        );
        await tester.pump();

        api.queueController.add(
          QueueSnapshot(
            items: [
              _track(
                bvid: 'BV1second',
                coverUrl: 'https://i0.hdslb.com/second.jpg',
              ),
            ],
            currentIndex: BigInt.zero,
            positionMs: BigInt.zero,
            playMode: PlayMode.sequential,
          ),
        );
        await tester.pumpAndSettle();

        final secondExpected = await extractor.extract(
          'https://i0.hdslb.com/second.jpg',
        );
        expect(glow().palette, secondExpected);

        // Completing stale track 1 extraction must NOT overwrite track 2 palette.
        firstGate.complete(_solidRgba(4, 250, 20, 40));
        await tester.pumpAndSettle();
        expect(glow().palette, secondExpected);

        // In standard motionMode, default theme palette is used.
        final apiStandard = _FakeBridgeApi()
          ..prefs = const AppPreferences(
            themeMode: 'dark',
            locale: 'en',
            motionMode: 'standard',
            audioQuality: AudioQuality.high,
            volume: 0.8,
            playMode: PlayMode.sequential,
          );
        addTearDown(apiStandard.close);

        await tester.pumpWidget(
          _wrapOverlay(
            scopeKey: const ValueKey<String>('scope_palette_standard'),
            api: apiStandard,
            child: LyricsOverlay(
              onClose: () {},
              glowProgramOverride: program,
              paletteExtractor: extractor,
            ),
          ),
        );
        await tester.pumpAndSettle();
        apiStandard.queueController.add(
          QueueSnapshot(
            items: [
              _track(
                bvid: 'BV1second',
                coverUrl: 'https://i0.hdslb.com/second.jpg',
              ),
            ],
            currentIndex: BigInt.zero,
            positionMs: BigInt.zero,
            playMode: PlayMode.sequential,
          ),
        );
        await tester.pumpAndSettle();
        expect(glow().palette, defaultPalette);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}
