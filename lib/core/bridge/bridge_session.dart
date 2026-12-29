import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'api.dart' as bridge_api;
import 'frb_generated.dart';

final bridgeSessionProvider = Provider<BridgeSession>((ref) {
  final session = BridgeSession();
  ref.onDispose(() {
    unawaited(session.dispose());
  });
  return session;
});

/// Manages the FRB v2 runtime lifecycle and tracks active Rust event streams
/// so every subscription is cancelled deterministically on teardown.
class BridgeSession {
  BridgeSession({this.manageRuntime = true, this._onInit, this._onDispose});

  final bool manageRuntime;
  final Future<void> Function()? _onInit;
  final void Function()? _onDispose;
  final Set<StreamSubscription<Object?>> _subscriptions = {};
  Future<void>? _initFuture;
  Future<void>? _disposeFuture;
  bool _initialized = false;
  bool _runtimeDisposed = false;
  bool _disposed = false;

  bool get isInitialized => _initialized;
  bool get isDisposed => _disposed;
  int get activeSubscriptionCount => _subscriptions.length;

  /// Initializes [RustLib] once. Safe to call repeatedly or concurrently.
  Future<void> ensureInitialized() {
    if (_disposed) {
      throw StateError('BridgeSession has already been disposed');
    }
    return _initFuture ??= _runInit();
  }

  Future<void> _runInit() async {
    try {
      await (_onInit?.call() ?? RustLib.init());
      if (_disposed) {
        _disposeRuntimeOnce();
        return;
      }
      _initialized = true;
    } catch (_) {
      _initFuture = null;
      rethrow;
    }
  }

  void _disposeRuntimeOnce() {
    if (manageRuntime && !_runtimeDisposed) {
      _runtimeDisposed = true;
      _initialized = false;
      (_onDispose ?? RustLib.dispose)();
    }
  }

  Future<String> ping(String input) async {
    await ensureInitialized();
    if (_disposed) {
      throw StateError('BridgeSession has already been disposed');
    }
    return bridge_api.ping(input: input);
  }

  Future<void> playBvid(String bvid) async {
    await ensureInitialized();
    if (_disposed) {
      throw StateError('BridgeSession has already been disposed');
    }
    return bridge_api.playBvid(bvid: bvid);
  }

  Future<void> togglePause() async {
    await ensureInitialized();
    if (_disposed) {
      throw StateError('BridgeSession has already been disposed');
    }
    return bridge_api.togglePause();
  }

  Future<void> seekMs(int positionMs) async {
    await ensureInitialized();
    if (_disposed) {
      throw StateError('BridgeSession has already been disposed');
    }
    return bridge_api.seekMs(positionMs: BigInt.from(positionMs));
  }

  Future<void> setVolume(double volume) async {
    await ensureInitialized();
    if (_disposed) {
      throw StateError('BridgeSession has already been disposed');
    }
    return bridge_api.setVolume(volume: volume);
  }

  Future<void> stopPlayback() async {
    await ensureInitialized();
    if (_disposed) {
      throw StateError('BridgeSession has already been disposed');
    }
    return bridge_api.stopPlayback();
  }

  /// Registers any stream subscription so [cancelAllSubscriptions] and
  /// [dispose] will cancel it cleanly.
  StreamSubscription<T> trackSubscription<T>(
    StreamSubscription<T> subscription,
  ) {
    if (_disposed) {
      unawaited(subscription.cancel());
      throw StateError('BridgeSession has already been disposed');
    }
    _subscriptions.add(subscription);
    return subscription;
  }

  Future<void> untrackAndCancel(
    StreamSubscription<Object?>? subscription,
  ) async {
    if (subscription == null) {
      return;
    }
    _subscriptions.remove(subscription);
    await subscription.cancel();
  }

  Future<StreamSubscription<T>> _subscribe<T>({
    required Stream<T> Function() openStream,
    required void Function(T event) onData,
    void Function(Object error, StackTrace stackTrace)? onError,
    void Function()? onDone,
  }) async {
    await ensureInitialized();
    if (_disposed) {
      throw StateError('BridgeSession has already been disposed');
    }
    late final StreamSubscription<T> subscription;
    subscription = openStream().listen(
      onData,
      onError: onError,
      onDone: () {
        _subscriptions.remove(subscription);
        onDone?.call();
      },
      cancelOnError: false,
    );
    return trackSubscription(subscription);
  }

  Future<StreamSubscription<BigInt>> subscribeHeartbeat({
    required void Function(BigInt sequence) onData,
    void Function(Object error, StackTrace stackTrace)? onError,
    void Function()? onDone,
  }) {
    return _subscribe(
      openStream: bridge_api.subscribeHeartbeat,
      onData: onData,
      onError: onError,
      onDone: onDone,
    );
  }

  Future<StreamSubscription<bridge_api.PlaybackClockAnchor>> subscribeClock({
    required void Function(bridge_api.PlaybackClockAnchor anchor) onData,
    void Function(Object error, StackTrace stackTrace)? onError,
    void Function()? onDone,
  }) {
    return _subscribe(
      openStream: bridge_api.subscribeClock,
      onData: onData,
      onError: onError,
      onDone: onDone,
    );
  }

  Future<StreamSubscription<bridge_api.EngineStates>> subscribeStates({
    required void Function(bridge_api.EngineStates state) onData,
    void Function(Object error, StackTrace stackTrace)? onError,
    void Function()? onDone,
  }) {
    return _subscribe(
      openStream: bridge_api.subscribeStates,
      onData: onData,
      onError: onError,
      onDone: onDone,
    );
  }

  Future<void> cancelAllSubscriptions() async {
    final active = List<StreamSubscription<Object?>>.of(_subscriptions);
    _subscriptions.clear();
    await Future.wait(active.map((sub) => sub.cancel()));
  }

  Future<void> dispose() {
    _disposed = true;
    return _disposeFuture ??= _runDispose();
  }

  Future<void> _runDispose() async {
    await cancelAllSubscriptions();
    final initFuture = _initFuture;
    if (initFuture != null) {
      try {
        await initFuture;
      } catch (_) {
        // Init failed, so runtime was never initialized and must not be disposed.
        return;
      }
    }
    if (_initialized) {
      _disposeRuntimeOnce();
    }
  }
}
