import 'dart:async';

import 'package:bilibeats/core/bridge/api.dart';
import 'package:bilibeats/core/bridge/bridge_session.dart';
import 'package:bilibeats/core/bridge/frb_generated.dart';
import 'package:bilibeats/main.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _FakeRustLibApi implements RustLibApi {
  _FakeRustLibApi(this.controller);

  final StreamController<BigInt> controller;
  int subscribeCalls = 0;

  @override
  Future<void> crateApiInitApp() async {}

  @override
  Future<String> crateApiPing({required String input}) async => 'pong: $input';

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
  testWidgets('displays ping reply, heartbeat ticks, and cancels cleanly', (
    WidgetTester tester,
  ) async {
    final controller = StreamController<BigInt>.broadcast();
    final fakeApi = _FakeRustLibApi(controller);
    var disposed = false;
    RustLib.initMock(api: fakeApi);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          bridgeSessionProvider.overrideWith((ref) {
            final session = BridgeSession(
              onInit: () async {},
              onDispose: () => disposed = true,
            );
            ref.onDispose(() {
              unawaited(session.dispose());
            });
            return session;
          }),
        ],
        child: const BiliBeatsApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Bridge ready'), findsOneWidget);
    expect(find.text('Ping: pong: bilibeats'), findsOneWidget);
    expect(fakeApi.subscribeCalls, 1);
    expect(controller.hasListener, isTrue);

    controller.add(BigInt.from(7));
    await tester.pumpAndSettle();
    expect(find.text('Heartbeat: 7'), findsOneWidget);

    await tester.tap(find.text('Cancel Heartbeat'));
    await tester.pumpAndSettle();
    expect(controller.hasListener, isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(disposed, isTrue);

    await controller.close();
  });

  testWidgets('handles init failure cleanly on Ping and Start Heartbeat taps', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          bridgeSessionProvider.overrideWith((ref) {
            final session = BridgeSession(
              onInit: () async => throw StateError('init boom'),
              onDispose: () {},
            );
            ref.onDispose(() {
              unawaited(session.dispose());
            });
            return session;
          }),
        ],
        child: const BiliBeatsApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Bridge init failed:'), findsOneWidget);

    await tester.tap(find.text('Ping'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Ping: Error:'), findsOneWidget);

    await tester.tap(find.text('Start Heartbeat'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Heartbeat failed:'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
