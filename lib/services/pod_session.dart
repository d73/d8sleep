import 'history_store.dart';
import '../models/night.dart';
import '../models/pod.dart';
import 'dart:async';
import 'package:flutter/foundation.dart';

import 'eight_api.dart';

/// Owns one signed-in session. A failed read leaves the last snapshot visible
/// but disables writes until the user explicitly refreshes it.
class PodSession extends ChangeNotifier {
  PodSession(
    this._api,
    this.number,
    this._pod, {
    this.archive = HistoryStore.none,
  });
  final HistoryStore archive;
  final EightApi _api;
  final int number;
  Pod _pod;
  Pod get pod => _pod;
  bool busy = false;
  bool _disposed = false;
  String? error;
  bool get canChange => !busy && error == null && pod.online != false;

  Future<({List<Night> nights, String? warning})> history(
    Reading reading,
  ) async {
    if (!pod.sides.contains(reading) || _disposed) {
      throw StateError('No active side');
    }
    final warnings = <String>{};
    var archived = <Night>[];
    var recent = <Night>[];
    try {
      archived = await archive.archive(reading, warn: warnings.add);
    } catch (_) {
      warnings.add('Local history unavailable.');
    }
    if (!_disposed) {
      try {
        recent = await _api.intervals(reading, warn: warnings.add);
      } catch (_) {
        warnings.add('Could not refresh recent sessions.');
      }
    }
    return (
      nights: combineNights(archived, recent),
      warning: warnings.isEmpty ? null : warnings.join(' '),
    );
  }

  Future<void> refresh() => _perform(() => _api.read(number - 1));

  Future<void> change(Reading reading, {int? level, bool? power}) async {
    if (!canChange || !pod.sides.contains(reading)) return;
    await _perform(
      () => _api.change(number - 1, pod, reading, level: level, power: power),
    );
  }

  Future<void> _perform(Future<Pod> Function() action) async {
    if (busy || _disposed) return;
    busy = true;
    notifyListeners();
    try {
      _pod = await action();
      error = null;
    } on PodError catch (e) {
      error = e.message;
    } catch (_) {
      error = 'Unable to verify Pod status. Refresh before continuing.';
    } finally {
      busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _api.close();
    super.dispose();
  }
}
