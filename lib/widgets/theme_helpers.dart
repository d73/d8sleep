import 'package:material_ui/material_ui.dart';

extension ThemeShortcuts on BuildContext {
  ColorScheme get colors => Theme.of(this).colorScheme;
  bool get day => colors.brightness == Brightness.light;
}
