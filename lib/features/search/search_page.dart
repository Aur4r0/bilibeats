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
import '../../shared/widgets/artwork_image.dart';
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

/// Search and direct BV lookup destination inside the desktop shell.
class SearchPage extends ConsumerStatefulWidget {
  const SearchPage({
    super.key,
    this.query = '',
  });

  static const playAllButtonKey = ValueKey<String>('search_play_all');
  static const loadMoreButtonKey = ValueKey<String>('search_load_more');
  static const retryButtonKey = ValueKey<String>('search_retry');
  static const bvHeroCardKey = ValueKey<String>('search_bv_hero_card');
  static const bvPlayButtonKey = ValueKey<String>('search_bv_play');
  static const bvEnqueueButtonKey = ValueKey<String>('search_bv_enqueue');
  static const bvLikeButtonKey = ValueKey<String>('search_bv_like');

  static Key resultRowKey(int index) =>
      ValueKey<String>('search_result_row_$index');

  static Key episodeRowKey(int index) =>
      ValueKey<String>('search_episode_row_$index');

  static Key episodeEnqueueKey(int index) =>
      ValueKey<String>('search_episode_enqueue_$index');

  static Key episodeLikeKey(int index) =>
      ValueKey<String>('search_episode_like_$index');

  final String query;

  @override
  ConsumerState<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends ConsumerState<SearchPage> {
  int _searchSeq = 0;
  String _activeRawQuery = '';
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

  @override
  void initState() {
    super.initState();
    final trimmed = widget.query.trim();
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
      unawaited(_executeQuery(next));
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

  Future<void> _executeQuery(String raw) async {
    final trimmed = raw.trim();
    final seq = ++_searchSeq;

    if (trimmed.isEmpty) {
      setState(() {
        _activeRawQuery = '';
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
      final l10n = AppLocalizations.of(context);
      ref
          .read(localToastProvider.notifier)
          .showError(formatCommandError(l10n, error));
    }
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

  @override
  Widget build(BuildContext context) {
    final tokens = BiliBeatsTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final queue = ref.watch(queueSnapshotProvider).value;
    final playback = ref.watch(engineStatesProvider).value?.playback;
    final likedIds = ref.watch(likedIdsProvider);
    final currentKey = _currentTrackKey(queue);

    if (_activeRawQuery.isEmpty) {
      return _SearchEmptyPrompt(tokens: tokens, l10n: l10n);
    }

    if (_isLoading) {
      return _SearchLoadingState(
        tokens: tokens,
        message: _activeBvid != null ? l10n.searchBvidDetected : l10n.loading,
      );
    }

    if (_error != null) {
      return _SearchErrorState(
        tokens: tokens,
        l10n: l10n,
        message: _formatSearchError(l10n, _error!),
        onRetry: () => unawaited(_executeQuery(_activeRawQuery)),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 760;
        final horizontalPadding = isCompact ? tokens.spaceLg : tokens.spaceXl;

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
            isCompact: isCompact,
          );
        }

        if (_results.isEmpty) {
          return _SearchNoResultsState(
            tokens: tokens,
            l10n: l10n,
            query: _activeRawQuery,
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
        );
      },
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
            tokens.spaceLg,
            horizontalPadding,
            tokens.spaceLg,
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
              tokens.spaceXl,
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
  }) {
    final onPrimary = Theme.of(context).colorScheme.onPrimary;

    return CustomScrollView(
      slivers: <Widget>[
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            horizontalPadding,
            tokens.spaceLg,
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
              );
            },
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            horizontalPadding,
            tokens.spaceLg,
            horizontalPadding,
            tokens.spaceXl,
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
          color: highlight ? tokens.accent : tokens.textSecondary,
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
    required this.message,
    required this.onRetry,
  });

  final BiliBeatsTokens tokens;
  final AppLocalizations l10n;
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
                  color: tokens.toastError.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(tokens.radiusLg),
                ),
                child: Icon(
                  Icons.error_outline_rounded,
                  size: 28,
                  color: tokens.toastError,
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
                key: SearchPage.retryButtonKey,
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

class _SearchNoResultsState extends StatelessWidget {
  const _SearchNoResultsState({
    required this.tokens,
    required this.l10n,
    required this.query,
  });

  final BiliBeatsTokens tokens;
  final AppLocalizations l10n;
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
                l10n.searchNoResults,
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
