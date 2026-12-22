import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/night.dart';
import '../models/pod.dart';
import 'diagnostics.dart';
import 'eight_api.dart';
import 'history_store.dart';

/// Owns one signed-in session. A failed read leaves the last snapshot visible
/// but disables writes until a successful refresh.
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
  Timer? _refreshTimer;
  bool _confirming = false;
  bool _retryRead = false;
  bool get canChange =>
      !_disposed &&
      !_confirming &&
      !busy &&
      error == null &&
      pod.online != false;

  void startPolling({required bool Function() canPoll}) {
    if (_disposed) return;
    _refreshTimer?.cancel();
    _refreshTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!_confirming && !busy && (error == null || _retryRead) && canPoll()) {
        unawaited(refresh());
      }
    });
  }

  Future<void> togglePower(
    Reading side, {
    Future<bool> Function(bool turnOn)? confirm,
  }) async {
    final power = side.power;
    if (!canChange || power == null || !pod.sides.contains(side)) return;
    if (confirm != null) {
      _confirming = true;
      try {
        if (!await confirm(!power)) return;
      } finally {
        _confirming = false;
      }
    }
    // The session or selected reading may have expired during confirmation.
    await change(side, power: !power);
  }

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
    } on FileSystemException {
      warnings.add('Local history unavailable.');
    } catch (error, stack) {
      reportUnexpected('Read archived history', error, stack);
      warnings.add('Local history unavailable.');
    }
    if (!_disposed) {
      try {
        recent = await _api.intervals(reading, warn: warnings.add);
      } on PodError {
        warnings.add('Could not refresh recent sessions.');
      } catch (error, stack) {
        reportUnexpected('Refresh history', error, stack);
        warnings.add('Could not refresh recent sessions.');
      }
    }
    return (
      nights: combineNights(archived, recent),
      warning: warnings.isEmpty ? null : warnings.join(' '),
    );
  }

  Future<void> refresh() => _perform(() => _api.read(number - 1), isRead: true);

  Future<void> change(Reading reading, {int? level, bool? power}) async {
    if (!canChange || !pod.sides.contains(reading)) return;
    await _perform(
      () => _api.change(number - 1, pod, reading, level: level, power: power),
    );
  }

  Future<void> _perform(
    Future<Pod> Function() action, {
    bool isRead = false,
  }) async {
    if (busy || _disposed) return;
    _retryRead = false;
    busy = true;
    notifyListeners();
    try {
      _pod = await action();
      error = null;
    } on PodError catch (e) {
      _retryRead = isRead && e.transient;
      error = e.message;
    } catch (failure, stack) {
      reportUnexpected('Pod operation', failure, stack);
      error = 'Unable to verify Pod status. Refresh before continuing.';
    } finally {
      busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _refreshTimer?.cancel();
    _api.close();
    super.dispose();
  }
}
