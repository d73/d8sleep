import 'dart:convert';
import 'package:d8sleep/services/eight_api.dart';
import 'package:d8sleep/services/login_store.dart';
import 'package:d8sleep/services/pod_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class MemoryLogin extends LoginStore {
  MemoryLogin() : super(null);
  SavedLogin? saved;
  @override
  Future<SavedLogin?> read() async => saved;
  @override
  Future<void> save(SavedLogin login, {bool rotation = false}) async {
    saved = login;
  }

  @override
  Future<void> clear() async {
    saved = null;
  }
}

class FakePod {
  String? deviceName;
  int renewals = 0;
  String left = 'user-a';
  int target = -35;
  int current = -12;
  int writes = 0;
  Future<void>? writeGate;
  bool off = false;
  bool ignore = false;
  bool expired = false;
  bool redirect = false;
  int rejectReads = 0, readCode = 401, deniedWrites = 0;
  int? authRejection;
  bool invalidHistory = false;
  final clientPairs = <(String, String)>[];
  String? offlinePath;

  late final client = MockClient((request) async {
    http.Response json(Object data) => http.Response(jsonEncode(data), 200);
    final path = request.url.path;
    if (path == offlinePath) throw http.ClientException('offline');
    if (path == '/v1/tokens') {
      expectSync(request.method, 'POST');
      expectSync(request.headers.containsKey('Authorization'), isFalse);
      if (redirect) return http.Response('private response', 307);
      final body = jsonDecode(request.body);
      clientPairs.add((
        body['client_id'] as String,
        body['client_secret'] as String,
      ));
      if (authRejection != null) {
        return http.Response('private response', authRejection!);
      }
      if (body['grant_type'] == 'refresh_token') {
        expectSync(body.containsKey('password'), isFalse);
        expectSync(
          body['refresh_token'],
          renewals == 0 ? 'fixture-refresh' : 'rotated',
        );
        renewals++;
      }
      return json({
        'access_token': 'fixture-token',
        'refresh_token': renewals > 0 ? 'rotated' : 'fixture-refresh',
        'expires_in': 72000,
      });
    }
    expectSync(request.headers['Authorization'], 'Bearer fixture-token');
    if (request.method == 'GET' && rejectReads > 0) {
      rejectReads--;
      return http.Response('denied', readCode);
    }
    if (request.method == 'PUT' && deniedWrites > 0) {
      deniedWrites--;
      writes++;
      return http.Response('denied', 403);
    }
    if (expired) return http.Response('private response', 401);
    if (path == '/v1/users/me') {
      return json({
        'user': {
          'devices': ['pod'],
        },
      });
    }
    if (path == '/v1/devices/pod') {
      return json({
        'result': {
          'leftUserId': left,
          'rightUserId': 'user-b',
          'modelString': 'Pod Test',
          'deviceName': deviceName,
          'firmwareVersion': 'test-1.0',
          'priming': false,
          'bedSize': 'Queen',
          'isTemperatureAvailable': true,
          'needsPriming': false,
          'lastPrime': '2026-12-10T02:12:00Z',
          'lastHeard': '2026-12-12T02:12:00Z',
          'firmwareUpdating': false,
          'timezone': 'America/Los_Angeles',
          'online': true,
          'hasWater': true,
        },
      });
    }
    if (path.endsWith('/intervals')) {
      return json({
        'intervals': [
          if (invalidHistory) {'ts': 'invalid'},
          {'id': 'sleep0', 'ts': '2026-12-11T02:12:00Z', 'score': 73},
          {
            'id': 'sleep1',
            'ts': '2026-12-12T02:12:00Z',
            'score': 89,
            'stageSummary': {'sleepDuration': 25200, 'deepDuration': 1200},
            'stages': [
              for (var i = 0; i < 8; i++) ...[
                {'stage': 'light', 'duration': 1500},
                {'stage': 'deep', 'duration': 900},
                {'stage': 'rem', 'duration': 600},
                {'stage': 'awake', 'duration': 150},
                {'stage': 'out', 'duration': 90},
              ],
            ],
            'timeseries': {
              for (final key in ['tempRoomC', 'hrv', 'respiratoryRate'])
                key: [
                  ['2026-12-12T02:12:00Z', 24],
                ],
              'tempBedC': [
                ['2026-12-12T02:12:00Z', 25],
                ['2026-12-12T02:22:00Z', 27],
              ],
              'heartRate': [
                for (var i = 0; i < 40; i++)
                  [
                    DateTime.utc(
                      2026,
                      12,
                      12,
                      2,
                      12 + i * 10,
                    ).toIso8601String(),
                    58 + (i * 7) % 9 + i % 5,
                  ],
              ],
            },
          },
        ],
      });
    }
    if (request.method == 'PUT') {
      expectSync(path, '/v1/users/user-a/temperature');
      writes++;
      await writeGate;
      final data = jsonDecode(request.body);
      if (!ignore) {
        if (data['currentLevel'] != null) {
          target = data['currentLevel'];
        } else {
          off = data['currentState']['type'] == 'off';
        }
      }
      return http.Response('', 204);
    }
    return json({
      'currentState': {'type': off ? 'off' : 'smart'},
      'currentLevel': path.contains('user-b') ? 10 : target,
      'currentDeviceLevel': current,
    });
  });

  Future<PodSession> start() async {
    final api = EightApi(client);
    await api.signIn('demo@example.com', 'test');
    final session = PodSession(api, 1, await api.read(0));
    addTearDown(session.dispose);
    return session;
  }
}
