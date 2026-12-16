import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

/// Platform channel for the secure session store and the data folder.
const sessionChannel = MethodChannel('d8sleep/session');

typedef WritableCheck = Future<bool> Function(Directory);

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

/// Where the app keeps its settings, saved login and local session history.
///
/// Chosen once at startup and passed to whatever needs it.
class Storage {
  const Storage({
    this.folder,
    this.localFolder,
    this.portableSource,
    this.notice,
  });

  /// No storage at all, for tests and tools.
  static const none = Storage();

  /// The folder that holds config.jsonc and data/.
  final Directory? folder;

  /// Windows app data root for earlier session imports.
  final Directory? localFolder;

  /// The read-only install folder, when [folder] is a fallback copy.
  final Directory? portableSource;

  /// A message for the user when storage is not the normal location.
  final String? notice;

  File? get configFile =>
      folder == null ? null : File('${folder!.path}/config.jsonc');

  /// Folders that may hold saved sessions, oldest location first.
  List<Directory> get historyFolders => [
    if (localFolder case final Directory legacy)
      Directory('${legacy.path}/sessions'),
    for (final root in [portableSource, folder].whereType<Directory>())
      Directory('${root.path}/data'),
  ];

  /// Prefer the install folder. If it is read-only, fall back to [local].
  static Future<Storage> select(
    Directory install,
    Directory? local, {
    WritableCheck writable = _writable,
  }) async {
    if (await writable(install)) {
      return Storage(folder: install, localFolder: local);
    }
    if (local != null) {
      final id = sha256
          .convert(utf8.encode(install.absolute.path.toLowerCase()))
          .toString()
          .substring(0, 16);
      final fallback = Directory('${local.path}/installs/$id');
      if (await writable(fallback)) {
        return Storage(
          folder: fallback,
          localFolder: local,
          portableSource: install,
          notice:
              'Read-only installation. Settings and login are stored in ${fallback.path}.',
        );
      }
    }
    return Storage(
      folder: install,
      localFolder: local,
      notice:
          'Storage is read-only. Login and settings changes may not persist.',
    );
  }

  /// Choose the storage for this platform.
  static Future<Storage> open() async {
    if (Platform.isWindows) {
      final base = Platform.environment['LOCALAPPDATA'];
      final local = base == null || base.isEmpty
          ? null
          : Directory('$base/d8sleep');
      return select(File(Platform.resolvedExecutable).parent, local);
    }
    if (Platform.isAndroid || Platform.isIOS) {
      final path = await sessionChannel.invokeMethod<String>('folder');
      if (path != null) return Storage(folder: Directory(path));
    }
    return none;
  }
}
