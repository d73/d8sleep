import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'storage.dart';

typedef SavedLogin = ({String refresh, String device});

class LoginStore {
  LoginStore(this.folder, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;
  final DateTime Function() _clock;
  static const maxAge = Duration(days: 30);
  DateTime? _lastSignIn;
  bool expired = false;
  final Directory? folder;
  File get _file => File('${folder!.path}/data/session.enc');

  Future<SavedLogin?> read() => _serialize(_read);

  Future<SavedLogin?> _read() async {
    expired = false;
    _lastSignIn = null;
    if (folder == null || !await _file.exists()) return null;
    final bytes = await sessionChannel.invokeMethod<Uint8List>(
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
      await _removeFiles();
      return null;
    }
    _lastSignIn = last;
    return (
      refresh: value['refresh'] as String,
      device: value['device'] as String,
    );
  }

  Future<void> _queue = Future.value();
  Future<T> _serialize<T>(Future<T> Function() action) {
    final next = _queue.then<T>((_) => action());
    _queue = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<void> save(SavedLogin login, {bool rotation = false}) => _serialize(
    () async {
      if (folder == null) throw StateError('No secure storage');
      final last = rotation ? _lastSignIn : _clock().toUtc();
      if (last == null) return;
      final data = utf8.encode(
        jsonEncode({
          'refresh': login.refresh,
          'device': login.device,
          'lastSignInUtc': last.toIso8601String(),
        }),
      );
      final bytes = await sessionChannel.invokeMethod<Uint8List>('seal', data);
      if (bytes == null || bytes.isEmpty) throw const FormatException();
      await _file.parent.create(recursive: true);
      final temp = File('${_file.path}.tmp');
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(_file.path);
      _lastSignIn = last;
      expired = false;
    },
  );

  Future<void> clear() => _serialize(_removeFiles);
  Future<void> _removeFiles() async {
    _lastSignIn = null;
    if (folder == null) return;
    for (final file in [_file, File('${_file.path}.tmp')]) {
      if (await file.exists()) await file.delete();
    }
  }
}
