import 'dart:async';
import 'package:http/http.dart' as http;
import 'eight_api.dart';
import 'pod_session.dart';
import 'sign_in.dart';
import 'package:material_ui/material_ui.dart';

import 'level_control.dart';
import 'side_settings.dart';

void main() => runApp(const SleepApp());

const accents = {
  'Blue': Color(0xff3974b8),
  'Teal': Color(0xff217571),
  'Amber': Color(0xff925100),
  'Rose': Color(0xffad3859),
  'Plum': Color(0xff695c91),
};

class SleepApp extends StatefulWidget {
  const SleepApp({super.key, this.clientFactory});
  final http.Client Function()? clientFactory;
  @override
  State<SleepApp> createState() => _SleepAppState();
}

class _SleepAppState extends State<SleepApp> {
  bool day = false;
  Color accent = accents['Blue']!;
  @override
  Widget build(BuildContext context) {
    final scheme =
        ColorScheme.fromSeed(
          seedColor: accent,
          brightness: day ? Brightness.light : Brightness.dark,
        ).copyWith(
          primary: accent,
          surface: day ? Colors.white : const Color(0xff1b202b),
          surfaceContainer: day
              ? const Color(0xffedf1f7)
              : const Color(0xff252c38),
          onSurface: day ? const Color(0xff202937) : const Color(0xffeeeef1),
          onSurfaceVariant: day
              ? const Color(0xff536174)
              : const Color(0xffa9b0bd),
          outline: day ? const Color(0xffccd4e1) : const Color(0xff303645),
        );
    return MaterialApp(
      title: 'd8sleep',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: scheme,
        scaffoldBackgroundColor: day
            ? const Color(0xfff0f3f9)
            : const Color(0xff10141c),
        dividerColor: scheme.outline,
      ),
      home: Dashboard(
        clientFactory: widget.clientFactory,
        onAccent: (c) => setState(() => accent = c),
        onDay: (v) => setState(() => day = v),
      ),
    );
  }
}

class Dashboard extends StatefulWidget {
  final http.Client Function()? clientFactory;
  const Dashboard({
    super.key,
    this.clientFactory,
    required this.onAccent,
    required this.onDay,
  });
  final ValueChanged<Color> onAccent;
  final ValueChanged<bool> onDay;
  @override
  State<Dashboard> createState() => _DashboardState();
}

class _DashboardState extends State<Dashboard> {
  final sides = [
    const SideSettings(level: -3, enabled: true),
    const SideSettings(level: 2, enabled: true),
  ];
  static const demoNames = ['Left', 'Right'];
  static const demoLevels = [-1, 1];
  int selected = 0;
  bool settings = false;
  String unit = 'Off';
  final panels = <int>{};
  PodSession? session;
  Timer? timer;
  int? pending;
  bool confirming = false;
  bool get live => session != null;
  List<String> get names =>
      session?.pod.sides.map((s) => s.name).toList() ?? demoNames;
  Reading? get reading => session?.pod.sides[selected];
  num? get current => live ? reading!.current : demoLevels[selected];
  String get connection => !live
      ? 'Demo mode'
      : session!.error != null
      ? 'Stale'
      : session!.pod.online == false
      ? 'Offline'
      : 'Live';
  bool get writable =>
      !live || (session!.canChange && reading!.power != null && !confirming);
  SideSettings get side => live
      ? SideSettings(
          level: pending ?? reading!.target ?? 0,
          enabled: reading!.power == true,
        )
      : sides[selected];

  void sync() {
    final prior = selectedName;
    final next = names.indexOf(prior);
    selected = next < 0 ? 0 : next;
    selectedName = names[selected];
    setState(() {});
  }

  String selectedName = 'Left';

  Future<void> connect() async {
    final api = EightApi(widget.clientFactory?.call() ?? http.Client());
    final result = await showDialog<PodSession>(
      context: context,
      builder: (_) => SignInDialog(api: api),
    );
    if (result == null) return;
    if (!mounted) {
      result.dispose();
      return;
    }
    session = result..addListener(sync);
    selectedName = names.first;
    sync();
    timer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!confirming &&
          pending == null &&
          result.error == null &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        result.refresh();
      }
    });
  }

  void disconnect() {
    timer?.cancel();
    session?.dispose();
    session = null;
    selected = 0;
    selectedName = demoNames.first;
    pending = null;
  }

  @override
  void dispose() {
    disconnect();
    super.dispose();
  }

  Future<void> power() async {
    if (!live) {
      update(side.toggle());
      return;
    }
    final s = session!;
    final r = reading!;
    final next = !side.enabled;
    confirming = true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Turn ${r.name} ${next ? "on" : "off"}?'),
        content: Text(
          'This changes Pod ${s.number} (${s.pod.model}).${next ? " Smart mode will start." : ""}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(next ? 'Turn on' : 'Turn off'),
          ),
        ],
      ),
    );
    confirming = false;
    if (mounted && ok == true) await s.change(r, power: next);
  }

  Widget account() {
    final s = session;
    if (s == null) {
      return Center(
        child: TextButton.icon(
          onPressed: connect,
          icon: const Icon(Icons.login, size: 18),
          label: Text(
            'Sign in to Eight Sleep',
            style: TextStyle(color: colors.onSurface),
          ),
        ),
      );
    }
    final last = TimeOfDay.fromDateTime(s.checked).format(context);
    return Column(
      children: [
        if (s.busy) const LinearProgressIndicator(),
        if (s.error != null)
          Text(s.error!, style: TextStyle(color: colors.error)),
        if (pending != null) ...[
          Text(
            'Pod ${s.number} · ${names[selected]} · Set target to ${signed(pending!)}?',
          ),
          Wrap(
            children: [
              TextButton(
                onPressed: () => setState(() => pending = null),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: writable
                    ? () {
                        final level = pending!;
                        setState(() => pending = null);
                        s.change(reading!, level: level);
                      }
                    : null,
                child: const Text('Apply to Pod'),
              ),
            ],
          ),
        ] else
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Pod ${s.number} · $last',
                style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
              ),
              IconButton(
                tooltip: 'Refresh Pod',
                onPressed: s.busy ? null : s.refresh,
                icon: const Icon(Icons.refresh),
              ),
              TextButton(
                onPressed: s.busy ? null : () => setState(disconnect),
                child: Text(
                  'Sign out',
                  style: TextStyle(color: colors.onSurface),
                ),
              ),
            ],
          ),
      ],
    );
  }

  ColorScheme get colors => Theme.of(context).colorScheme;
  bool get day => colors.brightness == Brightness.light;
  void update(SideSettings next) => setState(() => sides[selected] = next);

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 1200;
    Widget drawer(int index) => Drawer(
      width: (MediaQuery.sizeOf(context).width * .92).clamp(0.0, 380.0),
      child: SafeArea(
        child: Builder(
          builder: (ctx) => panel(index, () => Navigator.pop(ctx)),
        ),
      ),
    );
    return Scaffold(
      drawer: wide ? null : drawer(0),
      endDrawer: wide ? null : drawer(1),
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: const Alignment(0, -1.2),
            radius: .65,
            colors: [
              day ? const Color(0xffdce6f6) : const Color(0xff28334a),
              Theme.of(context).scaffoldBackgroundColor,
            ],
          ),
        ),
        child: SafeArea(
          child: SizedBox.expand(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Builder(builder: (ctx) => stage(ctx, wide)),
            ),
          ),
        ),
      ),
    );
  }

  Widget stage(BuildContext ctx, bool wide) {
    void toggle(int i) {
      if (wide) {
        setState(() {
          if (!panels.remove(i)) panels.add(i);
        });
      } else if (i == 0) {
        Scaffold.of(ctx).openDrawer();
      } else {
        Scaffold.of(ctx).openEndDrawer();
      }
    }

    Widget dock(int i) => SizedBox(
      width: 340,
      child: panels.contains(i) ? box(panel(i, () => toggle(i))) : null,
    );
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (wide) dock(0),
        Flexible(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: box(controls(wide, toggle)),
            ),
          ),
        ),
        if (wide) dock(1),
      ],
    );
  }

  Widget controls(bool wide, ValueChanged<int> toggle) => Column(
    children: [
      Stack(
        alignment: Alignment.center,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 22, 22, 20),
            child: Column(
              children: [
                header(),
                const SizedBox(height: 18),
                if (names.length > 1) sideSelector(),
                if (live && reading!.target == null)
                  const Padding(
                    padding: EdgeInsets.all(64),
                    child: Text('Target unavailable'),
                  )
                else
                  LevelControl(
                    side: side,
                    current: current,
                    unit: unit,
                    onChange: !writable
                        ? null
                        : (n) {
                            if (live) {
                              setState(
                                () => pending = n == reading!.target ? null : n,
                              );
                            } else {
                              update(side.withLevel(n));
                            }
                          },
                  ),
                const SizedBox(height: 25),
                const Divider(height: 1),
                const SizedBox(height: 16),
                footer(),
                account(),
              ],
            ),
          ),
          for (var i = 0; i < 2; i++) panelTab(i, wide, toggle),
        ],
      ),
      if (settings) preferences(),
    ],
  );
  Widget header() => Row(
    children: [
      Expanded(
        child: Wrap(
          spacing: 10,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              session?.pod.model ?? 'Pod',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                letterSpacing: -.6,
              ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.circle, size: 7, color: colors.onSurfaceVariant),
                const SizedBox(width: 7),
                Text(
                  connection,
                  style: TextStyle(
                    fontSize: 12,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
      Semantics(
        toggled: side.enabled,
        label: '${names[selected]} side power',
        child: OutlinedButton(
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(52, 40),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            padding: const EdgeInsets.symmetric(horizontal: 15),
            backgroundColor: !side.enabled
                ? colors.surfaceContainer
                : day
                ? const Color(0xffd7eee1)
                : const Color(0xff31483f),
            foregroundColor: !side.enabled
                ? colors.onSurface
                : day
                ? const Color(0xff20553a)
                : const Color(0xffb3e2c9),
            side: BorderSide(
              color: side.enabled ? const Color(0xff52725f) : colors.primary,
            ),
          ),
          onPressed: writable && pending == null ? power : null,
          child: Text(
            live && reading!.power == null
                ? '—'
                : side.enabled
                ? 'On'
                : 'Off',
          ),
        ),
      ),
    ],
  );
  Widget sideSelector() => Row(
    spacing: 6,
    children: [
      for (int i = 0; i < names.length; i++)
        Expanded(
          child: Semantics(
            selected: selected == i,
            child: TextButton(
              style: TextButton.styleFrom(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
                minimumSize: const Size(0, 38),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                backgroundColor: i == selected
                    ? colors.primary
                    : colors.surfaceContainer,
                foregroundColor: i == selected
                    ? Colors.white
                    : colors.onSurfaceVariant,
              ),
              onPressed: pending != null || session?.busy == true
                  ? null
                  : () => setState(() {
                      selected = i;
                      selectedName = names[i];
                    }),
              child: Text(names[i]),
            ),
          ),
        ),
    ],
  );
  Widget footer() => Row(
    children: [
      IconButton.outlined(
        tooltip: 'Settings',
        style: IconButton.styleFrom(
          side: BorderSide(color: colors.primary),
          backgroundColor: colors.surfaceContainer,
        ),
        onPressed: () => setState(() => settings = !settings),
        icon: const Icon(Icons.settings_outlined, size: 20),
      ),
      if (side.enabled && current != null)
        Expanded(
          child: Text.rich(
            TextSpan(
              text: 'Currently at ',
              children: [
                TextSpan(
                  text: signed(current!),
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: colors.onSurface,
                  ),
                ),
              ],
            ),
            textAlign: TextAlign.end,
            style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
          ),
        ),
    ],
  );
  Widget panelTab(int i, bool wide, ValueChanged<int> toggle) => Align(
    alignment: i == 0 ? Alignment.centerLeft : Alignment.centerRight,
    child: RotatedBox(
      quarterTurns: i == 0 ? 3 : 1,
      child: TextButton(
        style: TextButton.styleFrom(
          minimumSize: const Size(90, 36),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(10)),
          ),
          backgroundColor: wide && panels.contains(i)
              ? colors.primary
              : colors.surfaceContainer,
          foregroundColor: wide && panels.contains(i)
              ? Colors.white
              : colors.onSurfaceVariant,
        ),
        onPressed: () => toggle(i),
        child: Text(
          i == 0 ? '‹ Pod status' : 'Session ›',
          style: const TextStyle(fontSize: 12),
        ),
      ),
    ),
  );
  Widget box(Widget content) => DecoratedBox(
    decoration: BoxDecoration(
      color: colors.surface,
      borderRadius: BorderRadius.circular(22),
      border: Border.all(color: colors.outline),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: day ? 0.10 : 0.32),
          offset: const Offset(0, 20),
          blurRadius: 50,
        ),
      ],
    ),
    child: content,
  );

  Widget preferences() {
    Widget row(String label, Widget options) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: SizedBox(
        width: double.infinity,
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 10,
          children: [
            Text(
              label,
              style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
            ),
            options,
          ],
        ),
      ),
    );
    Widget group(
      List<String> labels,
      String choice,
      ValueChanged<String> pick,
    ) => DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Wrap(
        children: [
          for (final label in labels)
            Semantics(
              selected: choice == label,
              child: TextButton(
                style: TextButton.styleFrom(
                  minimumSize: const Size(44, 36),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  backgroundColor: choice == label ? colors.primary : null,
                  foregroundColor: choice == label
                      ? Colors.white
                      : colors.onSurfaceVariant,
                ),
                onPressed: () => pick(label),
                child: switch (label) {
                  'Day' => const Icon(
                    Icons.light_mode_outlined,
                    semanticLabel: 'Day mode',
                  ),
                  'Night' => const Icon(
                    Icons.nightlight_outlined,
                    semanticLabel: 'Night mode',
                  ),
                  _ => Text(label),
                },
              ),
            ),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 0, 22, 16),
      child: Column(
        children: [
          const Divider(height: 1),
          row(
            'Color',
            Wrap(
              children: [
                for (final entry in accents.entries)
                  IconButton(
                    tooltip: entry.key,
                    style: IconButton.styleFrom(
                      minimumSize: const Size.square(38),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      padding: const EdgeInsets.all(4),
                    ),
                    onPressed: () => widget.onAccent(entry.value),
                    icon: CircleAvatar(
                      radius: 14,
                      backgroundColor: entry.value,
                      child: colors.primary == entry.value
                          ? const Icon(
                              Icons.check,
                              color: Colors.white,
                              size: 16,
                            )
                          : null,
                    ),
                  ),
              ],
            ),
          ),
          row(
            'Temperature',
            group(['Off', '°C', '°F'], unit, (v) => setState(() => unit = v)),
          ),
          row(
            'Display mode',
            group(
              ['Day', 'Night'],
              day ? 'Day' : 'Night',
              (v) => widget.onDay(v == 'Day'),
            ),
          ),
        ],
      ),
    );
  }

  Widget panel(int index, VoidCallback close) {
    final status = index == 0;
    Widget tile(String label, String value) => Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      margin: const EdgeInsets.only(top: 10),
      decoration: BoxDecoration(
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
          ),
          const SizedBox(height: 6),
          Text(
            value,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500),
          ),
        ],
      ),
    );
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  status ? 'Pod status' : 'Session',
                  style: const TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Close',
                onPressed: close,
                icon: const Icon(Icons.close),
              ),
            ],
          ),
          Text(
            '$connection · ${names[selected]}',
            style: TextStyle(color: colors.onSurfaceVariant),
          ),
          if (status) ...[
            tile(
              'Power',
              live && reading!.power == null
                  ? 'Unknown'
                  : side.enabled
                  ? 'On'
                  : 'Off',
            ),
            tile(
              'Target',
              live
                  ? (reading!.target == null ? '—' : signed(reading!.target!))
                  : signed(side.level),
            ),
            tile(
              'Current',
              side.enabled && current != null ? signed(current!) : '—',
            ),
            if (!live)
              tile('Device details', 'No Pod connected.')
            else ...[
              tile('Device', session!.pod.model),
              tile('Water', switch (session!.pod.water) {
                true => 'Water present',
                false => 'Low or absent',
                null => 'Unknown',
              }),
              tile('Mode', reading!.mode ?? 'Unknown'),
            ],
          ] else ...[
            tile('Night summary', 'No session data available.'),
            tile('Session over time', 'No session samples available.'),
            tile('Nightly average · min–max', '—'),
          ],
        ],
      ),
    );
  }
}
