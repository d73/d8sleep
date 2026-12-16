import 'dart:convert';
import 'dart:io';

import 'package:d8sleep/models/night.dart';
import 'package:d8sleep/services/login_store.dart';
import 'package:d8sleep/services/storage.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('d8sleep/session');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory folder;
  late DateTime now;
  late File file;
  const login = (refresh: 'test-refresh', device: 'test-device');
  LoginStore open() => LoginStore(folder, clock: () => now);
  setUp(() async {
    now = DateTime.utc(2026, 10, 1);
    folder = await Directory.systemTemp.createTemp('d8-test-');
    file = File('${folder.path}/data/session.enc');
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => call.arguments as Uint8List,
    );
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    await folder.delete(recursive: true);
  });
  test(
    'day 30 waits for the next saved sign-in, even during rotation',
    () async {
      var opens = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'open') opens++;
        return call.arguments as Uint8List;
      });
      final store = open();
      await store.save(login);
      now = now.add(const Duration(days: 31));
      await store.save((
        refresh: 'rotated',
        device: login.device,
      ), rotation: true);
      expect(opens, 0);
      expect(file.existsSync(), isTrue);
      expect(await store.read(), isNull);
      expect(opens, 1);
      expect(store.expired, isTrue);
      expect(file.existsSync(), isFalse);
    },
  );
  test(
    'expiry is inclusive at 30 days and rotation does not extend it',
    () async {
      final store = open();
      await store.save(login);
      now = now.add(const Duration(days: 29, hours: 23, minutes: 59));
      await store.save((refresh: 'new', device: login.device), rotation: true);
      expect((await open().read())?.refresh, 'new');
      now = now.add(const Duration(minutes: 1));
      final next = open();
      expect(await next.read(), isNull);
      expect(next.expired, isTrue);
      expect(file.existsSync(), isFalse);
    },
  );
  test(
    'successful sign-in restarts expiry and expiry prevents late rotation',
    () async {
      final first = open();
      await first.save(login);
      now = now.add(const Duration(days: 25));
      final second = open();
      await second.save(login);
      now = now.add(const Duration(days: 5));
      expect(await open().read(), login);
      now = now.add(const Duration(days: 25));
      expect(await second.read(), isNull);
      expect(file.existsSync(), isFalse);
      await second.save(login, rotation: true);
      expect(file.existsSync(), isFalse);
    },
  );
  test(
    'legacy saved login uses file time, corrupt data is never deleted on read failure',
    () async {
      await file.parent.create();
      await file.writeAsString(
        jsonEncode({'refresh': login.refresh, 'device': login.device}),
      );
      await file.setLastModified(now);
      now = now.add(const Duration(days: 29));
      final store = open();
      expect(await store.read(), login);
      await store.save(login, rotation: true);
      now = now.add(const Duration(days: 1));
      expect(await open().read(), isNull);
      await file.writeAsString('broken');
      await expectLater(open().read(), throwsFormatException);
      expect(file.readAsStringSync(), 'broken');
    },
  );
  test(
    'portable storage is preferred and read-only installs use a separate writable location',
    () async {
      final local = Directory('${folder.path}/local');
      final normal = await Storage.select(folder, local);
      expect(normal.folder, folder);
      expect(normal.notice, isNull);
      expect(Storage.none.historyFolders, isEmpty);
      expect(normal.historyFolders.map((d) => d.path), [
        '${local.path}/sessions',
        '${folder.path}/data',
      ]);
      final fallback = await Storage.select(
        folder,
        local,
        writable: (dir) async => dir != folder,
      );
      expect(fallback.folder!.path, startsWith(local.path));
      expect(fallback.portableSource, folder);
      expect(fallback.notice, contains('Read-only'));
      expect(fallback.configFile!.path, startsWith(local.path));
      expect(fallback.historyFolders.map((d) => d.path), [
        '${local.path}/sessions',
        '${folder.path}/data',
        '${fallback.folder!.path}/data',
      ]);
      final readOnly = await Storage.select(
        folder,
        null,
        writable: (_) async => false,
      );
      expect(readOnly.notice, contains('read-only'));
    },
  );
  test('timestamps with an offset or no zone are kept and normalized', () {
    expect(
      Night.parse({'ts': '2026-12-14T21:00:00-08:00'})?.start,
      DateTime.utc(2026, 12, 15, 5),
    );
    expect(
      Night.parse({'ts': '2026-12-15T05:00:00'})?.start,
      DateTime(2026, 12, 15, 5).toUtc(),
    );
    expect(Night.parse({'ts': 'bad'}), isNull);
  });
}
