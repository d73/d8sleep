import 'package:d8sleep/services/app_settings.dart';
import 'package:d8sleep/services/login_store.dart';
import 'package:d8sleep/widgets/session_charts.dart';
import 'package:d8sleep/models/night.dart';
import 'dart:convert';

import 'package:d8sleep/services/eight_api.dart';
import 'package:d8sleep/app.dart';
import 'package:d8sleep/services/pod_session.dart';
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
  int writes = 0;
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
      expect(request.method, 'POST');
      expect(request.headers.containsKey('Authorization'), isFalse);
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
        expect(body.containsKey('password'), isFalse);
        expect(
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
    expect(request.headers['Authorization'], 'Bearer fixture-token');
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
  test(
    'series preserve gaps, convert units and round-trip chart preferences',
    () {
      final night = Night.parse({
        'ts': '2026-12-12T02:00:00Z',
        'timeseries': {
          'tempBedC': [
            for (final hour in ['05:00', '02:10', '02:00', '02:20'])
              ['2026-12-12T$hour:00Z', 25],
            ['bad', 8],
          ],
        },
      })!;
      final line = Series.read(night, 'tempBedC', true);
      expect(line.low, 77);
      expect(line.points.length, 4);
      expect(line.hasGap, isTrue);
      expect(
        line.nearest(DateTime.utc(2026, 12, 12, 3).millisecondsSinceEpoch),
        isNull,
      );
      final prefs = ChartPrefs()
        ..load({
          'order': ['tempBedC', 'tempBedC', 'bad'],
          'active': ['hrv'],
          'colors': {'hrv': '#114455'},
        });
      final saved = ChartPrefs()..load(prefs.toJson());
      expect(saved.order.first, 'tempBedC');
      expect(saved.order.length, 5);
      expect(saved.active, {'hrv'});
      expect(saved.colors['hrv'], 0xff114455);
    },
  );
  testWidgets(
    'named Pod, chart visibility and independent confirmation settings',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(900, 1300);
      addTearDown(tester.view.reset);
      final fake = FakePod()..deviceName = 'Bedroom';
      final store = MemoryLogin()
        ..saved = (refresh: 'fixture-refresh', device: 'pod');
      await tester.pumpWidget(
        SleepApp(clientFactory: () => fake.client, loginStore: store),
      );
      expect(find.text('Version 0.14'), findsOneWidget);
      await tester.pumpAndSettle();
      Future<void> tap(String text) async {
        await tester.tap(find.text(text));
        await tester.pumpAndSettle();
      }

      final panelSize = tester.getSize(
        find.byType(SingleChildScrollView).first,
      );
      for (final title in [
        'Bedroom Controls',
        'Status',
        'Settings',
        'Charts',
        'Summary',
      ]) {
        await tap(title);
        final button = tester.widget<TextButton>(
          find.widgetWithText(TextButton, title),
        );
        expect(button.style!.side!.resolve({})!.width, greaterThanOrEqualTo(1));
        expect(
          tester.getSize(find.byType(SingleChildScrollView).first),
          panelSize,
        );
        expect(
          find.text('Sign out'),
          title == 'Settings' ? findsOneWidget : findsNothing,
        );
        expect(
          tester.getSize(find.widgetWithText(TextButton, title)).width,
          closeTo(124.8, 0.01),
        );
      }
      await tap('Charts');
      expect(find.textContaining('own scale'), findsOneWidget);
      expect(find.byType(FilterChip), findsNWidgets(5));
      final bed = find.widgetWithText(FilterChip, 'Bed Temp');
      await tester.tap(bed);
      await tester.pumpAndSettle();
      expect(tester.widget<FilterChip>(bed).selected, isFalse);
      await tester.tap(bed);
      await tester.pumpAndSettle();
      expect(find.textContaining('own scale'), findsOneWidget);
      await tester.tap(find.byType(Timeline));
      await tester.pumpAndSettle();
      expect(find.textContaining('HR '), findsOneWidget);
      await tap('Settings');
      expect(find.text('Session charts'), findsNothing);
      await tap('Confirm temperature changes');
      await tap('Summary');
      expect(find.byType(Timeline), findsNothing);
      expect(find.text('Session over time'), findsNothing);
      expect(find.byType(FilterChip), findsNothing);
      expect(find.text('89'), findsOneWidget);
      expect(find.text('7h 0m'), findsOneWidget);
      expect(find.byKey(const ValueKey('sleep-stages')), findsOneWidget);
      expect(find.textContaining('Nightly average'), findsOneWidget);
      await tap('Bedroom Controls');
      final drag = await tester.startGesture(
        tester.getCenter(find.byType(Slider)),
      );
      await drag.moveBy(const Offset(100, 0));
      await tester.pump();
      expect(fake.writes, 0);
      await drag.up();
      await tester.pumpAndSettle();
      expect(fake.writes, 1);
      await tap('On');
      await tap('Cancel');
      expect(fake.writes, 1);
      await tap('Settings');
      await tap('Confirm before turning Pod on or off');
      await tap('Bedroom Controls');
      await tap('On');
      expect(fake.off, isTrue);
      expect(fake.writes, 2);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('chart editor keeps the timeline and tabs stationary', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(966, 645);
    addTearDown(tester.view.reset);
    final fake = FakePod();
    final store = MemoryLogin()
      ..saved = (refresh: 'fixture-refresh', device: 'pod');
    await tester.pumpWidget(
      SleepApp(clientFactory: () => fake.client, loginStore: store),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Charts'));
    await tester.pumpAndSettle();
    final panel = find.byKey(const ValueKey('panel-2'));
    final scroll = find
        .descendant(of: panel, matching: find.byType(Scrollable))
        .first;
    final timeline = find.byType(Timeline);
    final original = tester.getRect(timeline);
    tester.view.physicalSize = const Size(966, 845);
    await tester.pumpAndSettle();
    expect(tester.getRect(timeline).height, closeTo(original.height + 200, 1));
    tester.view.physicalSize = const Size(966, 645);
    await tester.pumpAndSettle();
    final tabs = tester.getRect(find.text('Charts'));
    expect(tester.state<ScrollableState>(scroll).position.maxScrollExtent, 0);
    await tester.tap(find.byTooltip('Chart colors and order'));
    await tester.pumpAndSettle();
    expect(find.text('Deep'), findsNothing);
    expect(find.byTooltip('Choose color'), findsNWidgets(5));
    expect(tester.getRect(timeline), original);
    expect(tester.getRect(find.text('Charts')), tabs);
    expect(
      tester.getBottomLeft(find.byTooltip('Move down').last).dy,
      lessThan(original.top),
    );
    await tester.tap(find.byTooltip('Move down').first);
    await tester.pumpAndSettle();
    expect(tester.getRect(timeline), original);
    await tester.tap(find.byTooltip('Close chart editor'));
    await tester.pumpAndSettle();
    expect(tester.getRect(timeline), original);
    await tester.tap(find.byTooltip('Older session'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Summary'));
    await tester.pumpAndSettle();
    expect(find.text('73'), findsOneWidget);
    await tester.tap(find.byTooltip('Sleep stage colors'));
    await tester.pumpAndSettle();
    for (final label in stages.values) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.byTooltip('Choose color'), findsNWidgets(4));
    expect(find.byTooltip('Move down'), findsNothing);
    await tester.tap(find.byTooltip('Reset sleep stage colors'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Close sleep stage editor'));
    await tester.pumpAndSettle();
    expect(find.byType(Timeline), findsNothing);
    await tester.tap(find.text('Charts'));
    await tester.pumpAndSettle();
    expect(find.text('2 of 2'), findsOneWidget);
    tester.view.physicalSize = const Size(320, 490);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Chart colors and order'));
    await tester.pumpAndSettle();
    expect(find.text('Awake'), findsNothing);
    await tester.ensureVisible(find.byTooltip('Move down').last);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  test('chart and sleep stage resets are independent', () {
    final prefs = ChartPrefs();
    prefs.colors['deep'] = 0xff123456;
    prefs.resetCharts();
    expect(prefs.colors['deep'], 0xff123456);
    prefs.colors['hrv'] = 0xff234567;
    prefs.active.remove('hrv');
    prefs.order.insert(0, prefs.order.removeLast());
    prefs.resetStages();
    expect(prefs.colors['deep'], defaults['deep']);
    expect(prefs.colors['hrv'], 0xff234567);
    expect(prefs.active.contains('hrv'), isFalse);
    expect(prefs.order.first, 'tempRoomC');
  });
  test('display preferences migrate from day flags and default to System', () {
    expect(savedDisplayMode({}), 'System');
    expect(savedDisplayMode({'day': true}), 'Day');
    expect(savedDisplayMode({'day': false}), 'Night');
    expect(savedDisplayMode({'day': false, 'displayMode': 'System'}), 'System');
  });
  testWidgets('System follows OS changes and explicit themes stay fixed', (
    tester,
  ) async {
    final platform = tester.binding.platformDispatcher;
    addTearDown(platform.clearPlatformBrightnessTestValue);
    platform.platformBrightnessTestValue = Brightness.dark;
    final fake = FakePod();
    final store = MemoryLogin()
      ..saved = (refresh: 'fixture-refresh', device: 'pod');
    await tester.pumpWidget(
      SleepApp(clientFactory: () => fake.client, loginStore: store),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Version 0.14'), findsOneWidget);
    expect(
      tester.getCenter(find.text('Account')).dy,
      greaterThan(tester.getCenter(find.text('Sign out when idle')).dy),
    );
    expect(find.byTooltip('https://github.com/d73/d8sleep'), findsOneWidget);
    expect(
      tester.getCenter(find.text('GitHub')).dx,
      greaterThan(tester.getCenter(find.text('Version 0.14')).dx),
    );
    Brightness current() =>
        Theme.of(tester.element(find.text('Display mode'))).brightness;
    expect(current(), Brightness.dark);
    platform.platformBrightnessTestValue = Brightness.light;
    await tester.pumpAndSettle();
    expect(current(), Brightness.light);
    for (final mode in ['Night', 'Day', 'System']) {
      await tester.tap(find.text(mode));
      await tester.pumpAndSettle();
      expect(current(), mode == 'Night' ? Brightness.dark : Brightness.light);
    }
    platform.platformBrightnessTestValue = Brightness.dark;
    await tester.pumpAndSettle();
    expect(current(), Brightness.dark);
    await tester.pumpWidget(const SizedBox());
  });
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
      expect(find.text('Loading…'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      await tester.pumpAndSettle();
      expect(find.text('Live'), findsOneWidget);
      expect(fake.renewals, 1);
      expect(fake.writes, 0);
      expect(store.saved?.refresh, 'rotated');
      await tester.pumpWidget(const SizedBox());
      expect(store.saved?.refresh, 'rotated');
    },
  );
  testWidgets(
    'offline restore and failed password attempts keep the saved login',
    (tester) async {
      const original = (refresh: 'fixture-refresh', device: 'pod');
      final store = MemoryLogin()..saved = original;
      final fake = FakePod()..offlinePath = '/v1/tokens';
      await tester.pumpWidget(
        SleepApp(clientFactory: () => fake.client, loginStore: store),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Could not reach Eight Sleep'),
        findsOneWidget,
      );
      expect(store.saved, original);
      for (final path in ['/v1/tokens', '/v1/users/me', '/v1/devices/pod']) {
        fake.offlinePath = path;
        await tester.enterText(
          find.byType(TextField).first,
          'other@example.com',
        );
        await tester.enterText(find.byType(TextField).last, 'test');
        await tester.tap(find.text('Sign in'));
        await tester.pumpAndSettle();
        expect(store.saved, original);
        expect(find.text('Retry saved login'), findsOneWidget);
      }
      fake.offlinePath = null;
      await tester.tap(find.text('Retry saved login'));
      await tester.pumpAndSettle();
      expect(find.text('Live'), findsOneWidget);
      expect(store.saved?.refresh, 'rotated');
      expect(fake.writes, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('discovery and refresh outages retain the latest rotated login', (
    tester,
  ) async {
    final store = MemoryLogin()
      ..saved = (refresh: 'fixture-refresh', device: 'pod');
    final fake = FakePod()..offlinePath = '/v1/users/me';
    await tester.pumpWidget(
      SleepApp(clientFactory: () => fake.client, loginStore: store),
    );
    await tester.pumpAndSettle();
    expect(store.saved?.refresh, 'rotated');
    fake.offlinePath = null;
    await tester.tap(find.text('Retry saved login'));
    await tester.pumpAndSettle();
    expect(find.text('Live'), findsOneWidget);
    fake.offlinePath = '/v1/devices/pod';
    await tester.tap(find.text('Status'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byTooltip('Refresh Pod'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Refresh Pod'));
    await tester.pumpAndSettle();
    expect(find.text('Stale'), findsOneWidget);
    expect(store.saved?.refresh, 'rotated');
    expect(fake.writes, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('unchecking stay logged in leaves no login', (tester) async {
    final store = MemoryLogin();
    final fake = FakePod();
    await tester.pumpWidget(
      SleepApp(clientFactory: () => fake.client, loginStore: store),
    );
    expect(find.text('Loading…'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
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
  for (final code in [401, 403]) {
    test(
      'GET $code refreshes once and retries, PUT is never replayed',
      () async {
        final fake = FakePod()..readCode = code;
        final session = await fake.start();
        fake.rejectReads = 1;
        await session.refresh();
        expect(session.error, isNull);
        expect(fake.renewals, 1);
        fake.deniedWrites = 1;
        await session.change(session.pod.sides.first, level: 4);
        expect(session.error, contains('unconfirmed'));
        expect(fake.writes, 1);
        expect(fake.renewals, 1);
        fake.rejectReads = 2;
        await session.refresh();
        expect(session.error, contains('Sign in again'));
        expect(fake.renewals, 2);
      },
    );
    testWidgets(
      'rejected login $code preserves the token until explicit opt-out',
      (tester) async {
        final fake = FakePod()..authRejection = code;
        const saved = (refresh: 'fixture-refresh', device: 'pod');
        final store = MemoryLogin()..saved = saved;
        await tester.pumpWidget(
          SleepApp(clientFactory: () => fake.client, loginStore: store),
        );
        await tester.pumpAndSettle();
        expect(store.saved, saved);
        expect(fake.clientPairs.length, 1);

        await tester.enterText(
          find.byType(TextField).first,
          'test@example.com',
        );
        await tester.enterText(find.byType(TextField).last, 'test');
        await tester.tap(find.text('Sign in'));
        await tester.pumpAndSettle();
        expect(store.saved, saved);
        expect(fake.clientPairs.length, 2);
        await tester.tap(find.text('Stay logged in'));
        await tester.pumpAndSettle();
        expect(store.saved, isNull);
        fake.authRejection = null;
        await tester.enterText(
          find.byType(TextField).first,
          'other@example.com',
        );
        await tester.enterText(find.byType(TextField).last, 'test');
        await tester.tap(find.text('Sign in'));
        await tester.pumpAndSettle();
        expect(find.text('Settings'), findsOneWidget);
        expect(store.saved, isNull);
        expect(fake.writes, 0);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  test('concurrent reads share renewal and client overrides', () async {
    final fake = FakePod();
    final api = EightApi(
      fake.client,
      environment: {'EIGHT_CLIENT_ID': 'custom', 'EIGHT_CLIENT_SECRET': 'pair'},
    );
    addTearDown(api.close);
    await api.signIn('test@example.com', 'test');
    fake.rejectReads = 2;
    await Future.wait([api.read(0), api.read(0)]);
    expect(fake.renewals, 1);
    expect(fake.clientPairs, [('custom', 'pair'), ('custom', 'pair')]);
  });
  test('programming errors are not reported as offline', () async {
    final api = EightApi(
      MockClient((_) async => throw StateError('unexpected')),
    );
    addTearDown(api.close);
    await expectLater(api.signIn('test@example.com', 'test'), throwsStateError);
  });
  test(
    'malformed history reports a warning and retains other nights',
    () async {
      final fake = FakePod()..invalidHistory = true;
      final session = await fake.start();
      final history = await session.history(session.pod.sides.first);
      expect(history.nights.length, 2);
      expect(history.warning, contains('invalid timestamps'));
    },
  );
  testWidgets('idle timeout signs out and deletes the saved login', (
    tester,
  ) async {
    final fake = FakePod();
    final store = MemoryLogin()
      ..saved = (refresh: 'fixture-refresh', device: 'pod');
    await tester.pumpWidget(
      SleepApp(clientFactory: () => fake.client, loginStore: store),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Never'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('5 minutes').last);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(minutes: 5));
    await tester.pumpAndSettle();
    expect(find.textContaining('Signed out after inactivity'), findsOneWidget);
    expect(find.text('Retry saved login'), findsNothing);
    expect(store.saved, isNull);
    await tester.pumpWidget(const SizedBox());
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
      expect(find.text('Left'), findsNothing);
      expect(find.text('Right'), findsNothing);
      expect(find.text('test-1.0'), findsOneWidget);
      expect(find.textContaining('Last updated at'), findsNothing);
      expect(find.text('Pod 1'), findsNothing);
      await tap('Charts');
      expect(find.text('7h 0m'), findsNothing);
      expect(find.text('89'), findsNothing);
      expect(find.byType(Timeline), findsOneWidget);
      expect(find.byKey(const ValueKey('sleep-stages')), findsNothing);
      expect(find.textContaining('Nightly average'), findsNothing);
      await tap('Right');
      expect(find.text('Sessions · Right'), findsOneWidget);
      await tap('Settings');
      expect(find.text('Sign out when idle'), findsOneWidget);
      await tap('°F');
      await tester.ensureVisible(find.byTooltip('Teal'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Teal'));
      await tester.pumpAndSettle();
      await tap('Day');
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
      await tap('Settings');
      await tap('Sign out');
      expect(store.saved, isNull);
      expect(find.text('Sign in to Eight Sleep'), findsOneWidget);
      expect(find.text('Pod Test'), findsNothing);
    },
  );
}
