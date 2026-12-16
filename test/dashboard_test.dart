import 'dart:io';
import 'dart:convert';
import 'package:d8sleep/history.dart';
import 'package:d8sleep/side_settings.dart';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('levels are bounded and power cycling keeps the target', () {
    const side = SideSettings(level: -4, enabled: true);
    expect(side.withLevel(-11).level, -10);
    expect(side.withLevel(11).level, 10);
    expect(side.toggle().enabled, isFalse);
    expect(side.toggle().toggle().level, -4);
  });

  test(
    'legacy records are scoped to the signed-in side and merged by ID',
    () async {
      final dir = await Directory.systemTemp.createTemp('sleep-fixture-');
      addTearDown(() => dir.delete(recursive: true));
      final record = {
        'id': 'night',
        'ts': '2026-12-12T02:12:00Z',
        'stageSummary': {'sleepDuration': 3500},
      };
      final file = File(
        '${dir.path}/left-20261212T021200Z-${archiveKey("user-a", "night")}.json',
      );
      await file.writeAsString(
        jsonEncode({'side': 'left', 'interval': record, 'score': 88}),
      );
      await File('${dir.path}/left-bad.json').writeAsString('{');
      final archived = await archivedNights(dir, 'left', 'user-a');
      expect(archived.single.duration('sleepDuration'), 3500);
      expect(await archivedNights(dir, 'left', 'other'), isEmpty);
      expect(await archivedNights(dir, 'right', 'user-a'), isEmpty);
      final merged = combineNights(archived, [
        Night.parse({...record, 'score': 0})!,
        Night.parse({'id': 'new', 'ts': '2026-12-13T02:12:00Z'})!,
      ]);
      expect(merged.length, 2);
      expect(merged.first.identity, 'new');
      expect(merged.last.score, 88);
    },
  );
}
