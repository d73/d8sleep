import 'dart:io';
import 'package:d8sleep/services/app_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show ThemeMode;

void main() {
  late Directory folder;
  late File file;
  setUp(() async {
    folder = await Directory.systemTemp.createTemp('d8-settings-');
    file = File('${folder.path}/config.jsonc');
  });
  tearDown(() => folder.delete(recursive: true));

  test('tab titles persist and cannot be empty', () async {
    final settings = AppSettings(file);
    expect(settings.tabTitles, {TabTitle.icons});
    for (final titles in [
      TabTitle.values.toSet(),
      {TabTitle.text},
      {TabTitle.icons},
    ]) {
      settings.setTabTitles(titles);
      settings.setTabTitles({});
      await settings.pendingWrites;
      expect(AppSettings(file).tabTitles, titles);
    }
  });

  test('defaults apply when there is no file', () {
    final settings = AppSettings(file);
    expect(settings.stayLoggedIn, isTrue);
    expect(settings.idleMinutes, 0);
    expect(settings.unit, 'Off');
    expect(settings.themeMode, ThemeMode.system);
    expect(settings.problem, isNull);
  });

  test('changes are saved, notified and reloaded', () async {
    final settings = AppSettings(file);
    var notified = 0;
    settings.addListener(() => notified++);
    settings
      ..setStayLoggedIn(false)
      ..setIdleMinutes(15)
      ..setUnit('°F')
      ..setDisplayMode('Night')
      ..setAccent(accents['Rose']!)
      ..setConfirmPower(false)
      ..setConfirmTemperature(false);
    expect(notified, 7);
    await settings.pendingWrites;
    final loaded = AppSettings(file);
    expect(loaded.stayLoggedIn, isFalse);
    expect(loaded.idleMinutes, 15);
    expect(loaded.unit, '°F');
    expect(loaded.themeMode, ThemeMode.dark);
    expect(loaded.accent, accents['Rose']);
    expect(loaded.confirmPower, isFalse);
    expect(loaded.confirmTemperature, isFalse);
  });

  test(
    'failed temporary write preserves the previous settings and recovers',
    () async {
      final settings = AppSettings(file);
      settings.setUnit('°C');
      await settings.pendingWrites;
      final blocked = await Directory('${file.path}.tmp').create();
      settings.setUnit('°F');
      await settings.pendingWrites;
      expect(settings.problem, contains('Could not save'));
      expect(AppSettings(file).unit, '°C');
      await blocked.delete();
      await settings.save();
      expect(settings.problem, isNull);
      expect(AppSettings(file).unit, '°F');
      expect(File(blocked.path).existsSync(), isFalse);
    },
  );

  test('comments are allowed and bad values fall back to defaults', () {
    file.writeAsStringSync('''
{
  // idle is out of range, unit is unknown
  "idle": 2,
  "unit": "K",
  "color": "Teal"
}''');
    final settings = AppSettings(file);
    expect(settings.idleMinutes, 0);
    expect(settings.unit, 'Off');
    expect(settings.accent, accents['Teal']);
    expect(settings.problem, isNull);
  });

  test('an invalid file reports a problem and a save clears it', () async {
    file.writeAsStringSync('{');
    final settings = AppSettings(file);
    expect(settings.problem, contains('Invalid'));
    settings.setUnit('°C');
    await settings.pendingWrites;
    expect(settings.problem, isNull);
  });

  test('display preferences migrate from day flags and default to System', () {
    expect(savedDisplayMode({}), 'System');
    expect(savedDisplayMode({'day': true}), 'Day');
    expect(savedDisplayMode({'day': false}), 'Night');
    expect(savedDisplayMode({'day': false, 'displayMode': 'System'}), 'System');
  });
  test('JSONC preserves comment markers inside strings', () {
    expect(
      decodeConfig(
        '{"name":"a//b",/*comment*/"stayLoggedIn":false}//tail',
      )['stayLoggedIn'],
      isFalse,
    );
  });
}
