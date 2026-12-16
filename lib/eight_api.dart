import 'history.dart';
import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;

// Public community client identifiers from the original pyEight integration.
// Personally assigned credentials never belong here.
const _publicId = '0894c7f33bb94800a03f1f4df13a4f38';
const _publicSecret =
    'f0954a3ed5763ba3d06834c73731a32f15f168f47d4f164751275def86db0c76';

class PodError implements Exception {
  const PodError(this.message);
  final String message;
  @override
  String toString() => message;
}

typedef Json = Map<String, dynamic>;
const _invalid = PodError('Unexpected Eight Sleep response.');
String _id(dynamic id) {
  if (id is! String && id is! int) throw _invalid;
  final text = id.toString();
  if (text.trim().isEmpty || text == '.' || text == '..') throw _invalid;
  return Uri.encodeComponent(text);
}

class Reading {
  const Reading(this.name, this._user, this.mode, this.target, this.current);
  final String name, _user;
  final String? mode;
  final num? target, current;
  String get historyKey => archiveKey(_user, name);
  Future<List<Night>> archive() async {
    final legacy = localFolder;
    final current = appFolder;
    final user = Uri.decodeComponent(_user);
    final side = name.toLowerCase();
    final old = await archivedNights(
      legacy == null ? null : Directory('${legacy.path}/sessions'),
      side,
      user,
    );
    final local = await archivedNights(
      current == null ? null : Directory('${current.path}/data'),
      side,
      user,
    );
    return combineNights(old, local);
  }

  bool? get power => mode == null ? null : mode != 'off';

  factory Reading.parse(String side, String user, Json data) {
    num? level(dynamic value) =>
        value is num && value >= -100 && value <= 100 ? value / 10 : null;
    final state = data['currentState'];
    final mode = state is Json ? state['type'] : null;
    return Reading(
      side,
      user,
      mode is String && mode.isNotEmpty ? mode : null,
      level(data['currentLevel']),
      level(data['currentDeviceLevel']),
    );
  }
}

class Pod {
  const Pod(
    this._id,
    this.model,
    this.sides,
    this.online,
    this.water, {
    this.label,
    this.details = const {},
  });
  final String? label;
  String get name => label ?? model;
  final Json details;
  final String _id, model;
  final List<Reading> sides;
  final bool? online, water;
}

class EightApi {
  EightApi(this._http);
  final http.Client _http;
  String? _token;
  String? _refresh;
  String? get refreshToken => _refresh;
  DateTime? _expires;
  Future<void>? _renewing;
  Future<void> Function(String)? onRotation;
  bool _closed = false;

  void _accept(Json auth, {bool renewing = false}) {
    final token = auth['access_token'];
    if (token is! String || token.trim().isEmpty || _closed) throw _invalid;
    _token = token;
    final refresh = auth['refresh_token'];
    if (refresh is String && refresh.isNotEmpty) {
      _refresh = refresh;
    } else if (!renewing) {
      _refresh = null;
    }
    final seconds = int.tryParse(auth['expires_in'].toString());
    _expires = seconds == null
        ? null
        : DateTime.now().add(Duration(seconds: seconds - 60));
  }

  Future<void> _renew() async {
    final auth = await _request('POST', 'https://auth-api.8slp.net/v1/tokens', {
      'client_id': _publicId,
      'client_secret': _publicSecret,
      'grant_type': 'refresh_token',
      'refresh_token': _refresh,
    });
    _accept(auth, renewing: true);
    await onRotation?.call(_refresh!);
  }

  Future<int> resume(String refresh) async {
    _refresh = refresh;
    await _renew();
    return _discover();
  }

  int deviceIndex(String device) => _devices.indexOf(device);
  String deviceAt(int index) => _devices[index];
  static const _client = 'https://client-api.8slp.net/v1';
  static const _app = 'https://app-api.8slp.net/v1';

  Future<Json> _request(String method, String url, [Json? body]) async {
    final request = http.Request(method, Uri.parse(url))
      ..followRedirects = false;
    request.headers['Accept'] = 'application/json';
    if (method != 'POST') {
      if (_refresh != null && _expires?.isBefore(DateTime.now()) == true) {
        await (_renewing ??= _renew().whenComplete(() => _renewing = null));
      }
      if (_token == null) throw const PodError('Sign in again.');
      request.headers['Authorization'] = 'Bearer $_token';
    }
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.bodyBytes = utf8.encode(jsonEncode(body));
    }
    try {
      final response = await _http
          .send(request)
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 20));
      if ([401, 403].contains(response.statusCode)) {
        _token = null;
        throw const PodError('Access denied or expired. Sign in again.');
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw PodError('Eight Sleep returned HTTP ${response.statusCode}.');
      }
      if (method == 'PUT') return {};
      final result = jsonDecode(utf8.decode(response.bodyBytes));
      if (result is! Json) throw _invalid;
      return result;
    } on PodError {
      rethrow;
    } on FormatException {
      throw _invalid;
    } catch (_) {
      throw const PodError(
        'Could not reach Eight Sleep. Check your connection.',
      );
    }
  }

  Future<int> signIn(
    String email,
    String password, {
    String? clientId,
    String? clientSecret,
  }) async {
    _token = null;
    final auth = await _request('POST', 'https://auth-api.8slp.net/v1/tokens', {
      'client_id': clientId ?? _publicId,
      'client_secret': clientSecret ?? _publicSecret,
      'grant_type': 'password',
      'username': email.trim(),
      'password': password,
    });
    _accept(auth);
    return _discover();
  }

  Future<int> _discover() async {
    final user = (await _request('GET', '$_client/users/me'))['user'];
    final devices = user is Json ? user['devices'] : null;
    if (devices is! List) throw _invalid;
    _devices = devices.map(_id).toSet().toList();
    if (_devices.isEmpty) {
      throw const PodError('No Pod found for this account.');
    }
    return _devices.length;
  }

  List<String> _devices = [];
  Future<Pod> read(int index) async {
    final device = _devices[index];
    final data = (await _request(
      'GET',
      '$_client/devices/$device?filter=leftUserId,rightUserId,awaySides,modelString,online,hasWater,needsPriming,priming,lastPrime,lastHeard,firmwareVersion,firmwareUpdating,isTemperatureAvailable,bedSize,timezone,name,deviceName,podName',
    ))['result'];
    if (data is! Json) throw _invalid;
    final owners = <String, String>{};
    void assign(String side, dynamic value) {
      if (value != null && value != '') owners[_id(value)] = side;
    }

    assign('Left', data['leftUserId']);
    assign('Right', data['rightUserId']);
    final away = data['awaySides'];
    if (away is Json) {
      for (final entry in away.entries) {
        final name = const {
          'left': 'Left',
          'leftuserid': 'Left',
          'right': 'Right',
          'rightuserid': 'Right',
          'solo': 'Solo',
        }[entry.key.toLowerCase()];
        if (name != null) assign(name, entry.value);
      }
    }
    if (owners.isEmpty) {
      throw const PodError('No sides are assigned to this Pod.');
    }
    final users = {for (final e in owners.entries) e.value: e.key};
    final sides = <Reading>[];
    for (final name in ['Left', 'Right', 'Solo']) {
      final uid = users[name];
      if (uid != null) {
        sides.add(
          Reading.parse(
            name,
            uid,
            await _request('GET', '$_app/users/$uid/temperature'),
          ),
        );
      }
    }
    final model = data['modelString'];
    return Pod(
      device,
      model is String && model.isNotEmpty ? model : 'Pod',
      List.unmodifiable(sides),
      data['online'] is bool ? data['online'] : null,
      data['hasWater'] is bool ? data['hasWater'] : null,
      label: [data['podName'], data['deviceName'], data['name']]
          .whereType<String>()
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .firstOrNull,
      details: Map.unmodifiable({
        for (final key in const [
          'needsPriming',
          'priming',
          'lastPrime',
          'lastHeard',
          'firmwareVersion',
          'firmwareUpdating',
          'isTemperatureAvailable',
          'bedSize',
          'timezone',
        ])
          if (data[key] is String || data[key] is bool) key: data[key],
      }),
    );
  }

  Future<List<Night>> intervals(Reading reading) async {
    final data = await _request(
      'GET',
      '$_client/users/${reading._user}/intervals',
    );
    final items = data['intervals'];
    if (items is! List) throw _invalid;
    final nights = items.map((v) => Night.parse(v)).whereType<Night>().toList()
      ..sort((a, b) => b.start.compareTo(a.start));
    if (nights.isEmpty || nights.every((n) => n.score != null)) return nights;
    // The intervals endpoint often reports 0. Trends supply a daily score
    // for the matching main session only, never for every nap that day.
    final selected = nights.take(14);
    final zone = selected.first.interval['timezone'];
    String day(DateTime d) => d.toIso8601String().substring(0, 10);
    final uri = Uri.parse('$_client/users/${reading._user}/trends').replace(
      queryParameters: {
        'tz': zone is String && zone.isNotEmpty ? zone : 'UTC',
        'from': day(selected.last.start.subtract(const Duration(days: 1))),
        'to': day(selected.first.start.add(const Duration(days: 1))),
        'include-main': 'false',
        'include-all-sessions': 'true',
        'model-version': 'v2',
      },
    );
    try {
      final days = (await _request('GET', uri.toString()))['days'];
      if (days is! List) return nights;
      final scores = <String, num>{};
      for (final item in days) {
        if (item is! Json) continue;
        final score = item['score'];
        final id = item['mainSessionId'];
        if (score is num && score > 0 && id != null) {
          scores[id.toString()] = score;
        }
      }
      return [
        for (final n in nights)
          Night(n.interval, n.start, n.score ?? scores[n.identity]),
      ];
    } on PodError {
      return nights;
    }
  }

  // Recheck assignment before a command. Never replay a PUT on failure.
  Future<Pod> change(
    int index,
    Pod previous,
    Reading side, {
    bool? power,
    int? level,
  }) async {
    if ((power == null) == (level == null) ||
        (level != null && level.abs() > 10)) {
      throw ArgumentError('Invalid Pod command');
    }
    final fresh = await read(index);
    final match = fresh.sides
        .where((s) => s.name == side.name && s._user == side._user)
        .firstOrNull;
    if (fresh._id != previous._id ||
        fresh.online == false ||
        match == null ||
        match.power == null ||
        match.power != side.power ||
        (level != null &&
            (match.power != true || match.target != side.target))) {
      throw const PodError(
        'Pod state changed or unavailable. Refresh before trying again.',
      );
    }
    try {
      await _request(
        'PUT',
        '$_app/users/${match._user}/temperature',
        power != null
            ? {
                'currentState': {'type': power ? 'smart' : 'off'},
              }
            : {'currentLevel': level! * 10},
      );
      final updated = await read(index);
      final actual = updated.sides
          .where((s) => s.name == side.name && s._user == side._user)
          .firstOrNull;
      if (actual != null &&
          (power != null ? actual.power == power : actual.target == level)) {
        return updated;
      }
    } on PodError {
      /* A write may have reached the Pod even if the response failed. */
    }
    throw const PodError(
      'Change unconfirmed. Refresh and check the Pod before retrying.',
    );
  }

  void close() {
    _closed = true;
    _refresh = null;
    onRotation = null;
    _token = null;
    _devices = [];
    _http.close();
  }
}
