import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'core/bridge/api.dart';
import 'core/bridge/bridge_session.dart';

final bridgeSessionProvider = Provider<BridgeSession>((ref) {
  final session = BridgeSession();
  ref.onDispose(() {
    unawaited(session.dispose());
  });
  return session;
});

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ProviderScope(child: BiliBeatsApp()));
}

class BiliBeatsApp extends StatelessWidget {
  const BiliBeatsApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'BiliBeats',
      theme: ThemeData(
        colorScheme: .fromSeed(seedColor: const Color(0xFFFA2D48)),
        useMaterial3: true,
      ),
      home: const BridgeValidationPage(),
    );
  }
}

class BridgeValidationPage extends ConsumerStatefulWidget {
  const BridgeValidationPage({super.key});

  @override
  ConsumerState<BridgeValidationPage> createState() =>
      _BridgeValidationPageState();
}

class _BridgeValidationPageState extends ConsumerState<BridgeValidationPage> {
  String _status = 'Initializing Rust bridge...';
  String _pingResult = '-';
  BigInt _heartbeat = BigInt.zero;
  bool _heartbeatActive = false;
  bool _heartbeatStarting = false;
  StreamSubscription<BigInt>? _heartbeatSub;

  @override
  void initState() {
    super.initState();
    unawaited(_bootstrap());
  }

  Future<void> _bootstrap() async {
    try {
      final session = ref.read(bridgeSessionProvider);
      await session.ensureInitialized();
      if (!mounted) return;
      setState(() => _status = 'Bridge ready');
      await _sendPing();
      if (!mounted) return;
      await _startHeartbeat();
    } on BridgeError catch (err) {
      if (!mounted) return;
      setState(() => _status = 'Bridge error [${err.code}]: ${err.message}');
    } catch (err) {
      if (!mounted) return;
      setState(() => _status = 'Bridge init failed: $err');
    }
  }

  Future<void> _sendPing() async {
    try {
      final reply = await ref.read(bridgeSessionProvider).ping('bilibeats');
      if (!mounted) return;
      setState(() => _pingResult = reply);
    } on BridgeError catch (err) {
      if (!mounted) return;
      setState(() => _pingResult = 'Error [${err.code}]: ${err.message}');
    } catch (err) {
      if (!mounted) return;
      setState(() => _pingResult = 'Error: $err');
    }
  }

  Future<void> _startHeartbeat() async {
    if (_heartbeatSub != null || _heartbeatStarting) return;
    setState(() => _heartbeatStarting = true);
    final session = ref.read(bridgeSessionProvider);
    try {
      final sub = await session.subscribeHeartbeat(
        onData: (seq) {
          if (!mounted) return;
          setState(() => _heartbeat = seq);
        },
        onError: (err, _) {
          if (!mounted) return;
          setState(() {
            _status = 'Heartbeat error: $err';
            _heartbeatActive = false;
            _heartbeatSub = null;
          });
        },
        onDone: () {
          if (!mounted) return;
          setState(() {
            _heartbeatActive = false;
            _heartbeatSub = null;
          });
        },
      );
      if (!mounted) {
        await session.untrackAndCancel(sub);
        return;
      }
      setState(() {
        _heartbeatSub = sub;
        _heartbeatActive = true;
      });
    } on BridgeError catch (err) {
      if (!mounted) return;
      setState(() => _status = 'Heartbeat error [${err.code}]: ${err.message}');
    } catch (err) {
      if (!mounted) return;
      setState(() => _status = 'Heartbeat failed: $err');
    } finally {
      if (mounted) {
        setState(() => _heartbeatStarting = false);
      }
    }
  }

  Future<void> _cancelHeartbeat() async {
    final sub = _heartbeatSub;
    _heartbeatSub = null;
    await ref.read(bridgeSessionProvider).untrackAndCancel(sub);
    if (!mounted) return;
    setState(() => _heartbeatActive = false);
  }

  @override
  void dispose() {
    final sub = _heartbeatSub;
    _heartbeatSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('BiliBeats — M0 Bridge Gate')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: .min,
            children: [
              Text(_status, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 16),
              Text('Ping: $_pingResult'),
              const SizedBox(height: 8),
              Text(
                'Heartbeat: $_heartbeat',
                style: Theme.of(context).textTheme.headlineMedium,
              ),
              const SizedBox(height: 24),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                alignment: .center,
                children: [
                  FilledButton(
                    onPressed: _sendPing,
                    child: const Text('Ping'),
                  ),
                  FilledButton.tonal(
                    onPressed: (_heartbeatActive || _heartbeatStarting)
                        ? null
                        : _startHeartbeat,
                    child: const Text('Start Heartbeat'),
                  ),
                  OutlinedButton(
                    onPressed: _heartbeatActive ? _cancelHeartbeat : null,
                    child: const Text('Cancel Heartbeat'),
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
