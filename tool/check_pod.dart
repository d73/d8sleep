import 'dart:io';

import 'package:d8sleep/models/night.dart';
import 'package:d8sleep/services/eight_api.dart';
import 'package:d8sleep/services/history_store.dart';
import 'package:http/http.dart' as http;

// Opt-in read-only local check. No account identifiers or response bodies in logs.
Future<void> main(List<String> args) async {
  final api = EightApi(http.Client());
  try {
    final config = <String, String>{};
    for (final line in await File('config/secrets/.env').readAsLines()) {
      final i = line.indexOf('=');
      if (i <= 0) continue;
      final key = line.substring(0, i).trim().toUpperCase();
      var value = line.substring(i + 1).trim();
      for (final quote in ['"', "'"]) {
        if (value.length >= 2 &&
            value.startsWith(quote) &&
            value.endsWith(quote)) {
          value = value.substring(1, value.length - 1);
        }
      }
      if (value.isNotEmpty) config.putIfAbsent(key, () => value);
    }
    final count = await api.signIn(
      config['EIGHT_EMAIL']!,
      config['EIGHT_PASSWORD']!,
      clientId: config['EIGHT_CLIENT_ID'],
      clientSecret: config['EIGHT_CLIENT_SECRET'],
    );
    stdout.writeln('Sign-in succeeded. Devices: $count');
    for (var i = 0; i < count; i++) {
      final pod = await api.read(i);
      for (final s in pod.sides) {
        final archive = await HistoryStore.none.archive(s);
        if (args.contains('--sessions')) {
          final recent = await api.intervals(s);
          final combined = combineNights(archive, recent);
          stdout.writeln(
            '${s.name}: ${recent.length} recent, ${combined.length} unique sessions',
          );
        }
        stdout.writeln('Verified local ${s.name} sessions: ${archive.length}');
        stdout.writeln(
          'Pod ${i + 1} ${s.name}: power known=${s.power != null}, target available=${s.target != null}, current available=${s.current != null}',
        );
      }
    }
  } on PodError catch (e) {
    stderr.writeln(e.message);
    exitCode = 1;
  } catch (_) {
    stderr.writeln('Check local credential file and response format.');
    exitCode = 1;
  } finally {
    api.close();
  }
}
