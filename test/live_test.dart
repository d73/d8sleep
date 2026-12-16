import 'package:d8sleep/login_store.dart';
import 'dart:convert';

import 'package:d8sleep/eight_api.dart';
import 'package:d8sleep/main.dart';
import 'package:d8sleep/pod_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

class MemoryLogin extends LoginStore {
  MemoryLogin() : super(null);
  SavedLogin? saved;
  @override
  Future<SavedLogin?> read() async => saved;
  @override
  Future<void> save(SavedLogin login) async {
    saved = login;
  }

  @override
  Future<void> clear() async {
    saved = null;
  }
}

class FakePod {
  int renewals = 0;
  String left = 'user-a';
  int target = -35;
  int writes = 0;
  bool off = false;
  bool ignore = false;
  bool expired = false;
  bool redirect = false;

  late final client = MockClient((request) async {
    http.Response json(Object data) => http.Response(jsonEncode(data), 200);
    final path = request.url.path;
    if (path == '/v1/tokens') {
      expect(request.method, 'POST');
      expect(request.headers.containsKey('Authorization'), isFalse);
      if (redirect) return http.Response('private response', 307);
      final body = jsonDecode(request.body);
      if (body['grant_type'] == 'refresh_token') {
        expect(body.containsKey('password'), isFalse);
        expect(body['refresh_token'], 'fixture-refresh');
        renewals++;
      }
      return json({
        'access_token': 'fixture-token',
        'refresh_token': renewals > 0 ? 'rotated' : 'fixture-refresh',
        'expires_in': 72000,
      });
    }
    expect(request.headers['Authorization'], 'Bearer fixture-token');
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
          'online': true,
          'hasWater': true,
        },
      });
    }
    if (path.endsWith('/intervals')) {
      return json({
        'intervals': [
          {
            'id': 'sleep1',
            'ts': '2026-12-12T02:12:00Z',
            'score': 89,
            'stageSummary': {'sleepDuration': 25200, 'deepDuration': 1200},
            'timeseries': {
              'heartRate': [
                ['time', 62],
              ],
            },
          },
        ],
      });
    }
    if (request.method == 'PUT') {
      expect(path, '/v1/users/user-a/temperature');
      writes++;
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
      'currentDeviceLevel': -12,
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

void main() {
  test('JSONC preserves comment markers inside strings', () {
    expect(
      decodeConfig(
        '{"name":"a//b",/*comment*/"stayLoggedIn":false}//tail',
      )['stayLoggedIn'],
      isFalse,
    );
  });
  testWidgets(
    'restores the selected Pod and rotates the token, without sending controls',
    (tester) async {
      final store = MemoryLogin()
        ..saved = (refresh: 'fixture-refresh', device: 'pod');
      final fake = FakePod();
      await tester.pumpWidget(
        SleepApp(clientFactory: () => fake.client, loginStore: store),
      );
      await tester.pumpAndSettle();
      expect(find.text('Live'), findsOneWidget);
      expect(fake.renewals, 1);
      expect(fake.writes, 0);
      expect(store.saved?.refresh, 'rotated');
      await tester.pumpWidget(const SizedBox());
      expect(store.saved?.refresh, 'rotated');
    },
  );
  testWidgets('unchecking stay logged in leaves no login', (tester) async {
    final store = MemoryLogin();
    final fake = FakePod();
    await tester.pumpWidget(
      SleepApp(clientFactory: () => fake.client, loginStore: store),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Stay logged in'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'demo@example.com');
    await tester.enterText(find.byType(TextField).last, 'test');
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    expect(find.text('Live'), findsOneWidget);
    expect(store.saved, isNull);
    await tester.pumpWidget(const SizedBox());
  });
  test(
    'reads tenths, verifies changes, and blocks a reassigned side',
    () async {
      final fake = FakePod();
      final session = await fake.start();
      expect(session.pod.sides.first.target, -3.5);
      expect(session.pod.sides.first.current, -1.2);
      await session.change(session.pod.sides.first, level: 4);
      expect(fake.target, 40);
      expect(session.pod.sides.first.target, 4);
      await session.change(session.pod.sides.first, power: false);
      expect(session.pod.sides.first.power, false);
      fake.left = 'replacement';
      await session.change(session.pod.sides.first, power: true);
      expect(fake.writes, 2);
      expect(session.canChange, false);
    },
  );
  test('unconfirmed changes are never replayed and require refresh', () async {
    final fake = FakePod()..ignore = true;
    final session = await fake.start();
    await session.change(session.pod.sides.first, level: 7);
    expect(session.error, contains('unconfirmed'));
    await session.change(session.pod.sides.first, level: 7);
    expect(fake.writes, 1);
    await session.refresh();
    expect(session.canChange, true);
    fake.expired = true;
    await session.refresh();
    expect(session.error, contains('Sign in again'));
    expect(session.error, isNot(contains('private response')));
    expect(session.canChange, false);
  });
  test('redirects fail without exposing the response', () async {
    final fake = FakePod()..redirect = true;
    final api = EightApi(fake.client);
    addTearDown(api.close);
    await expectLater(
      api.signIn('a', 'b'),
      throwsA(
        isA<PodError>().having(
          (e) => e.message,
          'message',
          equals('Eight Sleep returned HTTP 307.'),
        ),
      ),
    );
  });
  testWidgets(
    'live UI requires explicit apply and sign out clears live controls',
    (tester) async {
      final fake = FakePod();
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 760);
      addTearDown(tester.view.reset);
      final store = MemoryLogin();
      await tester.pumpWidget(
        SleepApp(clientFactory: () => fake.client, loginStore: store),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        true,
      );
      Future<void> tap(String label) async {
        await tester.ensureVisible(find.text(label));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      expect(find.byType(Slider), findsNothing);
      await tester.enterText(find.byType(TextField).first, 'demo@example.com');
      await tester.enterText(find.byType(TextField).last, 'test');
      await tap('Sign in');
      expect(find.text('Live'), findsOneWidget);
      expect(find.text('-3.5'), findsOneWidget);
      await tester.tap(find.byType(Slider));
      await tester.pumpAndSettle();
      expect(fake.writes, 0);
      await tap('Apply to Pod');
      expect(fake.writes, 1);
      expect(fake.target, 0);
      await tap('On');
      await tap('Cancel');
      expect(fake.writes, 1);
      await tap('Status');
      expect(find.text('Water present'), findsOneWidget);
      await tap('Sessions');
      expect(find.text('7h 0m'), findsOneWidget);
      expect(find.text('89'), findsOneWidget);
      await tap('Right');
      expect(find.text('Sessions · Right'), findsOneWidget);
      await tap('Settings');
      expect(find.text('Sign out when idle'), findsOneWidget);
      await tap('°F');
      await tester.tap(find.byTooltip('Teal'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.light_mode_outlined));
      await tester.pumpAndSettle();
      tester.view.physicalSize = const Size(1200, 800);
      await tester.pumpAndSettle();
      await tap('Pod Test Controls');
      expect(find.text('+1'), findsOneWidget);
      expect(find.textContaining('°F'), findsOneWidget);
      expect(
        Theme.of(tester.element(find.byType(Slider))).colorScheme.primary,
        accents['Teal'],
      );
      expect(
        Theme.of(tester.element(find.byType(Slider))).brightness,
        Brightness.light,
      );
      expect(find.byType(Drawer), findsNothing);
      expect(store.saved?.refresh, 'fixture-refresh');
      await tap('Sign out');
      expect(store.saved, isNull);
      expect(find.text('Sign in to Eight Sleep'), findsOneWidget);
      expect(find.text('Pod Test'), findsNothing);
    },
  );
}
