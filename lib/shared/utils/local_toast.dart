import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/bridge/api.dart';
import '../../core/l10n/generated/app_localizations.dart';

/// Monotonically sequenced local toast notification so consecutive identical
/// errors still notify listeners cleanly.
class LocalToastMessage {
  const LocalToastMessage({
    required this.id,
    required this.event,
  });

  final int id;
  final ToastEvent event;
}

class LocalToastNotifier extends Notifier<LocalToastMessage?> {
  int _nextId = 0;

  @override
  LocalToastMessage? build() => null;

  void show(ToastEvent event) {
    _nextId++;
    state = LocalToastMessage(id: _nextId, event: event);
  }

  void showError(String message) {
    show(
      ToastEvent(
        level: ToastLevel.error,
        code: ToastCode.custom,
        message: message,
      ),
    );
  }

  void clear() {
    state = null;
  }
}

final localToastProvider =
    NotifierProvider<LocalToastNotifier, LocalToastMessage?>(
      LocalToastNotifier.new,
    );

/// Formats a structured [ToastEvent] using [AppLocalizations].
String formatToastMessage(AppLocalizations l10n, ToastEvent event) {
  final detail = event.detail?.trim();
  final resolvedDetail = (detail != null && detail.isNotEmpty)
      ? detail
      : l10n.errorGeneric;
  return switch (event.code) {
    ToastCode.queueEnd => l10n.toastQueueEnd,
    ToastCode.loginProfileFetchFailed =>
      l10n.toastLoginProfileFetchFailed(resolvedDetail),
    ToastCode.credentialStoreUnavailable =>
      l10n.toastCredentialStoreUnavailable(resolvedDetail),
    ToastCode.sessionRestoreFailed =>
      l10n.toastSessionRestoreFailed(resolvedDetail),
    ToastCode.autoAdvanceFailed =>
      l10n.toastAutoAdvanceFailed(resolvedDetail),
    ToastCode.consecutiveErrorsStopped =>
      l10n.toastConsecutiveErrorsStopped(event.count ?? 0, resolvedDetail),
    ToastCode.trackSkippedOnError =>
      l10n.toastTrackSkippedOnError(resolvedDetail),
    ToastCode.skipFailed => l10n.toastSkipFailed(resolvedDetail),
    ToastCode.playbackFailed => l10n.toastPlaybackFailed(resolvedDetail),
    ToastCode.custom => event.message,
  };
}

/// Formats a command failure using localized [AppLocalizations] strings.
String formatCommandError(AppLocalizations l10n, Object error) {
  if (error is BridgeError) {
    final detail = error.message.trim();
    if (detail.isNotEmpty) {
      return l10n.errorWithDetail(detail);
    }
  }
  return l10n.errorGeneric;
}
