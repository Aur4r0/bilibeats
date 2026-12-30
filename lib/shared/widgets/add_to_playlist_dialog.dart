import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/bridge/api.dart';
import '../../core/bridge/app_providers.dart';
import '../../core/design_system/tokens.dart';
import '../../core/l10n/generated/app_localizations.dart';
import '../utils/local_toast.dart';
import 'artwork_image.dart';
import 'liquid_glass_surface.dart';

/// Reusable picker dialog for adding a [Track] to any custom local playlist,
/// moving it out of [sourcePlaylistId], or creating a new playlist inline.
class AddToPlaylistDialog extends ConsumerStatefulWidget {
  const AddToPlaylistDialog({
    super.key,
    required this.track,
    this.sourcePlaylistId,
  });

  static const createNameFieldKey = ValueKey<String>(
    'add_to_playlist_create_field',
  );
  static const createSubmitButtonKey = ValueKey<String>(
    'add_to_playlist_create_submit',
  );
  static const closeButtonKey = ValueKey<String>('add_to_playlist_close');
  static const retryButtonKey = ValueKey<String>('add_to_playlist_retry');
  static const inlineErrorKey = ValueKey<String>(
    'add_to_playlist_inline_error',
  );

  static Key playlistOptionKey(int playlistId) =>
      ValueKey<String>('add_to_playlist_option_$playlistId');

  final Track track;
  final int? sourcePlaylistId;

  /// Opens [AddToPlaylistDialog] and resolves to `true` when the track was
  /// added or moved, `false` when it was already present or dismissed without
  /// changing playlists, or `null` if cancelled/dismissed.
  static Future<bool?> show(
    BuildContext context, {
    required Track track,
    int? sourcePlaylistId,
  }) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: true,
      barrierColor: BiliBeatsTokens.of(context).modalBarrier,
      builder: (_) =>
          AddToPlaylistDialog(track: track, sourcePlaylistId: sourcePlaylistId),
    );
  }

  @override
  ConsumerState<AddToPlaylistDialog> createState() =>
      _AddToPlaylistDialogState();
}

class _AddToPlaylistDialogState extends ConsumerState<AddToPlaylistDialog> {
  final TextEditingController _nameController = TextEditingController();
  bool _isBusy = false;
  String? _inlineError;

  bool get _isMoveMode => widget.sourcePlaylistId != null;

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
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

  void _showError(Object error) {
    if (!mounted) {
      return;
    }
    final l10n = AppLocalizations.of(context);
    final message = formatCommandError(l10n, error);
    setState(() => _inlineError = message);
    ref.read(localToastProvider.notifier).showError(message);
  }

  Future<void> _selectTarget(Playlist target) async {
    if (_isBusy) {
      return;
    }
    setState(() {
      _isBusy = true;
      _inlineError = null;
    });
    try {
      final notifier = ref.read(playlistsProvider.notifier);
      if (_isMoveMode) {
        await notifier.moveTrackBetweenPlaylists(
          widget.sourcePlaylistId!,
          target.id,
          widget.track,
        );
        if (!mounted) {
          return;
        }
        final l10n = AppLocalizations.of(context);
        _showInfo(l10n.playlistMovedToast(target.name));
        Navigator.of(context).pop(true);
        return;
      }

      final added = await notifier.addToPlaylist(target.id, widget.track);
      if (!mounted) {
        return;
      }
      final l10n = AppLocalizations.of(context);
      _showInfo(
        added
            ? l10n.playlistAddedToast(target.name)
            : l10n.playlistAlreadyInToast(target.name),
      );
      Navigator.of(context).pop(added);
    } on Object catch (error) {
      _showError(error);
    } finally {
      if (mounted) {
        setState(() => _isBusy = false);
      }
    }
  }

  Future<void> _createAndApply() async {
    if (_isBusy) {
      return;
    }
    final l10n = AppLocalizations.of(context);
    final trimmed = _nameController.text.trim();
    if (trimmed.isEmpty) {
      setState(() => _inlineError = l10n.libraryPlaylistNameEmpty);
      return;
    }

    setState(() {
      _isBusy = true;
      _inlineError = null;
    });
    var createdPlaylist = false;
    try {
      final notifier = ref.read(playlistsProvider.notifier);
      final created = await notifier.createPlaylist(trimmed);
      createdPlaylist = true;
      if (!mounted) {
        return;
      }
      _nameController.clear();

      if (_isMoveMode) {
        await notifier.moveTrackBetweenPlaylists(
          widget.sourcePlaylistId!,
          created.id,
          widget.track,
        );
        if (!mounted) {
          return;
        }
        _showInfo(l10n.playlistMovedToast(created.name));
        Navigator.of(context).pop(true);
        return;
      }

      final added = await notifier.addToPlaylist(created.id, widget.track);
      if (!mounted) {
        return;
      }
      _showInfo(
        added
            ? l10n.playlistAddedToast(created.name)
            : l10n.playlistAlreadyInToast(created.name),
      );
      Navigator.of(context).pop(added);
    } on Object catch (error) {
      if (createdPlaylist && mounted) {
        _nameController.clear();
      }
      _showError(error);
    } finally {
      if (mounted) {
        setState(() => _isBusy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = BiliBeatsTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final onPrimary = Theme.of(context).colorScheme.onPrimary;
    final playlistsAsync = ref.watch(playlistsProvider);

    final targets = playlistsAsync.value
        ?.where((p) => !p.isBuiltinLiked && p.id != widget.sourcePlaylistId)
        .toList();

    final radius = BorderRadius.circular(BiliBeatsLayout.islandRadius);
    return Dialog(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: radius),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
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
                    Expanded(
                      child: Text(
                        _isMoveMode
                            ? l10n.playlistMoveDialogTitle
                            : l10n.playlistAddDialogTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                    IconButton(
                      key: AddToPlaylistDialog.closeButtonKey,
                      tooltip: l10n.close,
                      onPressed: _isBusy
                          ? null
                          : () => Navigator.of(context).pop(null),
                      icon: const Icon(Icons.close_rounded, size: 19),
                    ),
                  ],
                ),
                SizedBox(height: tokens.spaceSm),
                Container(
                  padding: EdgeInsets.all(tokens.spaceSm),
                  decoration: BoxDecoration(
                    color: tokens.bgSurface,
                    borderRadius: BorderRadius.circular(tokens.radiusMd),
                    border: Border.all(color: tokens.hairline),
                  ),
                  child: Row(
                    children: <Widget>[
                      ArtworkImage(
                        url: widget.track.coverUrl,
                        size: 40,
                        borderRadius: 6,
                      ),
                      SizedBox(width: tokens.spaceMd),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Text(
                              widget.track.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                            if (widget.track.artist.name.trim().isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                widget.track.artist.name.trim(),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(height: tokens.spaceMd),
                if (targets == null)
                  if (playlistsAsync.hasError)
                    Padding(
                      padding: EdgeInsets.symmetric(vertical: tokens.spaceMd),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            formatCommandError(l10n, playlistsAsync.error!),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 13,
                              color: tokens.errorText,
                            ),
                          ),
                          SizedBox(height: tokens.spaceSm),
                          OutlinedButton.icon(
                            key: AddToPlaylistDialog.retryButtonKey,
                            onPressed: _isBusy
                                ? null
                                : () => ref.invalidate(playlistsProvider),
                            icon: const Icon(Icons.refresh_rounded, size: 16),
                            label: Text(l10n.retry),
                          ),
                        ],
                      ),
                    )
                  else
                    Padding(
                      padding: EdgeInsets.symmetric(vertical: tokens.spaceLg),
                      child: Center(
                        child: SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: tokens.accent,
                          ),
                        ),
                      ),
                    )
                else if (targets.isEmpty)
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: tokens.spaceMd),
                    child: Text(
                      l10n.playlistPickerNoTargets,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  )
                else
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 220),
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: targets.length,
                      separatorBuilder: (_, _) =>
                          SizedBox(height: tokens.spaceXs),
                      itemBuilder: (context, index) {
                        final playlist = targets[index];
                        return Material(
                          color: tokens.bgSurface,
                          borderRadius: BorderRadius.circular(tokens.radiusSm),
                          child: InkWell(
                            key: AddToPlaylistDialog.playlistOptionKey(
                              playlist.id,
                            ),
                            onTap: _isBusy
                                ? null
                                : () => unawaited(_selectTarget(playlist)),
                            borderRadius: BorderRadius.circular(
                              tokens.radiusSm,
                            ),
                            hoverColor: tokens.hoverOverlay,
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
                                    color: tokens.accent,
                                  ),
                                  SizedBox(width: tokens.spaceMd),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: <Widget>[
                                        Text(
                                          playlist.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: Theme.of(context)
                                              .textTheme
                                              .bodyMedium
                                              ?.copyWith(
                                                fontWeight: FontWeight.w500,
                                              ),
                                        ),
                                        Text(
                                          l10n.libraryTrackCount(
                                            playlist.trackCount.toInt(),
                                          ),
                                          maxLines: 1,
                                          style: Theme.of(context)
                                              .textTheme
                                              .bodySmall,
                                        ),
                                      ],
                                    ),
                                  ),
                                  Icon(
                                    _isMoveMode
                                        ? Icons.drive_file_move_outlined
                                        : Icons.add_rounded,
                                    size: 18,
                                    color: tokens.textTertiary,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                SizedBox(height: tokens.spaceMd),
                Divider(height: 1, color: tokens.hairline),
                SizedBox(height: tokens.spaceMd),
                Text(
                  l10n.libraryPlaylistNewTitle,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                SizedBox(height: tokens.spaceSm),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: SizedBox(
                        height: 38,
                        child: TextField(
                          key: AddToPlaylistDialog.createNameFieldKey,
                          controller: _nameController,
                          enabled: !_isBusy,
                          textInputAction: TextInputAction.done,
                          onSubmitted: (_) => unawaited(_createAndApply()),
                          onChanged: (_) {
                            if (_inlineError != null) {
                              setState(() => _inlineError = null);
                            }
                          },
                          style: TextStyle(
                            fontSize: 13,
                            color: tokens.textPrimary,
                          ),
                          decoration: InputDecoration(
                            hintText: l10n.libraryPlaylistNameHint,
                          ),
                        ),
                      ),
                    ),
                    SizedBox(width: tokens.spaceSm),
                    FilledButton(
                      key: AddToPlaylistDialog.createSubmitButtonKey,
                      onPressed: _isBusy
                          ? null
                          : () => unawaited(_createAndApply()),
                      style: FilledButton.styleFrom(
                        backgroundColor: tokens.accent,
                        foregroundColor: onPrimary,
                        disabledBackgroundColor: tokens.bgSurface,
                        disabledForegroundColor: tokens.textTertiary,
                        padding: EdgeInsets.symmetric(
                          horizontal: tokens.spaceMd,
                          vertical: tokens.spaceSm,
                        ),
                        shape: const StadiumBorder(),
                      ),
                      child: _isBusy
                          ? SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: onPrimary,
                              ),
                            )
                          : Text(
                              _isMoveMode
                                  ? l10n.playlistCreateAndMove
                                  : l10n.playlistCreateAndAdd,
                            ),
                    ),
                  ],
                ),
                if (_inlineError != null) ...<Widget>[
                  SizedBox(height: tokens.spaceSm),
                  Text(
                    _inlineError!,
                    key: AddToPlaylistDialog.inlineErrorKey,
                    style: TextStyle(fontSize: 12, color: tokens.errorText),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
