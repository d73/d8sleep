import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:d8sleep/app.dart';
import 'package:d8sleep/models/chart_preferences.dart';
import 'package:d8sleep/screens/controls_tab.dart';
import 'package:d8sleep/services/app_settings.dart';
import 'package:d8sleep/version.dart';
import 'package:d8sleep/widgets/session_charts.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_pod.dart';

void main() {
  testWidgets('Android sends one change on release without confirmation', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.reset);
    final fake = FakePod();
    final store = MemoryLogin()
      ..saved = (refresh: 'fixture-refresh', device: 'pod');
    await tester.pumpWidget(
      SleepApp(
        settings: AppSettings(null, android: true),
        clientFactory: () => fake.client,
        loginStore: store,
      ),
    );
    await tester.pumpAndSettle();
    final slider = find.byType(Slider);
    expect(
      tester.getTopLeft(find.byTooltip('Controls')).dy,
      greaterThan(tester.getBottomLeft(slider).dy),
    );
    final tallY = tester.getCenter(slider).dy;
    tester.view.physicalSize = const Size(360, 620);
    await tester.pumpAndSettle();
    expect(tester.getCenter(slider).dy, lessThan(tallY - 40));
    expect(
      tester.getBottomLeft(slider).dy,
      lessThan(tester.getTopLeft(find.byTooltip('Controls')).dy),
    );
    tester.view.physicalSize = const Size(360, 800);
    await tester.pumpAndSettle();
    final drag = await tester.startGesture(tester.getCenter(slider));
    await drag.moveBy(const Offset(70, 0));
    await tester.pump();
    expect(fake.writes, 0);
    expect(find.text('Apply to Pod'), findsNothing);
    final released = tester.widget<Slider>(slider).value;
    final gate = Completer<void>();
    fake.writeGate = gate.future;
    await drag.up();
    await tester.pump();
    expect(fake.writes, 1);
    expect(tester.widget<Slider>(slider).value, released);
    gate.complete();
    await tester.pumpAndSettle();
    expect(fake.writes, 1);
    await tester.tapAt(tester.getCenter(slider) - const Offset(60, 0));
    await tester.pumpAndSettle();
    expect(fake.writes, 2);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('Windows keeps temperature fresh when inactive or hidden', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      final fake = FakePod();
      final store = MemoryLogin()
        ..saved = (refresh: 'fixture-refresh', device: 'pod');
      await tester.pumpWidget(
        SleepApp(clientFactory: () => fake.client, loginStore: store),
      );
      await tester.pumpAndSettle();
      num? current() =>
          tester.widget<ControlsTab>(find.byType(ControlsTab)).current;
      expect(current(), -1.2);
      final lifecycle = tester.binding.handleAppLifecycleStateChanged;
      lifecycle(AppLifecycleState.inactive);
      fake.current = 24;
      await tester.pump(const Duration(minutes: 1));
      await tester.pumpAndSettle();
      expect(current(), 2.4);
      lifecycle(AppLifecycleState.hidden);
      fake.current = 31;
      await tester.pump(const Duration(minutes: 1));
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(current(), 3.1);
      expect(fake.writes, 0);
    } finally {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      debugDefaultTargetPlatformOverride = null;
      await tester.pumpWidget(const SizedBox());
    }
  });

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
      expect(buildName, isNotEmpty);
      expect(find.text(versionLabel), findsOneWidget);
      await tester.pumpAndSettle();
      Future<void> tap(String text) async {
        final target = find.byTooltip(text);
        await tester.tap(target.evaluate().isEmpty ? find.text(text) : target);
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
        expect(
          tester.getTopLeft(find.byTooltip(title)).dy,
          greaterThan(
            tester.getBottomLeft(find.byType(SingleChildScrollView).first).dy,
          ),
        );
        final button = tester.widget<TextButton>(
          find.ancestor(
            of: find.byTooltip(title),
            matching: find.byType(TextButton),
          ),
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
          tester
              .getSize(
                find.ancestor(
                  of: find.byTooltip(title),
                  matching: find.byType(TextButton),
                ),
              )
              .width,
          closeTo(124.8, 0.01),
        );
      }
      await tap('Charts');
      expect(find.textContaining('own scale'), findsNothing);
      expect(find.byType(FilterChip), findsNWidgets(5));
      final bed = find.widgetWithText(FilterChip, 'Bed Temp');
      await tester.tap(bed);
      await tester.pumpAndSettle();
      expect(tester.widget<FilterChip>(bed).selected, isFalse);
      await tester.tap(bed);
      await tester.pumpAndSettle();
      expect(find.textContaining('own scale'), findsNothing);
      await tester.tap(find.byType(Timeline));
      await tester.pumpAndSettle();
      expect(find.textContaining('HR '), findsOneWidget);
      await tap('Settings');
      expect(find.text('Session charts'), findsNothing);
      await tap('Text');
      expect(find.text('Bedroom Controls'), findsOneWidget);
      expect(find.byIcon(Icons.tune), findsOneWidget);
      await tap('Icons');
      expect(find.byIcon(Icons.tune), findsNothing);
      await tap('Text');
      expect(find.text('Bedroom Controls'), findsOneWidget);
      await tap('Icons');
      await tap('Text');
      expect(find.byTooltip('Bedroom Controls'), findsOneWidget);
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
  for (final scale in [1.0, 1.25]) {
    testWidgets('five-metric timeline inspection at 320px, scale $scale', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.reset);
      final prefs = ChartPrefs();
      final start = DateTime(2026, 12, 15).millisecondsSinceEpoch;
      final series = [
        for (final key in metrics.keys)
          Series(key, [
            for (final minute in [0, 10, 20, 100])
              (time: start + minute * 60000, value: 100.0 + minute),
          ], false),
      ];
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: Scaffold(
                body: SizedBox.expand(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: Timeline(series: series, prefs: prefs),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final plot = find.descendant(
        of: find.byType(Timeline),
        matching: find.byType(CustomPaint),
      );
      final bounds = tester.getRect(plot);
      expect(bounds.height, greaterThan(130));
      final scheme = Theme.of(tester.element(plot)).colorScheme;
      final point = bounds.centerLeft + const Offset(8, 0);
      final prompt = tester.widget<Text>(find.textContaining('Hover, tap'));
      final gap = tester.widget<Text>(
        find.text('Long gaps in readings are left blank.'),
      );
      expect(prompt.textAlign, TextAlign.center);
      expect(prompt.style!.fontSize, 16);
      expect(prompt.style!.color, scheme.onSurfaceVariant);
      expect(gap.textAlign, TextAlign.center);
      expect(gap.style!.color, scheme.onSurfaceVariant);
      expect(tester.getCenter(find.text(prompt.data!)).dx, bounds.center.dx);

      final sampleDots = series.length * series.first.points.length;
      final guideDots = ((bounds.height - 24) / 6).floor() + 1;
      void expectHidden() {
        expect(plot, paintsExactlyCountTimes(#drawCircle, sampleDots));
        expect(tester.getRect(plot), bounds);
      }

      void expectActive() {
        expect(
          plot,
          paintsExactlyCountTimes(
            #drawCircle,
            sampleDots + guideDots + series.length,
          ),
        );
        expect(tester.getRect(plot), bounds);
      }

      expectHidden();
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      final outside = Offset(point.dx, bounds.top - 1);
      await mouse.addPointer(location: outside);
      await mouse.moveTo(point);
      await tester.pumpAndSettle();
      expectActive();
      expect(
        plot,
        paints
          ..circle(x: 8, y: 12, radius: 1, color: scheme.onSurface)
          ..circle(x: 8, y: 18, radius: 1, color: scheme.onSurface)
          ..something((method, args) => method == #drawCircle && args[1] == 4),
      );
      final firstReadout = tester.widget<Text>(
        find.textContaining('HR 100 bpm'),
      );
      expect(firstReadout.textAlign, TextAlign.center);
      expect(firstReadout.style!.fontSize, 16);
      expect(firstReadout.style!.color, scheme.onSurface);
      expect(firstReadout.data, contains('Room 100.0 °C'));
      expect(
        tester.getCenter(find.text(firstReadout.data!)).dx,
        bounds.center.dx,
      );

      Future<void> exitChart() async {
        await mouse.moveTo(point);
        await mouse.moveTo(outside);
        await tester.pumpAndSettle();
        expectHidden();
        expect(find.text(firstReadout.data!), findsOneWidget);
      }

      await exitChart();
      await mouse.moveTo(point);
      await tester.pumpAndSettle();
      expectActive();
      await exitChart();
      await tester.tapAt(point);
      await tester.pumpAndSettle();
      expectActive();

      Future<void> press(LogicalKeyboardKey key, String reading) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
        expectActive();
        expect(find.textContaining('HR $reading bpm'), findsOneWidget);
      }

      await exitChart();
      await press(LogicalKeyboardKey.home, '100');
      await press(LogicalKeyboardKey.arrowRight, '110');
      await press(LogicalKeyboardKey.end, '200');
      await press(LogicalKeyboardKey.arrowLeft, '120');

      await exitChart();
      await tester.dragFrom(point, Offset(bounds.width - 16, 0));
      await tester.pumpAndSettle();
      expectActive();
      expect(find.textContaining('HR 200 bpm'), findsOneWidget);
      await mouse.removePointer();
    });
  }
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
    await tester.tap(find.byTooltip('Charts'));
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
    final tabs = tester.getRect(find.byTooltip('Charts'));
    expect(tester.state<ScrollableState>(scroll).position.maxScrollExtent, 0);
    await tester.tap(find.byTooltip('Chart colors and order'));
    await tester.pumpAndSettle();
    expect(find.text('Deep'), findsNothing);
    expect(find.byTooltip('Choose color'), findsNWidgets(5));
    expect(tester.getRect(timeline), original);
    expect(tester.getRect(find.byTooltip('Charts')), tabs);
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
    await tester.tap(find.byTooltip('Summary'));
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
    await tester.tap(find.byTooltip('Charts'));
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
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(find.text(versionLabel), findsOneWidget);
    expect(
      tester.getCenter(find.text('Account')).dy,
      greaterThan(tester.getCenter(find.text('Sign out when idle')).dy),
    );
    expect(find.byTooltip('https://github.com/d73/d8sleep'), findsOneWidget);
    expect(
      tester.getCenter(find.text('GitHub')).dx,
      greaterThan(tester.getCenter(find.text(versionLabel)).dx),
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
    await tester.tap(find.byTooltip('Status'));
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
    await tester.tap(find.byTooltip('Settings'));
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
        final tooltip = find.byTooltip(label);
        await tester.ensureVisible(
          tooltip.evaluate().isEmpty ? find.text(label) : tooltip,
        );
        await tester.pumpAndSettle();
        final target = find.byTooltip(label);
        await tester.tap(target.evaluate().isEmpty ? find.text(label) : target);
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
