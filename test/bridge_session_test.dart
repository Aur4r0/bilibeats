import 'dart:async';

import 'package:bilibeats/core/bridge/api.dart';
import 'package:bilibeats/core/bridge/bridge_session.dart';
import 'package:bilibeats/core/bridge/frb_generated.dart';
import 'package:flutter_test/flutter_test.dart';

class _CountingRustLibApi implements RustLibApi {
  StreamController<BigInt> controller = StreamController<BigInt>.broadcast();
  int pingCalls = 0;
  int subscribeCalls = 0;

  Future<void> reset() async {
    await controller.close();
    controller = StreamController<BigInt>.broadcast();
    pingCalls = 0;
    subscribeCalls = 0;
  }

  @override
  Future<void> crateApiInitApp() async {}

  @override
  Future<String> crateApiPing({required String input}) async {
    pingCalls++;
    return 'pong: $input';
  }

  @override
  Stream<BigInt> crateApiSubscribeHeartbeat() {
    subscribeCalls++;
    return controller.stream;
  }

  @override
  Future<void> crateApiPlayBvid({required String bvid}) async {}

  @override
  Future<void> crateApiSeekMs({required BigInt positionMs}) async {}

  @override
  Future<void> crateApiSetVolume({required double volume}) async {}

  @override
  Future<void> crateApiStopPlayback() async {}

  @override
  Future<void> crateApiTogglePause() async {}

  @override
  Stream<PlaybackClockAnchor> crateApiSubscribeClock() => const Stream.empty();

  @override
  Stream<EngineStates> crateApiSubscribeStates() => const Stream.empty();
}

void main() {
  final fakeApi = _CountingRustLibApi();

  setUpAll(() {
    RustLib.initMock(api: fakeApi);
  });

  setUp(() async {
    await fakeApi.reset();
  });

  tearDownAll(() async {
    await fakeApi.controller.close();
  });

  test('dispose during in-flight init disposes runtime once and blocks calls', () async {
    final initCompleter = Completer<void>();
    var disposeCalls = 0;

    final session = BridgeSession(
      onInit: () => initCompleter.future,
      onDispose: () => disposeCalls++,
    );

    final pingFuture = session.ping('hello');
    final subFuture = session.subscribeHeartbeat(onData: (_) {});
    final dispose1 = session.dispose();
    final dispose2 = session.dispose();

    var dispose1Done = false;
    unawaited(dispose1.then((_) => dispose1Done = true));
    await Future<void>.delayed(Duration.zero);
    expect(dispose1Done, isFalse);

    initCompleter.complete();

    await expectLater(pingFuture, throwsStateError);
    await expectLater(subFuture, throwsStateError);
    await Future.wait([dispose1, dispose2]);

    expect(disposeCalls, 1);
    expect(session.isInitialized, isFalse);
    expect(session.isDisposed, isTrue);
    expect(fakeApi.pingCalls, 0);
    expect(fakeApi.subscribeCalls, 0);

    await expectLater(session.ping('after'), throwsStateError);
    await expectLater(
      session.subscribeHeartbeat(onData: (_) {}),
      throwsStateError,
    );
  });

  test('dispose cancels tracked subscriptions before returning', () async {
    var disposeCalls = 0;

    final session = BridgeSession(
      onInit: () async {},
      onDispose: () => disposeCalls++,
    );

    await session.subscribeHeartbeat(onData: (_) {});
    expect(fakeApi.controller.hasListener, isTrue);
    expect(session.activeSubscriptionCount, 1);

    await Future.wait([session.dispose(), session.dispose()]);

    expect(fakeApi.controller.hasListener, isFalse);
    expect(session.activeSubscriptionCount, 0);
    expect(disposeCalls, 1);
  });

  test('dispose during failed init does not call onDispose', () async {
    final initCompleter = Completer<void>();
    var disposeCalls = 0;

    final session = BridgeSession(
      onInit: () => initCompleter.future,
      onDispose: () => disposeCalls++,
    );

    final initFuture = session.ensureInitialized();
    final disposeFuture = session.dispose();

    initCompleter.completeError(StateError('boom'));

    await expectLater(initFuture, throwsStateError);
    await disposeFuture;
    expect(disposeCalls, 0);
  });
}
