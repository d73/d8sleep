import 'package:d8sleep/models/chart_preferences.dart';
import 'package:d8sleep/models/night.dart';
import 'package:d8sleep/models/pod.dart';
import 'package:d8sleep/screens/sessions.dart';
import 'package:d8sleep/services/eight_api.dart';
import 'package:d8sleep/services/pod_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_pod.dart';

const _reading = Reading('Right', 'test-sleeper', null, null, null);

class _PickerSession extends PodSession {
  _PickerSession(this.nights)
    : super(
        EightApi(FakePod().client),
        1,
        const Pod('pod', 'Test Pod', [_reading], true, true),
      );

  final List<Night> nights;

  @override
  Future<({List<Night> nights, String? warning})> history(
    Reading reading,
  ) async => (nights: combineNights([], nights), warning: null);
}

void main() {
  for (final charts in [false, true]) {
    testWidgets(
      '${charts ? 'Charts' : 'Summary'} displays recorded sleep times',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(966, 645);
        addTearDown(tester.view.reset);

        // Encode local wall times as UTC, with offsets tested separately below.
        String utc(int day, int hour, int minute, [int second = 0]) => DateTime(
          2026,
          12,
          day,
          hour,
          minute,
          second,
        ).toUtc().toIso8601String();
        Night fixture(int day, Object? onset, Object? end) => Night.parse({
          'ts': utc(day, 22, 0),
          'sleepStart': ?onset,
          'sleepEnd': ?end,
        })!;

        final session = _PickerSession([
          fixture(1, null, null),
          fixture(2, null, utc(3, 6, 45)),
          fixture(3, utc(3, 23, 5), null),
          fixture(4, utc(5, 23, 10), utc(6, 7, 18)),
          fixture(0, utc(1, 23, 8, 50), utc(1, 23, 8, 10)),
          fixture(-1, '2026-02-30T23:00:00Z', 'invalid'),
          fixture(-2, utc(1, 23, 5), 42),
        ]);
        addTearDown(session.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SessionsTab(
                session: session,
                reading: _reading,
                prefs: ChartPrefs(),
                charts: charts,
                fahrenheit: true,
                savePrefs: () {},
                onActivity: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        const overnight = '12/05/26 23:10 - 07:18';
        const missingOnset = '12/02/26 — - 06:45';
        expect(find.text(overnight), findsOneWidget);
        expect(find.text('1 of 7'), findsOneWidget);
        final dropdown = find.byType(DropdownButton<int>);
        expect(
          tester
              .widget<DropdownButton<int>>(dropdown)
              .items!
              .map((item) => (item.child as Text).data),
          [
            overnight,
            '12/03/26 23:05 - —',
            missingOnset,
            '12/01/26 · Sleep times unavailable',
            '12/01/26 23:08 - —',
            '11/29/26 · Sleep times unavailable',
            '12/01/26 23:05 - —',
          ],
        );

        if (charts) {
          final indicator = find.widgetWithText(FilterChip, 'Bed Temp');
          await tester.tap(indicator);
          await tester.pumpAndSettle();
          expect(tester.widget<FilterChip>(indicator).selected, isFalse);
          expect(find.text(overnight), findsOneWidget);
        }

        await tester.tap(find.byTooltip('Older session'));
        await tester.pumpAndSettle();
        expect(find.text('12/03/26 23:05 - —'), findsOneWidget);
        await tester.tap(dropdown);
        await tester.pumpAndSettle();
        await tester.tap(find.text(missingOnset).last);
        await tester.pumpAndSettle();
        expect(find.text(missingOnset), findsOneWidget);
        expect(find.text('3 of 7'), findsOneWidget);
        await tester.tap(find.byTooltip('Newer session'));
        await tester.pumpAndSettle();
        expect(find.text('2 of 7'), findsOneWidget);
      },
    );
  }

  test(
    'Sleep timestamps preserve offsets and interpret offsetless values as UTC',
    () {
      final night = Night.parse({
        'ts': '2026-12-04T22:00:00Z',
        'sleepStart': '2026-12-04T23:10:00-08:00',
        'sleepEnd': '2026-12-05T15:18:00',
      })!;
      expect(night.sleepStart, DateTime.utc(2026, 12, 5, 7, 10));
      expect(night.sleepEnd, DateTime.utc(2026, 12, 5, 15, 18));
    },
  );
}
