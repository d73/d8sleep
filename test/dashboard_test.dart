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

  testWidgets('each side has independent level and power controls', (
    tester,
  ) async {
    await tester.pumpWidget(const SleepApp());
    expect(find.text('Demo mode'), findsOneWidget);
    await tester.tap(find.byTooltip('Increase Left side'));
    await tester.pumpAndSettle();
    expect(find.text('-2'), findsOneWidget);
    expect(find.text('+2'), findsOneWidget);
    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    expect(find.text('Off'), findsOneWidget);
    expect(tester.widget<Slider>(find.byType(Slider).first).onChanged, isNull);
    expect(
      tester.widget<Slider>(find.byType(Slider).last).onChanged,
      isNotNull,
    );
    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    expect(find.text('-2'), findsOneWidget);
  });

  testWidgets('window resize stacks cards without losing state', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.view.physicalSize = const Size(1200, 800);
    await tester.pumpWidget(const SleepApp());
    final left = find.text('Left side');
    final right = find.text('Right side');
    expect(tester.getTopLeft(left).dy, tester.getTopLeft(right).dy);
    await tester.tap(find.byTooltip('Decrease Right side'));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(320, 640);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(left).dy, lessThan(tester.getTopLeft(right).dy));
    await tester.ensureVisible(find.text('+1'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
