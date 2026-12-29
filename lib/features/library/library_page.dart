import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/bridge/api.dart';
import '../../core/bridge/app_providers.dart';
import '../../core/bridge/bridge_session.dart';
import '../../core/design_system/tokens.dart';
import '../../core/l10n/generated/app_localizations.dart';
import '../../shared/utils/local_toast.dart';
import '../../shared/widgets/track_row.dart';

enum _LibraryTab { liked, recent }

/// Desktop Library destination hosting Liked Songs and Recently Played views
/// with Play All, manual refresh, empty/error states, and live playing status.
class LibraryPage extends ConsumerStatefulWidget {
  const LibraryPage({super.key});

  static const likedTabKey = ValueKey<String>('library_tab_liked');
  static const recentTabKey = ValueKey<String>('library_tab_recent');
  static const playAllButtonKey = ValueKey<String>('library_play_all');
  static const refreshButtonKey = ValueKey<String>('library_refresh');
  static const retryButtonKey = ValueKey<String>('library_retry');

  static Key trackRowKey(int index) =>
      ValueKey<String>('library_track_row_$index');

  @override
  ConsumerState<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends ConsumerState<LibraryPage> {
  _LibraryTab _activeTab = _LibraryTab.liked;
  bool _isRefreshing = false;

  void _reportError(Object error) {
    if (!mounted) {
      return;
    }
    final l10n = AppLocalizations.of(context);
    ref
        .read(localToastProvider.notifier)
        .showError(formatCommandError(l10n, error));
  }

  Future<void> _refreshActiveTab() async {
    if (_isRefreshing) {
      return;
    }
    setState(() => _isRefreshing = true);
    try {
      switch (_activeTab) {
        case _LibraryTab.liked:
          await ref.read(likedTracksProvider.notifier).refresh();
        case _LibraryTab.recent:
          await ref.read(recentTracksProvider.notifier).refresh();
      }
    } on Object catch (error) {
      _reportError(error);
    } finally {
      if (mounted) {
        setState(() => _isRefreshing = false);
      }
    }
  }

  void _retryActiveTab() {
    switch (_activeTab) {
      case _LibraryTab.liked:
        ref.invalidate(likedTracksProvider);
      case _LibraryTab.recent:
        ref.invalidate(recentTracksProvider);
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
    final onPrimary = Theme.of(context).colorScheme.onPrimary;

    final likedAsync = ref.watch(likedTracksProvider);
    final recentAsync = ref.watch(recentTracksProvider);
    final activeAsync = _activeTab == _LibraryTab.liked
        ? likedAsync
        : recentAsync;
    final tracks = activeAsync.value;
    final likedIds = ref.watch(likedIdsProvider);
    final queue = ref.watch(queueSnapshotProvider).value;
    final playback = ref.watch(engineStatesProvider).value?.playback;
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
                tokens.spaceLg,
                horizontalPadding,
                tokens.spaceMd,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: tokens.spaceMd,
                    runSpacing: tokens.spaceSm,
                    children: <Widget>[
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            l10n.libraryTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.headlineMedium,
                          ),
                          SizedBox(height: tokens.spaceXs),
                          Text(
                            tracks != null
                                ? l10n.libraryTrackCount(tracks.length)
                                : (activeAsync.isLoading
                                      ? l10n.loading
                                      : l10n.libraryTrackCount(0)),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          IconButton(
                            key: LibraryPage.refreshButtonKey,
                            tooltip: l10n.libraryRefresh,
                            onPressed: _isRefreshing
                                ? null
                                : () => unawaited(_refreshActiveTab()),
                            icon: _isRefreshing
                                ? SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: tokens.accent,
                                    ),
                                  )
                                : const Icon(Icons.refresh_rounded, size: 19),
                          ),
                          SizedBox(width: tokens.spaceSm),
                          FilledButton.icon(
                            key: LibraryPage.playAllButtonKey,
                            onPressed: (tracks != null && tracks.isNotEmpty)
                                ? () => unawaited(
                                    _playQueue(tracks, startIndex: 0),
                                  )
                                : null,
                            style: FilledButton.styleFrom(
                              backgroundColor: tokens.accent,
                              foregroundColor: onPrimary,
                              disabledBackgroundColor: tokens.bgSurface,
                              disabledForegroundColor: tokens.textTertiary,
                              padding: EdgeInsets.symmetric(
                                horizontal: tokens.spaceLg,
                                vertical: tokens.spaceSm,
                              ),
                              shape: const StadiumBorder(),
                            ),
                            icon: const Icon(
                              Icons.play_arrow_rounded,
                              size: 18,
                            ),
                            label: Text(l10n.libraryPlayAll),
                          ),
                        ],
                      ),
                    ],
                  ),
                  SizedBox(height: tokens.spaceMd),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: _LibraryTabBar(
                      activeTab: _activeTab,
                      tokens: tokens,
                      l10n: l10n,
                      onSelect: (tab) => setState(() => _activeTab = tab),
                    ),
                  ),
                  SizedBox(height: tokens.spaceMd),
                  Divider(height: 1, color: tokens.hairline),
                ],
              ),
            ),
            Expanded(
              child: _buildBody(
                context: context,
                activeAsync: activeAsync,
                tracks: tracks,
                likedIds: likedIds,
                currentKey: currentKey,
                playback: playback,
                tokens: tokens,
                l10n: l10n,
                horizontalPadding: horizontalPadding,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildBody({
    required BuildContext context,
    required AsyncValue<List<Track>> activeAsync,
    required List<Track>? tracks,
    required Set<String> likedIds,
    required String? currentKey,
    required PlaybackState? playback,
    required BiliBeatsTokens tokens,
    required AppLocalizations l10n,
    required double horizontalPadding,
  }) {
    if (tracks == null) {
      if (activeAsync.hasError) {
        return _LibraryErrorState(
          tokens: tokens,
          l10n: l10n,
          message: formatCommandError(l10n, activeAsync.error!),
          onRetry: _retryActiveTab,
        );
      }
      return _LibraryLoadingState(tokens: tokens, l10n: l10n);
    }

    if (tracks.isEmpty) {
      final isLikedTab = _activeTab == _LibraryTab.liked;
      return _LibraryEmptyState(
        tokens: tokens,
        icon: isLikedTab
            ? Icons.favorite_border_rounded
            : Icons.history_rounded,
        title: isLikedTab ? l10n.libraryLikedEmpty : l10n.libraryRecentEmpty,
        hint: isLikedTab
            ? l10n.libraryLikedEmptyHint
            : l10n.libraryRecentEmptyHint,
      );
    }

    return ListView.separated(
      padding: EdgeInsets.fromLTRB(
        horizontalPadding,
        0,
        horizontalPadding,
        tokens.spaceXl,
      ),
      itemCount: tracks.length,
      separatorBuilder: (_, _) => Divider(
        height: 1,
        indent: 48,
        color: tokens.hairline,
      ),
      itemBuilder: (context, index) {
        final track = tracks[index];
        return TrackRow(
          key: LibraryPage.trackRowKey(index),
          track: track,
          index: index + 1,
          isPlaying: _isTrackPlaying(currentKey, playback, track),
          isLiked: likedIds.contains(trackIdKey(track.id)),
          onPlay: () => unawaited(_playQueue(tracks, startIndex: index)),
          onToggleLike: () => unawaited(_toggleLike(track)),
          onEnqueue: () => unawaited(_enqueue(track)),
        );
      },
    );
  }
}

class _LibraryTabBar extends StatelessWidget {
  const _LibraryTabBar({
    required this.activeTab,
    required this.tokens,
    required this.l10n,
    required this.onSelect,
  });

  final _LibraryTab activeTab;
  final BiliBeatsTokens tokens;
  final AppLocalizations l10n;
  final ValueChanged<_LibraryTab> onSelect;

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
          _LibraryTabPill(
            key: LibraryPage.likedTabKey,
            icon: Icons.favorite_rounded,
            label: l10n.libraryLikedTab,
            selected: activeTab == _LibraryTab.liked,
            tokens: tokens,
            onTap: () => onSelect(_LibraryTab.liked),
          ),
          _LibraryTabPill(
            key: LibraryPage.recentTabKey,
            icon: Icons.history_rounded,
            label: l10n.libraryRecentTab,
            selected: activeTab == _LibraryTab.recent,
            tokens: tokens,
            onTap: () => onSelect(_LibraryTab.recent),
          ),
        ],
      ),
    );
  }
}

class _LibraryTabPill extends StatelessWidget {
  const _LibraryTabPill({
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
                  color: selected ? tokens.accent : tokens.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LibraryLoadingState extends StatelessWidget {
  const _LibraryLoadingState({
    required this.tokens,
    required this.l10n,
  });

  final BiliBeatsTokens tokens;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(
              strokeWidth: 2.2,
              color: tokens.accent,
            ),
          ),
          SizedBox(height: tokens.spaceMd),
          Text(
            l10n.loading,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

class _LibraryEmptyState extends StatelessWidget {
  const _LibraryEmptyState({
    required this.tokens,
    required this.icon,
    required this.title,
    required this.hint,
  });

  final BiliBeatsTokens tokens;
  final IconData icon;
  final String title;
  final String hint;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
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
                style: Theme.of(context).textTheme.titleMedium,
              ),
              SizedBox(height: tokens.spaceXs),
              Text(
                hint,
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

class _LibraryErrorState extends StatelessWidget {
  const _LibraryErrorState({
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
              Icon(
                Icons.error_outline_rounded,
                size: 40,
                color: tokens.toastError,
              ),
              SizedBox(height: tokens.spaceMd),
              Text(
                message,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: tokens.textSecondary,
                ),
              ),
              SizedBox(height: tokens.spaceLg),
              FilledButton.icon(
                key: LibraryPage.retryButtonKey,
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
