import 'dart:async';

import 'package:d8sleep/controllers/auth_controller.dart';
import 'package:d8sleep/controllers/dashboard_controller.dart';
import 'package:d8sleep/services/app_settings.dart';
import 'package:d8sleep/services/auth_service.dart';
import 'package:d8sleep/services/eight_api.dart';
import 'package:d8sleep/services/history_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_pod.dart';

void main() {
  testWidgets(
    'polling respects preview, background, confirmation and sign-out',
    (tester) async {
      final fake = FakePod();
      final store = MemoryLogin();
      final settings = AppSettings(null);
      var foreground = false;
      final dashboard = DashboardController(
        settings,
        store,
        pollingAllowed: () => foreground,
        dismissDialogs: () => fail('Unexpected idle timeout'),
        onClearFailure: () => fail('Unexpected storage failure'),
      );
      final auth = AuthController(
        AuthService(EightApi(fake.client), store, HistoryStore.none),
        onConnected: dashboard.connected,
        onStay: settings.setStayLoggedIn,
        onSaveFailure: () => fail('Unexpected save failure'),
      );
      await auth.connect('test@example.com', 'test', true);
      auth.dispose();
      expect(store.saved, isNotNull);
      const tick = Duration(minutes: 1);
      fake.target = 20;
      await tester.pump(tick);
      expect(dashboard.reading.target, -3.5);
      foreground = true;
      fake.offlinePath = '/v1/devices/pod';
      await tester.pump(tick);
      expect(dashboard.session!.error, isNotNull);
      expect(dashboard.writable, isFalse);
      fake.offlinePath = null;
      dashboard.preview(3);
      dashboard.apply(1); // A late callback for a superseded preview.
      expect(dashboard.pending, 3);
      expect(fake.writes, 0);
      dashboard.selectSide(1);
      dashboard.apply(3);
      expect(dashboard.pending, isNull);
      expect(fake.writes, 0);
      dashboard.selectSide(0);
      dashboard.preview(3);
      await tester.pump(tick);
      expect(dashboard.reading.target, -3.5);
      dashboard.preview(null);
      await tester.pump(tick);
      await tester.pumpAndSettle();
      expect(dashboard.session!.error, isNull);
      expect(dashboard.session!.busy, isFalse);
      expect(dashboard.reading.target, 2);
      final confirm = Completer<bool>();
      final session = dashboard.session!;
      final change = session.togglePower(
        dashboard.reading,
        confirm: (_) => confirm.future,
      );
      fake.target = 40;
      await tester.pump(tick);
      expect(dashboard.reading.target, 2);
      await dashboard.signOut();
      dashboard.preview(3);
      expect(dashboard.pending, isNull);
      confirm.complete(true);
      await change;
      await tester.pump(tick);
      expect(session.canChange, isFalse);
      expect(store.saved, isNull);
      expect(fake.writes, 0);
      dashboard.dispose();
      settings.dispose();
    },
  );
}
