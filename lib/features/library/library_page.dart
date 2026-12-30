import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/bridge/api.dart';
import '../../core/bridge/app_providers.dart';
import '../../core/bridge/bridge_session.dart';
import '../../core/design_system/tokens.dart';
import '../../core/l10n/generated/app_localizations.dart';
import '../../shared/utils/local_toast.dart';
import '../../shared/widgets/add_to_playlist_dialog.dart';
import '../../shared/widgets/artwork_image.dart';
import '../../shared/widgets/liquid_glass_surface.dart';
import '../../shared/widgets/shell_insets.dart';
import '../../shared/widgets/track_row.dart';
import '../auth/qr_login_dialog.dart';

enum _LibraryTab { liked, playlists, collections, favs, recent }

/// Desktop Library destination hosting Liked Songs, Local Playlists CRUD,
/// Saved Collections/Series, Bilibili Favorite Folders, and Recently Played.
class LibraryPage extends ConsumerStatefulWidget {
  const LibraryPage({super.key});

  static const likedTabKey = ValueKey<String>('library_tab_liked');
  static const playlistsTabKey = ValueKey<String>('library_tab_playlists');
  static const collectionsTabKey = ValueKey<String>('library_tab_collections');
  static const favsTabKey = ValueKey<String>('library_tab_favs');
  static const recentTabKey = ValueKey<String>('library_tab_recent');
  static const playAllButtonKey = ValueKey<String>('library_play_all');
  static const refreshButtonKey = ValueKey<String>('library_refresh');
  static const retryButtonKey = ValueKey<String>('library_retry');

  static const newPlaylistButtonKey = ValueKey<String>('library_playlist_new');
  static const renamePlaylistButtonKey = ValueKey<String>(
    'library_playlist_rename',
  );
  static const deletePlaylistButtonKey = ValueKey<String>(
    'library_playlist_delete',
  );
  static const playlistNameFieldKey = ValueKey<String>(
    'library_playlist_name_field',
  );
  static const playlistDialogConfirmKey = ValueKey<String>(
    'library_playlist_dialog_confirm',
  );
  static const playlistDeleteConfirmKey = ValueKey<String>(
    'library_playlist_delete_confirm',
  );

  static const favsLoginButtonKey = ValueKey<String>('library_favs_login');
  static const favLoadMoreKey = ValueKey<String>('library_fav_load_more');
  static const favItemsRetryKey = ValueKey<String>('library_fav_items_retry');

  static Key trackRowKey(int index) =>
      ValueKey<String>('library_track_row_$index');

  static Key playlistItemKey(int playlistId) =>
      ValueKey<String>('library_playlist_item_$playlistId');

  static Key playlistTrackRowKey(int index) =>
      ValueKey<String>('library_playlist_track_row_$index');

  static Key savedCollectionCardKey(int index) =>
      ValueKey<String>('library_saved_collection_$index');

  static Key savedCollectionExpandKey(int index) =>
      ValueKey<String>('library_saved_collection_expand_$index');

  static Key savedCollectionPlayAllKey(int index) =>
      ValueKey<String>('library_saved_collection_play_all_$index');

  static Key savedCollectionUnsaveKey(int index) =>
      ValueKey<String>('library_saved_collection_unsave_$index');

  static Key savedCollectionTrackRowKey(int colIndex, int trackIndex) =>
      ValueKey<String>('library_saved_collection_${colIndex}_track_$trackIndex');

  static Key favFolderItemKey(int folderId, {bool isSeason = false}) =>
      ValueKey<String>(
        'library_fav_folder_${isSeason ? 'season' : 'folder'}_$folderId',
      );

  static Key favTrackRowKey(int index) =>
      ValueKey<String>('library_fav_track_row_$index');

  @override
  ConsumerState<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends ConsumerState<LibraryPage> {
  static const _favPageSize = 20;

  _LibraryTab _activeTab = _LibraryTab.liked;
  bool _isRefreshing = false;

  // Local Playlists master-detail state.
  int? _selectedPlaylistId;
  String? _loadedPlaylistSignature;
  int _playlistTracksSeq = 0;
  bool _playlistTracksLoading = false;
  Object? _playlistTracksError;
  List<Track> _playlistTracks = const <Track>[];
  bool _playlistMutating = false;

  // Saved Collections state.
  final Set<String> _expandedCollectionIds = <String>{};
  final Set<String> _unsavingCollectionIds = <String>{};

  // Bilibili Favorite Folders state.
  FavFolder? _selectedFavFolder;
  int _favItemsSeq = 0;
  bool _favItemsLoading = false;
  bool _favLoadingMore = false;
  bool _favHasMore = false;
  int _favPage = 1;
  Object? _favItemsError;
  List<Track> _favItems = const <Track>[];

  void _reportError(Object error) {
    if (!mounted) {
      return;
    }
    final l10n = AppLocalizations.of(context);
    ref
        .read(localToastProvider.notifier)
        .showError(formatCommandError(l10n, error));
  }

  void _showInfo(String message) {
    if (!mounted) {
      return;
    }
    ref
        .read(localToastProvider.notifier)
        .show(
          ToastEvent(
            level: ToastLevel.info,
            code: ToastCode.custom,
            message: message,
          ),
        );
  }

  List<Playlist> _customPlaylists(List<Playlist>? all) {
    if (all == null) {
      return const <Playlist>[];
    }
    return all.where((p) => !p.isBuiltinLiked).toList();
  }

  Playlist? _selectedPlaylistFrom(List<Playlist> custom) {
    if (custom.isEmpty) {
      return null;
    }
    final selectedId = _selectedPlaylistId;
    if (selectedId != null) {
      for (final playlist in custom) {
        if (playlist.id == selectedId) {
          return playlist;
        }
      }
    }
    return custom.first;
  }

  String _playlistSignature(Playlist playlist) =>
      '${playlist.id}:${playlist.trackCount}';

  void _selectTab(_LibraryTab tab) {
    if (_activeTab == tab) {
      return;
    }
    setState(() => _activeTab = tab);
    if (tab == _LibraryTab.playlists) {
      final playlists = ref.read(playlistsProvider).value;
      if (playlists != null) {
        _syncSelectedPlaylist(playlists);
      }
    } else if (tab == _LibraryTab.favs) {
      final auth = ref.read(authStatusProvider).value;
      if (auth != null && auth.loggedIn) {
        final folders = ref.read(favFoldersProvider).value;
        if (folders != null) {
          _syncSelectedFavFolder(folders);
        }
      }
    }
  }

  void _syncSelectedPlaylist(List<Playlist> all, {bool force = false}) {
    final custom = _customPlaylists(all);
    if (custom.isEmpty) {
      _playlistTracksSeq++;
      if (!mounted) {
        return;
      }
      setState(() {
        _selectedPlaylistId = null;
        _loadedPlaylistSignature = null;
        _playlistTracksLoading = false;
        _playlistTracksError = null;
        _playlistTracks = const <Track>[];
      });
      return;
    }

    final target = _selectedPlaylistFrom(custom)!;
    final signature = _playlistSignature(target);
    if (!force &&
        _selectedPlaylistId == target.id &&
        _loadedPlaylistSignature == signature) {
      return;
    }
    unawaited(_loadPlaylistTracks(target));
  }

  Future<void> _loadPlaylistTracks(Playlist playlist) async {
    final seq = ++_playlistTracksSeq;
    final signature = _playlistSignature(playlist);
    if (mounted) {
      setState(() {
        _selectedPlaylistId = playlist.id;
        _loadedPlaylistSignature = signature;
        _playlistTracksLoading = true;
        _playlistTracksError = null;
        _playlistTracks = const <Track>[];
      });
    }
    final session = ref.read(bridgeSessionProvider);
    try {
      final tracks = await session.playlistTracks(playlist.id);
      if (!mounted || seq != _playlistTracksSeq) {
        return;
      }
      setState(() {
        _playlistTracks = tracks;
        _playlistTracksLoading = false;
      });
    } on Object catch (error) {
      if (!mounted || seq != _playlistTracksSeq) {
        return;
      }
      setState(() {
        _playlistTracksError = error;
        _playlistTracksLoading = false;
      });
    }
  }

  void _resetFavItemsState() {
    _favItemsSeq++;
    _selectedFavFolder = null;
    _favItemsLoading = false;
    _favLoadingMore = false;
    _favHasMore = false;
    _favPage = 1;
    _favItemsError = null;
    _favItems = const <Track>[];
  }

  void _syncSelectedFavFolder(List<FavFolder> folders, {bool force = false}) {
    if (folders.isEmpty) {
      if (!mounted) {
        return;
      }
      setState(_resetFavItemsState);
      return;
    }
    final current = _selectedFavFolder;
    FavFolder? match;
    if (current != null) {
      for (final folder in folders) {
        if (folder.id == current.id && folder.isSeason == current.isSeason) {
          match = folder;
          break;
        }
      }
    }
    final target = match ?? folders.first;
    if (!force &&
        current != null &&
        current.id == target.id &&
        current.isSeason == target.isSeason) {
      return;
    }
    unawaited(_loadFavItemsFirstPage(target));
  }

  Future<void> _loadFavItemsFirstPage(FavFolder folder) async {
    final seq = ++_favItemsSeq;
    if (mounted) {
      setState(() {
        _selectedFavFolder = folder;
        _favItemsLoading = true;
        _favLoadingMore = false;
        _favHasMore = false;
        _favPage = 1;
        _favItemsError = null;
        _favItems = const <Track>[];
      });
    }
    final session = ref.read(bridgeSessionProvider);
    try {
      final page = await session.fetchFavItems(
        folder,
        page: 1,
        pageSize: _favPageSize,
      );
      if (!mounted || seq != _favItemsSeq) {
        return;
      }
      final (unique, _) = _mergeUniqueTracks(const <Track>[], page.items);
      setState(() {
        _favItems = unique;
        _favPage = 1;
        _favHasMore = page.hasMore && unique.isNotEmpty;
        _favItemsLoading = false;
      });
    } on Object catch (error) {
      if (!mounted || seq != _favItemsSeq) {
        return;
      }
      setState(() {
        _favItemsError = error;
        _favItemsLoading = false;
      });
    }
  }

  Future<void> _loadMoreFavItems() async {
    final folder = _selectedFavFolder;
    if (folder == null || _favItemsLoading || _favLoadingMore || !_favHasMore) {
      return;
    }
    final seq = _favItemsSeq;
    final nextPage = _favPage + 1;
    setState(() => _favLoadingMore = true);
    final session = ref.read(bridgeSessionProvider);
    try {
      final page = await session.fetchFavItems(
        folder,
        page: nextPage,
        pageSize: _favPageSize,
      );
      if (!mounted || seq != _favItemsSeq) {
        return;
      }
      final (merged, added) = _mergeUniqueTracks(_favItems, page.items);
      setState(() {
        _favItems = merged;
        _favPage = nextPage;
        _favHasMore = page.hasMore && added > 0;
        _favLoadingMore = false;
      });
    } on Object catch (error) {
      if (!mounted || seq != _favItemsSeq) {
        return;
      }
      setState(() => _favLoadingMore = false);
      _reportError(error);
    }
  }

  (List<Track>, int) _mergeUniqueTracks(
    List<Track> existing,
    List<Track> incoming,
  ) {
    final seen = <String>{for (final t in existing) trackIdKey(t.id)};
    final merged = List<Track>.of(existing);
    var added = 0;
    for (final track in incoming) {
      if (seen.add(trackIdKey(track.id))) {
        merged.add(track);
        added++;
      }
    }
    return (merged, added);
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
        case _LibraryTab.playlists:
          await ref.read(playlistsProvider.notifier).refresh();
          final playlists = ref.read(playlistsProvider).value;
          if (mounted && playlists != null) {
            _syncSelectedPlaylist(playlists, force: true);
          }
        case _LibraryTab.collections:
          await ref.read(savedCollectionsProvider.notifier).refresh();
        case _LibraryTab.favs:
          final auth = ref.read(authStatusProvider).value;
          if (auth != null && auth.loggedIn) {
            await ref.read(favFoldersProvider.notifier).refresh();
            final folders = ref.read(favFoldersProvider).value;
            if (mounted && folders != null) {
              _syncSelectedFavFolder(folders, force: true);
            }
          }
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
      case _LibraryTab.playlists:
        ref.invalidate(playlistsProvider);
      case _LibraryTab.collections:
        ref.invalidate(savedCollectionsProvider);
      case _LibraryTab.favs:
        ref.invalidate(favFoldersProvider);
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

  Future<void> _openMoveTrackDialog(Playlist source, Track track) async {
    final moved = await AddToPlaylistDialog.show(
      context,
      track: track,
      sourcePlaylistId: source.id,
    );
    if (moved == true && mounted) {
      final latest = ref.read(playlistsProvider).value;
      if (latest != null) {
        _syncSelectedPlaylist(latest);
      }
    }
  }

  Future<void> _removeTrackFromPlaylist(Playlist playlist, Track track) async {
    if (_playlistMutating) {
      return;
    }
    setState(() => _playlistMutating = true);
    try {
      final removed = await ref
          .read(playlistsProvider.notifier)
          .removeFromPlaylist(playlist.id, track.id.bvid, track.id.cid);
      if (!mounted) {
        return;
      }
      if (removed) {
        final l10n = AppLocalizations.of(context);
        _showInfo(l10n.libraryPlaylistTrackRemoved);
      }
      final latest = ref.read(playlistsProvider).value;
      if (latest != null) {
        _syncSelectedPlaylist(latest, force: true);
      }
    } on Object catch (error) {
      _reportError(error);
    } finally {
      if (mounted) {
        setState(() => _playlistMutating = false);
      }
    }
  }

  Future<void> _createPlaylist() async {
    final l10n = AppLocalizations.of(context);
    final name = await _PlaylistNameDialog.show(
      context,
      title: l10n.libraryPlaylistNewTitle,
      confirmLabel: l10n.libraryPlaylistCreateButton,
    );
    if (name == null || !mounted) {
      return;
    }
    setState(() => _playlistMutating = true);
    try {
      final created = await ref
          .read(playlistsProvider.notifier)
          .createPlaylist(name);
      if (!mounted) {
        return;
      }
      _showInfo(l10n.libraryPlaylistCreated(created.name));
      unawaited(_loadPlaylistTracks(created));
    } on Object catch (error) {
      _reportError(error);
    } finally {
      if (mounted) {
        setState(() => _playlistMutating = false);
      }
    }
  }

  Future<void> _renamePlaylist(Playlist playlist) async {
    final l10n = AppLocalizations.of(context);
    final newName = await _PlaylistNameDialog.show(
      context,
      title: l10n.libraryPlaylistRenameTitle,
      confirmLabel: l10n.libraryPlaylistSaveButton,
      initialName: playlist.name,
    );
    if (newName == null || !mounted) {
      return;
    }
    setState(() => _playlistMutating = true);
    try {
      final renamed = await ref
          .read(playlistsProvider.notifier)
          .renamePlaylist(playlist.id, newName);
      if (!mounted) {
        return;
      }
      _showInfo(l10n.libraryPlaylistRenamed(renamed.name));
    } on Object catch (error) {
      _reportError(error);
    } finally {
      if (mounted) {
        setState(() => _playlistMutating = false);
      }
    }
  }

  Future<void> _deletePlaylist(Playlist playlist) async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await _DeletePlaylistDialog.show(
      context,
      playlistName: playlist.name,
    );
    if (confirmed != true || !mounted) {
      return;
    }
    setState(() => _playlistMutating = true);
    try {
      await ref.read(playlistsProvider.notifier).deletePlaylist(playlist.id);
      if (!mounted) {
        return;
      }
      _showInfo(l10n.libraryPlaylistDeleted(playlist.name));
      if (_selectedPlaylistId == playlist.id) {
        _selectedPlaylistId = null;
        _loadedPlaylistSignature = null;
      }
      final latest = ref.read(playlistsProvider).value;
      if (latest != null) {
        _syncSelectedPlaylist(latest, force: true);
      }
    } on Object catch (error) {
      _reportError(error);
    } finally {
      if (mounted) {
        setState(() => _playlistMutating = false);
      }
    }
  }

  Future<void> _unsaveCollection(BiliCollection collection) async {
    if (_unsavingCollectionIds.contains(collection.id)) {
      return;
    }
    setState(() => _unsavingCollectionIds.add(collection.id));
    try {
      final removed = await ref
          .read(savedCollectionsProvider.notifier)
          .removeSavedCollection(collection.id);
      if (!mounted) {
        return;
      }
      _expandedCollectionIds.remove(collection.id);
      if (removed) {
        final l10n = AppLocalizations.of(context);
        _showInfo(l10n.libraryCollectionUnsavedToast);
      }
    } on Object catch (error) {
      _reportError(error);
    } finally {
      if (mounted) {
        setState(() => _unsavingCollectionIds.remove(collection.id));
      }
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
    ref.listen<AsyncValue<List<Playlist>>>(playlistsProvider, (_, next) {
      if (_activeTab == _LibraryTab.playlists && next.hasValue) {
        _syncSelectedPlaylist(next.value!);
      }
    });
    ref.listen<AsyncValue<AuthStatus>>(authStatusProvider, (_, next) {
      final auth = next.value;
      if (auth == null || !auth.loggedIn) {
        if (_selectedFavFolder != null || _favItems.isNotEmpty) {
          setState(_resetFavItemsState);
        }
      }
    });
    ref.listen<AsyncValue<List<FavFolder>>>(favFoldersProvider, (_, next) {
      if (_activeTab == _LibraryTab.favs && next.hasValue) {
        final auth = ref.read(authStatusProvider).value;
        if (auth != null && auth.loggedIn) {
          _syncSelectedFavFolder(next.value!);
        }
      }
    });

    final tokens = BiliBeatsTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final shellInsets = BiliBeatsShellInsets.of(context);
    final onPrimary = Theme.of(context).colorScheme.onPrimary;

    final likedAsync = ref.watch(likedTracksProvider);
    final recentAsync = ref.watch(recentTracksProvider);
    final playlistsAsync = ref.watch(playlistsProvider);
    final savedCollectionsAsync = ref.watch(savedCollectionsProvider);
    final authAsync = ref.watch(authStatusProvider);
    final favFoldersAsync = ref.watch(favFoldersProvider);

    final likedIds = ref.watch(likedIdsProvider);
    final queue = ref.watch(queueSnapshotProvider).value;
    final playback = ref.watch(engineStatesProvider).value?.playback;
    final currentKey = _currentTrackKey(queue);

    final customPlaylists = _customPlaylists(playlistsAsync.value);
    final selectedPlaylist = _selectedPlaylistFrom(customPlaylists);
    final auth = authAsync.value;
    final isLoggedIn = auth != null && auth.loggedIn;

    final (String subtitleText, List<Track>? playAllTracks, bool showPlayAll) =
        switch (_activeTab) {
          _LibraryTab.liked => (
            likedAsync.value != null
                ? l10n.libraryTrackCount(likedAsync.value!.length)
                : (likedAsync.isLoading
                      ? l10n.loading
                      : l10n.libraryTrackCount(0)),
            likedAsync.value,
            true,
          ),
          _LibraryTab.recent => (
            recentAsync.value != null
                ? l10n.libraryTrackCount(recentAsync.value!.length)
                : (recentAsync.isLoading
                      ? l10n.loading
                      : l10n.libraryTrackCount(0)),
            recentAsync.value,
            true,
          ),
          _LibraryTab.playlists => (
            selectedPlaylist != null
                ? (_playlistTracksLoading
                      ? l10n.loading
                      : l10n.libraryTrackCount(_playlistTracks.length))
                : (playlistsAsync.isLoading
                      ? l10n.loading
                      : l10n.libraryTrackCount(0)),
            (selectedPlaylist != null && !_playlistTracksLoading)
                ? _playlistTracks
                : null,
            true,
          ),
          _LibraryTab.collections => (
            savedCollectionsAsync.value != null
                ? l10n.libraryCollectionCount(
                    savedCollectionsAsync.value!.length,
                  )
                : (savedCollectionsAsync.isLoading
                      ? l10n.loading
                      : l10n.libraryCollectionCount(0)),
            null,
            false,
          ),
          _LibraryTab.favs => (
            !isLoggedIn
                ? l10n.profileGuest
                : (_selectedFavFolder != null
                      ? (_favItemsLoading
                            ? l10n.loading
                            : l10n.libraryTrackCount(_favItems.length))
                      : (favFoldersAsync.isLoading
                            ? l10n.loading
                            : l10n.libraryFavsFolderCount(
                                favFoldersAsync.value?.length ?? 0,
                              ))),
            (isLoggedIn && _selectedFavFolder != null && !_favItemsLoading)
                ? _favItems
                : null,
            isLoggedIn,
          ),
        };

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 760;
        final isStackedMasterDetail = constraints.maxWidth < 820;
        final horizontalPadding = isCompact ? tokens.spaceLg : tokens.spaceXl;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: EdgeInsets.fromLTRB(
                horizontalPadding,
                tokens.spaceLg + shellInsets.top,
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
                            subtitleText,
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
                          if (showPlayAll) ...<Widget>[
                            SizedBox(width: tokens.spaceSm),
                            FilledButton.icon(
                              key: LibraryPage.playAllButtonKey,
                              onPressed:
                                  (playAllTracks != null &&
                                      playAllTracks.isNotEmpty)
                                  ? () => unawaited(
                                      _playQueue(playAllTracks, startIndex: 0),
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
                      onSelect: _selectTab,
                    ),
                  ),
                  SizedBox(height: tokens.spaceMd),
                  Divider(height: 1, color: tokens.hairline),
                ],
              ),
            ),
            Expanded(
              child: switch (_activeTab) {
                _LibraryTab.liked => _buildTrackListBody(
                  activeAsync: likedAsync,
                  likedIds: likedIds,
                  currentKey: currentKey,
                  playback: playback,
                  tokens: tokens,
                  l10n: l10n,
                  horizontalPadding: horizontalPadding,
                  bottomInset: shellInsets.bottom,
                  emptyIcon: Icons.favorite_border_rounded,
                  emptyTitle: l10n.libraryLikedEmpty,
                  emptyHint: l10n.libraryLikedEmptyHint,
                ),
                _LibraryTab.recent => _buildTrackListBody(
                  activeAsync: recentAsync,
                  likedIds: likedIds,
                  currentKey: currentKey,
                  playback: playback,
                  tokens: tokens,
                  l10n: l10n,
                  horizontalPadding: horizontalPadding,
                  bottomInset: shellInsets.bottom,
                  emptyIcon: Icons.history_rounded,
                  emptyTitle: l10n.libraryRecentEmpty,
                  emptyHint: l10n.libraryRecentEmptyHint,
                ),
                _LibraryTab.playlists => _buildPlaylistsTab(
                  playlistsAsync: playlistsAsync,
                  customPlaylists: customPlaylists,
                  selectedPlaylist: selectedPlaylist,
                  likedIds: likedIds,
                  currentKey: currentKey,
                  playback: playback,
                  tokens: tokens,
                  l10n: l10n,
                  horizontalPadding: horizontalPadding,
                  bottomInset: shellInsets.bottom,
                  stacked: isStackedMasterDetail,
                ),
                _LibraryTab.collections => _buildCollectionsTab(
                  collectionsAsync: savedCollectionsAsync,
                  likedIds: likedIds,
                  currentKey: currentKey,
                  playback: playback,
                  tokens: tokens,
                  l10n: l10n,
                  horizontalPadding: horizontalPadding,
                  bottomInset: shellInsets.bottom,
                  isCompact: isCompact,
                ),
                _LibraryTab.favs => _buildFavsTab(
                  isLoggedIn: isLoggedIn,
                  foldersAsync: favFoldersAsync,
                  likedIds: likedIds,
                  currentKey: currentKey,
                  playback: playback,
                  tokens: tokens,
                  l10n: l10n,
                  horizontalPadding: horizontalPadding,
                  bottomInset: shellInsets.bottom,
                  stacked: isStackedMasterDetail,
                ),
              },
            ),
          ],
        );
      },
    );
  }

  Widget _buildTrackListBody({
    required AsyncValue<List<Track>> activeAsync,
    required Set<String> likedIds,
    required String? currentKey,
    required PlaybackState? playback,
    required BiliBeatsTokens tokens,
    required AppLocalizations l10n,
    required double horizontalPadding,
    required double bottomInset,
    required IconData emptyIcon,
    required String emptyTitle,
    required String emptyHint,
  }) {
    final tracks = activeAsync.value;
    if (tracks == null) {
      if (activeAsync.hasError) {
        return _LibraryErrorState(
          tokens: tokens,
          l10n: l10n,
          retryKey: LibraryPage.retryButtonKey,
          message: formatCommandError(l10n, activeAsync.error!),
          bottomInset: bottomInset,
          onRetry: _retryActiveTab,
        );
      }
      return _LibraryLoadingState(
        tokens: tokens,
        l10n: l10n,
        bottomInset: bottomInset,
      );
    }

    if (tracks.isEmpty) {
      return _LibraryEmptyState(
        tokens: tokens,
        icon: emptyIcon,
        title: emptyTitle,
        hint: emptyHint,
        bottomInset: bottomInset,
      );
    }

    return ListView.separated(
      padding: EdgeInsets.fromLTRB(
        horizontalPadding,
        0,
        horizontalPadding,
        tokens.spaceXl + bottomInset,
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
          onAddToPlaylist: () => unawaited(_openAddToPlaylist(track)),
        );
      },
    );
  }

  Widget _buildPlaylistsTab({
    required AsyncValue<List<Playlist>> playlistsAsync,
    required List<Playlist> customPlaylists,
    required Playlist? selectedPlaylist,
    required Set<String> likedIds,
    required String? currentKey,
    required PlaybackState? playback,
    required BiliBeatsTokens tokens,
    required AppLocalizations l10n,
    required double horizontalPadding,
    required double bottomInset,
    required bool stacked,
  }) {
    if (!playlistsAsync.hasValue) {
      if (playlistsAsync.hasError) {
        return _LibraryErrorState(
          tokens: tokens,
          l10n: l10n,
          retryKey: LibraryPage.retryButtonKey,
          message: formatCommandError(l10n, playlistsAsync.error!),
          bottomInset: bottomInset,
          onRetry: _retryActiveTab,
        );
      }
      return _LibraryLoadingState(
        tokens: tokens,
        l10n: l10n,
        bottomInset: bottomInset,
      );
    }

    final master = _buildPlaylistMasterPanel(
      customPlaylists: customPlaylists,
      selectedPlaylist: selectedPlaylist,
      tokens: tokens,
      l10n: l10n,
      bottomInset: stacked ? 0 : bottomInset,
    );
    final detail = _buildPlaylistDetailPanel(
      customPlaylists: customPlaylists,
      selectedPlaylist: selectedPlaylist,
      likedIds: likedIds,
      currentKey: currentKey,
      playback: playback,
      tokens: tokens,
      l10n: l10n,
      bottomInset: bottomInset,
    );

    if (stacked) {
      return Padding(
        padding: EdgeInsets.fromLTRB(
          horizontalPadding,
          0,
          horizontalPadding,
          0,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (customPlaylists.isEmpty)
              master
            else
              SizedBox(height: 140, child: master),
            SizedBox(height: tokens.spaceSm),
            Divider(height: 1, color: tokens.hairline),
            SizedBox(height: tokens.spaceSm),
            Expanded(child: detail),
          ],
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.fromLTRB(
        horizontalPadding,
        0,
        horizontalPadding,
        0,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(width: 248, child: master),
          SizedBox(width: tokens.spaceMd),
          VerticalDivider(width: 1, color: tokens.hairline),
          SizedBox(width: tokens.spaceMd),
          Expanded(child: detail),
        ],
      ),
    );
  }

  Widget _buildPlaylistMasterPanel({
    required List<Playlist> customPlaylists,
    required Playlist? selectedPlaylist,
    required BiliBeatsTokens tokens,
    required AppLocalizations l10n,
    required double bottomInset,
  }) {
    final onPrimary = Theme.of(context).colorScheme.onPrimary;
    return Column(
      mainAxisSize: customPlaylists.isEmpty
          ? MainAxisSize.min
          : MainAxisSize.max,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                l10n.libraryPlaylistsTab,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            SizedBox(width: tokens.spaceXs),
            FilledButton.icon(
              key: LibraryPage.newPlaylistButtonKey,
              onPressed: _playlistMutating
                  ? null
                  : () => unawaited(_createPlaylist()),
              style: FilledButton.styleFrom(
                backgroundColor: tokens.accent,
                foregroundColor: onPrimary,
                padding: EdgeInsets.symmetric(
                  horizontal: tokens.spaceMd,
                  vertical: 6,
                ),
                minimumSize: const Size(0, 32),
                shape: const StadiumBorder(),
              ),
              icon: const Icon(Icons.add_rounded, size: 16),
              label: Text(l10n.libraryPlaylistNew),
            ),
          ],
        ),
        if (customPlaylists.isNotEmpty) ...<Widget>[
          SizedBox(height: tokens.spaceSm),
          Expanded(
            child: ListView.separated(
              padding: EdgeInsets.only(bottom: tokens.spaceLg + bottomInset),
              itemCount: customPlaylists.length,
              separatorBuilder: (_, _) => SizedBox(height: tokens.spaceXs),
              itemBuilder: (context, index) {
                final playlist = customPlaylists[index];
                final selected = selectedPlaylist?.id == playlist.id;
                return Material(
                  color: selected ? tokens.accentSoft : tokens.bgSurface,
                  borderRadius: BorderRadius.circular(tokens.radiusSm),
                  child: InkWell(
                    key: LibraryPage.playlistItemKey(playlist.id),
                    onTap: () => unawaited(_loadPlaylistTracks(playlist)),
                    borderRadius: BorderRadius.circular(tokens.radiusSm),
                    hoverColor: selected
                        ? tokens.accentSoft
                        : tokens.hoverOverlay,
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: tokens.spaceMd,
                        vertical: tokens.spaceSm,
                      ),
                      child: Row(
                        children: <Widget>[
                          Icon(
                            Icons.queue_music_rounded,
                            size: 18,
                            color: selected
                                ? tokens.accent
                                : tokens.textSecondary,
                          ),
                          SizedBox(width: tokens.spaceSm),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Text(
                                  playlist.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: selected
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                    color: tokens.textPrimary,
                                  ),
                                ),
                                Text(
                                  l10n.libraryTrackCount(
                                    playlist.trackCount.toInt(),
                                  ),
                                  maxLines: 1,
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildPlaylistDetailPanel({
    required List<Playlist> customPlaylists,
    required Playlist? selectedPlaylist,
    required Set<String> likedIds,
    required String? currentKey,
    required PlaybackState? playback,
    required BiliBeatsTokens tokens,
    required AppLocalizations l10n,
    required double bottomInset,
  }) {
    if (customPlaylists.isEmpty) {
      return _LibraryEmptyState(
        tokens: tokens,
        icon: Icons.queue_music_rounded,
        title: l10n.libraryPlaylistEmpty,
        hint: l10n.libraryPlaylistEmptyHint,
        bottomInset: bottomInset,
      );
    }

    if (selectedPlaylist == null) {
      return _LibraryEmptyState(
        tokens: tokens,
        icon: Icons.queue_music_rounded,
        title: l10n.libraryPlaylistSelectHint,
        hint: l10n.libraryPlaylistEmptyHint,
        bottomInset: bottomInset,
      );
    }

    Widget content;
    if (_playlistTracksLoading) {
      content = _LibraryLoadingState(
        tokens: tokens,
        l10n: l10n,
        bottomInset: bottomInset,
      );
    } else if (_playlistTracksError != null) {
      content = _LibraryErrorState(
        tokens: tokens,
        l10n: l10n,
        retryKey: LibraryPage.retryButtonKey,
        message: formatCommandError(l10n, _playlistTracksError!),
        bottomInset: bottomInset,
        onRetry: () => unawaited(_loadPlaylistTracks(selectedPlaylist)),
      );
    } else if (_playlistTracks.isEmpty) {
      content = _LibraryEmptyState(
        tokens: tokens,
        icon: Icons.music_note_rounded,
        title: l10n.libraryPlaylistTracksEmpty,
        hint: l10n.libraryPlaylistTracksEmptyHint,
        bottomInset: bottomInset,
      );
    } else {
      content = ListView.separated(
        padding: EdgeInsets.only(bottom: tokens.spaceLg + bottomInset),
        itemCount: _playlistTracks.length,
        separatorBuilder: (_, _) => Divider(
          height: 1,
          indent: 48,
          color: tokens.hairline,
        ),
        itemBuilder: (context, index) {
          final track = _playlistTracks[index];
          return TrackRow(
            key: LibraryPage.playlistTrackRowKey(index),
            track: track,
            index: index + 1,
            isPlaying: _isTrackPlaying(currentKey, playback, track),
            isLiked: likedIds.contains(trackIdKey(track.id)),
            onPlay: () =>
                unawaited(_playQueue(_playlistTracks, startIndex: index)),
            onToggleLike: () => unawaited(_toggleLike(track)),
            onEnqueue: () => unawaited(_enqueue(track)),
            onMoveToPlaylist: () =>
                unawaited(_openMoveTrackDialog(selectedPlaylist, track)),
            onRemoveFromPlaylist: () => unawaited(
              _removeTrackFromPlaylist(selectedPlaylist, track),
            ),
          );
        },
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: tokens.spaceSm,
          runSpacing: tokens.spaceXs,
          children: <Widget>[
            Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Flexible(
                  child: Text(
                    selectedPlaylist.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                SizedBox(width: tokens.spaceSm),
                Text(
                  l10n.libraryTrackCount(_playlistTracks.length),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
            Wrap(
              spacing: tokens.spaceSm,
              runSpacing: tokens.spaceXs,
              children: <Widget>[
                OutlinedButton.icon(
                  key: LibraryPage.renamePlaylistButtonKey,
                  onPressed: _playlistMutating
                      ? null
                      : () => unawaited(_renamePlaylist(selectedPlaylist)),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: tokens.textPrimary,
                    side: BorderSide(color: tokens.hairline),
                    backgroundColor: tokens.bgSurface,
                    padding: EdgeInsets.symmetric(
                      horizontal: tokens.spaceMd,
                      vertical: 6,
                    ),
                    minimumSize: const Size(0, 32),
                    shape: const StadiumBorder(),
                  ),
                  icon: const Icon(Icons.edit_outlined, size: 15),
                  label: Text(l10n.libraryPlaylistRename),
                ),
                OutlinedButton.icon(
                  key: LibraryPage.deletePlaylistButtonKey,
                  onPressed: _playlistMutating
                      ? null
                      : () => unawaited(_deletePlaylist(selectedPlaylist)),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: tokens.errorText,
                    side: BorderSide(
                      color: tokens.errorText.withValues(alpha: 0.45),
                    ),
                    backgroundColor: tokens.bgSurface,
                    padding: EdgeInsets.symmetric(
                      horizontal: tokens.spaceMd,
                      vertical: 6,
                    ),
                    minimumSize: const Size(0, 32),
                    shape: const StadiumBorder(),
                  ),
                  icon: const Icon(Icons.delete_outline_rounded, size: 16),
                  label: Text(l10n.libraryPlaylistDelete),
                ),
              ],
            ),
          ],
        ),
        SizedBox(height: tokens.spaceSm),
        Divider(height: 1, color: tokens.hairline),
        SizedBox(height: tokens.spaceXs),
        Expanded(child: content),
      ],
    );
  }

  Widget _buildCollectionsTab({
    required AsyncValue<List<BiliCollection>> collectionsAsync,
    required Set<String> likedIds,
    required String? currentKey,
    required PlaybackState? playback,
    required BiliBeatsTokens tokens,
    required AppLocalizations l10n,
    required double horizontalPadding,
    required double bottomInset,
    required bool isCompact,
  }) {
    final collections = collectionsAsync.value;
    if (collections == null) {
      if (collectionsAsync.hasError) {
        return _LibraryErrorState(
          tokens: tokens,
          l10n: l10n,
          retryKey: LibraryPage.retryButtonKey,
          message: formatCommandError(l10n, collectionsAsync.error!),
          bottomInset: bottomInset,
          onRetry: _retryActiveTab,
        );
      }
      return _LibraryLoadingState(
        tokens: tokens,
        l10n: l10n,
        bottomInset: bottomInset,
      );
    }

    if (collections.isEmpty) {
      return _LibraryEmptyState(
        tokens: tokens,
        icon: Icons.video_collection_outlined,
        title: l10n.libraryCollectionsEmpty,
        hint: l10n.libraryCollectionsEmptyHint,
        bottomInset: bottomInset,
      );
    }

    return ListView.separated(
      padding: EdgeInsets.fromLTRB(
        horizontalPadding,
        0,
        horizontalPadding,
        tokens.spaceXl + bottomInset,
      ),
      itemCount: collections.length,
      separatorBuilder: (_, _) => SizedBox(height: tokens.spaceMd),
      itemBuilder: (context, index) {
        final collection = collections[index];
        final isExpanded = _expandedCollectionIds.contains(collection.id);
        final isUnsaving = _unsavingCollectionIds.contains(collection.id);
        return _SavedCollectionCard(
          key: LibraryPage.savedCollectionCardKey(index),
          index: index,
          collection: collection,
          isExpanded: isExpanded,
          isUnsaving: isUnsaving,
          isCompact: isCompact,
          currentKey: currentKey,
          playback: playback,
          likedIds: likedIds,
          tokens: tokens,
          l10n: l10n,
          isTrackPlaying: _isTrackPlaying,
          onToggleExpand: () {
            setState(() {
              if (!_expandedCollectionIds.remove(collection.id)) {
                _expandedCollectionIds.add(collection.id);
              }
            });
          },
          onPlayAll: () => unawaited(
            _playQueue(collection.tracks, startIndex: 0),
          ),
          onPlayTrack: (trackIdx) => unawaited(
            _playQueue(collection.tracks, startIndex: trackIdx),
          ),
          onUnsave: () => unawaited(_unsaveCollection(collection)),
          onEnqueue: (track) => unawaited(_enqueue(track)),
          onToggleLike: (track) => unawaited(_toggleLike(track)),
          onAddToPlaylist: (track) => unawaited(_openAddToPlaylist(track)),
        );
      },
    );
  }

  Widget _buildFavsTab({
    required bool isLoggedIn,
    required AsyncValue<List<FavFolder>> foldersAsync,
    required Set<String> likedIds,
    required String? currentKey,
    required PlaybackState? playback,
    required BiliBeatsTokens tokens,
    required AppLocalizations l10n,
    required double horizontalPadding,
    required double bottomInset,
    required bool stacked,
  }) {
    if (!isLoggedIn) {
      final onPrimary = Theme.of(context).colorScheme.onPrimary;
      return _CenteredScrollContainer(
        bottomInset: bottomInset,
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
                    Icons.folder_special_outlined,
                    size: 28,
                    color: tokens.accent,
                  ),
                ),
                SizedBox(height: tokens.spaceLg),
                Text(
                  l10n.libraryFavsLoginTitle,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                SizedBox(height: tokens.spaceXs),
                Text(
                  l10n.libraryFavsLoginHint,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                SizedBox(height: tokens.spaceLg),
                FilledButton.icon(
                  key: LibraryPage.favsLoginButtonKey,
                  onPressed: () => unawaited(QrLoginDialog.show(context)),
                  style: FilledButton.styleFrom(
                    backgroundColor: tokens.accent,
                    foregroundColor: onPrimary,
                    padding: EdgeInsets.symmetric(
                      horizontal: tokens.spaceLg,
                      vertical: tokens.spaceSm,
                    ),
                    shape: const StadiumBorder(),
                  ),
                  icon: const Icon(Icons.qr_code_rounded, size: 18),
                  label: Text(l10n.loginButton),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final folders = foldersAsync.value;
    if (folders == null) {
      if (foldersAsync.hasError) {
        return _LibraryErrorState(
          tokens: tokens,
          l10n: l10n,
          retryKey: LibraryPage.retryButtonKey,
          message: formatCommandError(l10n, foldersAsync.error!),
          bottomInset: bottomInset,
          onRetry: _retryActiveTab,
        );
      }
      return _LibraryLoadingState(
        tokens: tokens,
        l10n: l10n,
        bottomInset: bottomInset,
      );
    }

    if (folders.isEmpty) {
      return _LibraryEmptyState(
        tokens: tokens,
        icon: Icons.folder_open_rounded,
        title: l10n.libraryFavsEmpty,
        hint: l10n.libraryFavsEmptyHint,
        bottomInset: bottomInset,
      );
    }

    final master = _buildFavFoldersMaster(
      folders: folders,
      tokens: tokens,
      l10n: l10n,
      bottomInset: stacked ? 0 : bottomInset,
    );
    final detail = _buildFavItemsDetail(
      likedIds: likedIds,
      currentKey: currentKey,
      playback: playback,
      tokens: tokens,
      l10n: l10n,
      bottomInset: bottomInset,
    );

    if (stacked) {
      return Padding(
        padding: EdgeInsets.fromLTRB(
          horizontalPadding,
          0,
          horizontalPadding,
          0,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SizedBox(height: 136, child: master),
            SizedBox(height: tokens.spaceSm),
            Divider(height: 1, color: tokens.hairline),
            SizedBox(height: tokens.spaceSm),
            Expanded(child: detail),
          ],
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.fromLTRB(
        horizontalPadding,
        0,
        horizontalPadding,
        0,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(width: 248, child: master),
          SizedBox(width: tokens.spaceMd),
          VerticalDivider(width: 1, color: tokens.hairline),
          SizedBox(width: tokens.spaceMd),
          Expanded(child: detail),
        ],
      ),
    );
  }

  Widget _buildFavFoldersMaster({
    required List<FavFolder> folders,
    required BiliBeatsTokens tokens,
    required AppLocalizations l10n,
    required double bottomInset,
  }) {
    return ListView.separated(
      padding: EdgeInsets.only(bottom: tokens.spaceLg + bottomInset),
      itemCount: folders.length,
      separatorBuilder: (_, _) => SizedBox(height: tokens.spaceXs),
      itemBuilder: (context, index) {
        final folder = folders[index];
        final selected =
            _selectedFavFolder?.id == folder.id &&
            _selectedFavFolder?.isSeason == folder.isSeason;
        final badge = folder.isSeason
            ? l10n.libraryFavsSeasonBadge
            : l10n.libraryFavsFolderBadge;
        return Material(
          color: selected ? tokens.accentSoft : tokens.bgSurface,
          borderRadius: BorderRadius.circular(tokens.radiusSm),
          child: InkWell(
            key: LibraryPage.favFolderItemKey(
              folder.id,
              isSeason: folder.isSeason,
            ),
            onTap: () => unawaited(_loadFavItemsFirstPage(folder)),
            borderRadius: BorderRadius.circular(tokens.radiusSm),
            hoverColor: selected ? tokens.accentSoft : tokens.hoverOverlay,
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: tokens.spaceMd,
                vertical: tokens.spaceSm,
              ),
              child: Row(
                children: <Widget>[
                  Icon(
                    folder.isSeason
                        ? Icons.video_collection_rounded
                        : Icons.folder_rounded,
                    size: 18,
                    color: selected ? tokens.accent : tokens.textSecondary,
                  ),
                  SizedBox(width: tokens.spaceSm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          folder.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: selected
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: tokens.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Row(
                          children: <Widget>[
                            _SmallBadge(
                              tokens: tokens,
                              label: badge,
                              highlight: folder.isSeason,
                            ),
                            SizedBox(width: tokens.spaceXs),
                            Flexible(
                              child: Text(
                                l10n.libraryTrackCount(folder.mediaCount),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodySmall,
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
          ),
        );
      },
    );
  }

  Widget _buildFavItemsDetail({
    required Set<String> likedIds,
    required String? currentKey,
    required PlaybackState? playback,
    required BiliBeatsTokens tokens,
    required AppLocalizations l10n,
    required double bottomInset,
  }) {
    final folder = _selectedFavFolder;
    if (folder == null) {
      return _LibraryEmptyState(
        tokens: tokens,
        icon: Icons.folder_open_rounded,
        title: l10n.libraryFavsSelectHint,
        hint: l10n.libraryFavsEmptyHint,
        bottomInset: bottomInset,
      );
    }

    if (_favItemsLoading) {
      return _LibraryLoadingState(
        tokens: tokens,
        l10n: l10n,
        bottomInset: bottomInset,
      );
    }
    if (_favItemsError != null) {
      return _LibraryErrorState(
        tokens: tokens,
        l10n: l10n,
        retryKey: LibraryPage.favItemsRetryKey,
        message: formatCommandError(l10n, _favItemsError!),
        bottomInset: bottomInset,
        onRetry: () => unawaited(_loadFavItemsFirstPage(folder)),
      );
    }
    if (_favItems.isEmpty) {
      return _LibraryEmptyState(
        tokens: tokens,
        icon: Icons.folder_open_rounded,
        title: l10n.libraryFavsItemsEmpty,
        hint: folder.title,
        bottomInset: bottomInset,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            Flexible(
              child: Text(
                folder.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            SizedBox(width: tokens.spaceSm),
            _SmallBadge(
              tokens: tokens,
              label: folder.isSeason
                  ? l10n.libraryFavsSeasonBadge
                  : l10n.libraryFavsFolderBadge,
              highlight: folder.isSeason,
            ),
          ],
        ),
        SizedBox(height: tokens.spaceSm),
        Divider(height: 1, color: tokens.hairline),
        SizedBox(height: tokens.spaceXs),
        Expanded(
          child: CustomScrollView(
            slivers: <Widget>[
              SliverList.separated(
                itemCount: _favItems.length,
                separatorBuilder: (_, _) => Divider(
                  height: 1,
                  indent: 48,
                  color: tokens.hairline,
                ),
                itemBuilder: (context, index) {
                  final track = _favItems[index];
                  return TrackRow(
                    key: LibraryPage.favTrackRowKey(index),
                    track: track,
                    index: index + 1,
                    isPlaying: _isTrackPlaying(currentKey, playback, track),
                    isLiked: likedIds.contains(trackIdKey(track.id)),
                    onPlay: () =>
                        unawaited(_playQueue(_favItems, startIndex: index)),
                    onToggleLike: () => unawaited(_toggleLike(track)),
                    onEnqueue: () => unawaited(_enqueue(track)),
                    onAddToPlaylist: () => unawaited(_openAddToPlaylist(track)),
                  );
                },
              ),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  0,
                  _favHasMore ? tokens.spaceLg : 0,
                  0,
                  tokens.spaceLg + bottomInset,
                ),
                sliver: SliverToBoxAdapter(
                  child: _favHasMore
                      ? Center(
                          child: OutlinedButton(
                            key: LibraryPage.favLoadMoreKey,
                            onPressed: _favLoadingMore
                                ? null
                                : () => unawaited(_loadMoreFavItems()),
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
                            child: _favLoadingMore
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
                                : Text(l10n.libraryFavsLoadMore),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
              ),
            ],
          ),
        ),
      ],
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
        borderRadius: BorderRadius.circular(tokens.radiusMd),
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
            key: LibraryPage.playlistsTabKey,
            icon: Icons.queue_music_rounded,
            label: l10n.libraryPlaylistsTab,
            selected: activeTab == _LibraryTab.playlists,
            tokens: tokens,
            onTap: () => onSelect(_LibraryTab.playlists),
          ),
          _LibraryTabPill(
            key: LibraryPage.collectionsTabKey,
            icon: Icons.video_collection_rounded,
            label: l10n.libraryCollectionsTab,
            selected: activeTab == _LibraryTab.collections,
            tokens: tokens,
            onTap: () => onSelect(_LibraryTab.collections),
          ),
          _LibraryTabPill(
            key: LibraryPage.favsTabKey,
            icon: Icons.folder_special_rounded,
            label: l10n.libraryFavsTab,
            selected: activeTab == _LibraryTab.favs,
            tokens: tokens,
            onTap: () => onSelect(_LibraryTab.favs),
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
          padding: const EdgeInsets.symmetric(
            horizontal: 10,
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

class _SavedCollectionCard extends StatelessWidget {
  const _SavedCollectionCard({
    super.key,
    required this.index,
    required this.collection,
    required this.isExpanded,
    required this.isUnsaving,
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
    required this.onUnsave,
    required this.onEnqueue,
    required this.onToggleLike,
    required this.onAddToPlaylist,
  });

  final int index;
  final BiliCollection collection;
  final bool isExpanded;
  final bool isUnsaving;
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
  final VoidCallback onUnsave;
  final ValueChanged<Track> onEnqueue;
  final ValueChanged<Track> onToggleLike;
  final ValueChanged<Track> onAddToPlaylist;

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
                          _SmallBadge(
                            tokens: tokens,
                            label: kindLabel,
                            highlight: true,
                          ),
                          _SmallBadge(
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
                            key: LibraryPage.savedCollectionPlayAllKey(index),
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
                            label: Text(l10n.libraryPlayAll),
                          ),
                          OutlinedButton.icon(
                            key: LibraryPage.savedCollectionUnsaveKey(index),
                            onPressed: isUnsaving ? null : onUnsave,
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
                            icon: const Icon(
                              Icons.bookmark_remove_outlined,
                              size: 16,
                            ),
                            label: Text(l10n.libraryCollectionUnsave),
                          ),
                          TextButton.icon(
                            key: LibraryPage.savedCollectionExpandKey(index),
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
                      key: LibraryPage.savedCollectionTrackRowKey(index, i),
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

class _PlaylistNameDialog extends StatefulWidget {
  const _PlaylistNameDialog({
    required this.title,
    required this.confirmLabel,
    this.initialName,
  });

  final String title;
  final String confirmLabel;
  final String? initialName;

  static Future<String?> show(
    BuildContext context, {
    required String title,
    required String confirmLabel,
    String? initialName,
  }) {
    return showDialog<String>(
      context: context,
      barrierDismissible: true,
      barrierColor: BiliBeatsTokens.of(context).modalBarrier,
      builder: (_) => _PlaylistNameDialog(
        title: title,
        confirmLabel: confirmLabel,
        initialName: initialName,
      ),
    );
  }

  @override
  State<_PlaylistNameDialog> createState() => _PlaylistNameDialogState();
}

class _PlaylistNameDialogState extends State<_PlaylistNameDialog> {
  late final TextEditingController _controller;
  String? _validationError;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialName ?? '');
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final l10n = AppLocalizations.of(context);
    final trimmed = _controller.text.trim();
    if (trimmed.isEmpty) {
      setState(() => _validationError = l10n.libraryPlaylistNameEmpty);
      return;
    }
    Navigator.of(context).pop(trimmed);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = BiliBeatsTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final onPrimary = Theme.of(context).colorScheme.onPrimary;

    final radius = BorderRadius.circular(BiliBeatsLayout.islandRadius);
    return Dialog(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: radius),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: LiquidGlassSurface(
          variant: LiquidGlassVariant.modal,
          useBackdropGroup: false,
          borderRadius: radius,
          child: SingleChildScrollView(
            padding: EdgeInsets.all(tokens.spaceXl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(
                  widget.title,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                SizedBox(height: tokens.spaceMd),
                TextField(
                  key: LibraryPage.playlistNameFieldKey,
                  controller: _controller,
                  autofocus: true,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _submit(),
                  onChanged: (_) {
                    if (_validationError != null) {
                      setState(() => _validationError = null);
                    }
                  },
                  style: TextStyle(fontSize: 13, color: tokens.textPrimary),
                  decoration: InputDecoration(
                    labelText: l10n.libraryPlaylistNameLabel,
                    hintText: l10n.libraryPlaylistNameHint,
                  ),
                ),
                if (_validationError != null) ...<Widget>[
                  SizedBox(height: tokens.spaceXs),
                  Text(
                    _validationError!,
                    style: TextStyle(fontSize: 12, color: tokens.errorText),
                  ),
                ],
                SizedBox(height: tokens.spaceLg),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: <Widget>[
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(null),
                      style: TextButton.styleFrom(
                        foregroundColor: tokens.textSecondary,
                      ),
                      child: Text(l10n.cancel),
                    ),
                    SizedBox(width: tokens.spaceSm),
                    FilledButton(
                      key: LibraryPage.playlistDialogConfirmKey,
                      onPressed: _submit,
                      style: FilledButton.styleFrom(
                        backgroundColor: tokens.accent,
                        foregroundColor: onPrimary,
                        shape: const StadiumBorder(),
                      ),
                      child: Text(widget.confirmLabel),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DeletePlaylistDialog extends StatelessWidget {
  const _DeletePlaylistDialog({required this.playlistName});

  final String playlistName;

  static Future<bool?> show(
    BuildContext context, {
    required String playlistName,
  }) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: true,
      barrierColor: BiliBeatsTokens.of(context).modalBarrier,
      builder: (_) => _DeletePlaylistDialog(playlistName: playlistName),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = BiliBeatsTokens.of(context);
    final l10n = AppLocalizations.of(context);

    final radius = BorderRadius.circular(BiliBeatsLayout.islandRadius);
    return Dialog(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: radius),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: LiquidGlassSurface(
          variant: LiquidGlassVariant.modal,
          useBackdropGroup: false,
          borderRadius: radius,
          child: SingleChildScrollView(
            padding: EdgeInsets.all(tokens.spaceXl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(
                      Icons.warning_amber_rounded,
                      size: 22,
                      color: tokens.errorText,
                    ),
                    SizedBox(width: tokens.spaceSm),
                    Expanded(
                      child: Text(
                        l10n.libraryPlaylistDeleteTitle,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                  ],
                ),
                SizedBox(height: tokens.spaceMd),
                Text(
                  l10n.libraryPlaylistDeleteConfirm(playlistName),
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: tokens.textSecondary,
                  ),
                ),
                SizedBox(height: tokens.spaceLg),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: <Widget>[
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(false),
                      style: TextButton.styleFrom(
                        foregroundColor: tokens.textSecondary,
                      ),
                      child: Text(l10n.cancel),
                    ),
                    SizedBox(width: tokens.spaceSm),
                    FilledButton(
                      key: LibraryPage.playlistDeleteConfirmKey,
                      onPressed: () => Navigator.of(context).pop(true),
                      style: FilledButton.styleFrom(
                        backgroundColor: tokens.toastError,
                        foregroundColor: tokens.toastErrorForeground,
                        shape: const StadiumBorder(),
                      ),
                      child: Text(l10n.libraryPlaylistDelete),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SmallBadge extends StatelessWidget {
  const _SmallBadge({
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
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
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
          fontSize: 10,
          fontWeight: FontWeight.w600,
          color: highlight ? tokens.accent : tokens.textSecondary,
        ),
      ),
    );
  }
}

class _CenteredScrollContainer extends StatelessWidget {
  const _CenteredScrollContainer({
    required this.child,
    this.bottomInset = 0,
  });

  final Widget child;
  final double bottomInset;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final minHeight = constraints.maxHeight.isFinite
            ? (constraints.maxHeight - bottomInset).clamp(0.0, double.infinity)
            : 0.0;
        return SingleChildScrollView(
          padding: EdgeInsets.only(bottom: bottomInset),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: minHeight),
            child: Center(child: child),
          ),
        );
      },
    );
  }
}

class _LibraryLoadingState extends StatelessWidget {
  const _LibraryLoadingState({
    required this.tokens,
    required this.l10n,
    this.bottomInset = 0,
  });

  final BiliBeatsTokens tokens;
  final AppLocalizations l10n;
  final double bottomInset;

  @override
  Widget build(BuildContext context) {
    return _CenteredScrollContainer(
      bottomInset: bottomInset,
      child: Padding(
        padding: EdgeInsets.all(tokens.spaceMd),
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
    this.bottomInset = 0,
  });

  final BiliBeatsTokens tokens;
  final IconData icon;
  final String title;
  final String hint;
  final double bottomInset;

  @override
  Widget build(BuildContext context) {
    return _CenteredScrollContainer(
      bottomInset: bottomInset,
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
    required this.retryKey,
    required this.message,
    required this.onRetry,
    this.bottomInset = 0,
  });

  final BiliBeatsTokens tokens;
  final AppLocalizations l10n;
  final Key retryKey;
  final String message;
  final VoidCallback onRetry;
  final double bottomInset;

  @override
  Widget build(BuildContext context) {
    final onPrimary = Theme.of(context).colorScheme.onPrimary;
    return _CenteredScrollContainer(
      bottomInset: bottomInset,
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
                color: tokens.errorText,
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
