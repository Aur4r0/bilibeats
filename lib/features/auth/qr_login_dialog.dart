import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart';

import '../../core/bridge/api.dart';
import '../../core/bridge/bridge_session.dart';
import '../../core/design_system/tokens.dart';
import '../../core/l10n/generated/app_localizations.dart';
import '../../shared/utils/local_toast.dart';

enum _QrDialogPhase {
  loading,
  waiting,
  scanned,
  confirmed,
  expired,
  unknown,
  error,
}

/// Modal dialog that fetches a Bilibili QR login URL, renders it with a
/// pure-Dart [CustomPaint] QR matrix, and polls status every [pollInterval]
/// until confirmed, expired, errored, or dismissed.
///
/// The session `qrcodeKey` is strictly internal and is never logged, printed,
/// or rendered in UI text (including redacted error messages).
class QrLoginDialog extends ConsumerStatefulWidget {
  const QrLoginDialog({
    super.key,
    this.pollInterval = const Duration(seconds: 2),
  });

  static const qrPaintKey = ValueKey<String>('qr_login_matrix_paint');
  static const refreshButtonKey = ValueKey<String>('qr_login_refresh');
  static const retryButtonKey = ValueKey<String>('qr_login_retry');
  static const closeButtonKey = ValueKey<String>('qr_login_close');
  static const statusTextKey = ValueKey<String>('qr_login_status_text');

  final Duration pollInterval;

  /// Opens [QrLoginDialog] and resolves to the confirmed [AuthStatus] when
  /// login succeeds, or `null` when dismissed before confirmation.
  static Future<AuthStatus?> show(
    BuildContext context, {
    Duration pollInterval = const Duration(seconds: 2),
  }) {
    return showDialog<AuthStatus>(
      context: context,
      barrierDismissible: true,
      builder: (_) => QrLoginDialog(pollInterval: pollInterval),
    );
  }

  @override
  ConsumerState<QrLoginDialog> createState() => _QrLoginDialogState();
}

class _QrLoginDialogState extends ConsumerState<QrLoginDialog> {
  static const _autoCloseDelay = Duration(milliseconds: 900);

  _QrDialogPhase _phase = _QrDialogPhase.loading;
  QrImage? _qrImage;
  String? _qrcodeKey;
  AuthStatus? _confirmedAuth;
  String? _errorMessage;

  Timer? _pollTimer;
  Timer? _autoCloseTimer;
  int _sessionSeq = 0;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    unawaited(_startNewSession());
  }

  @override
  void dispose() {
    _closing = true;
    _sessionSeq++;
    _cancelTimers();
    _qrcodeKey = null;
    super.dispose();
  }

  void _cancelTimers() {
    _pollTimer?.cancel();
    _pollTimer = null;
    _autoCloseTimer?.cancel();
    _autoCloseTimer = null;
  }

  String _sanitizeError(AppLocalizations l10n, Object error, String? key) {
    final formatted = formatCommandError(l10n, error);
    if (key != null && key.isNotEmpty && formatted.contains(key)) {
      return formatted.replaceAll(key, '[redacted]');
    }
    return formatted;
  }

  QrImage _buildQrImage(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) {
      throw StateError('QR URL is empty');
    }
    final code = QrCode(
      payload: QrPayload.fromString(trimmed),
      errorCorrectLevel: QrErrorCorrectLevel.medium,
    );
    return QrImage(code);
  }

  Future<void> _startNewSession() async {
    if (_closing) {
      return;
    }
    _cancelTimers();
    final seq = ++_sessionSeq;
    _qrcodeKey = null;

    setState(() {
      _phase = _QrDialogPhase.loading;
      _qrImage = null;
      _confirmedAuth = null;
      _errorMessage = null;
    });

    final session = ref.read(bridgeSessionProvider);
    try {
      final info = await session.startQrLogin();
      if (!mounted || _closing || seq != _sessionSeq) {
        return;
      }
      final image = _buildQrImage(info.url);
      _qrcodeKey = info.qrcodeKey;
      setState(() {
        _qrImage = image;
        _phase = _QrDialogPhase.waiting;
      });
      _scheduleNextPoll(seq);
    } on Object catch (error) {
      if (!mounted || _closing || seq != _sessionSeq) {
        return;
      }
      final l10n = AppLocalizations.of(context);
      setState(() {
        _phase = _QrDialogPhase.error;
        _qrImage = null;
        _errorMessage = error is BridgeError
            ? _sanitizeError(l10n, error, null)
            : l10n.authQrLoadError;
      });
    }
  }

  void _scheduleNextPoll(int seq) {
    if (_closing || seq != _sessionSeq) {
      return;
    }
    _pollTimer?.cancel();
    _pollTimer = Timer(widget.pollInterval, () {
      _pollTimer = null;
      unawaited(_pollOnce(seq));
    });
  }

  Future<void> _pollOnce(int seq) async {
    final key = _qrcodeKey;
    if (!mounted ||
        _closing ||
        seq != _sessionSeq ||
        key == null ||
        key.isEmpty) {
      return;
    }

    final session = ref.read(bridgeSessionProvider);
    try {
      final result = await session.pollQrLogin(key);
      if (!mounted || _closing || seq != _sessionSeq) {
        return;
      }
      switch (result.status) {
        case QrPollStatus.waiting:
          if (_phase != _QrDialogPhase.waiting) {
            setState(() => _phase = _QrDialogPhase.waiting);
          }
          _scheduleNextPoll(seq);
        case QrPollStatus.scanned:
          if (_phase != _QrDialogPhase.scanned) {
            setState(() => _phase = _QrDialogPhase.scanned);
          }
          _scheduleNextPoll(seq);
        case QrPollStatus.success:
          _cancelTimers();
          _qrcodeKey = null;
          setState(() {
            _phase = _QrDialogPhase.confirmed;
            _confirmedAuth = result.auth;
          });
          _autoCloseTimer = Timer(_autoCloseDelay, () {
            if (mounted && !_closing && seq == _sessionSeq) {
              _closing = true;
              _sessionSeq++;
              _qrcodeKey = null;
              _cancelTimers();
              Navigator.of(context).pop(result.auth);
            }
          });
        case QrPollStatus.expired:
          _cancelTimers();
          _qrcodeKey = null;
          setState(() => _phase = _QrDialogPhase.expired);
        case QrPollStatus.unknown:
          _cancelTimers();
          _qrcodeKey = null;
          setState(() => _phase = _QrDialogPhase.unknown);
      }
    } on Object catch (error) {
      if (!mounted || _closing || seq != _sessionSeq) {
        return;
      }
      _cancelTimers();
      final l10n = AppLocalizations.of(context);
      final sanitized = _sanitizeError(l10n, error, key);
      _qrcodeKey = null;
      setState(() {
        _phase = _QrDialogPhase.error;
        _errorMessage = sanitized;
      });
    }
  }

  void _close() {
    if (_closing) {
      return;
    }
    _closing = true;
    _sessionSeq++;
    _qrcodeKey = null;
    _cancelTimers();
    Navigator.of(context).pop(_confirmedAuth);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = BiliBeatsTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final onPrimary = Theme.of(context).colorScheme.onPrimary;

    final (String statusText, Color statusColor, IconData? statusIcon) =
        switch (_phase) {
          _QrDialogPhase.loading => (
            l10n.authGeneratingQr,
            tokens.textSecondary,
            null,
          ),
          _QrDialogPhase.waiting => (
            l10n.authStatusWaiting,
            tokens.textSecondary,
            Icons.qr_code_scanner_rounded,
          ),
          _QrDialogPhase.scanned => (
            l10n.authStatusScanned,
            tokens.accent,
            Icons.phone_iphone_rounded,
          ),
          _QrDialogPhase.confirmed => (
            l10n.authStatusSuccess,
            tokens.accent,
            Icons.check_circle_rounded,
          ),
          _QrDialogPhase.expired => (
            l10n.authStatusExpired,
            tokens.toastWarning,
            Icons.schedule_rounded,
          ),
          _QrDialogPhase.unknown => (
            l10n.authStatusUnknown,
            tokens.toastWarning,
            Icons.help_outline_rounded,
          ),
          _QrDialogPhase.error => (
            _errorMessage ?? l10n.authQrLoadError,
            tokens.toastError,
            Icons.error_outline_rounded,
          ),
        };

    final displayName = _confirmedAuth?.username?.trim();
    final showRefresh =
        _phase == _QrDialogPhase.expired || _phase == _QrDialogPhase.unknown;
    final showRetry = _phase == _QrDialogPhase.error;

    return Dialog(
      backgroundColor: tokens.bgElevated,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(tokens.radiusLg),
        side: BorderSide(color: tokens.hairline),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: SingleChildScrollView(
          padding: EdgeInsets.all(tokens.spaceXl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      l10n.authTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    key: QrLoginDialog.closeButtonKey,
                    tooltip: l10n.close,
                    onPressed: _close,
                    icon: const Icon(Icons.close_rounded, size: 19),
                  ),
                ],
              ),
              SizedBox(height: tokens.spaceSm),
              Text(
                l10n.authScanPrompt,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              SizedBox(height: tokens.spaceLg),
              _QrSurface(
                phase: _phase,
                qrImage: _qrImage,
                tokens: tokens,
                onRefresh: () => unawaited(_startNewSession()),
              ),
              SizedBox(height: tokens.spaceLg),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  if (statusIcon != null) ...<Widget>[
                    Icon(statusIcon, size: 17, color: statusColor),
                    SizedBox(width: tokens.spaceSm),
                  ],
                  Flexible(
                    child: Text(
                      statusText,
                      key: QrLoginDialog.statusTextKey,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w500,
                        color: statusColor,
                      ),
                    ),
                  ),
                ],
              ),
              if (_phase == _QrDialogPhase.confirmed &&
                  displayName != null &&
                  displayName.isNotEmpty) ...<Widget>[
                SizedBox(height: tokens.spaceXs),
                Text(
                  l10n.authLoggedInAs(displayName),
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
              SizedBox(height: tokens.spaceLg),
              Wrap(
                spacing: tokens.spaceSm,
                runSpacing: tokens.spaceSm,
                alignment: WrapAlignment.center,
                children: <Widget>[
                  if (showRefresh)
                    FilledButton.icon(
                      key: QrLoginDialog.refreshButtonKey,
                      onPressed: () => unawaited(_startNewSession()),
                      style: FilledButton.styleFrom(
                        backgroundColor: tokens.accent,
                        foregroundColor: onPrimary,
                        padding: EdgeInsets.symmetric(
                          horizontal: tokens.spaceLg,
                          vertical: tokens.spaceSm,
                        ),
                        shape: const StadiumBorder(),
                      ),
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: Text(l10n.authRefreshQr),
                    ),
                  if (showRetry)
                    FilledButton.icon(
                      key: QrLoginDialog.retryButtonKey,
                      onPressed: () => unawaited(_startNewSession()),
                      style: FilledButton.styleFrom(
                        backgroundColor: tokens.accent,
                        foregroundColor: onPrimary,
                        padding: EdgeInsets.symmetric(
                          horizontal: tokens.spaceLg,
                          vertical: tokens.spaceSm,
                        ),
                        shape: const StadiumBorder(),
                      ),
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: Text(l10n.retry),
                    ),
                  if (!showRefresh && !showRetry)
                    OutlinedButton(
                      onPressed: _close,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: tokens.textPrimary,
                        side: BorderSide(color: tokens.hairline),
                        backgroundColor: tokens.bgSurface,
                        padding: EdgeInsets.symmetric(
                          horizontal: tokens.spaceLg,
                          vertical: tokens.spaceSm,
                        ),
                        shape: const StadiumBorder(),
                      ),
                      child: Text(l10n.close),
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

class _QrSurface extends StatelessWidget {
  const _QrSurface({
    required this.phase,
    required this.qrImage,
    required this.tokens,
    required this.onRefresh,
  });

  final _QrDialogPhase phase;
  final QrImage? qrImage;
  final BiliBeatsTokens tokens;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    const double frameSize = 204;
    final image = qrImage;
    final dimQr =
        phase == _QrDialogPhase.expired ||
        phase == _QrDialogPhase.unknown ||
        phase == _QrDialogPhase.error;

    return Container(
      width: frameSize,
      height: frameSize,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: image != null ? Colors.white : tokens.bgSurface,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        border: Border.all(color: tokens.hairline),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: <Widget>[
          if (image != null)
            Positioned.fill(
              child: Opacity(
                opacity: dimQr ? 0.16 : 1.0,
                child: CustomPaint(
                  key: QrLoginDialog.qrPaintKey,
                  painter: _QrMatrixPainter(qrImage: image),
                ),
              ),
            ),
          if (phase == _QrDialogPhase.loading)
            SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(
                strokeWidth: 2.4,
                color: tokens.accent,
              ),
            )
          else if (phase == _QrDialogPhase.scanned)
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: tokens.bgElevated.withValues(alpha: 0.92),
                shape: BoxShape.circle,
                border: Border.all(color: tokens.hairline),
              ),
              child: Icon(
                Icons.phone_iphone_rounded,
                size: 24,
                color: tokens.accent,
              ),
            )
          else if (phase == _QrDialogPhase.confirmed)
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: tokens.accent,
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.check_rounded,
                size: 32,
                color: Colors.white,
              ),
            )
          else if (phase == _QrDialogPhase.expired ||
              phase == _QrDialogPhase.unknown)
            Material(
              color: tokens.bgElevated.withValues(alpha: 0.9),
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: onRefresh,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Icon(
                    Icons.refresh_rounded,
                    size: 28,
                    color: tokens.textPrimary,
                  ),
                ),
              ),
            )
          else if (phase == _QrDialogPhase.error)
            Icon(
              Icons.error_outline_rounded,
              size: 40,
              color: tokens.toastError,
            ),
        ],
      ),
    );
  }
}

class _QrMatrixPainter extends CustomPainter {
  const _QrMatrixPainter({required this.qrImage});

  static const int _quietZoneModules = 4;

  final QrImage qrImage;

  @override
  void paint(Canvas canvas, Size size) {
    final side = size.shortestSide;
    if (side <= 0) {
      return;
    }
    final moduleCount = qrImage.moduleCount;
    final totalModules = moduleCount + (_quietZoneModules * 2);
    final moduleSize = side / totalModules;
    final offsetX = (size.width - side) / 2 + (_quietZoneModules * moduleSize);
    final offsetY = (size.height - side) / 2 + (_quietZoneModules * moduleSize);

    final bgPaint = Paint()..color = Colors.white;
    canvas.drawRect(Offset.zero & size, bgPaint);

    final darkPaint = Paint()
      ..color = Colors.black
      ..isAntiAlias = false;

    for (var row = 0; row < moduleCount; row++) {
      final top = offsetY + row * moduleSize;
      final bottom = offsetY + (row + 1) * moduleSize;
      for (var col = 0; col < moduleCount; col++) {
        if (!qrImage.isDark(row, col)) {
          continue;
        }
        final left = offsetX + col * moduleSize;
        final right = offsetX + (col + 1) * moduleSize;
        canvas.drawRect(Rect.fromLTRB(left, top, right, bottom), darkPaint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _QrMatrixPainter oldDelegate) {
    return oldDelegate.qrImage != qrImage;
  }
}
