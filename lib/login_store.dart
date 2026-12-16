import 'dart:convert';
import 'history.dart';
import 'package:crypto/crypto.dart';
import 'dart:io';
import 'package:flutter/services.dart';

typedef SavedLogin = ({String refresh, String device});

const _channel = MethodChannel('d8sleep/session');

Future<bool> _writable(Directory root) async {
  try {
    for (final dir in [root, Directory('${root.path}/data')]) {
      await dir.create(recursive: true);
      final probe = await dir.createTemp('.d8sleep-');
      await probe.delete();
    }
    return true;
  } on FileSystemException {
    return false;
  }
}

Future<void> selectStorage(
  Directory install,
  Directory? local, {
  Future<bool> Function(Directory) writable = _writable,
}) async {
  appFolder = install;
  portableSource = null;
  storageNotice = null;
  if (await writable(install)) return;
  if (local != null) {
    final id = sha256
        .convert(utf8.encode(install.absolute.path.toLowerCase()))
        .toString()
        .substring(0, 16);
    final fallback = Directory('${local.path}/installs/$id');
    if (await writable(fallback)) {
      portableSource = install;
      appFolder = fallback;
      storageNotice =
          'Read-only installation. Settings and login are stored in ${fallback.path}.';
      return;
    }
  }
  storageNotice =
      'Storage is read-only. Login and settings changes may not persist.';
}

Future<void> initializeFolder() async {
  if (Platform.isWindows) {
    await selectStorage(File(Platform.resolvedExecutable).parent, localFolder);
  } else if (Platform.isAndroid || Platform.isIOS) {
    final path = await _channel.invokeMethod<String>('folder');
    if (path != null) appFolder = Directory(path);
  }
}

class LoginStore {
  LoginStore(this.folder, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;
  final DateTime Function() _clock;
  static const maxAge = Duration(days: 30);
  DateTime? _lastSignIn;
  bool expired = false;
  final Directory? folder;
  File get _file => File('${folder!.path}/data/session.enc');

  Future<SavedLogin?> read() async {
    expired = false;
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
    final timestamp = value['lastSignInUtc'];
    final last = timestamp == null
        ? (await _file.lastModified()).toUtc()
        : timestamp is String
        ? DateTime.tryParse(timestamp)
        : null;
    if (last == null || !last.isUtc) throw const FormatException();
    if (_clock().toUtc().difference(last) >= maxAge) {
      expired = true;
      await clear();
      return null;
    }
    _lastSignIn = last;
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

  Future<void> save(SavedLogin login, {bool rotation = false}) =>
      _serialize(() async {
        if (folder == null) throw StateError('No secure storage');
        final now = _clock().toUtc();
        final last = rotation ? _lastSignIn : now;
        if (last == null || now.difference(last) >= maxAge) return;
        final data = utf8.encode(
          jsonEncode({
            'refresh': login.refresh,
            'device': login.device,
            'lastSignInUtc': last.toIso8601String(),
          }),
        );
        final bytes = await _channel.invokeMethod<Uint8List>('seal', data);
        if (bytes == null || bytes.isEmpty) throw const FormatException();
        await _file.parent.create(recursive: true);
        final temp = File('${_file.path}.tmp');
        await temp.writeAsBytes(bytes, flush: true);
        await temp.rename(_file.path);
        _lastSignIn = last;
        expired = false;
      });

  Future<void> expireIfDue() async {
    final last = _lastSignIn;
    if (last == null || _clock().toUtc().difference(last) < maxAge) return;
    // Recheck the file because another app window may have signed in.
    await read();
  }

  Future<void> clear() => _serialize(_removeFiles);
  Future<void> _removeFiles() async {
    _lastSignIn = null;
    if (folder == null) return;
    for (final file in [_file, File('${_file.path}.tmp')]) {
      if (await file.exists()) await file.delete();
    }
  }
}

// Strip comments only outside strings. Settings are written as plain JSON,
// which is also valid JSONC.
dynamic decodeConfig(String text) => jsonDecode(
  text.replaceAllMapped(
    RegExp(r'"(?:\\.|[^"\\])*"|//[^\r\n]*|/\*[\s\S]*?\*/'),
    (m) => m[0]!.startsWith('"') ? m[0]! : ' ',
  ),
);
