import 'dart:ui';

import 'package:bilibeats/shared/shaders/fluid_glow_background.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _testPalette = <Color>[
  Color(0xFFFA2D48),
  Color(0xFF7B2FF7),
  Color(0xFF1F4E79),
  Color(0xFF12101F),
];

void main() {
  testWidgets(
    'falls back to static gradient when shader unavailable or reducedMotion is true',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: FluidGlowBackground(
              palette: _testPalette,
              animate: true,
              reducedMotion: true,
              child: Text('Lyrics Preview'),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Lyrics Preview'), findsOneWidget);
      final decoratedFinder = find.byKey(
        FluidGlowBackground.fallbackGradientKey,
      );
      expect(decoratedFinder, findsOneWidget);
      final decorated = tester.widget<DecoratedBox>(decoratedFinder);
      expect(decorated.decoration, isA<BoxDecoration>());
      final box = decorated.decoration as BoxDecoration;
      expect(box.gradient, isA<LinearGradient>());
      expect(find.byKey(FluidGlowBackground.shaderPaintKey), findsNothing);
    },
  );

  testWidgets(
    'falls back strictly to static gradient when programLoader throws',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: FluidGlowBackground(
              palette: _testPalette,
              animate: true,
              reducedMotion: false,
              programLoader: () async =>
                  throw StateError('simulated shader compile failure'),
              child: const Text('Fallback Child'),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Fallback Child'), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(FluidGlowBackground.fallbackGradientKey),
        findsOneWidget,
      );
      expect(find.byKey(FluidGlowBackground.shaderPaintKey), findsNothing);
      final state = tester.state<FluidGlowBackgroundState>(
        find.byType(FluidGlowBackground),
      );
      expect(state.isTickerActive, isFalse);
      expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);
    },
  );

  testWidgets('stops Ticker when animate switches from true to false', (
    WidgetTester tester,
  ) async {
    FragmentProgram? program;
    try {
      program = await FragmentProgram.fromAsset('shaders/fluid_glow.frag');
    } catch (_) {
      // If asset is unavailable in this test phase, let the expectation below fail clearly.
    }
    expect(
      program,
      isNotNull,
      reason: 'shaders/fluid_glow.frag must be registered and loadable',
    );

    Widget buildHarness({
      required bool animate,
      bool reducedMotion = false,
      FragmentProgram? override,
    }) {
      return MaterialApp(
        home: Scaffold(
          body: FluidGlowBackground(
            palette: _testPalette,
            animate: animate,
            reducedMotion: reducedMotion,
            programOverride: override,
            child: const SizedBox.expand(),
          ),
        ),
      );
    }

    await tester.pumpWidget(buildHarness(animate: true, override: program));
    await tester.pump();

    expect(find.byKey(FluidGlowBackground.shaderPaintKey), findsOneWidget);
    final state = tester.state<FluidGlowBackgroundState>(
      find.byType(FluidGlowBackground),
    );
    expect(state.isTickerActive, isTrue);
    expect(SchedulerBinding.instance.hasScheduledFrame, isTrue);

    await tester.pumpWidget(buildHarness(animate: false, override: program));
    await tester.pump();

    expect(state.isTickerActive, isFalse);
    // Advance one frame to clear the rebuild frame itself, then verify no ongoing frames.
    await tester.pump(const Duration(milliseconds: 16));
    expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);
  });

  testWidgets(
    'stops Ticker and schedules no frames when reducedMotion flips false to true',
    (WidgetTester tester) async {
      final program = await FragmentProgram.fromAsset(
        'shaders/fluid_glow.frag',
      );

      Widget buildHarness({required bool reducedMotion}) {
        return MaterialApp(
          home: Scaffold(
            body: FluidGlowBackground(
              palette: _testPalette,
              animate: true,
              reducedMotion: reducedMotion,
              programOverride: program,
              child: const SizedBox.expand(),
            ),
          ),
        );
      }

      await tester.pumpWidget(buildHarness(reducedMotion: false));
      await tester.pump();

      final state = tester.state<FluidGlowBackgroundState>(
        find.byType(FluidGlowBackground),
      );
      expect(find.byKey(FluidGlowBackground.shaderPaintKey), findsOneWidget);
      expect(state.isTickerActive, isTrue);
      expect(SchedulerBinding.instance.hasScheduledFrame, isTrue);

      await tester.pumpWidget(buildHarness(reducedMotion: true));
      await tester.pump();

      expect(
        find.byKey(FluidGlowBackground.fallbackGradientKey),
        findsOneWidget,
      );
      expect(find.byKey(FluidGlowBackground.shaderPaintKey), findsNothing);
      expect(state.isTickerActive, isFalse);
      await tester.pump(const Duration(milliseconds: 16));
      expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);
    },
  );

  testWidgets(
    'stops Ticker on hidden/paused/inactive lifecycle and resumes on resumed',
    (WidgetTester tester) async {
      final program = await FragmentProgram.fromAsset(
        'shaders/fluid_glow.frag',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: FluidGlowBackground(
              palette: _testPalette,
              animate: true,
              reducedMotion: false,
              programOverride: program,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );
      await tester.pump();

      final state = tester.state<FluidGlowBackgroundState>(
        find.byType(FluidGlowBackground),
      );
      expect(state.isTickerActive, isTrue);

      for (final hiddenState in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(hiddenState);
        await tester.pump();
        expect(
          state.isTickerActive,
          isFalse,
          reason: 'Ticker must stop on $hiddenState',
        );
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          SchedulerBinding.instance.hasScheduledFrame,
          isFalse,
          reason: 'No frame must remain scheduled on $hiddenState',
        );
      }

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(state.isTickerActive, isTrue);
      expect(SchedulerBinding.instance.hasScheduledFrame, isTrue);

      // Cleanly restore lifecycle state before teardown.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );
}
