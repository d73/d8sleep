import '../models/pod.dart';
import 'eight_api.dart';
import 'history_store.dart';
import 'login_store.dart';
import 'pod_session.dart';

/// Owns the API client until a verified Pod takes over the connection.
class AuthService {
  AuthService(this._api, this._store, this._history);
  final EightApi _api;
  final LoginStore _store;
  final HistoryStore _history;
  bool _transferred = false;

  Future<int> signIn(String email, String password) {
    _api.onRotation = null;
    return _api.signIn(email, password);
  }

  Future<SavedLogin?> savedLogin() => _store.read();
  bool get expired => _store.expired;

  Future<void> forget() {
    _api.onRotation = null;
    return _store.clear();
  }

  void _watchRotation(String device) {
    final store = _store;
    _api.onRotation = (token) =>
        store.save((refresh: token, device: device), rotation: true);
  }

  Future<({int count, int index})> resume(SavedLogin login) async {
    _watchRotation(login.device);
    final count = await _api.resume(login.refresh);
    return (count: count, index: _api.deviceIndex(login.device));
  }

  Future<Pod> read(int index) => _api.read(index);

  // Only successful Pod access restarts the saved login lifetime.
  Future<void> remember(int index) async {
    final device = _api.deviceAt(index);
    final token = _api.refreshToken;
    if (token == null) throw const FormatException();
    await _store.save((refresh: token, device: device));
    _watchRotation(device);
  }

  PodSession transfer(int index, Pod pod) {
    _transferred = true;
    return PodSession(_api, index + 1, pod, archive: _history);
  }

  void dispose() {
    if (!_transferred) _api.close();
  }
}
