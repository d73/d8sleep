import 'package:d8sleep/app.dart';
import 'package:d8sleep/services/eight_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'support/fake_pod.dart';

void main() {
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
        expect(find.byTooltip('Settings'), findsOneWidget);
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
}
