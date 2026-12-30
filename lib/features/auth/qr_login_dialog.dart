import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart';

import '../../core/bridge/api.dart';
import '../../core/bridge/bridge_session.dart';
import '../../core/design_system/tokens.dart';
import '../../core/l10n/generated/app_localizations.dart';
import '../../shared/utils/local_toast.dart';
import '../../shared/widgets/liquid_glass_surface.dart';

enum _LoginMode { qr, sms }

enum _QrDialogPhase {
  loading,
  waiting,
  scanned,
  confirmed,
  expired,
  unknown,
  error,
}

enum _SmsPhase { idle, verifying, sending, codeSent, submitting, error }

/// Modal dialog supporting Bilibili login via QR code (default) or SMS with
/// browser-assisted Geetest verification.
///
/// Sensitive values (`qrcodeKey`, phone number, SMS code, `captchaKey`,
/// Geetest challenge/result tokens) are strictly redacted from error messages
/// and never logged or displayed outside user input fields.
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

  static const qrTabKey = ValueKey<String>('login_mode_qr');
  static const smsTabKey = ValueKey<String>('login_mode_sms');
  static const smsCountryFieldKey = ValueKey<String>('sms_login_country');
  static const smsPhoneFieldKey = ValueKey<String>('sms_login_phone');
  static const smsSendButtonKey = ValueKey<String>('sms_login_send');
  static const smsCodeFieldKey = ValueKey<String>('sms_login_code');
  static const smsSubmitButtonKey = ValueKey<String>('sms_login_submit');
  static const smsStatusTextKey = ValueKey<String>('sms_login_status');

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
      barrierColor: BiliBeatsTokens.of(context).modalBarrier,
      builder: (_) => QrLoginDialog(pollInterval: pollInterval),
    );
  }

  @override
  ConsumerState<QrLoginDialog> createState() => _QrLoginDialogState();
}

class _QrLoginDialogState extends ConsumerState<QrLoginDialog> {
  static const _autoCloseDelay = Duration(milliseconds: 900);
  static const _resendCooldownDuration = 60;
  static final _digitsOnly = RegExp(r'^\d+$');

  _LoginMode _mode = _LoginMode.qr;

  // QR state
  _QrDialogPhase _phase = _QrDialogPhase.loading;
  QrImage? _qrImage;
  String? _qrcodeKey;
  AuthStatus? _confirmedAuth;
  String? _errorMessage;

  Timer? _pollTimer;
  Timer? _autoCloseTimer;
  int _sessionSeq = 0;

  // SMS state
  final _countryController = TextEditingController(text: '86');
  final _phoneController = TextEditingController();
  final _codeController = TextEditingController();
  _SmsPhase _smsPhase = _SmsPhase.idle;
  String? _smsCaptchaKey;
  String? _smsMessage;
  bool _smsBusy = false;
  int _smsCooldownSeconds = 0;
  Timer? _smsCooldownTimer;
  int _smsSeq = 0;
  int _smsCooldownSeq = 0;

  bool _closing = false;
  final Set<String> _redactionSecrets = <String>{};

  @override
  void initState() {
    super.initState();
    unawaited(_startNewSession());
  }

  @override
  void dispose() {
    _closing = true;
    _sessionSeq++;
    _smsSeq++;
    _smsCooldownSeq++;
    _cancelTimers();
    _clearSecrets();
    _redactionSecrets.clear();
    _countryController.dispose();
    _phoneController.dispose();
    _codeController.dispose();
    super.dispose();
  }

  void _recordSecret(String? value) {
    if (value != null && value.isNotEmpty) {
      _redactionSecrets.add(value);
    }
  }

  void _clearSecrets() {
    _qrcodeKey = null;
    _smsCaptchaKey = null;
  }

  void _cancelQrTimers() {
    _pollTimer?.cancel();
    _pollTimer = null;
    _autoCloseTimer?.cancel();
    _autoCloseTimer = null;
  }

  void _cancelSmsCooldownTimer() {
    _smsCooldownTimer?.cancel();
    _smsCooldownTimer = null;
  }

  void _cancelTimers() {
    _cancelQrTimers();
    _cancelSmsCooldownTimer();
  }

  String _sanitizeError(
    AppLocalizations l10n,
    Object error,
    Iterable<String?> secrets,
  ) {
    var formatted = formatCommandError(l10n, error);
    final unique = <String>{
      ..._redactionSecrets,
      for (final value in secrets)
        if (value != null && value.isNotEmpty) value,
    }.toList(growable: false)
      ..sort((a, b) => b.length.compareTo(a.length));
    for (final secret in unique) {
      if (formatted.contains(secret)) {
        formatted = formatted.replaceAll(secret, '<redacted>');
      }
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

  void _switchMode(_LoginMode nextMode) {
    if (_closing ||
        nextMode == _mode ||
        _phase == _QrDialogPhase.confirmed) {
      return;
    }
    if (nextMode == _LoginMode.sms) {
      // Pause/cancel QR polling immediately so zero background polls run on SMS.
      _cancelQrTimers();
      _sessionSeq++;
      _qrcodeKey = null;
      setState(() => _mode = _LoginMode.sms);
      return;
    }

    // Cancel any in-flight SMS request result when returning to QR mode.
    if (_smsBusy) {
      _smsSeq++;
      _smsBusy = false;
      _smsPhase = _smsCaptchaKey != null ? _SmsPhase.codeSent : _SmsPhase.idle;
      _smsMessage = null;
    }
    setState(() => _mode = _LoginMode.qr);
    unawaited(_startNewSession());
  }

  Future<void> _startNewSession() async {
    if (_closing) {
      return;
    }
    _cancelQrTimers();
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
      _recordSecret(info.qrcodeKey);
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
            ? _sanitizeError(l10n, error, [_qrcodeKey])
            : l10n.authQrLoadError;
      });
    }
  }

  void _scheduleNextPoll(int seq) {
    if (_closing || seq != _sessionSeq || _mode != _LoginMode.qr) {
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
        _mode != _LoginMode.qr ||
        key == null ||
        key.isEmpty) {
      return;
    }

    final session = ref.read(bridgeSessionProvider);
    try {
      final result = await session.pollQrLogin(key);
      if (!mounted || _closing || seq != _sessionSeq || _mode != _LoginMode.qr) {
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
          _clearSecrets();
          setState(() {
            _phase = _QrDialogPhase.confirmed;
            _confirmedAuth = result.auth;
          });
          _autoCloseTimer = Timer(_autoCloseDelay, () {
            if (mounted && !_closing && seq == _sessionSeq) {
              _closing = true;
              _sessionSeq++;
              _smsSeq++;
              _smsCooldownSeq++;
              _clearSecrets();
              _cancelTimers();
              Navigator.of(context).pop(result.auth);
            }
          });
        case QrPollStatus.expired:
          _cancelQrTimers();
          _qrcodeKey = null;
          setState(() => _phase = _QrDialogPhase.expired);
        case QrPollStatus.unknown:
          _cancelQrTimers();
          _qrcodeKey = null;
          setState(() => _phase = _QrDialogPhase.unknown);
      }
    } on Object catch (error) {
      if (!mounted || _closing || seq != _sessionSeq || _mode != _LoginMode.qr) {
        return;
      }
      _cancelQrTimers();
      final l10n = AppLocalizations.of(context);
      final sanitized = _sanitizeError(l10n, error, [key, _smsCaptchaKey]);
      _qrcodeKey = null;
      setState(() {
        _phase = _QrDialogPhase.error;
        _errorMessage = sanitized;
      });
    }
  }

  String _normalizedCountryCid() {
    var cid = _countryController.text.trim();
    if (cid.startsWith('+')) {
      cid = cid.substring(1).trim();
    }
    return cid;
  }

  void _startCooldownTimer() {
    _cancelSmsCooldownTimer();
    final cooldownSeq = ++_smsCooldownSeq;
    setState(() => _smsCooldownSeconds = _resendCooldownDuration);
    _smsCooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted || _closing || cooldownSeq != _smsCooldownSeq) {
        timer.cancel();
        if (identical(_smsCooldownTimer, timer)) {
          _smsCooldownTimer = null;
        }
        return;
      }
      final next = _smsCooldownSeconds - 1;
      if (next <= 0) {
        timer.cancel();
        _smsCooldownTimer = null;
        setState(() => _smsCooldownSeconds = 0);
      } else {
        setState(() => _smsCooldownSeconds = next);
      }
    });
  }

  Future<void> _sendSmsCode() async {
    if (_closing || _smsBusy || _smsCooldownSeconds > 0) {
      return;
    }
    final l10n = AppLocalizations.of(context);
    final countryCid = _normalizedCountryCid();
    final phone = _phoneController.text.trim();
    final code = _codeController.text.trim();

    if (countryCid.isEmpty ||
        !_digitsOnly.hasMatch(countryCid) ||
        phone.length < 5 ||
        !_digitsOnly.hasMatch(phone)) {
      setState(() {
        _smsPhase = _SmsPhase.error;
        _smsMessage = l10n.authSmsPhoneRequired;
      });
      return;
    }

    final smsSeq = ++_smsSeq;
    final qrKeySnapshot = _qrcodeKey;
    GeetestChallenge? challenge;
    GeetestResult? geetestResult;
    String? captchaKey;

    setState(() {
      _smsBusy = true;
      _smsPhase = _SmsPhase.verifying;
      _smsMessage = l10n.authSmsVerifying;
    });

    final session = ref.read(bridgeSessionProvider);
    try {
      challenge = await session.startSmsCaptcha();
      if (!mounted || _closing || smsSeq != _smsSeq) {
        return;
      }
      _recordSecret(challenge.token);
      _recordSecret(challenge.gt);
      _recordSecret(challenge.challenge);
      geetestResult = await session.runSmsGeetest(challenge);
      if (!mounted || _closing || smsSeq != _smsSeq) {
        return;
      }
      _recordSecret(geetestResult.challenge);
      _recordSecret(geetestResult.validate);
      _recordSecret(geetestResult.seccode);
      setState(() {
        _smsPhase = _SmsPhase.sending;
        _smsMessage = l10n.authSmsSending;
      });
      final sendResult = await session.sendSmsCode(
        countryCid: countryCid,
        phone: phone,
        challenge: challenge,
        result: geetestResult,
      );
      if (!mounted || _closing || smsSeq != _smsSeq) {
        return;
      }
      captchaKey = sendResult.captchaKey;
      _smsCaptchaKey = captchaKey;
      _recordSecret(captchaKey);
      _startCooldownTimer();
      setState(() {
        _smsBusy = false;
        _smsPhase = _SmsPhase.codeSent;
        _smsMessage = l10n.authSmsCodeSent;
      });
    } on Object catch (error) {
      if (!mounted || _closing || smsSeq != _smsSeq) {
        return;
      }
      final sanitized = _sanitizeError(l10n, error, [
        phone,
        code,
        captchaKey,
        _smsCaptchaKey,
        challenge?.token,
        challenge?.gt,
        challenge?.challenge,
        geetestResult?.challenge,
        geetestResult?.validate,
        geetestResult?.seccode,
        qrKeySnapshot,
        _qrcodeKey,
      ]);
      setState(() {
        _smsBusy = false;
        _smsPhase = _SmsPhase.error;
        _smsMessage = error is BridgeError ? sanitized : l10n.authSmsSendError;
      });
    }
  }

  Future<void> _submitSmsLogin() async {
    if (_closing || _smsBusy) {
      return;
    }
    final l10n = AppLocalizations.of(context);
    final countryCid = _normalizedCountryCid();
    final phone = _phoneController.text.trim();
    final code = _codeController.text.trim();
    final captchaKey = _smsCaptchaKey;

    if (countryCid.isEmpty ||
        !_digitsOnly.hasMatch(countryCid) ||
        phone.length < 5 ||
        !_digitsOnly.hasMatch(phone)) {
      setState(() {
        _smsPhase = _SmsPhase.error;
        _smsMessage = l10n.authSmsPhoneRequired;
      });
      return;
    }
    if (captchaKey == null || captchaKey.isEmpty) {
      setState(() {
        _smsPhase = _SmsPhase.error;
        _smsMessage = l10n.authSmsNeedSendFirst;
      });
      return;
    }
    if (code.isEmpty) {
      setState(() {
        _smsPhase = _SmsPhase.error;
        _smsMessage = l10n.authSmsCodeRequired;
      });
      return;
    }

    final smsSeq = ++_smsSeq;
    final qrKeySnapshot = _qrcodeKey;

    setState(() {
      _smsBusy = true;
      _smsPhase = _SmsPhase.submitting;
      _smsMessage = null;
    });

    final session = ref.read(bridgeSessionProvider);
    try {
      final auth = await session.submitSmsLogin(
        countryCid: countryCid,
        phone: phone,
        code: code,
        captchaKey: captchaKey,
      );
      if (!mounted || _closing || smsSeq != _smsSeq) {
        return;
      }
      _confirmedAuth = auth;
      _smsBusy = false;
      _close();
    } on Object catch (error) {
      if (!mounted || _closing || smsSeq != _smsSeq) {
        return;
      }
      final sanitized = _sanitizeError(l10n, error, [
        phone,
        code,
        captchaKey,
        _smsCaptchaKey,
        qrKeySnapshot,
        _qrcodeKey,
      ]);
      setState(() {
        _smsBusy = false;
        _smsPhase = _SmsPhase.error;
        _smsMessage =
            error is BridgeError ? sanitized : l10n.authSmsLoginError;
      });
    }
  }

  void _close() {
    if (_closing) {
      return;
    }
    _closing = true;
    _sessionSeq++;
    _smsSeq++;
    _smsCooldownSeq++;
    _clearSecrets();
    _redactionSecrets.clear();
    _cancelTimers();
    Navigator.of(context).pop(_confirmedAuth);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = BiliBeatsTokens.of(context);
    final l10n = AppLocalizations.of(context);
    final onPrimary = Theme.of(context).colorScheme.onPrimary;
    final canSwitchMode = _phase != _QrDialogPhase.confirmed;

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
                    Expanded(
                      child: Text(
                        _mode == _LoginMode.qr
                            ? l10n.authTitle
                            : l10n.authTabSms,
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
                _ModeSwitcher(
                  mode: _mode,
                  enabled: canSwitchMode,
                  tokens: tokens,
                  l10n: l10n,
                  onSelect: _switchMode,
                ),
                SizedBox(height: tokens.spaceLg),
                if (_mode == _LoginMode.qr)
                  _buildQrContent(context, tokens, l10n, onPrimary)
                else
                  _buildSmsContent(context, tokens, l10n, onPrimary),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildQrContent(
    BuildContext context,
    BiliBeatsTokens tokens,
    AppLocalizations l10n,
    Color onPrimary,
  ) {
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
            tokens.errorText,
            Icons.error_outline_rounded,
          ),
        };

    final displayName = _confirmedAuth?.username?.trim();
    final showRefresh =
        _phase == _QrDialogPhase.expired || _phase == _QrDialogPhase.unknown;
    final showRetry = _phase == _QrDialogPhase.error;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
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
    );
  }

  Widget _buildSmsContent(
    BuildContext context,
    BiliBeatsTokens tokens,
    AppLocalizations l10n,
    Color onPrimary,
  ) {
    final sendLabel = _smsCooldownSeconds > 0
        ? l10n.authSmsResendCountdown(_smsCooldownSeconds)
        : (_smsPhase == _SmsPhase.sending
              ? l10n.authSmsSending
              : l10n.authSmsSendButton);

    final statusColor = switch (_smsPhase) {
      _SmsPhase.error => tokens.errorText,
      _SmsPhase.codeSent => tokens.textPrimary,
      _ => tokens.textSecondary,
    };

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          l10n.authSmsPrompt,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        SizedBox(height: tokens.spaceLg),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SizedBox(
              width: 82,
              child: TextField(
                key: QrLoginDialog.smsCountryFieldKey,
                controller: _countryController,
                enabled: !_smsBusy,
                keyboardType: TextInputType.phone,
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[\d+]')),
                  LengthLimitingTextInputFormatter(5),
                ],
                style: TextStyle(fontSize: 13, color: tokens.textPrimary),
                decoration: InputDecoration(
                  labelText: l10n.authSmsCountryLabel,
                  hintText: l10n.authSmsCountryHint,
                  prefixText: '+',
                ),
              ),
            ),
            SizedBox(width: tokens.spaceSm),
            Expanded(
              child: TextField(
                key: QrLoginDialog.smsPhoneFieldKey,
                controller: _phoneController,
                enabled: !_smsBusy,
                keyboardType: TextInputType.phone,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(20),
                ],
                style: TextStyle(fontSize: 13, color: tokens.textPrimary),
                decoration: InputDecoration(
                  labelText: l10n.authSmsPhoneLabel,
                  hintText: l10n.authSmsPhoneHint,
                ),
              ),
            ),
          ],
        ),
        SizedBox(height: tokens.spaceMd),
        OutlinedButton.icon(
          key: QrLoginDialog.smsSendButtonKey,
          onPressed: (_smsBusy || _smsCooldownSeconds > 0)
              ? null
              : () => unawaited(_sendSmsCode()),
          style: OutlinedButton.styleFrom(
            foregroundColor: tokens.textPrimary,
            side: BorderSide(color: tokens.hairline),
            backgroundColor: tokens.bgSurface,
            padding: EdgeInsets.symmetric(
              horizontal: tokens.spaceLg,
              vertical: tokens.spaceMd,
            ),
            shape: const StadiumBorder(),
          ),
          icon:
              (_smsPhase == _SmsPhase.verifying ||
                  _smsPhase == _SmsPhase.sending)
              ? SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: tokens.accent,
                  ),
                )
              : const Icon(Icons.verified_user_outlined, size: 17),
          label: Text(sendLabel),
        ),
        SizedBox(height: tokens.spaceMd),
        TextField(
          key: QrLoginDialog.smsCodeFieldKey,
          controller: _codeController,
          enabled: !_smsBusy,
          keyboardType: TextInputType.number,
          inputFormatters: [
            FilteringTextInputFormatter.digitsOnly,
            LengthLimitingTextInputFormatter(8),
          ],
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => unawaited(_submitSmsLogin()),
          style: TextStyle(
            fontSize: 13,
            color: tokens.textPrimary,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
          decoration: InputDecoration(
            labelText: l10n.authSmsCodeLabel,
            hintText: l10n.authSmsCodeHint,
          ),
        ),
        if (_smsMessage != null && _smsMessage!.isNotEmpty) ...<Widget>[
          SizedBox(height: tokens.spaceMd),
          Text(
            _smsMessage!,
            key: QrLoginDialog.smsStatusTextKey,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: statusColor,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
        SizedBox(height: tokens.spaceLg),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: <Widget>[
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
            SizedBox(width: tokens.spaceSm),
            FilledButton(
              key: QrLoginDialog.smsSubmitButtonKey,
              onPressed: _smsBusy ? null : () => unawaited(_submitSmsLogin()),
              style: FilledButton.styleFrom(
                backgroundColor: tokens.accent,
                foregroundColor: onPrimary,
                disabledBackgroundColor: tokens.bgSurface,
                disabledForegroundColor: tokens.textTertiary,
                padding: EdgeInsets.symmetric(
                  horizontal: tokens.spaceXl,
                  vertical: tokens.spaceSm,
                ),
                shape: const StadiumBorder(),
              ),
              child: _smsPhase == _SmsPhase.submitting
                  ? SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: onPrimary,
                      ),
                    )
                  : Text(l10n.authSmsSubmitButton),
            ),
          ],
        ),
      ],
    );
  }
}

class _ModeSwitcher extends StatelessWidget {
  const _ModeSwitcher({
    required this.mode,
    required this.enabled,
    required this.tokens,
    required this.l10n,
    required this.onSelect,
  });

  final _LoginMode mode;
  final bool enabled;
  final BiliBeatsTokens tokens;
  final AppLocalizations l10n;
  final ValueChanged<_LoginMode> onSelect;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: tokens.bgSurface,
        borderRadius: BiliBeatsRadii.borderPill,
        border: Border.all(color: tokens.hairline),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: _ModeTab(
              key: QrLoginDialog.qrTabKey,
              label: l10n.authTabQr,
              selected: mode == _LoginMode.qr,
              enabled: enabled,
              tokens: tokens,
              onTap: () => onSelect(_LoginMode.qr),
            ),
          ),
          Expanded(
            child: _ModeTab(
              key: QrLoginDialog.smsTabKey,
              label: l10n.authTabSms,
              selected: mode == _LoginMode.sms,
              enabled: enabled,
              tokens: tokens,
              onTap: () => onSelect(_LoginMode.sms),
            ),
          ),
        ],
      ),
    );
  }
}

class _ModeTab extends StatelessWidget {
  const _ModeTab({
    super.key,
    required this.label,
    required this.selected,
    required this.enabled,
    required this.tokens,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final bool enabled;
  final BiliBeatsTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? tokens.bgElevated : Colors.transparent,
      borderRadius: BiliBeatsRadii.borderPill,
      child: InkWell(
        onTap: enabled ? onTap : null,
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
            textAlign: TextAlign.center,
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
              color: tokens.errorText,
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
