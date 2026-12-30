import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/bridge/api.dart';
import '../../core/bridge/app_providers.dart';
import '../../core/bridge/bridge_session.dart';
import '../../core/design_system/tokens.dart';
import '../../core/l10n/generated/app_localizations.dart';
import '../../shared/utils/formatters.dart';
import '../../shared/utils/local_toast.dart';
import '../../shared/widgets/add_to_playlist_dialog.dart';
import '../../shared/widgets/artwork_image.dart';
import '../../shared/widgets/shell_insets.dart';
import '../../shared/widgets/track_row.dart';

final RegExp _exactBvidRegex = RegExp(r'^BV[0-9A-Za-z]{10}$');
final RegExp _urlBvidRegex = RegExp(
  r'^(?:https?://)?(?:www\.|m\.)?bilibili\.com/video/(BV[0-9A-Za-z]{10})(?=[/?#]|$)',
  caseSensitive: true,
);

/// Extracts a canonical `BV[0-9A-Za-z]{10}` identifier from a trimmed bare BV ID
/// or a Bilibili video URL, returning `null` for keyword queries.
String? extractBvid(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return null;
  }
  if (_exactBvidRegex.hasMatch(trimmed)) {
    return trimmed;
  }
  final match = _urlBvidRegex.firstMatch(trimmed);
  return match?.group(1);
}

enum _SearchMode { videos, collections, local }

/// Search and direct BV lookup destination inside the desktop shell, hosting
/// segmented tabs for Videos, UP Collections/Multi-P, and Local Library.
class SearchPage extends ConsumerStatefulWidget {
  const SearchPage({
    super.key,
    this.query = '',
  });

  static const videosTabKey = ValueKey<String>('search_tab_videos');
  static const collectionsTabKey = ValueKey<String>('search_tab_collections');
  static const localTabKey = ValueKey<String>('search_tab_local');

  static const playAllButtonKey = ValueKey<String>('search_play_all');
  static const loadMoreButtonKey = ValueKey<String>('search_load_more');
  static const retryButtonKey = ValueKey<String>('search_retry');
  static const bvHeroCardKey = ValueKey<String>('search_bv_hero_card');
  static const bvPlayButtonKey = ValueKey<String>('search_bv_play');
  static const bvEnqueueButtonKey = ValueKey<String>('search_bv_enqueue');
  static const bvAddToPlaylistButtonKey = ValueKey<String>(
    'search_bv_add_to_playlist',
  );
  static const bvLikeButtonKey = ValueKey<String>('search_bv_like');

  static const collectionsLoadMoreKey = ValueKey<String>(
    'search_collections_load_more',
  );
  static const collectionsRetryKey = ValueKey<String>(
    'search_collections_retry',
  );

  static const localFilterFieldKey = ValueKey<String>(
    'search_local_filter_field',
  );
  static const localPlayAllKey = ValueKey<String>('search_local_play_all');
  static const localRetryKey = ValueKey<String>('search_local_retry');
  static const localPartialErrorKey = ValueKey<String>(
    'search_local_partial_error',
  );

  static Key resultRowKey(int index) =>
      ValueKey<String>('search_result_row_$index');

  static Key episodeRowKey(int index) =>
      ValueKey<String>('search_episode_row_$index');

  static Key episodeEnqueueKey(int index) =>
      ValueKey<String>('search_episode_enqueue_$index');

  static Key episodeAddToPlaylistKey(int index) =>
      ValueKey<String>('search_episode_add_to_playlist_$index');

  static Key episodeLikeKey(int index) =>
      ValueKey<String>('search_episode_like_$index');

  static Key collectionCardKey(int index) =>
      ValueKey<String>('search_collection_card_$index');

  static Key collectionExpandKey(int index) =>
      ValueKey<String>('search_collection_expand_$index');

  static Key collectionPlayAllKey(int index) =>
      ValueKey<String>('search_collection_play_all_$index');

  static Key collectionSaveKey(int index) =>
      ValueKey<String>('search_collection_save_$index');

  static Key collectionTrackRowKey(int collectionIndex, int trackIndex) =>
      ValueKey<String>('search_collection_${collectionIndex}_track_$trackIndex');

  static Key localRowKey(int index) =>
      ValueKey<String>('search_local_row_$index');

  final String query;

  @override
  ConsumerState<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends ConsumerState<SearchPage> {
  _SearchMode _mode = _SearchMode.videos;

  // Videos tab state.
  int _searchSeq = 0;
  String _activeRawQuery = '';
  String _videosLoadedKeyword = '';
  String _activeKeyword = '';
  String? _activeBvid;

  bool _isLoading = false;
  bool _isLoadingMore = false;
  bool _hasMore = false;
  int _currentPage = 1;
  Object? _error;

  List<Track> _results = const <Track>[];
  BvidLookupResult? _lookupResult;
  List<Track> _episodes = const <Track>[];

  // UP Collections tab state.
  int _collectionsSeq = 0;
  String _collectionsLoadedKeyword = '';
  bool _collectionsLoading = false;
  bool _collectionsLoadingMore = false;
  bool _collectionsHasMore = false;
  int _collectionsPage = 1;
  Object? _collectionsError;
  List<BiliCollection> _collectionResults = const <BiliCollection>[];
  final Set<String> _expandedCollectionIds = <String>{};
  final Set<String> _savingCollectionIds = <String>{};

  // Local Library tab state.
  late final TextEditingController _localFilterController;
  int _localPlaylistsSeq = 0;
  String? _loadedPlaylistsSignature;
  bool _localPlaylistsLoading = false;
  Object? _localPlaylistsError;
  List<Track> _playlistTracks = const <Track>[];

  @override
  void initState() {
    super.initState();
    final trimmed = widget.query.trim();
    _activeRawQuery = trimmed;
    _localFilterController = TextEditingController(text: trimmed);
    if (trimmed.isNotEmpty) {
      unawaited(_executeQuery(trimmed));
    }
  }

  @override
  void didUpdateWidget(covariant SearchPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final previous = oldWidget.query.trim();
    final next = widget.query.trim();
    if (previous != next) {
      _activeRawQuery = next;
      _localFilterController.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(offset: next.length),
      );
      if (next.isEmpty) {
        setState(() {
          _resetVideosState();
          _resetCollectionsState();
        });
        return;
      }
      switch (_mode) {
        case _SearchMode.videos:
          _resetCollectionsState();
          unawaited(_executeQuery(next));
        case _SearchMode.collections:
          _resetVideosState();
          unawaited(_executeCollectionSearch(next));
        case _SearchMode.local:
          _resetVideosState();
          _resetCollectionsState();
          setState(() {});
      }
    }
  }

  @override
  void dispose() {
    _localFilterController.dispose();
    super.dispose();
  }

  void _resetVideosState() {
    _searchSeq++;
    _videosLoadedKeyword = '';
    _activeKeyword = '';
    _activeBvid = null;
    _isLoading = false;
    _isLoadingMore = false;
    _hasMore = false;
    _currentPage = 1;
    _error = null;
    _results = const <Track>[];
    _lookupResult = null;
    _episodes = const <Track>[];
  }

  void _resetCollectionsState() {
    _collectionsSeq++;
    _collectionsLoadedKeyword = '';
    _collectionsLoading = false;
    _collectionsLoadingMore = false;
    _collectionsHasMore = false;
    _collectionsPage = 1;
    _collectionsError = null;
    _collectionResults = const <BiliCollection>[];
    _expandedCollectionIds.clear();
  }

  void _selectMode(_SearchMode mode) {
    if (_mode == mode) {
      return;
    }
    setState(() => _mode = mode);
    if (mode == _SearchMode.local) {
      final playlists = ref.read(playlistsProvider).value;
      if (playlists != null) {
        unawaited(_ensureLocalPlaylistTracks(playlists));
      }
      return;
    }
    if (_activeRawQuery.isEmpty) {
      return;
    }
    if (mode == _SearchMode.videos &&
        _videosLoadedKeyword != _activeRawQuery &&
        !_isLoading) {
      unawaited(_executeQuery(_activeRawQuery));
    } else if (mode == _SearchMode.collections &&
        _collectionsLoadedKeyword != _activeRawQuery &&
        !_collectionsLoading) {
      unawaited(_executeCollectionSearch(_activeRawQuery));
    }
  }

  String _playlistsSignature(List<Playlist> playlists) {
    return playlists
        .where((p) => !p.isBuiltinLiked)
        .map((p) => '${p.id}:${p.trackCount}')
        .join(',');
  }

  Future<void> _ensureLocalPlaylistTracks(
    List<Playlist> playlists, {
    bool force = false,
  }) async {
    final custom = playlists.where((p) => !p.isBuiltinLiked).toList();
    final signature = _playlistsSignature(playlists);
    if (!force && signature == _loadedPlaylistsSignature) {
      return;
    }
    final seq = ++_localPlaylistsSeq;
    if (custom.isEmpty) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loadedPlaylistsSignature = signature;
        _localPlaylistsLoading = false;
        _localPlaylistsError = null;
        _playlistTracks = const <Track>[];
      });
      return;
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _loadedPlaylistsSignature = signature;
      _localPlaylistsLoading = true;
      _localPlaylistsError = null;
    });
    final session = ref.read(bridgeSessionProvider);
    final results = await Future.wait<(List<Track>?, Object?)>(
      <Future<(List<Track>?, Object?)>>[
        for (final playlist in custom)
          session
              .playlistTracks(playlist.id)
              .then<(List<Track>?, Object?)>(
                (tracks) => (tracks, null),
                onError: (Object error) => (null, error),
              ),
      ],
    );
    if (!mounted || seq != _localPlaylistsSeq) {
      return;
    }
    final merged = <Track>[];
    final seen = <String>{};
    Object? firstError;
    for (final (tracks, error) in results) {
      if (error != null && firstError == null) {
        firstError = error;
      }
      if (tracks != null) {
        for (final track in tracks) {
          if (seen.add(trackIdKey(track.id))) {
            merged.add(track);
          }
        }
      }
    }
    setState(() {
      _playlistTracks = merged;
      _localPlaylistsError = firstError;
      _localPlaylistsLoading = false;
    });
  }

  void _retryLocalSources({
    required bool retryLiked,
    required bool retryRecent,
    required bool retryPlaylists,
  }) {
    if (retryLiked) {
      ref.invalidate(likedTracksProvider);
    }
    if (retryRecent) {
      ref.invalidate(recentTracksProvider);
    }
    if (retryPlaylists) {
      final playlistsAsync = ref.read(playlistsProvider);
      if (playlistsAsync.hasError || !playlistsAsync.hasValue) {
        _loadedPlaylistsSignature = null;
        ref.invalidate(playlistsProvider);
      } else {
        unawaited(
          _ensureLocalPlaylistTracks(playlistsAsync.value!, force: true),
        );
      }
    }
  }

  List<Track> _buildEpisodeTracks(BvidLookupResult result) {
    final base = result.track;
    final pages = result.pages;
    final totalPages = pages.length > 1 ? pages.length : base.pageCount;
    return <Track>[
      for (final page in pages)
        Track(
          id: TrackId(bvid: base.id.bvid, cid: page.cid),
          title: base.title,
          artist: base.artist,
          durationSecs: page.durationSecs,
          coverUrl: base.coverUrl,
          pageCount: totalPages,
          partTitle: page.part_.trim().isNotEmpty ? page.part_.trim() : null,
        ),
    ];
  }

  (List<Track>, int) _mergeUniqueTracks(
    List<Track> existing,
    List<Track> incoming,
  ) {
    final seen = <String>{
      for (final track in existing) trackIdKey(track.id),
    };
    final merged = <Track>[...existing];
    var added = 0;
    for (final track in incoming) {
      if (seen.add(trackIdKey(track.id))) {
        merged.add(track);
        added++;
      }
    }
    return (merged, added);
  }

  (List<BiliCollection>, int) _mergeUniqueCollections(
    List<BiliCollection> existing,
    List<BiliCollection> incoming,
  ) {
    final seen = <String>{
      for (final col in existing) col.id,
    };
    final merged = <BiliCollection>[...existing];
    var added = 0;
    for (final col in incoming) {
      if (seen.add(col.id)) {
        merged.add(col);
        added++;
      }
    }
    return (merged, added);
  }

  Future<void> _executeQuery(String raw) async {
    final trimmed = raw.trim();
    final seq = ++_searchSeq;

    if (trimmed.isEmpty) {
      setState(() {
        _activeRawQuery = '';
        _videosLoadedKeyword = '';
        _activeKeyword = '';
        _activeBvid = null;
        _isLoading = false;
        _isLoadingMore = false;
        _hasMore = false;
        _currentPage = 1;
        _error = null;
        _results = const <Track>[];
        _lookupResult = null;
        _episodes = const <Track>[];
      });
      return;
    }

    final bvid = extractBvid(trimmed);
    setState(() {
      _activeRawQuery = trimmed;
      _videosLoadedKeyword = trimmed;
      _activeKeyword = bvid == null ? trimmed : '';
      _activeBvid = bvid;
      _isLoading = true;
      _isLoadingMore = false;
      _hasMore = false;
      _currentPage = 1;
      _error = null;
      _results = const <Track>[];
      _lookupResult = null;
      _episodes = const <Track>[];
    });

    final session = ref.read(bridgeSessionProvider);
    try {
      if (bvid != null) {
        final lookup = await session.lookupBvid(bvid);
        if (!mounted || seq != _searchSeq) {
          return;
        }
        setState(() {
          _lookupResult = lookup;
          _episodes = _buildEpisodeTracks(lookup);
          _isLoading = false;
        });
      } else {
        final tracks = await session.searchTracks(trimmed, page: 1);
        if (!mounted || seq != _searchSeq) {
          return;
        }
        final (uniqueTracks, _) = _mergeUniqueTracks(const <Track>[], tracks);
        setState(() {
          _results = uniqueTracks;
          _currentPage = 1;
          _hasMore = uniqueTracks.isNotEmpty;
          _isLoading = false;
        });
      }
    } on Object catch (error) {
      if (!mounted || seq != _searchSeq) {
        return;
      }
      setState(() {
        _error = error;
        _isLoading = false;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_isLoading ||
        _isLoadingMore ||
        !_hasMore ||
        _activeBvid != null ||
        _activeKeyword.isEmpty) {
      return;
    }

    final seq = _searchSeq;
    final nextPage = _currentPage + 1;
    final keyword = _activeKeyword;
    final session = ref.read(bridgeSessionProvider);

    setState(() => _isLoadingMore = true);
    try {
      final pageItems = await session.searchTracks(keyword, page: nextPage);
      if (!mounted || seq != _searchSeq) {
        return;
      }
      final (merged, added) = _mergeUniqueTracks(_results, pageItems);
      if (added == 0) {
        setState(() {
          _hasMore = false;
          _isLoadingMore = false;
        });
        return;
      }
      setState(() {
        _results = merged;
        _currentPage = nextPage;
        _isLoadingMore = false;
      });
    } on Object catch (error) {
      if (!mounted || seq != _searchSeq) {
        return;
      }
      setState(() => _isLoadingMore = false);
      _reportError(error);
    }
  }

  Future<void> _executeCollectionSearch(String raw) async {
    final trimmed = raw.trim();
    final seq = ++_collectionsSeq;

    if (trimmed.isEmpty) {
      setState(() {
        _collectionsLoadedKeyword = '';
        _collectionsLoading = false;
        _collectionsLoadingMore = false;
        _collectionsHasMore = false;
        _collectionsPage = 1;
        _collectionsError = null;
        _collectionResults = const <BiliCollection>[];
        _expandedCollectionIds.clear();
      });
      return;
    }

    setState(() {
      _collectionsLoadedKeyword = trimmed;
      _collectionsLoading = true;
      _collectionsLoadingMore = false;
      _collectionsHasMore = false;
      _collectionsPage = 1;
      _collectionsError = null;
      _collectionResults = const <BiliCollection>[];
      _expandedCollectionIds.clear();
    });

    final session = ref.read(bridgeSessionProvider);
    try {
      final items = await session.searchCollections(trimmed, page: 1);
      if (!mounted || seq != _collectionsSeq) {
        return;
      }
      final (unique, _) = _mergeUniqueCollections(
        const <BiliCollection>[],
        items,
      );
      setState(() {
        _collectionResults = unique;
        _collectionsPage = 1;
        _collectionsHasMore = unique.isNotEmpty;
        _collectionsLoading = false;
      });
    } on Object catch (error) {
      if (!mounted || seq != _collectionsSeq) {
        return;
      }
      setState(() {
        _collectionsError = error;
        _collectionsLoading = false;
      });
    }
  }

  Future<void> _loadMoreCollections() async {
    if (_collectionsLoading ||
        _collectionsLoadingMore ||
        !_collectionsHasMore ||
        _collectionsLoadedKeyword.isEmpty) {
      return;
    }

    final seq = _collectionsSeq;
    final nextPage = _collectionsPage + 1;
    final keyword = _collectionsLoadedKeyword;
    final session = ref.read(bridgeSessionProvider);

    setState(() => _collectionsLoadingMore = true);
    try {
      final nextBatch = await session.searchCollections(
        keyword,
        page: nextPage,
      );
      if (!mounted || seq != _collectionsSeq) {
        return;
      }
      final (merged, added) = _mergeUniqueCollections(
        _collectionResults,
        nextBatch,
      );
      if (added == 0) {
        setState(() {
          _collectionsHasMore = false;
          _collectionsLoadingMore = false;
        });
        return;
      }
      setState(() {
        _collectionResults = merged;
        _collectionsPage = nextPage;
        _collectionsLoadingMore = false;
      });
    } on Object catch (error) {
      if (!mounted || seq != _collectionsSeq) {
        return;
      }
      setState(() => _collectionsLoadingMore = false);
      _reportError(error);
    }
  }

  Future<void> _toggleSaveCollection(BiliCollection collection) async {
    if (_savingCollectionIds.contains(collection.id)) {
      return;
    }
    setState(() => _savingCollectionIds.add(collection.id));
    try {
      await ref
          .read(savedCollectionsProvider.notifier)
          .toggleSavedCollection(collection);
    } on Object catch (error) {
      _reportError(error);
    } finally {
      if (mounted) {
        setState(() => _savingCollectionIds.remove(collection.id));
      }
    }
  }

  void _toggleExpandCollection(String collectionId) {
    setState(() {
      if (!_expandedCollectionIds.remove(collectionId)) {
        _expandedCollectionIds.add(collectionId);
      }
    });
  }

  void _reportError(Object error) {
    if (!mounted) {
      return;
    }
    final l10n = AppLocalizations.of(context);
    ref
        .read(localToastProvider.notifier)
        .showError(formatCommandError(l10n, error));
  }

  Future<void> _playTrack(Track track) async {
    try {
      await ref.read(bridgeSessionProvider).playTrack(track);
    } on Object catch (error) {
      _reportError(error);
    }
  }

  Future<void> _playQueue(List<Track> tracks, {required int startIndex}) async {
    if (tracks.isEmpty) {
      return;
    }
    try {
      await ref
          .read(bridgeSessionProvider)
          .playQueue(tracks, startIndex: startIndex);
    } on Object catch (error) {
      _reportError(error);
    }
  }

  Future<void> _enqueue(Track track) async {
    try {
      await ref.read(bridgeSessionProvider).enqueueTrack(track);
    } on Object catch (error) {
      _reportError(error);
    }
  }

  Future<void> _toggleLike(Track track) async {
    try {
      await ref.read(likedTracksProvider.notifier).toggleLike(track);
    } on Object catch (error) {
      _reportError(error);
    }
  }

  Future<void> _openAddToPlaylist(Track track) async {
    await AddToPlaylistDialog.show(context, track: track);
  }

  String _formatSearchError(AppLocalizations l10n, Object error) {
    if (error is BridgeError && error.message.trim().isNotEmpty) {
      return l10n.errorWithDetail(error.message.trim());
    }
    return l10n.searchError;
  }

  String? _currentTrackKey(QueueSnapshot? queue) {
    if (queue == null) {
      return null;
    }
    final idx = queue.currentIndex?.toInt();
    if (idx == null || idx < 0 || idx >= queue.items.length) {
      return null;
    }
    return trackIdKey(queue.items[idx].id);
  }

  bool _isTrackPlaying(
    String? currentKey,
    PlaybackState? playback,
    Track track,
  ) {
    if (currentKey == null || currentKey != trackIdKey(track.id)) {
      return false;
    }
    return playback != null &&
        playback != PlaybackState.idle &&
        playback != PlaybackState.failed;
  }

  List<Track> _filterLocalTracks(
    List<Track> liked,
    List<Track> recent,
    List<Track> playlistTracks,
    String needle,
  ) {
    final normalized = needle.trim().toLowerCase();
    if (normalized.isEmpty) {
      return const <Track>[];
    }
    final seen = <String>{};
    final matches = <Track>[];
    for (final track in <Track>[...liked, ...recent, ...playlistTracks]) {
      if (!seen.add(trackIdKey(track.id))) {
        continue;
      }
      final titleMatch = track.title.toLowerCase().contains(normalized);
      final artistMatch = track.artist.name.toLowerCase().contains(normalized);
      final partMatch =
          track.partTitle?.toLowerCase().contains(normalized) ?? false;
      final bvidMatch = track.id.bvid.toLowerCase().contains(normalized);
      if (titleMatch || artistMatch || partMatch || bvidMatch) {
        matches.add(track);
      }
    }
    return matches;
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<List<Playlist>>>(playlistsProvider, (_, next) {
      if (_mode == _SearchMode.local && next.hasValue) {
        unawaited(_ensureLocalPlaylistTracks(next.value!));
      }
    });

    final tokens = BiliBeatsTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final shellInsets = BiliBeatsShellInsets.of(context);
    final queue = ref.watch(queueSnapshotProvider).value;
    final playback = ref.watch(engineStatesProvider).value?.playback;
    final likedIds = ref.watch(likedIdsProvider);
    final currentKey = _currentTrackKey(queue);

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 760;
        final horizontalPadding = isCompact ? tokens.spaceLg : tokens.spaceXl;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: EdgeInsets.fromLTRB(
                horizontalPadding,
                tokens.spaceMd + shellInsets.top,
                horizontalPadding,
                tokens.spaceSm,
              ),
              child: Align(
                alignment: Alignment.centerLeft,
                child: _SearchModeBar(
                  activeMode: _mode,
                  tokens: tokens,
                  l10n: l10n,
                  onSelect: _selectMode,
                ),
              ),
            ),
            Expanded(
              child: switch (_mode) {
                _SearchMode.videos => _buildVideosTab(
                  context: context,
                  tokens: tokens,
                  l10n: l10n,
                  currentKey: currentKey,
                  playback: playback,
                  likedIds: likedIds,
                  horizontalPadding: horizontalPadding,
                  bottomInset: shellInsets.bottom,
                  isCompact: isCompact,
                ),
                _SearchMode.collections => _buildCollectionsTab(
                  context: context,
                  tokens: tokens,
                  l10n: l10n,
                  currentKey: currentKey,
                  playback: playback,
                  likedIds: likedIds,
                  horizontalPadding: horizontalPadding,
                  bottomInset: shellInsets.bottom,
                  isCompact: isCompact,
                ),
                _SearchMode.local => _buildLocalTab(
                  context: context,
                  tokens: tokens,
                  l10n: l10n,
                  currentKey: currentKey,
                  playback: playback,
                  likedIds: likedIds,
                  horizontalPadding: horizontalPadding,
                  bottomInset: shellInsets.bottom,
                ),
              },
            ),
          ],
        );
      },
    );
  }

  Widget _buildVideosTab({
    required BuildContext context,
    required BiliBeatsTokens tokens,
    required AppLocalizations l10n,
    required String? currentKey,
    required PlaybackState? playback,
    required Set<String> likedIds,
    required double horizontalPadding,
    required double bottomInset,
    required bool isCompact,
  }) {
    if (_activeRawQuery.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: _SearchEmptyPrompt(tokens: tokens, l10n: l10n),
      );
    }

    if (_isLoading) {
      return Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: _SearchLoadingState(
          tokens: tokens,
          message: _activeBvid != null ? l10n.searchBvidDetected : l10n.loading,
        ),
      );
    }

    if (_error != null) {
      return Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: _SearchErrorState(
          tokens: tokens,
          l10n: l10n,
          retryKey: SearchPage.retryButtonKey,
          message: _formatSearchError(l10n, _error!),
          onRetry: () => unawaited(_executeQuery(_activeRawQuery)),
        ),
      );
    }

    if (_lookupResult != null) {
      return _buildBvLookupView(
        context: context,
        tokens: tokens,
        l10n: l10n,
        result: _lookupResult!,
        episodes: _episodes,
        currentKey: currentKey,
        playback: playback,
        likedIds: likedIds,
        horizontalPadding: horizontalPadding,
        bottomInset: bottomInset,
        isCompact: isCompact,
      );
    }

    if (_results.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: _SearchNoResultsState(
          tokens: tokens,
          l10n: l10n,
          title: l10n.searchNoResults,
          query: _activeRawQuery,
        ),
      );
    }

    return _buildKeywordResultsView(
      context: context,
      tokens: tokens,
      l10n: l10n,
      currentKey: currentKey,
      playback: playback,
      likedIds: likedIds,
      horizontalPadding: horizontalPadding,
      bottomInset: bottomInset,
    );
  }

  Widget _buildCollectionsTab({
    required BuildContext context,
    required BiliBeatsTokens tokens,
    required AppLocalizations l10n,
    required String? currentKey,
    required PlaybackState? playback,
    required Set<String> likedIds,
    required double horizontalPadding,
    required double bottomInset,
    required bool isCompact,
  }) {
    if (_activeRawQuery.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: _SearchSimplePrompt(
          tokens: tokens,
          icon: Icons.video_collection_outlined,
          title: l10n.searchTabCollections,
          message: l10n.searchCollectionsEmpty,
        ),
      );
    }

    if (_collectionsLoading) {
      return Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: _SearchLoadingState(tokens: tokens, message: l10n.loading),
      );
    }

    if (_collectionsError != null) {
      return Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: _SearchErrorState(
          tokens: tokens,
          l10n: l10n,
          retryKey: SearchPage.collectionsRetryKey,
          message: _formatSearchError(l10n, _collectionsError!),
          onRetry: () => unawaited(_executeCollectionSearch(_activeRawQuery)),
        ),
      );
    }

    if (_collectionResults.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: _SearchNoResultsState(
          tokens: tokens,
          l10n: l10n,
          title: l10n.searchCollectionsNoResults,
          query: _activeRawQuery,
        ),
      );
    }

    final savedItems = ref.watch(savedCollectionsProvider).value;
    final savedIds = <String>{
      if (savedItems != null)
        for (final item in savedItems) item.id,
    };

    return CustomScrollView(
      slivers: <Widget>[
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            horizontalPadding,
            tokens.spaceSm,
            horizontalPadding,
            tokens.spaceMd,
          ),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  _activeRawQuery,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.headlineMedium,
                ),
                SizedBox(height: tokens.spaceXs),
                Text(
                  l10n.searchCollectionsCount(_collectionResults.length),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
          sliver: SliverList.separated(
            itemCount: _collectionResults.length,
            separatorBuilder: (_, _) => SizedBox(height: tokens.spaceMd),
            itemBuilder: (context, index) {
              final collection = _collectionResults[index];
              final isExpanded = _expandedCollectionIds.contains(collection.id);
              final isSaved = savedIds.contains(collection.id);
              final isSaving = _savingCollectionIds.contains(collection.id);

              return _CollectionCard(
                key: SearchPage.collectionCardKey(index),
                index: index,
                collection: collection,
                isExpanded: isExpanded,
                isSaved: isSaved,
                isSaving: isSaving,
                isCompact: isCompact,
                currentKey: currentKey,
                playback: playback,
                likedIds: likedIds,
                tokens: tokens,
                l10n: l10n,
                isTrackPlaying: _isTrackPlaying,
                onToggleExpand: () => _toggleExpandCollection(collection.id),
                onPlayAll: () => unawaited(
                  _playQueue(collection.tracks, startIndex: 0),
                ),
                onPlayTrack: (trackIdx) => unawaited(
                  _playQueue(collection.tracks, startIndex: trackIdx),
                ),
                onToggleSave: () =>
                    unawaited(_toggleSaveCollection(collection)),
                onEnqueue: (track) => unawaited(_enqueue(track)),
                onAddToPlaylist: (track) => unawaited(_openAddToPlaylist(track)),
                onToggleLike: (track) => unawaited(_toggleLike(track)),
              );
            },
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            horizontalPadding,
            tokens.spaceLg,
            horizontalPadding,
            tokens.spaceXl + bottomInset,
          ),
          sliver: SliverToBoxAdapter(
            child: _collectionsHasMore
                ? Center(
                    child: OutlinedButton(
                      key: SearchPage.collectionsLoadMoreKey,
                      onPressed: _collectionsLoadingMore
                          ? null
                          : () => unawaited(_loadMoreCollections()),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: tokens.textPrimary,
                        side: BorderSide(color: tokens.hairline),
                        backgroundColor: tokens.bgSurface,
                        padding: EdgeInsets.symmetric(
                          horizontal: tokens.spaceXl,
                          vertical: tokens.spaceMd,
                        ),
                        shape: const StadiumBorder(),
                      ),
                      child: _collectionsLoadingMore
                          ? Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: tokens.accent,
                                  ),
                                ),
                                SizedBox(width: tokens.spaceSm),
                                Text(l10n.loading),
                              ],
                            )
                          : Text(l10n.searchLoadMore),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ),
      ],
    );
  }

  Widget _buildLocalTab({
    required BuildContext context,
    required BiliBeatsTokens tokens,
    required AppLocalizations l10n,
    required String? currentKey,
    required PlaybackState? playback,
    required Set<String> likedIds,
    required double horizontalPadding,
    required double bottomInset,
  }) {
    final likedAsync = ref.watch(likedTracksProvider);
    final recentAsync = ref.watch(recentTracksProvider);
    final playlistsAsync = ref.watch(playlistsProvider);
    final likedHasError = likedAsync.hasError;
    final recentHasError = recentAsync.hasError;
    final playlistsHasError =
        playlistsAsync.hasError || _localPlaylistsError != null;
    final anyError = likedHasError || recentHasError || playlistsHasError;
    final allErrored = likedHasError && recentHasError && playlistsHasError;
    final firstError =
        likedAsync.error ??
        recentAsync.error ??
        playlistsAsync.error ??
        _localPlaylistsError;
    final hasAnyData =
        likedAsync.hasValue ||
        recentAsync.hasValue ||
        _playlistTracks.isNotEmpty;
    final anyLoading =
        likedAsync.isLoading ||
        recentAsync.isLoading ||
        playlistsAsync.isLoading ||
        _localPlaylistsLoading;
    final filterQuery = _localFilterController.text;
    final onPrimary = Theme.of(context).colorScheme.onPrimary;

    final likedTracks = likedAsync.value ?? const <Track>[];
    final recentTracks = recentAsync.value ?? const <Track>[];
    final filtered = _filterLocalTracks(
      likedTracks,
      recentTracks,
      _playlistTracks,
      filterQuery,
    );

    void onRetryLocal() => _retryLocalSources(
      retryLiked: likedHasError,
      retryRecent: recentHasError,
      retryPlaylists: playlistsHasError,
    );

    Widget content;
    if (!hasAnyData && anyLoading) {
      content = Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: _SearchLoadingState(tokens: tokens, message: l10n.loading),
      );
    } else if (!hasAnyData && allErrored && firstError != null) {
      content = Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: _SearchErrorState(
          tokens: tokens,
          l10n: l10n,
          retryKey: SearchPage.localRetryKey,
          message: _formatSearchError(l10n, firstError),
          onRetry: onRetryLocal,
        ),
      );
    } else if (filterQuery.trim().isEmpty) {
      content = Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: _SearchSimplePrompt(
          tokens: tokens,
          icon: Icons.library_music_outlined,
          title: l10n.searchTabLocal,
          message: l10n.searchLocalEmpty,
        ),
      );
    } else if (filtered.isEmpty) {
      content = Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: _SearchNoResultsState(
          tokens: tokens,
          l10n: l10n,
          title: l10n.searchLocalNoResults,
          query: filterQuery.trim(),
        ),
      );
    } else {
      content = CustomScrollView(
        slivers: <Widget>[
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              horizontalPadding,
              tokens.spaceSm,
              horizontalPadding,
              tokens.spaceSm,
            ),
            sliver: SliverToBoxAdapter(
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      l10n.searchLocalCount(filtered.length),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  FilledButton.icon(
                    key: SearchPage.localPlayAllKey,
                    onPressed: () =>
                        unawaited(_playQueue(filtered, startIndex: 0)),
                    style: FilledButton.styleFrom(
                      backgroundColor: tokens.accent,
                      foregroundColor: onPrimary,
                      padding: EdgeInsets.symmetric(
                        horizontal: tokens.spaceLg,
                        vertical: tokens.spaceSm,
                      ),
                      shape: const StadiumBorder(),
                    ),
                    icon: const Icon(Icons.play_arrow_rounded, size: 18),
                    label: Text(l10n.searchPlayAll),
                  ),
                ],
              ),
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              horizontalPadding,
              0,
              horizontalPadding,
              tokens.spaceXl + bottomInset,
            ),
            sliver: SliverList.separated(
              itemCount: filtered.length,
              separatorBuilder: (_, _) => Divider(
                height: 1,
                indent: 48,
                color: tokens.hairline,
              ),
              itemBuilder: (context, index) {
                final track = filtered[index];
                return TrackRow(
                  key: SearchPage.localRowKey(index),
                  track: track,
                  index: index + 1,
                  isPlaying: _isTrackPlaying(currentKey, playback, track),
                  isLiked: likedIds.contains(trackIdKey(track.id)),
                  onPlay: () =>
                      unawaited(_playQueue(filtered, startIndex: index)),
                  onToggleLike: () => unawaited(_toggleLike(track)),
                  onEnqueue: () => unawaited(_enqueue(track)),
                  onAddToPlaylist: () => unawaited(_openAddToPlaylist(track)),
                );
              },
            ),
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: EdgeInsets.fromLTRB(
            horizontalPadding,
            tokens.spaceSm,
            horizontalPadding,
            tokens.spaceSm,
          ),
          child: SizedBox(
            height: 38,
            child: TextField(
              key: SearchPage.localFilterFieldKey,
              controller: _localFilterController,
              onChanged: (_) => setState(() {}),
              style: TextStyle(fontSize: 13, color: tokens.textPrimary),
              decoration: InputDecoration(
                hintText: l10n.searchLocalHint,
                prefixIcon: Icon(
                  Icons.filter_list_rounded,
                  size: 18,
                  color: tokens.textTertiary,
                ),
                prefixIconConstraints: const BoxConstraints(
                  minWidth: 38,
                  minHeight: 38,
                ),
                suffixIcon: filterQuery.isEmpty
                    ? null
                    : IconButton(
                        tooltip: l10n.searchLocalClear,
                        onPressed: () {
                          _localFilterController.clear();
                          setState(() {});
                        },
                        iconSize: 16,
                        constraints: const BoxConstraints.tightFor(
                          width: 32,
                          height: 32,
                        ),
                        padding: EdgeInsets.zero,
                        icon: const Icon(Icons.close_rounded),
                      ),
              ),
            ),
          ),
        ),
        if (anyError && (hasAnyData || !allErrored) && firstError != null)
          Padding(
            padding: EdgeInsets.fromLTRB(
              horizontalPadding,
              0,
              horizontalPadding,
              tokens.spaceSm,
            ),
            child: _LocalErrorBanner(
              key: SearchPage.localPartialErrorKey,
              tokens: tokens,
              l10n: l10n,
              detail: firstError is BridgeError &&
                      firstError.message.trim().isNotEmpty
                  ? firstError.message.trim()
                  : l10n.errorGeneric,
              onRetry: onRetryLocal,
            ),
          ),
        Expanded(child: content),
      ],
    );
  }

  Widget _buildBvLookupView({
    required BuildContext context,
    required BiliBeatsTokens tokens,
    required AppLocalizations l10n,
    required BvidLookupResult result,
    required List<Track> episodes,
    required String? currentKey,
    required PlaybackState? playback,
    required Set<String> likedIds,
    required double horizontalPadding,
    required double bottomInset,
    required bool isCompact,
  }) {
    final isMultiP = result.pages.length > 1;
    final heroTrack = isMultiP ? episodes.first : result.track;
    final isHeroLiked = likedIds.contains(trackIdKey(heroTrack.id));

    return CustomScrollView(
      slivers: <Widget>[
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            horizontalPadding,
            tokens.spaceSm,
            horizontalPadding,
            tokens.spaceLg + (isMultiP ? 0 : bottomInset),
          ),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(
                  l10n.searchTitle,
                  style: Theme.of(context).textTheme.headlineMedium,
                ),
                SizedBox(height: tokens.spaceLg),
                _BvHeroCard(
                  tokens: tokens,
                  l10n: l10n,
                  track: result.track,
                  pageCount: result.pages.length,
                  isMultiP: isMultiP,
                  isLiked: isHeroLiked,
                  isCompact: isCompact,
                  onPlay: () {
                    if (isMultiP) {
                      unawaited(_playQueue(episodes, startIndex: 0));
                    } else {
                      unawaited(_playTrack(result.track));
                    }
                  },
                  onEnqueue: () => unawaited(_enqueue(heroTrack)),
                  onAddToPlaylist: () =>
                      unawaited(_openAddToPlaylist(heroTrack)),
                  onToggleLike: () => unawaited(_toggleLike(heroTrack)),
                ),
                if (isMultiP) ...<Widget>[
                  SizedBox(height: tokens.spaceXl),
                  Row(
                    children: <Widget>[
                      Flexible(
                        child: Text(
                          l10n.searchLookupPages,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                      SizedBox(width: tokens.spaceSm),
                      _PillBadge(
                        tokens: tokens,
                        label: l10n.searchPartCount(result.pages.length),
                      ),
                    ],
                  ),
                  SizedBox(height: tokens.spaceSm),
                ],
              ],
            ),
          ),
        ),
        if (isMultiP)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              horizontalPadding,
              0,
              horizontalPadding,
              tokens.spaceXl + bottomInset,
            ),
            sliver: SliverList.separated(
              itemCount: result.pages.length,
              separatorBuilder: (_, _) => SizedBox(height: tokens.spaceXs),
              itemBuilder: (context, index) {
                final page = result.pages[index];
                final episode = episodes[index];
                final rawPart = page.part_.trim();
                final partLabel = rawPart.isNotEmpty
                    ? rawPart
                    : result.track.title;
                return _EpisodeRow(
                  key: SearchPage.episodeRowKey(index),
                  index: index,
                  pageNumber: page.page,
                  title: l10n.searchPageItem(page.page, partLabel),
                  durationSecs: page.durationSecs.toInt(),
                  isPlaying: _isTrackPlaying(currentKey, playback, episode),
                  isLiked: likedIds.contains(trackIdKey(episode.id)),
                  tokens: tokens,
                  l10n: l10n,
                  onPlay: () =>
                      unawaited(_playQueue(episodes, startIndex: index)),
                  onEnqueue: () => unawaited(_enqueue(episode)),
                  onAddToPlaylist: () => unawaited(_openAddToPlaylist(episode)),
                  onToggleLike: () => unawaited(_toggleLike(episode)),
                );
              },
            ),
          ),
      ],
    );
  }

  Widget _buildKeywordResultsView({
    required BuildContext context,
    required BiliBeatsTokens tokens,
    required AppLocalizations l10n,
    required String? currentKey,
    required PlaybackState? playback,
    required Set<String> likedIds,
    required double horizontalPadding,
    required double bottomInset,
  }) {
    final onPrimary = Theme.of(context).colorScheme.onPrimary;

    return CustomScrollView(
      slivers: <Widget>[
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            horizontalPadding,
            tokens.spaceSm,
            horizontalPadding,
            tokens.spaceMd,
          ),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            _activeRawQuery,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.headlineMedium,
                          ),
                          SizedBox(height: tokens.spaceXs),
                          Text(
                            l10n.searchResultsCount(_results.length),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    SizedBox(width: tokens.spaceMd),
                    FilledButton.icon(
                      key: SearchPage.playAllButtonKey,
                      onPressed: () =>
                          unawaited(_playQueue(_results, startIndex: 0)),
                      style: FilledButton.styleFrom(
                        backgroundColor: tokens.accent,
                        foregroundColor: onPrimary,
                        padding: EdgeInsets.symmetric(
                          horizontal: tokens.spaceLg,
                          vertical: tokens.spaceSm,
                        ),
                        shape: const StadiumBorder(),
                      ),
                      icon: const Icon(Icons.play_arrow_rounded, size: 18),
                      label: Text(l10n.searchPlayAll),
                    ),
                  ],
                ),
                SizedBox(height: tokens.spaceMd),
                Divider(height: 1, color: tokens.hairline),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
          sliver: SliverList.separated(
            itemCount: _results.length,
            separatorBuilder: (_, _) => Divider(
              height: 1,
              indent: 48,
              color: tokens.hairline,
            ),
            itemBuilder: (context, index) {
              final track = _results[index];
              return TrackRow(
                key: SearchPage.resultRowKey(index),
                track: track,
                index: index + 1,
                isPlaying: _isTrackPlaying(currentKey, playback, track),
                isLiked: likedIds.contains(trackIdKey(track.id)),
                onPlay: () =>
                    unawaited(_playQueue(_results, startIndex: index)),
                onToggleLike: () => unawaited(_toggleLike(track)),
                onEnqueue: () => unawaited(_enqueue(track)),
                onAddToPlaylist: () => unawaited(_openAddToPlaylist(track)),
              );
            },
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            horizontalPadding,
            tokens.spaceLg,
            horizontalPadding,
            tokens.spaceXl + bottomInset,
          ),
          sliver: SliverToBoxAdapter(
            child: _hasMore
                ? Center(
                    child: OutlinedButton(
                      key: SearchPage.loadMoreButtonKey,
                      onPressed: _isLoadingMore
                          ? null
                          : () => unawaited(_loadMore()),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: tokens.textPrimary,
                        side: BorderSide(color: tokens.hairline),
                        backgroundColor: tokens.bgSurface,
                        padding: EdgeInsets.symmetric(
                          horizontal: tokens.spaceXl,
                          vertical: tokens.spaceMd,
                        ),
                        shape: const StadiumBorder(),
                      ),
                      child: _isLoadingMore
                          ? Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: tokens.accent,
                                  ),
                                ),
                                SizedBox(width: tokens.spaceSm),
                                Text(l10n.loading),
                              ],
                            )
                          : Text(l10n.searchLoadMore),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ),
      ],
    );
  }
}

class _SearchModeBar extends StatelessWidget {
  const _SearchModeBar({
    required this.activeMode,
    required this.tokens,
    required this.l10n,
    required this.onSelect,
  });

  final _SearchMode activeMode;
  final BiliBeatsTokens tokens;
  final AppLocalizations l10n;
  final ValueChanged<_SearchMode> onSelect;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: tokens.bgSurface,
        borderRadius: BiliBeatsRadii.borderPill,
        border: Border.all(color: tokens.hairline),
      ),
      child: Wrap(
        spacing: 2,
        runSpacing: 2,
        children: <Widget>[
          _ModePill(
            key: SearchPage.videosTabKey,
            icon: Icons.music_video_rounded,
            label: l10n.searchTabVideos,
            selected: activeMode == _SearchMode.videos,
            tokens: tokens,
            onTap: () => onSelect(_SearchMode.videos),
          ),
          _ModePill(
            key: SearchPage.collectionsTabKey,
            icon: Icons.video_collection_rounded,
            label: l10n.searchTabCollections,
            selected: activeMode == _SearchMode.collections,
            tokens: tokens,
            onTap: () => onSelect(_SearchMode.collections),
          ),
          _ModePill(
            key: SearchPage.localTabKey,
            icon: Icons.library_music_rounded,
            label: l10n.searchTabLocal,
            selected: activeMode == _SearchMode.local,
            tokens: tokens,
            onTap: () => onSelect(_SearchMode.local),
          ),
        ],
      ),
    );
  }
}

class _ModePill extends StatelessWidget {
  const _ModePill({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.tokens,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final BiliBeatsTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? tokens.accentSoft : Colors.transparent,
      borderRadius: BiliBeatsRadii.borderPill,
      child: InkWell(
        onTap: onTap,
        borderRadius: BiliBeatsRadii.borderPill,
        hoverColor: selected ? tokens.accentSoft : tokens.hoverOverlay,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: tokens.spaceMd,
            vertical: 6,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                icon,
                size: 15,
                color: selected ? tokens.accent : tokens.textSecondary,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: tokens.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CollectionCard extends StatelessWidget {
  const _CollectionCard({
    super.key,
    required this.index,
    required this.collection,
    required this.isExpanded,
    required this.isSaved,
    required this.isSaving,
    required this.isCompact,
    required this.currentKey,
    required this.playback,
    required this.likedIds,
    required this.tokens,
    required this.l10n,
    required this.isTrackPlaying,
    required this.onToggleExpand,
    required this.onPlayAll,
    required this.onPlayTrack,
    required this.onToggleSave,
    required this.onEnqueue,
    required this.onAddToPlaylist,
    required this.onToggleLike,
  });

  final int index;
  final BiliCollection collection;
  final bool isExpanded;
  final bool isSaved;
  final bool isSaving;
  final bool isCompact;
  final String? currentKey;
  final PlaybackState? playback;
  final Set<String> likedIds;
  final BiliBeatsTokens tokens;
  final AppLocalizations l10n;
  final bool Function(String? currentKey, PlaybackState? playback, Track track)
  isTrackPlaying;
  final VoidCallback onToggleExpand;
  final VoidCallback onPlayAll;
  final ValueChanged<int> onPlayTrack;
  final VoidCallback onToggleSave;
  final ValueChanged<Track> onEnqueue;
  final ValueChanged<Track> onAddToPlaylist;
  final ValueChanged<Track> onToggleLike;

  @override
  Widget build(BuildContext context) {
    final onPrimary = Theme.of(context).colorScheme.onPrimary;
    final kindLabel = switch (collection.kind) {
      CollectionKind.ugcSeason => l10n.searchCollectionKindSeason,
      CollectionKind.multiP => l10n.searchCollectionKindMultiP,
    };
    final hasTracks = collection.tracks.isNotEmpty;

    return Container(
      decoration: BoxDecoration(
        color: tokens.bgSurface,
        borderRadius: BorderRadius.circular(tokens.radiusLg),
        border: Border.all(color: tokens.hairline),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: EdgeInsets.all(tokens.spaceLg),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                ArtworkImage(
                  url: collection.coverUrl,
                  size: isCompact ? 64 : 80,
                  borderRadius: tokens.radiusMd,
                  placeholderIcon: Icons.video_collection_rounded,
                ),
                SizedBox(width: tokens.spaceMd),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Wrap(
                        spacing: tokens.spaceSm,
                        runSpacing: tokens.spaceXs,
                        children: <Widget>[
                          _PillBadge(
                            tokens: tokens,
                            label: kindLabel,
                            highlight: true,
                          ),
                          _PillBadge(
                            tokens: tokens,
                            label: l10n.searchCollectionTrackCount(
                              collection.tracks.length,
                            ),
                          ),
                        ],
                      ),
                      SizedBox(height: tokens.spaceXs),
                      Text(
                        collection.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      if (collection.owner.name.trim().isNotEmpty) ...<Widget>[
                        const SizedBox(height: 2),
                        Text(
                          collection.owner.name.trim(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                      SizedBox(height: tokens.spaceMd),
                      Wrap(
                        spacing: tokens.spaceSm,
                        runSpacing: tokens.spaceSm,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: <Widget>[
                          FilledButton.icon(
                            key: SearchPage.collectionPlayAllKey(index),
                            onPressed: hasTracks ? onPlayAll : null,
                            style: FilledButton.styleFrom(
                              backgroundColor: tokens.accent,
                              foregroundColor: onPrimary,
                              disabledBackgroundColor: tokens.bgElevated,
                              disabledForegroundColor: tokens.textTertiary,
                              padding: EdgeInsets.symmetric(
                                horizontal: tokens.spaceMd,
                                vertical: tokens.spaceSm,
                              ),
                              shape: const StadiumBorder(),
                            ),
                            icon: const Icon(
                              Icons.play_arrow_rounded,
                              size: 17,
                            ),
                            label: Text(l10n.searchPlayAll),
                          ),
                          OutlinedButton.icon(
                            key: SearchPage.collectionSaveKey(index),
                            onPressed: isSaving ? null : onToggleSave,
                            style: OutlinedButton.styleFrom(
                              foregroundColor: isSaved
                                  ? tokens.accent
                                  : tokens.textPrimary,
                              side: BorderSide(
                                color: isSaved ? tokens.accent : tokens.hairline,
                              ),
                              backgroundColor: isSaved
                                  ? tokens.accentSoft
                                  : tokens.bgElevated,
                              padding: EdgeInsets.symmetric(
                                horizontal: tokens.spaceMd,
                                vertical: tokens.spaceSm,
                              ),
                              shape: const StadiumBorder(),
                            ),
                            icon: Icon(
                              isSaved
                                  ? Icons.bookmark_rounded
                                  : Icons.bookmark_border_rounded,
                              size: 16,
                            ),
                            label: Text(
                              isSaved
                                  ? l10n.searchCollectionSaved
                                  : l10n.searchCollectionSave,
                            ),
                          ),
                          TextButton.icon(
                            key: SearchPage.collectionExpandKey(index),
                            onPressed: onToggleExpand,
                            style: TextButton.styleFrom(
                              foregroundColor: tokens.textSecondary,
                              padding: EdgeInsets.symmetric(
                                horizontal: tokens.spaceSm,
                                vertical: tokens.spaceSm,
                              ),
                            ),
                            icon: Icon(
                              isExpanded
                                  ? Icons.expand_less_rounded
                                  : Icons.expand_more_rounded,
                              size: 18,
                            ),
                            label: Text(
                              isExpanded
                                  ? l10n.searchCollectionCollapse
                                  : l10n.searchCollectionExpand,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (isExpanded) ...<Widget>[
            Divider(height: 1, color: tokens.hairline),
            if (!hasTracks)
              Padding(
                padding: EdgeInsets.all(tokens.spaceLg),
                child: Text(
                  l10n.searchCollectionEmptyTracks,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              )
            else
              Column(
                children: <Widget>[
                  for (var i = 0; i < collection.tracks.length; i++) ...<Widget>[
                    if (i > 0)
                      Divider(
                        height: 1,
                        indent: 48,
                        color: tokens.hairline,
                      ),
                    TrackRow(
                      key: SearchPage.collectionTrackRowKey(index, i),
                      track: collection.tracks[i],
                      index: i + 1,
                      isPlaying: isTrackPlaying(
                        currentKey,
                        playback,
                        collection.tracks[i],
                      ),
                      isLiked: likedIds.contains(
                        trackIdKey(collection.tracks[i].id),
                      ),
                      onPlay: () => onPlayTrack(i),
                      onToggleLike: () => onToggleLike(collection.tracks[i]),
                      onEnqueue: () => onEnqueue(collection.tracks[i]),
                      onAddToPlaylist: () =>
                          onAddToPlaylist(collection.tracks[i]),
                    ),
                  ],
                ],
              ),
          ],
        ],
      ),
    );
  }
}

class _BvHeroCard extends StatelessWidget {
  const _BvHeroCard({
    required this.tokens,
    required this.l10n,
    required this.track,
    required this.pageCount,
    required this.isMultiP,
    required this.isLiked,
    required this.isCompact,
    required this.onPlay,
    required this.onEnqueue,
    required this.onAddToPlaylist,
    required this.onToggleLike,
  });

  final BiliBeatsTokens tokens;
  final AppLocalizations l10n;
  final Track track;
  final int pageCount;
  final bool isMultiP;
  final bool isLiked;
  final bool isCompact;
  final VoidCallback onPlay;
  final VoidCallback onEnqueue;
  final VoidCallback onAddToPlaylist;
  final VoidCallback onToggleLike;

  @override
  Widget build(BuildContext context) {
    final onPrimary = Theme.of(context).colorScheme.onPrimary;
    final artworkSize = isCompact ? 92.0 : 116.0;
    final metaParts = <String>[
      if (track.artist.name.trim().isNotEmpty) track.artist.name.trim(),
      formatDurationSecs(track.durationSecs.toInt()),
    ];

    return Container(
      key: SearchPage.bvHeroCardKey,
      padding: EdgeInsets.all(tokens.spaceLg),
      decoration: BoxDecoration(
        color: tokens.bgSurface,
        borderRadius: BorderRadius.circular(tokens.radiusLg),
        border: Border.all(color: tokens.hairline),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          ArtworkImage(
            url: track.coverUrl,
            size: artworkSize,
            borderRadius: tokens.radiusMd,
          ),
          SizedBox(width: tokens.spaceLg),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Wrap(
                  spacing: tokens.spaceSm,
                  runSpacing: tokens.spaceXs,
                  children: <Widget>[
                    _PillBadge(
                      tokens: tokens,
                      label: l10n.searchDirectLabel,
                      highlight: true,
                    ),
                    _PillBadge(
                      tokens: tokens,
                      label: track.id.bvid,
                    ),
                    if (isMultiP)
                      _PillBadge(
                        tokens: tokens,
                        label: l10n.searchPartCount(pageCount),
                      ),
                  ],
                ),
                SizedBox(height: tokens.spaceSm),
                Text(
                  track.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                SizedBox(height: tokens.spaceXs),
                Text(
                  metaParts.join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: tokens.textSecondary,
                  ),
                ),
                SizedBox(height: tokens.spaceMd),
                Wrap(
                  spacing: tokens.spaceSm,
                  runSpacing: tokens.spaceSm,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    FilledButton.icon(
                      key: SearchPage.bvPlayButtonKey,
                      onPressed: onPlay,
                      style: FilledButton.styleFrom(
                        backgroundColor: tokens.accent,
                        foregroundColor: onPrimary,
                        padding: EdgeInsets.symmetric(
                          horizontal: tokens.spaceLg,
                          vertical: tokens.spaceSm,
                        ),
                        shape: const StadiumBorder(),
                      ),
                      icon: const Icon(Icons.play_arrow_rounded, size: 18),
                      label: Text(
                        isMultiP ? l10n.searchPlayAll : l10n.playerPlay,
                      ),
                    ),
                    OutlinedButton.icon(
                      key: SearchPage.bvEnqueueButtonKey,
                      onPressed: onEnqueue,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: tokens.textPrimary,
                        side: BorderSide(color: tokens.hairline),
                        backgroundColor: tokens.bgElevated,
                        padding: EdgeInsets.symmetric(
                          horizontal: tokens.spaceMd,
                          vertical: tokens.spaceSm,
                        ),
                        shape: const StadiumBorder(),
                      ),
                      icon: const Icon(Icons.playlist_add_rounded, size: 18),
                      label: Text(l10n.searchAddToQueue),
                    ),
                    IconButton(
                      key: SearchPage.bvAddToPlaylistButtonKey,
                      tooltip: l10n.playlistAddAction,
                      onPressed: onAddToPlaylist,
                      style: IconButton.styleFrom(
                        foregroundColor: tokens.textSecondary,
                        backgroundColor: tokens.bgElevated,
                        side: BorderSide(color: tokens.hairline),
                        minimumSize: const Size(38, 38),
                        shape: const CircleBorder(),
                      ),
                      icon: const Icon(Icons.library_add_rounded, size: 18),
                    ),
                    IconButton(
                      key: SearchPage.bvLikeButtonKey,
                      tooltip: isLiked ? l10n.playerUnlike : l10n.playerLike,
                      onPressed: onToggleLike,
                      style: IconButton.styleFrom(
                        foregroundColor: isLiked
                            ? tokens.accent
                            : tokens.textSecondary,
                        backgroundColor: tokens.bgElevated,
                        side: BorderSide(color: tokens.hairline),
                        minimumSize: const Size(38, 38),
                        shape: const CircleBorder(),
                      ),
                      icon: Icon(
                        isLiked
                            ? Icons.favorite_rounded
                            : Icons.favorite_border_rounded,
                        size: 18,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _EpisodeRow extends StatelessWidget {
  const _EpisodeRow({
    super.key,
    required this.index,
    required this.pageNumber,
    required this.title,
    required this.durationSecs,
    required this.isPlaying,
    required this.isLiked,
    required this.tokens,
    required this.l10n,
    required this.onPlay,
    required this.onEnqueue,
    required this.onAddToPlaylist,
    required this.onToggleLike,
  });

  final int index;
  final int pageNumber;
  final String title;
  final int durationSecs;
  final bool isPlaying;
  final bool isLiked;
  final BiliBeatsTokens tokens;
  final AppLocalizations l10n;
  final VoidCallback onPlay;
  final VoidCallback onEnqueue;
  final VoidCallback onAddToPlaylist;
  final VoidCallback onToggleLike;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(tokens.radiusMd);
    return Material(
      color: isPlaying ? tokens.accentSoft : tokens.bgSurface,
      borderRadius: radius,
      child: InkWell(
        onTap: onPlay,
        borderRadius: radius,
        hoverColor: isPlaying ? tokens.accentSoft : tokens.hoverOverlay,
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: tokens.spaceMd,
            vertical: tokens.spaceSm,
          ),
          decoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(
              color: isPlaying ? tokens.accent : tokens.hairline,
            ),
          ),
          child: Row(
            children: <Widget>[
              SizedBox(
                width: 28,
                child: Center(
                  child: isPlaying
                      ? Icon(
                          Icons.equalizer_rounded,
                          size: 17,
                          color: tokens.accent,
                        )
                      : Text(
                          '$pageNumber',
                          style: TextStyle(
                            fontSize: 12,
                            color: tokens.textTertiary,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                ),
              ),
              SizedBox(width: tokens.spaceSm),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: isPlaying ? FontWeight.w600 : FontWeight.w500,
                    color: isPlaying ? tokens.accent : tokens.textPrimary,
                  ),
                ),
              ),
              SizedBox(width: tokens.spaceSm),
              IconButton(
                key: SearchPage.episodeEnqueueKey(index),
                tooltip: l10n.searchAddToQueue,
                onPressed: onEnqueue,
                iconSize: 18,
                constraints: const BoxConstraints.tightFor(
                  width: 30,
                  height: 30,
                ),
                padding: EdgeInsets.zero,
                style: IconButton.styleFrom(
                  foregroundColor: tokens.textTertiary,
                ),
                icon: const Icon(Icons.playlist_add_rounded),
              ),
              IconButton(
                key: SearchPage.episodeAddToPlaylistKey(index),
                tooltip: l10n.playlistAddAction,
                onPressed: onAddToPlaylist,
                iconSize: 17,
                constraints: const BoxConstraints.tightFor(
                  width: 30,
                  height: 30,
                ),
                padding: EdgeInsets.zero,
                style: IconButton.styleFrom(
                  foregroundColor: tokens.textTertiary,
                ),
                icon: const Icon(Icons.library_add_rounded),
              ),
              IconButton(
                key: SearchPage.episodeLikeKey(index),
                tooltip: isLiked ? l10n.playerUnlike : l10n.playerLike,
                onPressed: onToggleLike,
                iconSize: 17,
                constraints: const BoxConstraints.tightFor(
                  width: 30,
                  height: 30,
                ),
                padding: EdgeInsets.zero,
                style: IconButton.styleFrom(
                  foregroundColor: isLiked
                      ? tokens.accent
                      : tokens.textTertiary,
                ),
                icon: Icon(
                  isLiked
                      ? Icons.favorite_rounded
                      : Icons.favorite_border_rounded,
                ),
              ),
              SizedBox(width: tokens.spaceXs),
              SizedBox(
                width: 48,
                child: Text(
                  formatDurationSecs(durationSecs),
                  maxLines: 1,
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontSize: 12,
                    color: tokens.textTertiary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PillBadge extends StatelessWidget {
  const _PillBadge({
    required this.tokens,
    required this.label,
    this.highlight = false,
  });

  final BiliBeatsTokens tokens;
  final String label;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: highlight ? tokens.accentSoft : tokens.bgElevated,
        borderRadius: BiliBeatsRadii.borderPill,
        border: Border.all(
          color: highlight ? tokens.accentSoft : tokens.hairline,
        ),
      ),
      child: Text(
        label,
        maxLines: 1,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: highlight ? tokens.textPrimary : tokens.textSecondary,
        ),
      ),
    );
  }
}

class _SearchEmptyPrompt extends StatelessWidget {
  const _SearchEmptyPrompt({required this.tokens, required this.l10n});

  final BiliBeatsTokens tokens;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: EdgeInsets.all(tokens.spaceXl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: tokens.accentSoft,
                  borderRadius: BorderRadius.circular(tokens.radiusLg),
                ),
                child: Icon(
                  Icons.search_rounded,
                  size: 28,
                  color: tokens.accent,
                ),
              ),
              SizedBox(height: tokens.spaceLg),
              Text(
                l10n.searchTitle,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              SizedBox(height: tokens.spaceXs),
              Text(
                l10n.searchSubtitle,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: tokens.textSecondary,
                ),
              ),
              SizedBox(height: tokens.spaceSm),
              Text(
                l10n.searchEmpty,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SearchSimplePrompt extends StatelessWidget {
  const _SearchSimplePrompt({
    required this.tokens,
    required this.icon,
    required this.title,
    required this.message,
  });

  final BiliBeatsTokens tokens;
  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: EdgeInsets.all(tokens.spaceXl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: tokens.accentSoft,
                  borderRadius: BorderRadius.circular(tokens.radiusLg),
                ),
                child: Icon(icon, size: 28, color: tokens.accent),
              ),
              SizedBox(height: tokens.spaceLg),
              Text(
                title,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              SizedBox(height: tokens.spaceSm),
              Text(
                message,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SearchLoadingState extends StatelessWidget {
  const _SearchLoadingState({required this.tokens, required this.message});

  final BiliBeatsTokens tokens;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: EdgeInsets.all(tokens.spaceXl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(
                strokeWidth: 2.5,
                color: tokens.accent,
              ),
            ),
            SizedBox(height: tokens.spaceMd),
            Text(
              message,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: tokens.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SearchErrorState extends StatelessWidget {
  const _SearchErrorState({
    required this.tokens,
    required this.l10n,
    required this.retryKey,
    required this.message,
    required this.onRetry,
  });

  final BiliBeatsTokens tokens;
  final AppLocalizations l10n;
  final Key retryKey;
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final onPrimary = Theme.of(context).colorScheme.onPrimary;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: EdgeInsets.all(tokens.spaceXl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: tokens.errorText.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(tokens.radiusLg),
                ),
                child: Icon(
                  Icons.error_outline_rounded,
                  size: 28,
                  color: tokens.errorText,
                ),
              ),
              SizedBox(height: tokens.spaceLg),
              Text(
                message,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: tokens.textPrimary,
                ),
              ),
              SizedBox(height: tokens.spaceLg),
              FilledButton.icon(
                key: retryKey,
                onPressed: onRetry,
                style: FilledButton.styleFrom(
                  backgroundColor: tokens.accent,
                  foregroundColor: onPrimary,
                  shape: const StadiumBorder(),
                ),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: Text(l10n.retry),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LocalErrorBanner extends StatelessWidget {
  const _LocalErrorBanner({
    super.key,
    required this.tokens,
    required this.l10n,
    required this.detail,
    required this.onRetry,
  });

  final BiliBeatsTokens tokens;
  final AppLocalizations l10n;
  final String detail;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spaceMd,
        vertical: tokens.spaceSm,
      ),
      decoration: BoxDecoration(
        color: tokens.errorText.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        border: Border.all(
          color: tokens.errorText.withValues(alpha: 0.28),
        ),
      ),
      child: Row(
        children: <Widget>[
          Icon(
            Icons.error_outline_rounded,
            size: 16,
            color: tokens.errorText,
          ),
          SizedBox(width: tokens.spaceSm),
          Expanded(
            child: Text(
              l10n.searchLocalPartialError(detail),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: tokens.errorText,
              ),
            ),
          ),
          SizedBox(width: tokens.spaceSm),
          TextButton(
            key: SearchPage.localRetryKey,
            onPressed: onRetry,
            style: TextButton.styleFrom(
              foregroundColor: tokens.errorText,
              padding: EdgeInsets.symmetric(
                horizontal: tokens.spaceSm,
                vertical: 4,
              ),
              minimumSize: const Size(0, 28),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(l10n.retry),
          ),
        ],
      ),
    );
  }
}

class _SearchNoResultsState extends StatelessWidget {
  const _SearchNoResultsState({
    required this.tokens,
    required this.l10n,
    required this.title,
    required this.query,
  });

  final BiliBeatsTokens tokens;
  final AppLocalizations l10n;
  final String title;
  final String query;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: EdgeInsets.all(tokens.spaceXl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.search_off_rounded,
                size: 44,
                color: tokens.textTertiary,
              ),
              SizedBox(height: tokens.spaceMd),
              Text(
                title,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              SizedBox(height: tokens.spaceXs),
              Text(
                query,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
