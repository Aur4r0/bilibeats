import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'app/app.dart';

export 'app/app.dart' show BiliBeatsApp;
export 'core/bridge/bridge_session.dart' show bridgeSessionProvider;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ProviderScope(child: BiliBeatsApp()));
}
