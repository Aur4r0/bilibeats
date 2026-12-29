import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/bridge/app_providers.dart';
import '../core/l10n/generated/app_localizations.dart';
import '../core/theme/app_theme.dart';
import 'shell_page.dart';

/// Maps a persisted `themeMode` preference string to Flutter's [ThemeMode].
ThemeMode resolveThemeMode(String raw) {
  return switch (raw.trim().toLowerCase()) {
    'light' => ThemeMode.light,
    'dark' => ThemeMode.dark,
    _ => ThemeMode.system,
  };
}

/// Maps a persisted `locale` preference string to a supported [Locale], or
/// `null` to follow the operating system locale.
Locale? resolveAppLocale(String raw) {
  final normalized = raw.trim().toLowerCase().replaceAll('_', '-');
  if (normalized.startsWith('zh')) {
    return const Locale('zh');
  }
  if (normalized.startsWith('en')) {
    return const Locale('en');
  }
  return null;
}

/// Root M1 application widget configured with [BiliBeatsTheme],
/// [AppLocalizations], and preference-driven theme/locale selection.
class BiliBeatsApp extends ConsumerWidget {
  const BiliBeatsApp({
    super.key,
    this.home,
    this.initialSection = AppSection.search,
    this.searchBuilder,
    this.libraryBuilder,
    this.settingsBuilder,
    this.lyricsOverlayBuilder,
    this.onAuthTap,
    this.onSearchSubmit,
  });

  final Widget? home;
  final AppSection initialSection;
  final Widget Function(BuildContext context, String query)? searchBuilder;
  final WidgetBuilder? libraryBuilder;
  final WidgetBuilder? settingsBuilder;
  final Widget Function(BuildContext context, VoidCallback onClose)?
  lyricsOverlayBuilder;
  final VoidCallback? onAuthTap;
  final ValueChanged<String>? onSearchSubmit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final prefs = ref.watch(appPreferencesProvider).value;
    final themeMode = resolveThemeMode(prefs?.themeMode ?? 'system');
    final locale = resolveAppLocale(prefs?.locale ?? 'system');

    return MaterialApp(
      debugShowCheckedModeBanner: false,
      onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
      theme: BiliBeatsTheme.light(),
      darkTheme: BiliBeatsTheme.dark(),
      themeMode: themeMode,
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home:
          home ??
          BiliBeatsShell(
            initialSection: initialSection,
            searchBuilder: searchBuilder,
            libraryBuilder: libraryBuilder,
            settingsBuilder: settingsBuilder,
            lyricsOverlayBuilder: lyricsOverlayBuilder,
            onAuthTap: onAuthTap,
            onSearchSubmit: onSearchSubmit,
          ),
    );
  }
}
