import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'features/m0_harness/m0_harness_page.dart';

export 'core/bridge/bridge_session.dart' show bridgeSessionProvider;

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
        brightness: Brightness.dark,
        colorScheme: .fromSeed(
          seedColor: const Color(0xFFFA2D48),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: const M0HarnessPage(),
    );
  }
}
