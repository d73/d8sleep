import 'dart:convert';
import 'dart:io';
import 'package:material_ui/material_ui.dart';
import '../widgets/session_charts.dart';

const accents = {
  'Blue': Color(0xff3974b8),
  'Teal': Color(0xff217571),
  'Amber': Color(0xff925100),
  'Rose': Color(0xffad3859),
  'Plum': Color(0xff695c91),
};

const displayModes = {
  'System': ThemeMode.system,
  'Day': ThemeMode.light,
  'Night': ThemeMode.dark,
};

const temperatureUnits = ['Off', '°C', '°F'];

String savedDisplayMode(Map prefs) {
  final mode = prefs['displayMode'];
  if (mode is String && displayModes.containsKey(mode)) return mode;
  return switch (prefs['day']) {
    true => 'Day',
    false => 'Night',
    _ => 'System',
  };
}

// Strip comments only outside strings. Settings are written as plain JSON,
// which is also valid JSONC.
dynamic decodeConfig(String text) => jsonDecode(
  text.replaceAllMapped(
    RegExp(r'"(?:\\.|[^"\\])*"|//[^\r\n]*|/\*[\s\S]*?\*/'),
    (m) => m[0]!.startsWith('"') ? m[0]! : ' ',
  ),
);

/// User preferences, loaded from and saved to config.jsonc.
///
/// Every setter saves the file and notifies listeners.
class AppSettings extends ChangeNotifier {
  AppSettings(this.file) {
    _load();
  }

  final File? file;
  final chartPrefs = ChartPrefs();
  bool stayLoggedIn = true;
  bool confirmPower = true;
  bool confirmTemperature = true;
  int idleMinutes = 0;
  String unit = 'Off';
  String displayMode = 'System';
  Color accent = accents['Blue']!;

  /// Whether the previous run ended with an idle sign-out.
  bool idleLocked = false;

  /// Set when config.jsonc could not be read or saved.
  String? problem;

  ThemeMode get themeMode => displayModes[displayMode]!;

  void _load() {
    final file = this.file;
    if (file == null || !file.existsSync()) return;
    try {
      final prefs = decodeConfig(file.readAsStringSync());
      if (prefs is! Map) return;
      stayLoggedIn = prefs['stayLoggedIn'] != false;
      idleLocked = prefs['idleLocked'] == true;
      confirmPower = prefs['confirmPower'] != false;
      confirmTemperature = prefs['confirmTemperature'] != false;
      chartPrefs.load(prefs['charts']);
      if (temperatureUnits.contains(prefs['unit'])) unit = prefs['unit'];
      final minutes = prefs['idle'];
      if (minutes is int && minutes >= 5 && minutes <= 1440) {
        idleMinutes = minutes;
      }
      displayMode = savedDisplayMode(prefs);
      accent = accents[prefs['color']] ?? accent;
    } on FileSystemException {
      problem = 'Could not read config.jsonc.';
    } on FormatException {
      problem = 'Invalid config.jsonc. Using defaults.';
    }
  }

  void save() {
    final file = this.file;
    if (file == null) return;
    try {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert({
          'stayLoggedIn': stayLoggedIn,
          'confirmPower': confirmPower,
          'confirmTemperature': confirmTemperature,
          'charts': chartPrefs.toJson(),
          'color': accents.keys.firstWhere(
            (key) => accents[key] == accent,
            orElse: () => 'Blue',
          ),
          'displayMode': displayMode,
          'unit': unit,
          'idle': idleMinutes,
        }),
      );
      if (problem != null) {
        problem = null;
        notifyListeners();
      }
    } on FileSystemException {
      problem = 'Could not save config.jsonc. Changes are temporary.';
      notifyListeners();
    }
  }

  void _change(void Function() update) {
    update();
    notifyListeners();
    save();
  }

  void setStayLoggedIn(bool value) => _change(() => stayLoggedIn = value);
  void setConfirmPower(bool value) => _change(() => confirmPower = value);
  void setConfirmTemperature(bool value) =>
      _change(() => confirmTemperature = value);
  void setIdleMinutes(int value) => _change(() => idleMinutes = value);
  void setUnit(String value) => _change(() => unit = value);
  void setDisplayMode(String value) => _change(() => displayMode = value);
  void setAccent(Color value) => _change(() => accent = value);
}
