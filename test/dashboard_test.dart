import 'package:d8sleep/main.dart';
import 'package:d8sleep/side_settings.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('levels are bounded and power cycling keeps the target', () {
    const side = SideSettings(level: -4, enabled: true);
    expect(side.withLevel(-11).level, -10);
    expect(side.withLevel(11).level, 10);
    expect(side.toggle().enabled, isFalse);
    expect(side.toggle().toggle().level, -4);
  });
  testWidgets('one slider follows the selected side and respects power', (
    tester,
  ) async {
    await tester.pumpWidget(const SleepApp());
    expect(find.text('Demo mode'), findsOneWidget);
    final slider = find.byType(Slider);
    expect(slider, findsOneWidget);
    await tester.tap(slider);
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(slider).value, 0);
    await tester.tap(find.text('On'));
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(slider).onChanged, isNull);
    await tester.tap(find.text('Right'));
    await tester.pumpAndSettle();
    expect(find.text('+2'), findsOneWidget);
    expect(tester.widget<Slider>(slider).onChanged, isNotNull);
    await tester.tap(find.text('Left'));
    await tester.pumpAndSettle();
    expect(find.text('Off'), findsOneWidget);
    expect(tester.widget<Slider>(slider).value, 0);
  });

  testWidgets('desktop panels dock and phone drawers open over controls', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.view.physicalSize = const Size(1200, 800);
    await tester.pumpWidget(const SleepApp());
    await tester.tap(find.text('Right'));
    await tester.tap(find.text('‹ Pod status'));
    await tester.tap(find.text('Session ›'));
    await tester.pumpAndSettle();
    expect(find.text('Pod status'), findsOneWidget);
    expect(find.text('Session'), findsOneWidget);
    tester.view.physicalSize = const Size(320, 640);
    await tester.pumpAndSettle();
    expect(find.text('+2'), findsOneWidget);
    expect(find.text('Session'), findsNothing);
    for (final tab in ['‹ Pod status', 'Session ›']) {
      await tester.tap(find.text(tab));
      await tester.pumpAndSettle();
      expect(find.text('Demo mode · Right'), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('display controls update accent, mode and estimated degrees', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.view.physicalSize = const Size(320, 640);
    await tester.pumpWidget(const SleepApp());
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    for (final target in [
      find.byTooltip('Teal'),
      find.text('°F'),
      find.byIcon(Icons.light_mode_outlined),
    ]) {
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
    }
    final scheme = Theme.of(tester.element(find.byType(Slider))).colorScheme;
    expect(scheme.brightness, Brightness.light);
    expect(scheme.primary, accents['Teal']);
    expect(find.text('~74°F'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
