import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/bridge/api.dart';
import '../core/bridge/app_providers.dart';
import '../core/bridge/bridge_session.dart';
import '../core/design_system/tokens.dart';
import '../core/l10n/generated/app_localizations.dart';
import '../features/auth/qr_login_dialog.dart';
import '../features/library/library_page.dart';
import '../features/search/search_page.dart';
import '../features/settings/settings_page.dart';
import '../shared/utils/local_toast.dart';
import '../shared/widgets/artwork_image.dart';
import '../shared/widgets/player_bar.dart';
import '../shared/widgets/queue_drawer.dart';

/// Primary desktop navigation destinations inside [BiliBeatsShell].
enum AppSection { search, library, settings }

/// Apple Music–inspired responsive desktop shell hosting the sidebar, top bar,
/// main content slot, persistent [PlayerBar], slide-over [QueueDrawer],
/// expandable lyrics overlay slot, and global toast notifications.
class BiliBeatsShell extends ConsumerStatefulWidget {
  const BiliBeatsShell({
    super.key,
    this.initialSection = AppSection.search,
    this.searchBuilder,
    this.libraryBuilder,
    this.settingsBuilder,
    this.lyricsOverlayBuilder,
    this.onAuthTap,
    this.onSearchSubmit,
  });

  static const searchFieldKey = ValueKey<String>('shell_search_field');
  static const themeToggleKey = ValueKey<String>('shell_theme_toggle');
  static const localeToggleKey = ValueKey<String>('shell_locale_toggle');
  static const authChipKey = ValueKey<String>('shell_auth_chip');
  static const accountLogoutKey = ValueKey<String>('shell_account_logout');
  static const accountCloseKey = ValueKey<String>('shell_account_close');
  static const toastCloseKey = ValueKey<String>('shell_toast_close');

  static Key navItemKey(AppSection section) =>
      ValueKey<String>('shell_nav_${section.name}');

  final AppSection initialSection;
  final Widget Function(BuildContext context, String query)? searchBuilder;
  final WidgetBuilder? libraryBuilder;
  final WidgetBuilder? settingsBuilder;
  final Widget Function(BuildContext context, VoidCallback onClose)?
  lyricsOverlayBuilder;
  final VoidCallback? onAuthTap;
  final ValueChanged<String>? onSearchSubmit;

  @override
  ConsumerState<BiliBeatsShell> createState() => _BiliBeatsShellState();
}

class _BiliBeatsShellState extends ConsumerState<BiliBeatsShell> {
  static const _toastDuration = Duration(seconds: 4);

  final _searchController = TextEditingController();
  late AppSection _section;
  late final Set<AppSection> _visitedSections;
  String _searchQuery = '';
  bool _queueOpen = false;
  bool _lyricsOpen = false;
  ToastEvent? _activeToast;
  Timer? _toastTimer;

  @override
  void initState() {
    super.initState();
    _section = widget.initialSection;
    _visitedSections = <AppSection>{_section};
    _searchController.addListener(() {
      if (mounted) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _toastTimer?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _showToast(ToastEvent event) {
    _toastTimer?.cancel();
    setState(() => _activeToast = event);
    _toastTimer = Timer(_toastDuration, () {
      if (mounted) {
        setState(() => _activeToast = null);
      }
    });
  }

  void _dismissToast() {
    _toastTimer?.cancel();
    if (_activeToast != null) {
      setState(() => _activeToast = null);
    }
  }

  void _submitSearch(String raw) {
    final query = raw.trim();
    setState(() {
      _searchQuery = query;
      _section = AppSection.search;
      _visitedSections.add(AppSection.search);
    });
    widget.onSearchSubmit?.call(query);
  }

  void _openLyrics() {
    setState(() => _lyricsOpen = true);
  }

  void _closeLyrics() {
    setState(() => _lyricsOpen = false);
  }

  void _toggleLyrics() {
    setState(() => _lyricsOpen = !_lyricsOpen);
  }

  void _toggleQueue() {
    setState(() => _queueOpen = !_queueOpen);
  }

  void _handleEscape() {
    if (_lyricsOpen) {
      _closeLyrics();
    } else if (_queueOpen) {
      setState(() => _queueOpen = false);
    }
  }

  AppPreferences _currentOrDefaultPrefs() {
    return ref.read(appPreferencesProvider).value ??
        const AppPreferences(
          themeMode: 'system',
          locale: 'zh',
          motionMode: 'immersive',
          audioQuality: AudioQuality.high,
          volume: 0.8,
          playMode: PlayMode.sequential,
        );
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

  void _toggleThemeMode() {
    final current = _currentOrDefaultPrefs();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final nextMode = isDark ? 'light' : 'dark';
    unawaited(
      ref
          .read(appPreferencesProvider.notifier)
          .updatePreferences(
            AppPreferences(
              themeMode: nextMode,
              locale: current.locale,
              motionMode: current.motionMode,
              audioQuality: current.audioQuality,
              volume: current.volume,
              playMode: current.playMode,
            ),
          )
          .then<void>((_) {}, onError: _reportError),
    );
  }

  void _toggleLocale() {
    final current = _currentOrDefaultPrefs();
    final isZh = Localizations.localeOf(context).languageCode == 'zh';
    final nextLocale = isZh ? 'en' : 'zh';
    unawaited(
      ref
          .read(appPreferencesProvider.notifier)
          .updatePreferences(
            AppPreferences(
              themeMode: current.themeMode,
              locale: nextLocale,
              motionMode: current.motionMode,
              audioQuality: current.audioQuality,
              volume: current.volume,
              playMode: current.playMode,
            ),
          )
          .then<void>((_) {}, onError: _reportError),
    );
  }

  void _handleAuthTap(AuthStatus? auth) {
    final override = widget.onAuthTap;
    if (override != null) {
      override();
      return;
    }
    if (auth?.loggedIn == true) {
      unawaited(
        showDialog<void>(
          context: context,
          builder: (_) => _AccountDialog(auth: auth!),
        ),
      );
    } else {
      unawaited(QrLoginDialog.show(context));
    }
  }

  Widget _buildSectionContent(
    AppSection section,
    BuildContext context,
  ) {
    if (!_visitedSections.contains(section)) {
      return const SizedBox.shrink();
    }
    return switch (section) {
      AppSection.search =>
        widget.searchBuilder?.call(context, _searchQuery) ??
            SearchPage(query: _searchQuery),
      AppSection.library =>
        widget.libraryBuilder?.call(context) ?? const LibraryPage(),
      AppSection.settings =>
        widget.settingsBuilder?.call(context) ?? const SettingsPage(),
    };
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<ToastEvent>>(toastStreamProvider, (_, next) {
      final event = next.value;
      if (event != null) {
        _showToast(event);
      }
    });
    ref.listen<LocalToastMessage?>(localToastProvider, (_, next) {
      if (next != null) {
        _showToast(next.event);
      }
    });

    final tokens = BiliBeatsTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final auth = ref.watch(authStatusProvider).value;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): _handleEscape,
      },
      child: Focus(
        autofocus: false,
        child: Scaffold(
          backgroundColor: tokens.bgCanvas,
          body: LayoutBuilder(
            builder: (context, constraints) {
              final isCompact =
                  constraints.maxWidth < BiliBeatsLayout.compactBreakpoint;
              final sidebarWidth = isCompact
                  ? BiliBeatsLayout.sidebarCompactWidth
                  : BiliBeatsLayout.sidebarWidth;

              return Column(
                children: <Widget>[
                  Expanded(
                    child: Stack(
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            _Sidebar(
                              width: sidebarWidth,
                              activeSection: _section,
                              auth: auth,
                              tokens: tokens,
                              l10n: l10n,
                              onSelectSection: (section) {
                                setState(() {
                                  _section = section;
                                  _visitedSections.add(section);
                                });
                              },
                              onAuthTap: () => _handleAuthTap(auth),
                            ),
                            Expanded(
                              child: Column(
                                children: <Widget>[
                                  _TopBar(
                                    controller: _searchController,
                                    tokens: tokens,
                                    l10n: l10n,
                                    onSearchSubmit: _submitSearch,
                                    onToggleTheme: _toggleThemeMode,
                                    onToggleLocale: _toggleLocale,
                                  ),
                                  Expanded(
                                    child: ClipRect(
                                      child: Stack(
                                        children: <Widget>[
                                          Positioned.fill(
                                            child: ColoredBox(
                                              color: tokens.bgCanvas,
                                              child: IndexedStack(
                                                index: _section.index,
                                                children: <Widget>[
                                                  for (final section
                                                      in AppSection.values)
                                                    KeyedSubtree(
                                                      key: ValueKey<AppSection>(
                                                        section,
                                                      ),
                                                      child:
                                                          _buildSectionContent(
                                                            section,
                                                            context,
                                                          ),
                                                    ),
                                                ],
                                              ),
                                            ),
                                          ),
                                          Align(
                                            alignment: Alignment.centerRight,
                                            child: AnimatedSwitcher(
                                              duration: tokens.motionMedium,
                                              switchInCurve:
                                                  tokens.curveStandard,
                                              switchOutCurve:
                                                  tokens.curveStandard,
                                              transitionBuilder:
                                                  (child, animation) {
                                                    return SlideTransition(
                                                      position:
                                                          Tween<Offset>(
                                                            begin: const Offset(
                                                              1,
                                                              0,
                                                            ),
                                                            end: Offset.zero,
                                                          ).animate(animation),
                                                      child: child,
                                                    );
                                                  },
                                              child: _queueOpen
                                                  ? QueueDrawer(
                                                      key: const ValueKey<String>(
                                                        'shell_queue_drawer_open',
                                                      ),
                                                      onClose: () => setState(
                                                        () =>
                                                            _queueOpen = false,
                                                      ),
                                                    )
                                                  : const SizedBox.shrink(
                                                      key: ValueKey<String>(
                                                        'shell_queue_drawer_closed',
                                                      ),
                                                    ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        // Expandable full-surface lyrics overlay (above shell, keeps PlayerBar accessible).
                        Positioned.fill(
                          child: IgnorePointer(
                            ignoring: !_lyricsOpen,
                            child: AnimatedSwitcher(
                              duration: tokens.motionSlow,
                              switchInCurve: tokens.curveEmphasized,
                              switchOutCurve: tokens.curveStandard,
                              transitionBuilder: (child, animation) {
                                return SlideTransition(
                                  position: Tween<Offset>(
                                    begin: const Offset(0, 0.08),
                                    end: Offset.zero,
                                  ).animate(animation),
                                  child: FadeTransition(
                                    opacity: animation,
                                    child: child,
                                  ),
                                );
                              },
                              child: _lyricsOpen
                                  ? ColoredBox(
                                      key: const ValueKey<String>(
                                        'shell_lyrics_overlay_open',
                                      ),
                                      color: tokens.bgCanvas,
                                      child:
                                          widget.lyricsOverlayBuilder?.call(
                                            context,
                                            _closeLyrics,
                                          ) ??
                                          _DefaultLyricsPlaceholder(
                                            l10n: l10n,
                                            tokens: tokens,
                                            onClose: _closeLyrics,
                                          ),
                                    )
                                  : const SizedBox.shrink(
                                      key: ValueKey<String>(
                                        'shell_lyrics_overlay_closed',
                                      ),
                                    ),
                            ),
                          ),
                        ),
                        // Global floating toast banner (centered above PlayerBar so it never blocks QueueDrawer header actions).
                        Positioned(
                          bottom: tokens.spaceLg,
                          left: tokens.spaceLg,
                          right: tokens.spaceLg,
                          child: Align(
                            alignment: Alignment.bottomCenter,
                            child: AnimatedSwitcher(
                              duration: tokens.motionMedium,
                              switchInCurve: tokens.curveStandard,
                              switchOutCurve: tokens.curveStandard,
                              transitionBuilder: (child, animation) {
                                return SlideTransition(
                                  position: Tween<Offset>(
                                    begin: const Offset(0, 0.25),
                                    end: Offset.zero,
                                  ).animate(animation),
                                  child: FadeTransition(
                                    opacity: animation,
                                    child: child,
                                  ),
                                );
                              },
                              child: _activeToast == null
                                  ? const SizedBox.shrink(
                                      key: ValueKey<String>('toast_empty'),
                                    )
                                  : _ToastBanner(
                                      key: ValueKey<String>(
                                        'toast_${_activeToast!.level.name}_${_activeToast!.message}',
                                      ),
                                      event: _activeToast!,
                                      tokens: tokens,
                                      l10n: l10n,
                                      onDismiss: _dismissToast,
                                    ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  PlayerBar(
                    isQueueOpen: _queueOpen,
                    isLyricsOpen: _lyricsOpen,
                    onOpenLyrics: _lyricsOpen ? _toggleLyrics : _openLyrics,
                    onToggleQueue: _toggleQueue,
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.width,
    required this.activeSection,
    required this.auth,
    required this.tokens,
    required this.l10n,
    required this.onSelectSection,
    required this.onAuthTap,
  });

  final double width;
  final AppSection activeSection;
  final AuthStatus? auth;
  final BiliBeatsTokens tokens;
  final AppLocalizations l10n;
  final ValueChanged<AppSection> onSelectSection;
  final VoidCallback? onAuthTap;

  @override
  Widget build(BuildContext context) {
    final isLoggedIn = auth?.loggedIn ?? false;
    final hasDegraded = auth?.degradedReason != null;
    final displayName = isLoggedIn
        ? (auth?.username?.trim().isNotEmpty == true
              ? auth!.username!
              : l10n.profileLoggedIn)
        : l10n.profileGuest;
    final subtitle = hasDegraded
        ? l10n.profileDegraded
        : (isLoggedIn
              ? (auth?.uid != null ? l10n.authUidLabel(auth!.uid!) : l10n.profileLoggedIn)
              : l10n.loginButton);

    return Container(
      width: width,
      decoration: BoxDecoration(
        color: tokens.bgSidebar,
        border: Border(right: BorderSide(color: tokens.hairline, width: 1)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(
            height: BiliBeatsLayout.topBarHeight,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: tokens.spaceLg),
              child: Row(
                children: <Widget>[
                  Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: tokens.accent,
                      borderRadius: BorderRadius.circular(tokens.radiusSm),
                    ),
                    child: const Icon(
                      Icons.graphic_eq_rounded,
                      size: 17,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      l10n.appTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.3,
                        color: tokens.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          SizedBox(height: tokens.spaceSm),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: tokens.spaceMd),
            child: Column(
              children: <Widget>[
                _NavTile(
                  key: BiliBeatsShell.navItemKey(AppSection.search),
                  icon: Icons.search_rounded,
                  label: l10n.navSearch,
                  selected: activeSection == AppSection.search,
                  tokens: tokens,
                  onTap: () => onSelectSection(AppSection.search),
                ),
                const SizedBox(height: 2),
                _NavTile(
                  key: BiliBeatsShell.navItemKey(AppSection.library),
                  icon: Icons.library_music_rounded,
                  label: l10n.navLibrary,
                  selected: activeSection == AppSection.library,
                  tokens: tokens,
                  onTap: () => onSelectSection(AppSection.library),
                ),
                const SizedBox(height: 2),
                _NavTile(
                  key: BiliBeatsShell.navItemKey(AppSection.settings),
                  icon: Icons.settings_rounded,
                  label: l10n.navSettings,
                  selected: activeSection == AppSection.settings,
                  tokens: tokens,
                  onTap: () => onSelectSection(AppSection.settings),
                ),
              ],
            ),
          ),
          const Spacer(),
          Divider(height: 1, color: tokens.hairline),
          Padding(
            padding: EdgeInsets.all(tokens.spaceMd),
            child: Material(
              color: tokens.bgSurface,
              borderRadius: BorderRadius.circular(tokens.radiusMd),
              child: InkWell(
                key: BiliBeatsShell.authChipKey,
                onTap: onAuthTap,
                borderRadius: BorderRadius.circular(tokens.radiusMd),
                hoverColor: tokens.hoverOverlay,
                child: Padding(
                  padding: EdgeInsets.all(tokens.spaceSm),
                  child: Row(
                    children: <Widget>[
                      ArtworkImage(
                        url: isLoggedIn ? auth?.avatarUrl : null,
                        size: 32,
                        borderRadius: BiliBeatsRadii.pill,
                        placeholderIcon: Icons.person_rounded,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Text(
                              displayName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: tokens.textPrimary,
                              ),
                            ),
                            Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: hasDegraded
                                    ? tokens.toastWarning
                                    : tokens.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (hasDegraded)
                        Container(
                          width: 7,
                          height: 7,
                          margin: const EdgeInsets.only(left: 4),
                          decoration: BoxDecoration(
                            color: tokens.toastWarning,
                            shape: BoxShape.circle,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _NavTile extends StatelessWidget {
  const _NavTile({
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
      borderRadius: BorderRadius.circular(tokens.radiusSm),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(tokens.radiusSm),
        hoverColor: selected ? tokens.accentSoft : tokens.hoverOverlay,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Row(
            children: <Widget>[
              Icon(
                icon,
                size: 19,
                color: selected ? tokens.accent : tokens.textSecondary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: selected ? tokens.accent : tokens.textPrimary,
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

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.controller,
    required this.tokens,
    required this.l10n,
    required this.onSearchSubmit,
    required this.onToggleTheme,
    required this.onToggleLocale,
  });

  final TextEditingController controller;
  final BiliBeatsTokens tokens;
  final AppLocalizations l10n;
  final ValueChanged<String> onSearchSubmit;
  final VoidCallback onToggleTheme;
  final VoidCallback onToggleLocale;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      height: BiliBeatsLayout.topBarHeight,
      padding: EdgeInsets.symmetric(horizontal: tokens.spaceLg),
      decoration: BoxDecoration(
        color: tokens.bgCanvas,
        border: Border(bottom: BorderSide(color: tokens.hairline, width: 1)),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: SizedBox(
                  height: 36,
                  child: TextField(
                    key: BiliBeatsShell.searchFieldKey,
                    controller: controller,
                    textInputAction: TextInputAction.search,
                    onSubmitted: onSearchSubmit,
                    style: TextStyle(fontSize: 13, color: tokens.textPrimary),
                    decoration: InputDecoration(
                      hintText: l10n.searchPlaceholder,
                      prefixIcon: Icon(
                        Icons.search_rounded,
                        size: 18,
                        color: tokens.textTertiary,
                      ),
                      prefixIconConstraints: const BoxConstraints(
                        minWidth: 36,
                        minHeight: 36,
                      ),
                      suffixIcon: controller.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: l10n.close,
                              onPressed: controller.clear,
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
            ),
          ),
          SizedBox(width: tokens.spaceMd),
          IconButton(
            key: BiliBeatsShell.themeToggleKey,
            tooltip: l10n.themeToggleTooltip,
            onPressed: onToggleTheme,
            iconSize: 19,
            constraints: const BoxConstraints.tightFor(width: 34, height: 34),
            padding: EdgeInsets.zero,
            icon: Icon(
              isDark ? Icons.light_mode_rounded : Icons.dark_mode_rounded,
            ),
          ),
          SizedBox(width: tokens.spaceXs),
          Tooltip(
            message: l10n.localeToggleTooltip,
            child: OutlinedButton(
              key: BiliBeatsShell.localeToggleKey,
              onPressed: onToggleLocale,
              style: OutlinedButton.styleFrom(
                foregroundColor: tokens.textPrimary,
                side: BorderSide(color: tokens.hairline),
                backgroundColor: tokens.bgSurface,
                minimumSize: const Size(42, 32),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                shape: const StadiumBorder(),
              ),
              child: Text(
                l10n.localeToggleLabel,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AccountDialog extends ConsumerStatefulWidget {
  const _AccountDialog({required this.auth});

  final AuthStatus auth;

  @override
  ConsumerState<_AccountDialog> createState() => _AccountDialogState();
}

class _AccountDialogState extends ConsumerState<_AccountDialog> {
  bool _isLoggingOut = false;
  String? _errorMessage;

  Future<void> _logout() async {
    if (_isLoggingOut) {
      return;
    }
    setState(() {
      _isLoggingOut = true;
      _errorMessage = null;
    });
    try {
      await ref.read(bridgeSessionProvider).logout();
      if (mounted) {
        Navigator.of(context).pop();
      }
    } on Object catch (error) {
      if (!mounted) {
        return;
      }
      final l10n = AppLocalizations.of(context);
      setState(() {
        _isLoggingOut = false;
        _errorMessage = formatCommandError(l10n, error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = BiliBeatsTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final username = widget.auth.username?.trim();
    final accountHeading = (username != null && username.isNotEmpty)
        ? l10n.authLoggedInAs(username)
        : l10n.profileLoggedIn;

    return Dialog(
      backgroundColor: tokens.bgElevated,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(tokens.radiusLg),
        side: BorderSide(color: tokens.hairline),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: SingleChildScrollView(
          padding: EdgeInsets.all(tokens.spaceXl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              ArtworkImage(
                url: widget.auth.avatarUrl,
                size: 56,
                borderRadius: BiliBeatsRadii.pill,
                placeholderIcon: Icons.person_rounded,
              ),
              SizedBox(height: tokens.spaceMd),
              Text(
                accountHeading,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              if (widget.auth.uid != null) ...<Widget>[
                SizedBox(height: tokens.spaceXs),
                Text(
                  l10n.authUidLabel(widget.auth.uid!),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
              if (widget.auth.degradedReason != null) ...<Widget>[
                SizedBox(height: tokens.spaceSm),
                Text(
                  l10n.authDegradedNotice,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: tokens.toastWarning,
                  ),
                ),
              ],
              if (_errorMessage != null) ...<Widget>[
                SizedBox(height: tokens.spaceSm),
                Text(
                  _errorMessage!,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: tokens.toastError,
                  ),
                ),
              ],
              SizedBox(height: tokens.spaceLg),
              Wrap(
                spacing: tokens.spaceSm,
                runSpacing: tokens.spaceSm,
                alignment: WrapAlignment.center,
                children: <Widget>[
                  OutlinedButton(
                    key: BiliBeatsShell.accountCloseKey,
                    onPressed: _isLoggingOut
                        ? null
                        : () => Navigator.of(context).pop(),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: tokens.textPrimary,
                      side: BorderSide(color: tokens.hairline),
                      backgroundColor: tokens.bgSurface,
                      shape: const StadiumBorder(),
                    ),
                    child: Text(l10n.close),
                  ),
                  FilledButton(
                    key: BiliBeatsShell.accountLogoutKey,
                    onPressed: _isLoggingOut ? null : () => unawaited(_logout()),
                    style: FilledButton.styleFrom(
                      backgroundColor: tokens.toastError,
                      foregroundColor: Colors.white,
                      shape: const StadiumBorder(),
                    ),
                    child: Text(l10n.authLogout),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DefaultLyricsPlaceholder extends StatelessWidget {
  const _DefaultLyricsPlaceholder({
    required this.l10n,
    required this.tokens,
    required this.onClose,
  });

  final AppLocalizations l10n;
  final BiliBeatsTokens tokens;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: <Widget>[
        Center(
          child: Padding(
            padding: EdgeInsets.all(tokens.spaceXl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  Icons.lyrics_outlined,
                  size: 48,
                  color: tokens.textTertiary,
                ),
                SizedBox(height: tokens.spaceMd),
                Text(
                  l10n.lyricsTitle,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                SizedBox(height: tokens.spaceXs),
                Text(
                  l10n.lyricsNoTrack,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
        Positioned(
          top: tokens.spaceLg,
          right: tokens.spaceLg,
          child: IconButton(
            tooltip: l10n.lyricsCollapse,
            onPressed: onClose,
            icon: const Icon(Icons.keyboard_arrow_down_rounded),
          ),
        ),
      ],
    );
  }
}

class _ToastBanner extends StatelessWidget {
  const _ToastBanner({
    super.key,
    required this.event,
    required this.tokens,
    required this.l10n,
    required this.onDismiss,
  });

  final ToastEvent event;
  final BiliBeatsTokens tokens;
  final AppLocalizations l10n;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final (Color bg, IconData icon) = switch (event.level) {
      ToastLevel.info => (tokens.toastInfo, Icons.info_outline_rounded),
      ToastLevel.warning => (tokens.toastWarning, Icons.warning_amber_rounded),
      ToastLevel.error => (tokens.toastError, Icons.error_outline_rounded),
    };

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 360),
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        elevation: 6,
        shadowColor: tokens.shadowColor,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            tokens.spaceMd,
            tokens.spaceSm,
            tokens.spaceXs,
            tokens.spaceSm,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(icon, size: 18, color: Colors.white),
              SizedBox(width: tokens.spaceSm),
              Flexible(
                child: Text(
                  event.message,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: Colors.white,
                  ),
                ),
              ),
              SizedBox(width: tokens.spaceXs),
              IconButton(
                key: BiliBeatsShell.toastCloseKey,
                tooltip: l10n.toastDismiss,
                onPressed: onDismiss,
                iconSize: 16,
                constraints: const BoxConstraints.tightFor(
                  width: 28,
                  height: 28,
                ),
                padding: EdgeInsets.zero,
                style: IconButton.styleFrom(foregroundColor: Colors.white70),
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
