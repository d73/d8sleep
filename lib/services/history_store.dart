import 'dart:convert';
import 'dart:io';
import '../models/night.dart';
import '../models/pod.dart';
import 'storage.dart';

/// Reads the sessions archived on disk for a side.
class HistoryStore {
  const HistoryStore(this.storage);

  /// A store with nothing on disk, for tests and tools.
  static const none = HistoryStore(Storage.none);

  final Storage storage;

  Future<List<Night>> archive(Reading reading, {HistoryWarning? warn}) async {
    var nights = <Night>[];
    for (final folder in storage.historyFolders) {
      try {
        final records = await archivedNights(
          folder,
          reading.name.toLowerCase(),
          reading.userId,
          warn: warn,
        );
        nights = combineNights(nights, records);
      } on FileSystemException {
        warn?.call('Local history unavailable.');
      }
    }
    return nights;
  }
}

Future<List<Night>> archivedNights(
  Directory? directory,
  String side,
  String user, {
  HistoryWarning? warn,
}) async {
  if (directory == null || !await directory.exists()) return [];
  final result = <String, Night>{};
  await for (final file in directory.list(followLinks: false)) {
    if (file is! File) continue;
    final name = file.uri.pathSegments.last;
    if (!name.startsWith('$side-') || !name.endsWith('.json')) continue;
    try {
      final record = jsonDecode(await file.readAsString());
      if (record is! RecordMap || record['side'] != side) continue;
      final night = Night.parse(record['interval'], record['score']);
      if (night == null) {
        warn?.call('Some local sessions have invalid timestamps or data.');
        continue;
      }
      if (!name.endsWith('-${archiveKey(user, night.identity)}.json')) {
        continue;
      }
      result[night.identity] = night;
    } on FormatException {
      warn?.call('Some local sessions could not be decoded.');
    } on FileSystemException {
      warn?.call('Some local sessions could not be read.');
    }
  }
  return result.values.toList();
}
