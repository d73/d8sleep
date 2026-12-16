import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../services/auth_service.dart';
import '../services/diagnostics.dart';
import '../services/eight_api.dart';
import '../services/pod_session.dart';

class AuthController extends ChangeNotifier {
  AuthController(
    this._auth, {
    required this.onStay,
    required this.onConnected,
    required this.onSaveFailure,
  });
  final AuthService _auth;
  final ValueChanged<bool> onStay;
  final ValueChanged<PodSession> onConnected;
  final VoidCallback onSaveFailure;
  bool _disposed = false;
  bool busy = false;
  bool loading = false;
  bool hasSavedLogin = false;
  int devices = 0;
  int index = 0;
  String? error;

  void select(int i) {
    index = i;
    notifyListeners();
  }

  void back() {
    devices = 0;
    error = null;
    select(0);
  }

  Future<void> _forget() async {
    hasSavedLogin = false;
    try {
      await _auth.forget();
    } on FileSystemException {
      error = 'Could not delete the saved login. Check folder permissions.';
    }
  }

  Future<void> changeStay(bool? value) async {
    if (busy || value == null) return;
    onStay(value);
    if (!value) await _run(_forget);
  }

  Future<void> restore(bool stay) async {
    if (loading || busy) return;
    loading = true;
    hasSavedLogin = false;
    devices = index = 0;
    error = null;
    notifyListeners();
    final firstFrame = Future<void>.delayed(const Duration(milliseconds: 350));
    try {
      if (!stay) return await _forget();
      final login = await _auth.savedLogin();
      if (_disposed) return;
      if (login == null) {
        if (_auth.expired) {
          error = 'Saved login expired after 30 days. Sign in again.';
        }
        return;
      }
      hasSavedLogin = true;
      final result = await _auth.resume(login);
      if (_disposed) return;
      if (result.index < 0) {
        devices = result.count;
        error = 'The saved Pod is unavailable. Confirm a Pod to continue.';
        return;
      }
      final pod = await _auth.read(result.index);
      if (_disposed) return;
      await _auth.remember(result.index);
      await firstFrame;
      if (!_disposed) onConnected(_auth.transfer(result.index, pod));
    } on PodError catch (e) {
      error = e.message;
    } catch (e, stack) {
      _storageFailure('Restore saved login', e, stack);
      error = 'Could not restore your session. Sign in to continue.';
    } finally {
      await firstFrame;
      loading = false;
      if (!_disposed) notifyListeners();
    }
  }

  void _storageFailure(String operation, Object e, StackTrace stack) {
    if (e is! FileSystemException &&
        e is! PlatformException &&
        e is! FormatException) {
      reportUnexpected(operation, e, stack);
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (busy || loading) return;
    busy = true;
    error = null;
    notifyListeners();
    try {
      await action();
    } on PodError catch (e) {
      error = e.message;
    } catch (e, stack) {
      reportUnexpected('Connect to Pod', e, stack);
      error = 'Could not connect to your Pod.';
    } finally {
      busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> connect(String email, String password, bool stay) =>
      _run(() async {
        if (devices == 0) {
          if (email.trim().isEmpty || password.isEmpty) {
            error = 'Enter your email and password.';
            return;
          }
          devices = await _auth.signIn(email, password);
          if (_disposed || devices > 1) return;
        }
        final pod = await _auth.read(index);
        if (_disposed) return;
        if (stay) {
          try {
            await _auth.remember(index);
          } catch (e, stack) {
            _storageFailure('Save login', e, stack);
            if (_disposed) return;
            onStay(false);
            onSaveFailure();
          }
        }
        if (!_disposed) onConnected(_auth.transfer(index, pod));
      });

  @override
  void dispose() {
    _disposed = true;
    _auth.dispose();
    super.dispose();
  }
}
