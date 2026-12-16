import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';

typedef RecordMap = Map<String, dynamic>;

Directory? appFolder;
Directory? portableSource;
String? storageNotice;

typedef HistoryWarning = void Function(String message);

Directory? get localFolder {
  final base = Platform.environment['LOCALAPPDATA'];
  if (Platform.environment.containsKey('FLUTTER_TEST') ||
      !Platform.isWindows ||
      base == null ||
      base.isEmpty) {
    return null;
  }
  return Directory('$base/d8sleep');
}

class Night {
  Night(this.interval, this.start, this.score);
  final RecordMap interval;
  final DateTime start;
  final num? score;
  String get identity =>
      interval['id']?.toString() ?? 'start:${interval['ts']}';

  static Night? parse(dynamic raw, [dynamic fallback]) {
    if (raw is! RecordMap || raw['ts'] is! String) return null;
    final date = DateTime.tryParse(raw['ts']);
    if (date == null) return null;
    final value = raw['score'];
    final score = value is num && value > 0 ? value : fallback;
    return Night(raw, date.toUtc(), score is num && score > 0 ? score : null);
  }

  num? duration(String key) {
    final summary = interval['stageSummary'];
    final value = summary is RecordMap ? summary[key] : null;
    return value is num && value >= 0 ? value : null;
  }
}

// Match the previous Python json.dumps([user_id, interval_id]) format.
// The digest in the filename binds each interval to its assigned sleeper.
String archiveKey(String user, String identity) {
  final encoded = '[${jsonEncode(user)}, ${jsonEncode(identity)}]';
  final ascii = encoded.codeUnits
      .map(
        (c) => c > 126
            ? '\\u${c.toRadixString(16).padLeft(4, "0")}'
            : String.fromCharCode(c),
      )
      .join();
  return sha256.convert(utf8.encode(ascii)).toString();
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

List<Night> combineNights(List<Night> archived, List<Night> recent) {
  final nights = {for (final night in archived) night.identity: night};
  for (final night in recent) {
    final score = night.score ?? nights[night.identity]?.score;
    nights[night.identity] = Night(night.interval, night.start, score);
  }
  return nights.values.toList()..sort((a, b) => b.start.compareTo(a.start));
}
