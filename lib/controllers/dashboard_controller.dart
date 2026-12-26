import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/pod.dart';
import '../services/app_settings.dart';
import '../services/diagnostics.dart';
import '../services/login_store.dart';
import '../services/pod_session.dart';

class DashboardController extends ChangeNotifier {
  DashboardController(
    this.settings,
    this.store, {
    required this.pollingAllowed,
    required this.dismissDialogs,
    required this.onClearFailure,
  });
  final AppSettings settings;
  final LoginStore store;
  final bool Function() pollingAllowed;
  final VoidCallback dismissDialogs, onClearFailure;
  Timer? _idle;
  bool _disposed = false;
  PodSession? _session;
  PodSession? get session => _session;
  bool restore = true;
  bool idleSignedOut = false;
  bool signingOut = false;
  String? _selectedName;
  int? _pending;
  int? _sending;
  num? get displayedLevel => _pending ?? _sending ?? reading.target;
  int? get pending => _pending;

  List<String> get names => session!.pod.sides.map((s) => s.name).toList();
  int get selected {
    final index = names.indexOf(_selectedName ?? '');
    return index < 0 ? 0 : index;
  }

  Reading get reading => session!.pod.sides[selected];
  bool get writable => session?.canChange == true && reading.power != null;

  void selectSide(int index) {
    if (index != selected) _pending = null;
    _selectedName = names[index];
    notifyListeners();
  }

  void preview(int? level) {
    if (_session == null) return;
    _pending = level == reading.target ? null : level;
    notifyListeners();
  }

  void apply(int level) {
    if (!writable || pending != level) return;
    _pending = null;
    if (level == reading.target) return notifyListeners();
    _sending = level;
    session!.change(reading, level: level);
  }

  void activity() {
    _idle?.cancel();
    if (settings.idleMinutes == 0 || session == null) return;
    _idle = Timer(Duration(minutes: settings.idleMinutes), () {
      dismissDialogs();
      idleSignedOut = true;
      signOut();
    });
  }

  void changeIdle(int value) {
    settings.setIdleMinutes(value);
    activity();
  }

  void connected(PodSession result) {
    idleSignedOut = false;
    _session = result..addListener(_sync);
    _selectedName = names.first;
    activity();
    result.startPolling(canPoll: () => pending == null && pollingAllowed());
    notifyListeners();
  }

  void _sync() {
    if (!session!.busy || reading.name != _selectedName) _sending = null;
    if (reading.name != _selectedName) _pending = null;
    _selectedName = reading.name;
    notifyListeners();
  }

  Future<void> signOut() async {
    if (signingOut || session == null) return;
    signingOut = true;
    restore = false;
    _disconnect();
    notifyListeners();
    try {
      await store.clear();
    } catch (error, stack) {
      if (error is! FileSystemException) {
        reportUnexpected('Clear login', error, stack);
      }
      if (!_disposed) {
        settings.setStayLoggedIn(false);
        onClearFailure();
      }
    } finally {
      signingOut = false;
      if (!_disposed) notifyListeners();
    }
  }

  void _disconnect() {
    _idle?.cancel();
    _session?.dispose();
    _session = null;
    _sending = null;
    _pending = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _disconnect();
    super.dispose();
  }
}
