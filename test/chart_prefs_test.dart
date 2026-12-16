import 'package:d8sleep/models/chart_preferences.dart';
import 'package:d8sleep/models/night.dart';
import 'package:d8sleep/widgets/session_charts.dart';
import 'package:flutter_test/flutter_test.dart';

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
}
