import 'dart:convert';

import 'package:crypto/crypto.dart';

typedef RecordMap = Map<String, dynamic>;
typedef HistoryWarning = void Function(String message);

class Night {
  Night(this.interval, this.start, this.score);
  final RecordMap interval;
  final DateTime start;
  final num? score;
  DateTime? get sleepStart => _sleepTimestamp('sleepStart');
  DateTime? get sleepEnd => _sleepTimestamp('sleepEnd');
  String get identity =>
      interval['id']?.toString() ?? 'start:${interval['ts']}';

  static final _sleepTimestampPattern = RegExp(
    r'^(\d{4}-\d{2}-\d{2})[T ](?:[01]\d|2[0-3]):[0-5]\d'
    r'(?::[0-5]\d(?:[.,]\d+)?)?([Zz]|[+-](?:[01]\d|2[0-3]):?[0-5]\d)?$',
  );

  DateTime? _sleepTimestamp(String key) {
    final value = interval[key];
    if (value is! String) return null;
    final match = _sleepTimestampPattern.firstMatch(value);
    if (match == null) return null;
    final date = match[1]!;
    // DateTime.parse rolls out-of-range calendar dates into the next month.
    if (!DateTime.parse(
      '${date}T00:00:00Z',
    ).toIso8601String().startsWith(date)) {
      return null;
    }
    return DateTime.tryParse(match[2] == null ? '${value}Z' : value);
  }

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

List<Night> combineNights(List<Night> archived, List<Night> recent) {
  final nights = {for (final night in archived) night.identity: night};
  for (final night in recent) {
    final score = night.score ?? nights[night.identity]?.score;
    nights[night.identity] = Night(night.interval, night.start, score);
  }
  return nights.values.toList()..sort((a, b) => b.start.compareTo(a.start));
}
