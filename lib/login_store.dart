import 'dart:convert';
import 'history.dart' show appFolder;
import 'dart:io';
import 'package:flutter/services.dart';

typedef SavedLogin = ({String refresh, String device});

const _channel = MethodChannel('d8sleep/session');

Future<void> initializeFolder() async {
  if (Platform.isWindows) {
    appFolder = File(Platform.resolvedExecutable).parent;
  } else if (Platform.isAndroid || Platform.isIOS) {
    final path = await _channel.invokeMethod<String>('folder');
    if (path != null) appFolder = Directory(path);
  }
}

class LoginStore {
  LoginStore(this.folder);
  final Directory? folder;
  File get _file => File('${folder!.path}/data/session.enc');

  Future<SavedLogin?> read() async {
    if (folder == null || !await _file.exists()) return null;
    final bytes = await _channel.invokeMethod<Uint8List>(
      'open',
      await _file.readAsBytes(),
    );
    if (bytes == null) throw const FormatException();
    final value = jsonDecode(utf8.decode(bytes));
    if (value is! Map ||
        value['refresh'] is! String ||
        value['device'] is! String) {
      throw const FormatException();
    }
    return (
      refresh: value['refresh'] as String,
      device: value['device'] as String,
    );
  }

  Future<void> _queue = Future.value();
  Future<void> _serialize(Future<void> Function() action) {
    final next = _queue.then((_) => action());
    _queue = next.catchError((Object _) {});
    return next;
  }

  Future<void> save(SavedLogin login) => _serialize(() async {
    if (folder == null) throw StateError('No secure storage');
    final data = utf8.encode(
      jsonEncode({'refresh': login.refresh, 'device': login.device}),
    );
    final bytes = await _channel.invokeMethod<Uint8List>('seal', data);
    if (bytes == null || bytes.isEmpty) throw const FormatException();
    await _file.parent.create(recursive: true);
    final temp = File('${_file.path}.tmp');
    await temp.writeAsBytes(bytes, flush: true);
    await temp.rename(_file.path);
  });

  Future<void> clear() => _serialize(() async {
    if (folder == null) return;
    for (final file in [_file, File('${_file.path}.tmp')]) {
      if (await file.exists()) await file.delete();
    }
  });
}

// Strip comments only outside strings. Settings are written as plain JSON,
// which is also valid JSONC.
dynamic decodeConfig(String text) => jsonDecode(
  text.replaceAllMapped(
    RegExp(r'"(?:\\.|[^"\\])*"|//[^\r\n]*|/\*[\s\S]*?\*/'),
    (m) => m[0]!.startsWith('"') ? m[0]! : ' ',
  ),
);
