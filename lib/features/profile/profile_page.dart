import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/bridge/api.dart';
import '../../core/bridge/app_providers.dart';
import '../../core/bridge/bridge_session.dart';
import '../../core/design_system/tokens.dart';
import '../../core/l10n/generated/app_localizations.dart';
import '../../shared/utils/local_toast.dart';
import '../../shared/widgets/add_to_playlist_dialog.dart';
import '../../shared/widgets/shell_insets.dart';
import '../../shared/widgets/track_row.dart';

enum _ProfileChartTab { weekly, allTime }

/// Apple Music–inspired Personal Center displaying listening summary cards,
/// a 7-day activity bar chart, time-of-day distribution bar, annual tags,
/// and playable Weekly Top 10 / All-Time Top 100 rankings.
class ProfilePage extends ConsumerStatefulWidget {
  const ProfilePage({super.key});

  static const refreshButtonKey = ValueKey<String>('profile_refresh');
  static const retryButtonKey = ValueKey<String>('profile_retry');
  static const emptyStateKey = ValueKey<String>('profile_empty_state');

  static const summaryTotalTimeKey = ValueKey<String>('profile_stat_time');
  static const summaryTotalPlaysKey = ValueKey<String>('profile_stat_plays');
  static const summaryUniqueTracksKey = ValueKey<String>('profile_stat_unique');

  static const weeklyChartKey = ValueKey<String>('profile_weekly_chart');
  static const weeklyChartPaintKey = ValueKey<String>(
    'profile_weekly_chart_paint',
  );
  static const timeDistributionKey = ValueKey<String>('profile_time_dist');
  static const timeDistributionPaintKey = ValueKey<String>(
    'profile_time_dist_paint',
  );
  static const annualTagsSectionKey = ValueKey<String>('profile_annual_tags');

  static const weeklyTopTabKey = ValueKey<String>('profile_tab_weekly');
  static const allTimeTopTabKey = ValueKey<String>('profile_tab_all_time');
  static const playAllButtonKey = ValueKey<String>('profile_play_all');

  static Key rankRowKey(int index) =>
      ValueKey<String>('profile_rank_row_$index');

  static Key playCountBadgeKey(int index) =>
      ValueKey<String>('profile_play_count_$index');

  @override
  ConsumerState<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends ConsumerState<ProfilePage> {
  _ProfileChartTab _activeTab = _ProfileChartTab.weekly;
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

  Future<void> _refresh() async {
    if (_isRefreshing) {
      return;
    }
    setState(() => _isRefreshing = true);
    try {
      await ref.read(listeningStatsProvider.notifier).refresh();
    } on Object catch (error) {
      _reportError(error);
    } finally {
      if (mounted) {
        setState(() => _isRefreshing = false);
      }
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

  Track? _currentTrack(QueueSnapshot? queue) {
    if (queue == null) {
      return null;
    }
    final idx = queue.currentIndex?.toInt();
    if (idx == null || idx < 0 || idx >= queue.items.length) {
      return null;
    }
    return queue.items[idx];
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

  String _formatListeningDuration(AppLocalizations l10n, BigInt totalMs) {
    final oneMinuteMs = BigInt.from(60000);
    if (totalMs < oneMinuteMs) {
      return l10n.profileDurationLessThanMinute;
    }
    final totalMinutes = totalMs ~/ oneMinuteMs;
    final sixty = BigInt.from(60);
    final hours = totalMinutes ~/ sixty;
    final minutes = (totalMinutes % sixty).toInt();
    if (hours == BigInt.zero) {
      return l10n.profileDurationMinutes(minutes);
    }
    return l10n.profileDurationHoursMinutes(hours.toInt(), minutes);
  }

  bool _isEmptyStats(ListeningStats stats) {
    return stats.totalPlays == BigInt.zero &&
        stats.weeklyTop.isEmpty &&
        stats.allTimeTop.isEmpty;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = BiliBeatsTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final shellInsets = BiliBeatsShellInsets.of(context);
    final statsAsync = ref.watch(listeningStatsProvider);
    final likedIds = ref.watch(likedIdsProvider);
    final queue = ref.watch(queueSnapshotProvider).value;
    final playback = ref.watch(engineStatesProvider).value?.playback;
    final currentTrack = _currentTrack(queue);
    final currentKey = currentTrack != null
        ? trackIdKey(currentTrack.id)
        : null;

    final stats = statsAsync.value;

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 760;
        final horizontalPadding = isCompact ? tokens.spaceLg : tokens.spaceXl;
        final contentWidth = constraints.maxWidth - horizontalPadding * 2;
        final showChartsSideBySide = contentWidth >= 680;
        final showStatsInRow = contentWidth >= 520;

        if (stats == null) {
          if (statsAsync.hasError) {
            return Padding(
              padding: EdgeInsets.fromLTRB(
                horizontalPadding,
                horizontalPadding + shellInsets.top,
                horizontalPadding,
                horizontalPadding + shellInsets.bottom,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  _ProfileHeader(
                    l10n: l10n,
                    tokens: tokens,
                    isRefreshing: _isRefreshing,
                    onRefresh: () => unawaited(_refresh()),
                  ),
                  Expanded(
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Icon(
                            Icons.error_outline_rounded,
                            size: 36,
                            color: tokens.errorText,
                          ),
                          SizedBox(height: tokens.spaceMd),
                          Text(
                            formatCommandError(l10n, statsAsync.error!),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 14,
                              color: tokens.errorText,
                            ),
                          ),
                          SizedBox(height: tokens.spaceMd),
                          OutlinedButton.icon(
                            key: ProfilePage.retryButtonKey,
                            onPressed: () =>
                                ref.invalidate(listeningStatsProvider),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: tokens.textPrimary,
                              side: BorderSide(color: tokens.hairline),
                              backgroundColor: tokens.bgSurface,
                              shape: const StadiumBorder(),
                            ),
                            icon: const Icon(Icons.refresh_rounded, size: 17),
                            label: Text(l10n.retry),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            );
          }

          return Padding(
            padding: EdgeInsets.fromLTRB(
              horizontalPadding,
              horizontalPadding + shellInsets.top,
              horizontalPadding,
              horizontalPadding + shellInsets.bottom,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                _ProfileHeader(
                  l10n: l10n,
                  tokens: tokens,
                  isRefreshing: _isRefreshing,
                  onRefresh: () => unawaited(_refresh()),
                ),
                Expanded(
                  child: Center(
                    child: SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.4,
                        color: tokens.accent,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        }

        if (_isEmptyStats(stats)) {
          return Padding(
            padding: EdgeInsets.fromLTRB(
              horizontalPadding,
              horizontalPadding + shellInsets.top,
              horizontalPadding,
              horizontalPadding + shellInsets.bottom,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                _ProfileHeader(
                  l10n: l10n,
                  tokens: tokens,
                  isRefreshing: _isRefreshing,
                  onRefresh: () => unawaited(_refresh()),
                ),
                Expanded(
                  child: Center(
                    child: ConstrainedBox(
                      key: ProfilePage.emptyStateKey,
                      constraints: const BoxConstraints(maxWidth: 420),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Container(
                            width: 60,
                            height: 60,
                            decoration: BoxDecoration(
                              color: tokens.bgSurface,
                              shape: BoxShape.circle,
                              border: Border.all(color: tokens.hairline),
                            ),
                            child: Icon(
                              Icons.insights_rounded,
                              size: 28,
                              color: tokens.textSecondary,
                            ),
                          ),
                          SizedBox(height: tokens.spaceLg),
                          Text(
                            l10n.profileEmptyTitle,
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          SizedBox(height: tokens.spaceSm),
                          Text(
                            l10n.profileEmptyHint,
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        }

        final activeEntries = _activeTab == _ProfileChartTab.weekly
            ? stats.weeklyTop.take(10).toList(growable: false)
            : stats.allTimeTop.take(100).toList(growable: false);
        final activeTracks = [for (final entry in activeEntries) entry.track];

        return CustomScrollView(
          slivers: <Widget>[
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                horizontalPadding,
                tokens.spaceXl + shellInsets.top,
                horizontalPadding,
                tokens.spaceLg,
              ),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    _ProfileHeader(
                      l10n: l10n,
                      tokens: tokens,
                      isRefreshing: _isRefreshing,
                      onRefresh: () => unawaited(_refresh()),
                    ),
                    SizedBox(height: tokens.spaceLg),
                    _SummaryStatsRow(
                      inRow: showStatsInRow,
                      tokens: tokens,
                      totalTimeLabel: l10n.profileTotalTime,
                      totalTimeValue: _formatListeningDuration(
                        l10n,
                        stats.totalListenedMs,
                      ),
                      totalPlaysLabel: l10n.profileTotalPlays,
                      totalPlaysValue: stats.totalPlays.toString(),
                      uniqueTracksLabel: l10n.profileUniqueTracks,
                      uniqueTracksValue: stats.uniqueTracks.toString(),
                    ),
                    SizedBox(height: tokens.spaceLg),
                    if (showChartsSideBySide)
                      IntrinsicHeight(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            Expanded(
                              child: _WeeklyActivityCard(
                                counts: stats.weeklyDailyCounts,
                                tokens: tokens,
                                l10n: l10n,
                              ),
                            ),
                            SizedBox(width: tokens.spaceLg),
                            Expanded(
                              child: _TimeDistributionCard(
                                percentages: stats.timeDistributionPct,
                                tokens: tokens,
                                l10n: l10n,
                              ),
                            ),
                          ],
                        ),
                      )
                    else
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          _WeeklyActivityCard(
                            counts: stats.weeklyDailyCounts,
                            tokens: tokens,
                            l10n: l10n,
                          ),
                          SizedBox(height: tokens.spaceLg),
                          _TimeDistributionCard(
                            percentages: stats.timeDistributionPct,
                            tokens: tokens,
                            l10n: l10n,
                          ),
                        ],
                      ),
                    if (stats.annualTags.isNotEmpty) ...<Widget>[
                      SizedBox(height: tokens.spaceLg),
                      _AnnualTagsSection(
                        tags: stats.annualTags,
                        tokens: tokens,
                        l10n: l10n,
                      ),
                    ],
                    SizedBox(height: tokens.spaceXl),
                    _RankingsHeader(
                      activeTab: _activeTab,
                      hasTracks: activeTracks.isNotEmpty,
                      tokens: tokens,
                      l10n: l10n,
                      onSelectTab: (tab) {
                        if (_activeTab != tab) {
                          setState(() => _activeTab = tab);
                        }
                      },
                      onPlayAll: () =>
                          unawaited(_playQueue(activeTracks, startIndex: 0)),
                    ),
                  ],
                ),
              ),
            ),
            if (activeEntries.isEmpty)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  horizontalPadding,
                  tokens.spaceLg,
                  horizontalPadding,
                  tokens.space2xl + shellInsets.bottom,
                ),
                sliver: SliverToBoxAdapter(
                  child: Container(
                    padding: EdgeInsets.all(tokens.spaceXl),
                    decoration: BoxDecoration(
                      color: tokens.bgSurface,
                      borderRadius: BorderRadius.circular(tokens.radiusMd),
                      border: Border.all(color: tokens.hairline),
                    ),
                    child: Text(
                      l10n.profileTopEmpty,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ),
              )
            else
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  horizontalPadding,
                  0,
                  horizontalPadding,
                  tokens.space2xl + shellInsets.bottom,
                ),
                sliver: SliverList.builder(
                  itemCount: activeEntries.length,
                  itemBuilder: (context, index) {
                    final entry = activeEntries[index];
                    final track = entry.track;
                    final isPlaying = _isTrackPlaying(
                      currentKey,
                      playback,
                      track,
                    );
                    final isLiked = likedIds.contains(trackIdKey(track.id));
                    return Padding(
                      key: ProfilePage.rankRowKey(index),
                      padding: EdgeInsets.only(bottom: tokens.spaceXs),
                      child: Row(
                        children: <Widget>[
                          Expanded(
                            child: TrackRow(
                              index: index + 1,
                              track: track,
                              isPlaying: isPlaying,
                              isLiked: isLiked,
                              onPlay: () => unawaited(
                                _playQueue(activeTracks, startIndex: index),
                              ),
                              onEnqueue: () => unawaited(_enqueue(track)),
                              onToggleLike: () => unawaited(_toggleLike(track)),
                              onAddToPlaylist: () =>
                                  unawaited(_openAddToPlaylist(track)),
                            ),
                          ),
                          SizedBox(width: tokens.spaceSm),
                          _PlayCountBadge(
                            key: ProfilePage.playCountBadgeKey(index),
                            label: l10n.profilePlayCount(
                              entry.playCount.toInt(),
                            ),
                            tokens: tokens,
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
          ],
        );
      },
    );
  }
}

class _ProfileHeader extends StatelessWidget {
  const _ProfileHeader({
    required this.l10n,
    required this.tokens,
    required this.isRefreshing,
    required this.onRefresh,
  });

  final AppLocalizations l10n;
  final BiliBeatsTokens tokens;
  final bool isRefreshing;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                l10n.profileTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.4,
                  color: tokens.textPrimary,
                ),
              ),
              SizedBox(height: tokens.spaceXs),
              Text(
                l10n.profileSubtitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: tokens.textSecondary,
                ),
              ),
            ],
          ),
        ),
        SizedBox(width: tokens.spaceMd),
        OutlinedButton.icon(
          key: ProfilePage.refreshButtonKey,
          onPressed: isRefreshing ? null : onRefresh,
          style: OutlinedButton.styleFrom(
            foregroundColor: tokens.textPrimary,
            side: BorderSide(color: tokens.hairline),
            backgroundColor: tokens.bgSurface,
            padding: EdgeInsets.symmetric(
              horizontal: tokens.spaceMd,
              vertical: tokens.spaceSm,
            ),
            shape: const StadiumBorder(),
          ),
          icon: isRefreshing
              ? SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: tokens.textSecondary,
                  ),
                )
              : const Icon(Icons.refresh_rounded, size: 17),
          label: Text(l10n.profileRefresh),
        ),
      ],
    );
  }
}

class _SummaryStatsRow extends StatelessWidget {
  const _SummaryStatsRow({
    required this.inRow,
    required this.tokens,
    required this.totalTimeLabel,
    required this.totalTimeValue,
    required this.totalPlaysLabel,
    required this.totalPlaysValue,
    required this.uniqueTracksLabel,
    required this.uniqueTracksValue,
  });

  final bool inRow;
  final BiliBeatsTokens tokens;
  final String totalTimeLabel;
  final String totalTimeValue;
  final String totalPlaysLabel;
  final String totalPlaysValue;
  final String uniqueTracksLabel;
  final String uniqueTracksValue;

  @override
  Widget build(BuildContext context) {
    final cards = <Widget>[
      _StatCard(
        key: ProfilePage.summaryTotalTimeKey,
        icon: Icons.schedule_rounded,
        label: totalTimeLabel,
        value: totalTimeValue,
        tokens: tokens,
      ),
      _StatCard(
        key: ProfilePage.summaryTotalPlaysKey,
        icon: Icons.headphones_rounded,
        label: totalPlaysLabel,
        value: totalPlaysValue,
        tokens: tokens,
      ),
      _StatCard(
        key: ProfilePage.summaryUniqueTracksKey,
        icon: Icons.library_music_rounded,
        label: uniqueTracksLabel,
        value: uniqueTracksValue,
        tokens: tokens,
      ),
    ];

    if (inRow) {
      return Row(
        children: <Widget>[
          Expanded(child: cards[0]),
          SizedBox(width: tokens.spaceMd),
          Expanded(child: cards[1]),
          SizedBox(width: tokens.spaceMd),
          Expanded(child: cards[2]),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        cards[0],
        SizedBox(height: tokens.spaceSm),
        cards[1],
        SizedBox(height: tokens.spaceSm),
        cards[2],
      ],
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    required this.tokens,
  });

  final IconData icon;
  final String label;
  final String value;
  final BiliBeatsTokens tokens;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.all(tokens.spaceLg),
      decoration: BoxDecoration(
        color: tokens.bgSurface,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        border: Border.all(color: tokens.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(icon, size: 17, color: tokens.accent),
              SizedBox(width: tokens.spaceSm),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: tokens.textSecondary,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: tokens.spaceMd),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.5,
              color: tokens.textPrimary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _WeeklyActivityCard extends StatelessWidget {
  const _WeeklyActivityCard({
    required this.counts,
    required this.tokens,
    required this.l10n,
  });

  final U64Array7 counts;
  final BiliBeatsTokens tokens;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final labels = <String>[
      l10n.profileWeekdayMon,
      l10n.profileWeekdayTue,
      l10n.profileWeekdayWed,
      l10n.profileWeekdayThu,
      l10n.profileWeekdayFri,
      l10n.profileWeekdaySat,
      l10n.profileWeekdaySun,
    ];
    final values = <int>[for (var i = 0; i < 7; i++) counts[i].toInt()];

    return Container(
      key: ProfilePage.weeklyChartKey,
      padding: EdgeInsets.all(tokens.spaceLg),
      decoration: BoxDecoration(
        color: tokens.bgSurface,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        border: Border.all(color: tokens.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            l10n.profileWeeklyActivityTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
              color: tokens.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
          SizedBox(height: tokens.spaceLg),
          Row(
            children: <Widget>[
              for (var i = 0; i < 7; i++)
                Expanded(
                  child: Text(
                    '${values[i]}',
                    maxLines: 1,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                      color: tokens.textSecondary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
            ],
          ),
          SizedBox(height: tokens.spaceXs),
          SizedBox(
            height: 112,
            child: CustomPaint(
              key: ProfilePage.weeklyChartPaintKey,
              painter: _WeeklyActivityChartPainter(
                counts: values,
                barColor: tokens.accent,
                trackColor: tokens.hairline,
              ),
            ),
          ),
          SizedBox(height: tokens.spaceSm),
          Row(
            children: <Widget>[
              for (var i = 0; i < 7; i++)
                Expanded(
                  child: Text(
                    labels[i],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 11,
                      color: tokens.textSecondary,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _WeeklyActivityChartPainter extends CustomPainter {
  const _WeeklyActivityChartPainter({
    required this.counts,
    required this.barColor,
    required this.trackColor,
  });

  final List<int> counts;
  final Color barColor;
  final Color trackColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0 || counts.isEmpty) {
      return;
    }
    final maxCount = counts.fold<int>(0, math.max);
    final slotWidth = size.width / counts.length;
    final barWidth = math.min(26.0, slotWidth * 0.52);
    final trackPaint = Paint()..color = trackColor;
    final barPaint = Paint()..color = barColor;
    final radius = Radius.circular(math.min(6.0, barWidth / 2));

    for (var i = 0; i < counts.length; i++) {
      final centerX = slotWidth * i + slotWidth / 2;
      final left = centerX - barWidth / 2;
      final trackRect = RRect.fromRectAndRadius(
        Rect.fromLTWH(left, 0, barWidth, size.height),
        radius,
      );
      canvas.drawRRect(trackRect, trackPaint);

      final count = counts[i];
      if (maxCount <= 0 || count <= 0) {
        continue;
      }
      final ratio = (count / maxCount).clamp(0.0, 1.0);
      final barHeight = math.max(6.0, size.height * ratio);
      final top = size.height - barHeight;
      final barRect = RRect.fromRectAndRadius(
        Rect.fromLTWH(left, top, barWidth, barHeight),
        radius,
      );
      canvas.drawRRect(barRect, barPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _WeeklyActivityChartPainter oldDelegate) {
    if (barColor != oldDelegate.barColor ||
        trackColor != oldDelegate.trackColor ||
        counts.length != oldDelegate.counts.length) {
      return true;
    }
    for (var i = 0; i < counts.length; i++) {
      if (counts[i] != oldDelegate.counts[i]) {
        return true;
      }
    }
    return false;
  }
}

class _TimeDistributionCard extends StatelessWidget {
  const _TimeDistributionCard({
    required this.percentages,
    required this.tokens,
    required this.l10n,
  });

  final U8Array4 percentages;
  final BiliBeatsTokens tokens;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final segments = <(String, int, Color)>[
      (l10n.profileTimeMorning, percentages[0], tokens.toastWarning),
      (l10n.profileTimeDay, percentages[1], tokens.accent),
      (
        l10n.profileTimeEvening,
        percentages[2],
        Color.lerp(tokens.accent, tokens.toastWarning, 0.5) ?? tokens.accent,
      ),
      (l10n.profileTimeNight, percentages[3], tokens.textSecondary),
    ];

    return Container(
      key: ProfilePage.timeDistributionKey,
      padding: EdgeInsets.all(tokens.spaceLg),
      decoration: BoxDecoration(
        color: tokens.bgSurface,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        border: Border.all(color: tokens.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: <Widget>[
          Text(
            l10n.profileTimeDistTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
              color: tokens.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
          SizedBox(height: tokens.spaceLg),
          SizedBox(
            height: 22,
            child: CustomPaint(
              key: ProfilePage.timeDistributionPaintKey,
              painter: _TimeDistributionBarPainter(
                values: [for (final s in segments) s.$2],
                colors: [for (final s in segments) s.$3],
                trackColor: tokens.hairline,
              ),
            ),
          ),
          SizedBox(height: tokens.spaceLg),
          Wrap(
            spacing: tokens.spaceLg,
            runSpacing: tokens.spaceSm,
            children: <Widget>[
              for (final (label, pct, color) in segments)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Container(
                      width: 9,
                      height: 9,
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    SizedBox(width: tokens.spaceXs + 2),
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 12,
                        color: tokens.textSecondary,
                      ),
                    ),
                    SizedBox(width: tokens.spaceXs),
                    Text(
                      '$pct%',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: tokens.textPrimary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _TimeDistributionBarPainter extends CustomPainter {
  const _TimeDistributionBarPainter({
    required this.values,
    required this.colors,
    required this.trackColor,
  });

  final List<int> values;
  final List<Color> colors;
  final Color trackColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) {
      return;
    }
    final outer = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(size.height / 2),
    );
    canvas.save();
    canvas.clipRRect(outer);
    canvas.drawRect(Offset.zero & size, Paint()..color = trackColor);

    final total = values.fold<int>(0, (sum, v) => sum + (v > 0 ? v : 0));
    if (total > 0) {
      var x = 0.0;
      final nonZeroCount = values.where((v) => v > 0).length;
      final gap = nonZeroCount > 1 ? 2.0 : 0.0;
      final totalGap = gap * (nonZeroCount - 1);
      final usableWidth = math.max(0.0, size.width - totalGap);
      var drawn = 0;

      for (var i = 0; i < values.length; i++) {
        final v = values[i];
        if (v <= 0) {
          continue;
        }
        final segWidth = drawn == nonZeroCount - 1
            ? math.max(0.0, size.width - x)
            : usableWidth * (v / total);
        canvas.drawRect(
          Rect.fromLTWH(x, 0, segWidth, size.height),
          Paint()..color = colors[i],
        );
        x += segWidth + gap;
        drawn++;
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _TimeDistributionBarPainter oldDelegate) {
    if (trackColor != oldDelegate.trackColor ||
        values.length != oldDelegate.values.length ||
        colors.length != oldDelegate.colors.length) {
      return true;
    }
    for (var i = 0; i < values.length; i++) {
      if (values[i] != oldDelegate.values[i] ||
          colors[i] != oldDelegate.colors[i]) {
        return true;
      }
    }
    return false;
  }
}

class _AnnualTagsSection extends StatelessWidget {
  const _AnnualTagsSection({
    required this.tags,
    required this.tokens,
    required this.l10n,
  });

  static const _topFanSuffix = '头号粉丝';

  final List<AnnualTag> tags;
  final BiliBeatsTokens tokens;
  final AppLocalizations l10n;

  String _localizedTagLabel(AnnualTag tag) {
    final mapped = switch (tag.label) {
      '深夜循环派' => l10n.profileTagLateNight,
      '早安元气党' => l10n.profileTagMorningVibe,
      '午后摸鱼听众' => l10n.profileTagAfternoonChill,
      '夜幕沉浸派' => l10n.profileTagEveningImmerse,
      '单曲循环死忠粉' => l10n.profileTagSingleLoop,
      '宝藏音乐探索家' => l10n.profileTagExplorer,
      '品味专一听众' => l10n.profileTagFocusedTaste,
      '年度耳机焊死达人' => l10n.profileTagHeadphonePro,
      '重度音乐依赖' => l10n.profileTagHeavyListener,
      '旋律常客' => l10n.profileTagRegularListener,
      '初入乐海' => l10n.profileTagNewListener,
      _ => null,
    };
    if (mapped != null) {
      return mapped;
    }
    if (tag.category == 'artist' && tag.label.endsWith(_topFanSuffix)) {
      final artist = tag.label
          .substring(0, tag.label.length - _topFanSuffix.length)
          .trim();
      if (artist.isNotEmpty) {
        return l10n.profileTagTopFan(artist);
      }
    }
    return tag.label;
  }

  IconData _iconForCategory(String category) {
    return switch (category) {
      'time' => Icons.schedule_rounded,
      'habit' => Icons.repeat_rounded,
      'artist' => Icons.person_rounded,
      'milestone' => Icons.workspace_premium_rounded,
      _ => Icons.auto_awesome_rounded,
    };
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      key: ProfilePage.annualTagsSectionKey,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          l10n.profileAnnualTagsTitle,
          style: Theme.of(context).textTheme.titleSmall?.copyWith(
            color: tokens.textPrimary,
            fontWeight: FontWeight.w600,
          ),
        ),
        SizedBox(height: tokens.spaceSm),
        Wrap(
          spacing: tokens.spaceSm,
          runSpacing: tokens.spaceSm,
          children: <Widget>[
            for (final tag in tags)
              Container(
                padding: EdgeInsets.symmetric(
                  horizontal: tokens.spaceMd,
                  vertical: tokens.spaceSm - 2,
                ),
                decoration: BoxDecoration(
                  color: tokens.bgSurface,
                  borderRadius: BiliBeatsRadii.borderPill,
                  border: Border.all(color: tokens.hairline),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      _iconForCategory(tag.category),
                      size: 14,
                      color: tokens.accent,
                    ),
                    SizedBox(width: tokens.spaceXs + 2),
                    Text(
                      _localizedTagLabel(tag),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: tokens.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class _RankingsHeader extends StatelessWidget {
  const _RankingsHeader({
    required this.activeTab,
    required this.hasTracks,
    required this.tokens,
    required this.l10n,
    required this.onSelectTab,
    required this.onPlayAll,
  });

  final _ProfileChartTab activeTab;
  final bool hasTracks;
  final BiliBeatsTokens tokens;
  final AppLocalizations l10n;
  final ValueChanged<_ProfileChartTab> onSelectTab;
  final VoidCallback onPlayAll;

  @override
  Widget build(BuildContext context) {
    final onPrimary = Theme.of(context).colorScheme.onPrimary;
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: tokens.spaceMd,
      runSpacing: tokens.spaceSm,
      children: <Widget>[
        Container(
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: tokens.bgSurface,
            borderRadius: BiliBeatsRadii.borderPill,
            border: Border.all(color: tokens.hairline),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              _TabPill(
                key: ProfilePage.weeklyTopTabKey,
                label: l10n.profileWeeklyTopTab,
                selected: activeTab == _ProfileChartTab.weekly,
                tokens: tokens,
                onTap: () => onSelectTab(_ProfileChartTab.weekly),
              ),
              _TabPill(
                key: ProfilePage.allTimeTopTabKey,
                label: l10n.profileAllTimeTopTab,
                selected: activeTab == _ProfileChartTab.allTime,
                tokens: tokens,
                onTap: () => onSelectTab(_ProfileChartTab.allTime),
              ),
            ],
          ),
        ),
        FilledButton.icon(
          key: ProfilePage.playAllButtonKey,
          onPressed: hasTracks ? onPlayAll : null,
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
          icon: const Icon(Icons.play_arrow_rounded, size: 18),
          label: Text(l10n.profilePlayAll),
        ),
      ],
    );
  }
}

class _TabPill extends StatelessWidget {
  const _TabPill({
    super.key,
    required this.label,
    required this.selected,
    required this.tokens,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final BiliBeatsTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? tokens.bgElevated : Colors.transparent,
      borderRadius: BiliBeatsRadii.borderPill,
      child: InkWell(
        onTap: onTap,
        borderRadius: BiliBeatsRadii.borderPill,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: tokens.spaceMd,
            vertical: tokens.spaceXs + 2,
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected ? tokens.textPrimary : tokens.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _PlayCountBadge extends StatelessWidget {
  const _PlayCountBadge({
    super.key,
    required this.label,
    required this.tokens,
  });

  final String label;
  final BiliBeatsTokens tokens;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: tokens.bgSurface,
        borderRadius: BiliBeatsRadii.borderPill,
        border: Border.all(color: tokens.hairline),
      ),
      child: Text(
        label,
        maxLines: 1,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w500,
          color: tokens.textPrimary,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}
