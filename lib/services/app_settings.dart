import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart'
    show ChangeNotifier, Color, ThemeMode;

import '../models/chart_preferences.dart';

enum TabTitle { icons, text }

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
  AppSettings(this.file, {bool? android})
    : isAndroid = android ?? Platform.isAndroid {
    _load();
  }

  final bool isAndroid;
  final File? file;
  final chartPrefs = ChartPrefs();
  bool stayLoggedIn = true;
  bool confirmPower = true;
  bool _confirmTemperature = true;
  bool get confirmTemperature => !isAndroid && _confirmTemperature;
  int idleMinutes = 0;
  Set<TabTitle> tabTitles = const {TabTitle.icons};
  void setTabTitles(Set<TabTitle> titles) {
    if (titles.isEmpty) return;
    _change(() => tabTitles = Set.unmodifiable(titles));
  }

  String unit = 'Off';
  String displayMode = 'System';
  Color accent = accents['Blue']!;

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
      confirmPower = prefs['confirmPower'] != false;
      _confirmTemperature = prefs['confirmTemperature'] != false;
      chartPrefs.load(prefs['charts']);
      if (temperatureUnits.contains(prefs['unit'])) unit = prefs['unit'];
      final minutes = prefs['idle'];
      if (minutes is int && minutes >= 5 && minutes <= 1440) {
        idleMinutes = minutes;
      }
      final titles = prefs['tabTitles'];
      if (titles is List) {
        final valid = TabTitle.values
            .where((t) => titles.contains(t.name))
            .toSet();
        if (valid.isNotEmpty) tabTitles = Set.unmodifiable(valid);
      }
      displayMode = savedDisplayMode(prefs);
      accent = accents[prefs['color']] ?? accent;
    } on FileSystemException {
      problem = 'Could not read config.jsonc.';
    } on FormatException {
      problem = 'Invalid config.jsonc. Using defaults.';
    }
  }

  Future<void> _writes = Future.value();
  Future<void> get pendingWrites => _writes;
  bool _disposed = false;

  Future<void> save() {
    final file = this.file;
    if (file == null) return _writes;
    // Capture the current preferences before the next edit can mutate them.
    final snapshot = const JsonEncoder.withIndent('  ').convert({
      'stayLoggedIn': stayLoggedIn,
      'confirmPower': confirmPower,
      'confirmTemperature': confirmTemperature,
      'charts': chartPrefs.toJson(),
      'color': accents.keys.firstWhere(
        (key) => accents[key] == accent,
        orElse: () => 'Blue',
      ),
      'displayMode': displayMode,
      'tabTitles': tabTitles.map((t) => t.name).toList(),
      'unit': unit,
      'idle': idleMinutes,
    });
    return _writes = _writes.then((_) => _write(file, snapshot));
  }

  Future<void> _write(File file, String snapshot) async {
    final temp = File('${file.path}.tmp');
    String? failure;
    try {
      await file.parent.create(recursive: true);
      await temp.writeAsString(snapshot, flush: true);
      await temp.rename(file.path);
    } on FileSystemException {
      failure = 'Could not save config.jsonc. Changes are temporary.';
    }
    if (!_disposed && problem != failure) {
      problem = failure;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void _change(void Function() update) {
    update();
    notifyListeners();
    unawaited(save());
  }

  void setStayLoggedIn(bool value) => _change(() => stayLoggedIn = value);
  void setConfirmPower(bool value) => _change(() => confirmPower = value);
  void setConfirmTemperature(bool value) =>
      _change(() => _confirmTemperature = value);
  void setIdleMinutes(int value) => _change(() => idleMinutes = value);
  void setUnit(String value) => _change(() => unit = value);
  void setDisplayMode(String value) => _change(() => displayMode = value);
  void setAccent(Color value) => _change(() => accent = value);
}
