import 'dart:convert';
import 'dart:io';

import 'package:d8sleep/models/night.dart';
import 'package:d8sleep/models/pod.dart';
import 'package:d8sleep/models/side_settings.dart';
import 'package:d8sleep/services/history_store.dart';
import 'package:d8sleep/services/storage.dart';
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

  test('history store reads the portable and fallback data folders', () async {
    final root = await Directory.systemTemp.createTemp('history-store-');
    addTearDown(() => root.delete(recursive: true));
    final install = Directory('${root.path}/install');
    final fallback = Directory('${root.path}/fallback');
    for (final dir in [install, fallback]) {
      await Directory('${dir.path}/data').create(recursive: true);
    }
    Future<void> write(Directory dir, String id, String ts) =>
        File(
          '${dir.path}/data/left-$id-${archiveKey("user-a", id)}.json',
        ).writeAsString(
          jsonEncode({
            'side': 'left',
            'interval': {'id': id, 'ts': ts},
          }),
        );
    await write(install, 'one', '2026-12-10T02:00:00Z');
    await write(fallback, 'two', '2026-12-11T02:00:00Z');
    final store = HistoryStore(
      Storage(folder: fallback, portableSource: install),
    );
    const side = Reading('Left', 'user-a', 'smart', 0, 0);
    final nights = await store.archive(side);
    expect(nights.map((n) => n.identity).toSet(), {'one', 'two'});
    expect(await HistoryStore.none.archive(side), isEmpty);
  });
}
