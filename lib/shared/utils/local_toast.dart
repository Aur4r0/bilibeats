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
    show(ToastEvent(level: ToastLevel.error, message: message));
  }

  void clear() {
    state = null;
  }
}

final localToastProvider =
    NotifierProvider<LocalToastNotifier, LocalToastMessage?>(
      LocalToastNotifier.new,
    );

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
