import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/bridge/api.dart';
import '../../core/bridge/bridge_session.dart';
import '../../shared/shaders/fluid_glow_background.dart';
import 'lyrics_clock.dart';

const _defaultGlowPalette = <Color>[
  Color(0xFFD92B50),
  Color(0xFF4F2A84),
  Color(0xFF163D6E),
  Color(0xFF0E0C1A),
];

const _sampleTracks = <String>[
  'BV1YYUazDEca',
  'BV1t5CEzZE8S',
  'BV117ULzdEpU',
  'BV1Lf4y197Yk',
];

class _LrcCue {
  const _LrcCue(this.timeMs, this.text);

  final int timeMs;
  final String text;
}

const _previewLyrics = <_LrcCue>[
  _LrcCue(0, 'Pure-Rust DASH audio streaming over PipeWire'),
  _LrcCue(4000, 'Compact clock anchors avoid frame-level FFI spam'),
  _LrcCue(8000, 'Local Ticker interpolates playback at 60 fps'),
  _LrcCue(12000, 'Fluid GLSL glow driven by four uniform colors'),
  _LrcCue(16000, 'Pausing or hiding freezes the shader immediately'),
  _LrcCue(20000, 'Rapid seeks converge cleanly without stale audio'),
];

const _previewCycleMs = 24000;

/// Minimal interactive validation harness for M0 on Fedora GNOME Wayland.
class M0HarnessPage extends ConsumerStatefulWidget {
  const M0HarnessPage({super.key});

  @override
  ConsumerState<M0HarnessPage> createState() => _M0HarnessPageState();
}

class _M0HarnessPageState extends ConsumerState<M0HarnessPage>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final _bvidController = TextEditingController(text: _sampleTracks.first);
  final _lyricsClock = const LyricsClock();
  final _stopwatch = Stopwatch()..start();

  late final Ticker _lyricsTicker;

  BridgeSession? _session;
  StreamSubscription<EngineStates>? _statesSub;
  StreamSubscription<PlaybackClockAnchor>? _clockSub;

  String _status = 'Initializing Rust bridge...';
  String? _errorMessage;

  EngineStates _states = const EngineStates(
    playback: PlaybackState.idle,
    network: NetworkState.disconnected,
    outputDevice: OutputDeviceState.uninitialized,
  );

  PlaybackClockAnchor _anchor = PlaybackClockAnchor(
    positionMs: BigInt.zero,
    durationMs: null,
    monotonicAnchorMs: BigInt.zero,
    isPlaying: false,
    playbackRate: 1.0,
  );

  /// Offset mapping Dart's local [Stopwatch] elapsed time to Rust's
  /// `ControllerCore::epoch` monotonic clock domain.
  int _clockOffsetMs = 0;
  int _anchorCount = 0;
  int _displayPositionMs = 0;
  double _dragSeekMs = 0;
  bool _isDraggingSeek = false;
  double _volume = 0.8;
  bool _reducedMotion = false;
  bool _commandBusy = false;
  AppLifecycleState _lifecycleState = AppLifecycleState.resumed;

  bool get _isVisible => _lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    _lifecycleState =
        WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    _lyricsTicker = createTicker((_) {
      if (!mounted) return;
      final nextPos = _currentInterpolatedMs();
      if (nextPos != _displayPositionMs && !_isDraggingSeek) {
        setState(() => _displayPositionMs = nextPos);
      }
    });
    unawaited(_bootstrap());
  }

  int _currentInterpolatedMs() {
    final nowMonotonicMs = _stopwatch.elapsedMilliseconds + _clockOffsetMs;
    return _lyricsClock.interpolatedPositionMs(_anchor, nowMonotonicMs);
  }

  void _syncLyricsTicker() {
    final shouldTick = _anchor.isPlaying && _isVisible;
    if (shouldTick) {
      if (!_lyricsTicker.isActive) {
        unawaited(_lyricsTicker.start());
      }
    } else {
      if (_lyricsTicker.isActive) {
        _lyricsTicker.stop();
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycleState = state;
    _syncLyricsTicker();
  }

  Future<void> _bootstrap() async {
    final session = ref.read(bridgeSessionProvider);
    _session = session;
    try {
      await session.ensureInitialized();
      if (!mounted) return;
      setState(() {
        _status = 'Bridge ready';
        _errorMessage = null;
      });

      final statesSub = await session.subscribeStates(
        onData: (next) {
          if (!mounted) return;
          setState(() => _states = next);
        },
        onError: (err, _) {
          if (!mounted) return;
          setState(() => _errorMessage = 'State stream error: $err');
        },
      );
      if (!mounted) {
        await session.untrackAndCancel(statesSub);
        return;
      }
      _statesSub = statesSub;

      final clockSub = await session.subscribeClock(
        onData: _onClockAnchor,
        onError: (err, _) {
          if (!mounted) return;
          setState(() => _errorMessage = 'Clock stream error: $err');
        },
      );
      if (!mounted) {
        await session.untrackAndCancel(clockSub);
        return;
      }
      _clockSub = clockSub;
    } on BridgeError catch (err) {
      if (!mounted) return;
      setState(() {
        _status = 'Bridge error [${err.code}]: ${err.message}';
        _errorMessage = '[${err.code}] ${err.message}';
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _status = 'Bridge init failed: $err';
        _errorMessage = '$err';
      });
    }
  }

  void _onClockAnchor(PlaybackClockAnchor anchor) {
    _anchor = anchor;
    _anchorCount++;
    _clockOffsetMs =
        anchor.monotonicAnchorMs.toInt() - _stopwatch.elapsedMilliseconds;
    if (!mounted) return;
    setState(() {
      if (anchor.durationMs == null || anchor.durationMs == BigInt.zero) {
        _isDraggingSeek = false;
      }
      if (!_isDraggingSeek) {
        _displayPositionMs = _currentInterpolatedMs();
      }
    });
    _syncLyricsTicker();
  }

  Future<void> _runCommand(Future<void> Function(BridgeSession s) action) async {
    if (_commandBusy) return;
    setState(() {
      _commandBusy = true;
      _errorMessage = null;
    });
    try {
      await action(ref.read(bridgeSessionProvider));
    } on BridgeError catch (err) {
      if (!mounted) return;
      setState(() => _errorMessage = '[${err.code}] ${err.message}');
    } catch (err) {
      if (!mounted) return;
      setState(() => _errorMessage = '$err');
    } finally {
      if (mounted) {
        setState(() => _commandBusy = false);
      }
    }
  }

  Future<void> _playCurrent() async {
    final bvid = _bvidController.text.trim();
    if (bvid.isEmpty) {
      setState(() => _errorMessage = 'Enter a BV ID before pressing Play.');
      return;
    }
    await _runCommand((s) async {
      await s.setVolume(_volume);
      await s.playBvid(bvid);
    });
  }

  Future<void> _togglePause() async {
    await _runCommand((s) => s.togglePause());
  }

  Future<void> _stopPlayback() async {
    await _runCommand((s) => s.stopPlayback());
  }

  Future<void> _commitSeek(double valueMs) async {
    final targetMs = valueMs.round();
    setState(() {
      _isDraggingSeek = false;
      _displayPositionMs = targetMs;
    });
    try {
      await ref.read(bridgeSessionProvider).seekMs(targetMs);
    } on BridgeError catch (err) {
      if (!mounted) return;
      setState(() => _errorMessage = '[${err.code}] ${err.message}');
    } catch (err) {
      if (!mounted) return;
      setState(() => _errorMessage = '$err');
    }
  }

  Future<void> _updateVolume(double value) async {
    setState(() => _volume = value);
    try {
      await ref.read(bridgeSessionProvider).setVolume(value);
    } on BridgeError catch (err) {
      if (!mounted) return;
      setState(() => _errorMessage = '[${err.code}] ${err.message}');
    } catch (err) {
      if (!mounted) return;
      setState(() => _errorMessage = '$err');
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _lyricsTicker.dispose();
    _bvidController.dispose();
    final session = _session;
    final statesSub = _statesSub;
    _statesSub = null;
    final clockSub = _clockSub;
    _clockSub = null;
    if (session != null) {
      unawaited(session.untrackAndCancel(statesSub));
      unawaited(session.untrackAndCancel(clockSub));
    } else {
      if (statesSub != null) {
        unawaited(statesSub.cancel());
      }
      if (clockSub != null) {
        unawaited(clockSub.cancel());
      }
    }
    super.dispose();
  }

  int _activeLyricIndex(int positionMs) {
    final cycleMs = positionMs % _previewCycleMs;
    var active = 0;
    for (var i = 0; i < _previewLyrics.length; i++) {
      if (_previewLyrics[i].timeMs <= cycleMs) {
        active = i;
      }
    }
    return active;
  }

  String _formatMs(int ms, {bool showMillis = false}) {
    final clamped = ms < 0 ? 0 : ms;
    final minutes = clamped ~/ 60000;
    final seconds = (clamped % 60000) ~/ 1000;
    final millis = clamped % 1000;
    final mm = minutes.toString().padLeft(2, '0');
    final ss = seconds.toString().padLeft(2, '0');
    if (!showMillis) return '$mm:$ss';
    final mmm = millis.toString().padLeft(3, '0');
    return '$mm:$ss.$mmm';
  }

  Color _playbackColor(PlaybackState state) => switch (state) {
    PlaybackState.playing => const Color(0xFF34D399),
    PlaybackState.paused => const Color(0xFFFBBF24),
    PlaybackState.loading ||
    PlaybackState.buffering ||
    PlaybackState.seeking ||
    PlaybackState.recovering => const Color(0xFF60A5FA),
    PlaybackState.failed => const Color(0xFFF87171),
    PlaybackState.idle => const Color(0xFFCBD5E1),
  };

  Color _networkColor(NetworkState state) => switch (state) {
    NetworkState.streaming => const Color(0xFF34D399),
    NetworkState.connecting || NetworkState.retrying => const Color(0xFF60A5FA),
    NetworkState.exhausted => const Color(0xFFF87171),
    NetworkState.disconnected => const Color(0xFFCBD5E1),
  };

  Color _deviceColor(OutputDeviceState state) => switch (state) {
    OutputDeviceState.ready => const Color(0xFF34D399),
    OutputDeviceState.switching ||
    OutputDeviceState.recovering => const Color(0xFFFBBF24),
    OutputDeviceState.unavailable => const Color(0xFFF87171),
    OutputDeviceState.uninitialized => const Color(0xFFCBD5E1),
  };

  Widget _stateBadge(String label, String value, Color accent) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: accent.withValues(alpha: 0.6)),
      ),
      child: Row(
        mainAxisSize: .min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
          ),
          const SizedBox(width: 8),
          Text(
            '$label: $value',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _glassCard({required Widget child}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.34),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
      ),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isPlaying = _states.playback == PlaybackState.playing;
    final shaderActive = !_reducedMotion && isPlaying;
    final durationMs = _anchor.durationMs?.toInt();
    final canSeek = durationMs != null && durationMs > 0;
    final sliderMax = canSeek ? durationMs.toDouble() : 1000.0;
    final displayedMs = _isDraggingSeek
        ? _dragSeekMs.round()
        : _displayPositionMs;
    final sliderValue = displayedMs.clamp(0, sliderMax.round()).toDouble();
    final activeIdx = _activeLyricIndex(displayedMs);

    return Scaffold(
      body: FluidGlowBackground(
        palette: _defaultGlowPalette,
        animate: shaderActive,
        reducedMotion: _reducedMotion,
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 780),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'BiliBeats — M0 Validation Harness',
                                style: Theme.of(context)
                                    .textTheme
                                    .headlineSmall
                                    ?.copyWith(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w700,
                                    ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                _status,
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.78),
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                        ),
                        SegmentedButton<bool>(
                          segments: const [
                            ButtonSegment<bool>(
                              value: false,
                              label: Text('Active'),
                            ),
                            ButtonSegment<bool>(
                              value: true,
                              label: Text('Reduced Motion'),
                            ),
                          ],
                          selected: {_reducedMotion},
                          onSelectionChanged: (selection) {
                            setState(() => _reducedMotion = selection.first);
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        _stateBadge(
                          'Playback',
                          _states.playback.name,
                          _playbackColor(_states.playback),
                        ),
                        _stateBadge(
                          'Network',
                          _states.network.name,
                          _networkColor(_states.network),
                        ),
                        _stateBadge(
                          'Output',
                          _states.outputDevice.name,
                          _deviceColor(_states.outputDevice),
                        ),
                      ],
                    ),
                    if (_errorMessage != null) ...[
                      const SizedBox(height: 14),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF7F1D1D).withValues(alpha: 0.75),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: const Color(0xFFF87171).withValues(alpha: 0.7),
                          ),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                _errorMessage!,
                                style: const TextStyle(color: Colors.white),
                              ),
                            ),
                            IconButton(
                              tooltip: 'Dismiss error',
                              onPressed: () =>
                                  setState(() => _errorMessage = null),
                              icon: const Icon(
                                Icons.close,
                                color: Colors.white,
                                size: 18,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 18),
                    _glassCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 10,
                            runSpacing: 10,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              ConstrainedBox(
                                constraints: const BoxConstraints(
                                  minWidth: 220,
                                  maxWidth: 340,
                                ),
                                child: TextField(
                                  controller: _bvidController,
                                  style: const TextStyle(color: Colors.white),
                                  decoration: const InputDecoration(
                                    labelText: 'Bilibili BV ID',
                                    hintText: 'BV1YYUazDEca',
                                    border: OutlineInputBorder(),
                                    isDense: true,
                                  ),
                                  onSubmitted: (_) => unawaited(_playCurrent()),
                                ),
                              ),
                              FilledButton.icon(
                                onPressed: _commandBusy ? null : _playCurrent,
                                icon: const Icon(Icons.play_arrow),
                                label: const Text('Play'),
                              ),
                              FilledButton.tonalIcon(
                                onPressed: _commandBusy ? null : _togglePause,
                                icon: Icon(
                                  isPlaying ? Icons.pause : Icons.play_arrow,
                                ),
                                label: Text(isPlaying ? 'Pause' : 'Resume'),
                              ),
                              OutlinedButton.icon(
                                onPressed: _commandBusy ? null : _stopPlayback,
                                icon: const Icon(Icons.stop),
                                label: const Text('Stop'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final sample in _sampleTracks)
                                ActionChip(
                                  label: Text(sample),
                                  onPressed: () {
                                    _bvidController.text = sample;
                                  },
                                ),
                            ],
                          ),
                          const SizedBox(height: 18),
                          Row(
                            children: [
                              const SizedBox(
                                width: 64,
                                child: Text(
                                  'Seek',
                                  style: TextStyle(color: Colors.white70),
                                ),
                              ),
                              Expanded(
                                child: Slider(
                                  value: sliderValue,
                                  max: sliderMax,
                                  onChangeStart: !canSeek
                                      ? null
                                      : (v) {
                                          setState(() {
                                            _isDraggingSeek = true;
                                            _dragSeekMs = v;
                                          });
                                        },
                                  onChanged: !canSeek
                                      ? null
                                      : (v) => setState(() => _dragSeekMs = v),
                                  onChangeEnd: !canSeek
                                      ? null
                                      : (v) => unawaited(_commitSeek(v)),
                                ),
                              ),
                              SizedBox(
                                width: 138,
                                child: Text(
                                  '${_formatMs(displayedMs, showMillis: true)} / ${!canSeek ? '--:--' : _formatMs(durationMs)}',
                                  textAlign: TextAlign.right,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontFeatures: [FontFeature.tabularFigures()],
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          Row(
                            children: [
                              const SizedBox(
                                width: 64,
                                child: Text(
                                  'Volume',
                                  style: TextStyle(color: Colors.white70),
                                ),
                              ),
                              Expanded(
                                child: Slider(
                                  value: _volume,
                                  onChanged: (v) => unawaited(_updateVolume(v)),
                                ),
                              ),
                              SizedBox(
                                width: 64,
                                child: Text(
                                  '${(_volume * 100).round()}%',
                                  textAlign: TextAlign.right,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontFeatures: [FontFeature.tabularFigures()],
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    _glassCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: 12,
                            runSpacing: 4,
                            children: [
                              const Text(
                                'Local-Interpolated LRC Preview',
                                style: TextStyle(
                                  color: Colors.white70,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                'anchors=$_anchorCount  rate=${_anchor.playbackRate.toStringAsFixed(2)}  shader=${_reducedMotion ? "reduced" : (shaderActive ? "animating" : "frozen")}',
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.65),
                                  fontSize: 11,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          for (final offset in [-1, 0, 1]) ...[
                            if (activeIdx + offset >= 0 &&
                                activeIdx + offset < _previewLyrics.length)
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 4),
                                child: Text(
                                  _previewLyrics[activeIdx + offset].text,
                                  style: TextStyle(
                                    color: offset == 0
                                        ? Colors.white
                                        : Colors.white.withValues(alpha: 0.42),
                                    fontSize: offset == 0 ? 22 : 15,
                                    fontWeight: offset == 0
                                        ? FontWeight.w700
                                        : FontWeight.w400,
                                  ),
                                ),
                              ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
