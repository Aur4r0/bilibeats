import 'package:material_ui/material_ui.dart';

/// Supplies safe scroll-under insets contributed by floating Liquid Glass shell
/// chrome (floating top capsule bar and floating bottom player dock) to pages
/// mounted inside `BiliBeatsShell`.
///
/// Defaults to [EdgeInsets.zero] when absent so pages remain self-contained in
/// standalone widget tests.
class BiliBeatsShellInsets extends InheritedWidget {
  const BiliBeatsShellInsets({
    super.key,
    required this.insets,
    required super.child,
  });

  final EdgeInsets insets;

  /// Returns the nearest [BiliBeatsShellInsets.insets], or [EdgeInsets.zero]
  /// if no [BiliBeatsShellInsets] ancestor is present.
  static EdgeInsets of(BuildContext context) {
    return context
            .dependOnInheritedWidgetOfExactType<BiliBeatsShellInsets>()
            ?.insets ??
        EdgeInsets.zero;
  }

  @override
  bool updateShouldNotify(BiliBeatsShellInsets oldWidget) {
    return oldWidget.insets != insets;
  }
}
