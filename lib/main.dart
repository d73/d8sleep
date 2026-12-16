import 'package:url_launcher/url_launcher.dart';
import 'session_charts.dart';
import 'login_store.dart';
import 'dart:convert';
import 'dart:io';
import 'history.dart';
import 'sessions.dart';
import 'dart:async';
import 'package:http/http.dart' as http;
import 'eight_api.dart';
import 'pod_session.dart';
import 'sign_in.dart';
import 'package:material_ui/material_ui.dart';

import 'level_control.dart';
import 'side_settings.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeFolder();
  runApp(const SleepApp());
}

const accents = {
  'Blue': Color(0xff3974b8),
  'Teal': Color(0xff217571),
  'Amber': Color(0xff925100),
  'Rose': Color(0xffad3859),
  'Plum': Color(0xff695c91),
};

class SleepApp extends StatefulWidget {
  const SleepApp({super.key, this.clientFactory, this.loginStore});
  final LoginStore? loginStore;
  final http.Client Function()? clientFactory;
  @override
  State<SleepApp> createState() => _SleepAppState();
}

const displayModes = {
  'System': ThemeMode.system,
  'Day': ThemeMode.light,
  'Night': ThemeMode.dark,
};

String savedDisplayMode(Map prefs) {
  final mode = prefs['displayMode'];
  if (mode is String && displayModes.containsKey(mode)) return mode;
  return switch (prefs['day']) {
    true => 'Day',
    false => 'Night',
    _ => 'System',
  };
}

class _SleepAppState extends State<SleepApp> {
  ThemeMode mode = ThemeMode.system;
  Color accent = accents['Blue']!;
  ThemeData appTheme(bool day) {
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
    return ThemeData(
      colorScheme: scheme,
      scaffoldBackgroundColor: day
          ? const Color(0xfff0f3f9)
          : const Color(0xff10141c),
      dividerColor: scheme.outline,
    );
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'd8sleep',
      debugShowCheckedModeBanner: false,
      themeMode: mode,
      theme: appTheme(true),
      darkTheme: appTheme(false),
      home: Dashboard(
        loginStore: widget.loginStore,
        clientFactory: widget.clientFactory,
        onAccent: (c) => setState(() => accent = c),
        onMode: (v) => setState(() => mode = v),
      ),
    );
  }
}

class Dashboard extends StatefulWidget {
  final LoginStore? loginStore;
  final http.Client Function()? clientFactory;
  const Dashboard({
    this.loginStore,
    super.key,
    this.clientFactory,
    required this.onAccent,
    required this.onMode,
  });
  final ValueChanged<Color> onAccent;
  final ValueChanged<ThemeMode> onMode;
  @override
  State<Dashboard> createState() => _DashboardState();
}

class _DashboardState extends State<Dashboard> {
  int selected = 0;
  int tab = 0;
  int idle = 0;
  String displayMode = 'System';
  String unit = 'Off';
  Timer? idleTimer, expiryTimer;
  bool locked = false;
  late final store = widget.loginStore ?? LoginStore(appFolder);
  bool stay = true;
  bool confirmPower = true;
  bool confirmTemperature = true;
  final chartPrefs = ChartPrefs();
  bool restore = true;
  bool signingOut = false;
  String? settingsProblem;
  File? get settingsFile =>
      appFolder == null ? null : File('${appFolder!.path}/config.jsonc');
  @override
  void initState() {
    super.initState();
    if (store.folder != null) {
      expiryTimer = Timer.periodic(const Duration(minutes: 1), (_) async {
        try {
          await store.expireIfDue();
        } on Exception {
          if (mounted) {
            setState(
              () => settingsProblem = 'Could not check the saved login expiry.',
            );
          }
        }
      });
    }
    final file = settingsFile;
    if (file == null || !file.existsSync()) return;
    try {
      final prefs = decodeConfig(file.readAsStringSync());
      if (prefs is! Map) return;
      stay = prefs['stayLoggedIn'] != false;
      locked = prefs['idleLocked'] == true;
      confirmPower = prefs['confirmPower'] != false;
      confirmTemperature = prefs['confirmTemperature'] != false;
      chartPrefs.load(prefs['charts']);

      if (['Off', '°C', '°F'].contains(prefs['unit'])) unit = prefs['unit'];
      final minutes = prefs['idle'];
      if (minutes is int && minutes >= 5 && minutes <= 1440) idle = minutes;
      displayMode = savedDisplayMode(prefs);
      final accent = accents[prefs['color']];
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (accent != null) widget.onAccent(accent);
        widget.onMode(displayModes[displayMode]!);
      });
    } on FileSystemException {
      settingsProblem = 'Could not read config.jsonc.';
    } on FormatException {
      settingsProblem = 'Invalid config.jsonc. Using defaults.';
    }
  }

  void saveSettings({Color? accent}) {
    final file = settingsFile;
    if (file == null) return;
    try {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert({
          'stayLoggedIn': stay,
          if (locked) 'idleLocked': true,
          'confirmPower': confirmPower,
          'confirmTemperature': confirmTemperature,
          'charts': chartPrefs.toJson(),
          'color': accents.keys.firstWhere(
            (key) => accents[key] == (accent ?? colors.primary),
            orElse: () => 'Blue',
          ),
          'displayMode': displayMode,
          'unit': unit,
          'idle': idle,
        }),
      );
      if (settingsProblem != null && mounted) {
        setState(() => settingsProblem = null);
      }
    } on FileSystemException {
      if (mounted) {
        setState(
          () => settingsProblem =
              'Could not save config.jsonc. Changes are temporary.',
        );
      }
    }
  }

  void activity() {
    idleTimer?.cancel();
    if (idle == 0 || session == null) return;
    idleTimer = Timer(Duration(minutes: idle), () {
      if (!mounted || session == null) return;
      Navigator.of(context).popUntil((route) => route.isFirst);
      setState(() {
        locked = true;
        restore = false;
        disconnect();
      });
      saveSettings();
    });
  }

  void changeIdle(int value) {
    setState(() => idle = value);
    activity();
    saveSettings();
  }

  PodSession? session;
  Timer? timer;
  int? pending;
  bool confirming = false;
  List<String> get names => session!.pod.sides.map((s) => s.name).toList();
  Reading get reading => session!.pod.sides[selected];
  num? get current => reading.current;
  String get connection => session!.error != null
      ? 'Stale'
      : session!.pod.online == false
      ? 'Offline'
      : 'Live';
  bool get writable =>
      session!.canChange && reading.power != null && !confirming;
  SideSettings get side => SideSettings(
    level: pending ?? reading.target ?? 0,
    enabled: reading.power == true,
  );
  void sync() {
    final prior = selectedName;
    final next = names.indexOf(prior);
    selected = next < 0 ? 0 : next;
    selectedName = names[selected];
    setState(() {});
  }

  String selectedName = 'Left';

  void connected(PodSession result) {
    if (locked) {
      locked = false;
      saveSettings();
    }
    session = result..addListener(sync);
    selectedName = names.first;
    sync();
    activity();
    timer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!confirming &&
          pending == null &&
          result.error == null &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        result.refresh();
      }
    });
  }

  Future<void> signOut() async {
    if (signingOut) return;
    setState(() {
      signingOut = true;
      restore = false;
      disconnect();
    });
    try {
      await store.clear();
    } catch (_) {
      stay = false;
      if (mounted) {
        saveSettings();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Could not remove saved session. Automatic sign-in disabled.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => signingOut = false);
    }
  }

  void disconnect() {
    timer?.cancel();
    session?.dispose();
    session = null;
    selected = 0;
    tab = 0;
    idleTimer?.cancel();
    selectedName = '';
    pending = null;
  }

  @override
  void dispose() {
    expiryTimer?.cancel();
    disconnect();
    super.dispose();
  }

  Future<void> power() async {
    final s = session!;
    final r = reading;
    final next = !side.enabled;
    if (!confirmPower) {
      await s.change(r, power: next);
      return;
    }
    confirming = true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Turn ${r.name} ${next ? "on" : "off"}?'),
        content: Text(
          'This changes ${s.pod.name}.${next ? " Smart mode will start." : ""}',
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
    if (mounted && session == s && ok == true) await s.change(r, power: next);
  }

  static final repository = Uri.https('github.com', '/d73/d8sleep');

  Future<void> openRepository() async {
    try {
      if (await launchUrl(repository, mode: LaunchMode.externalApplication)) {
        return;
      }
    } catch (_) {
      // Keep the address available if the system has no browser handler.
    }
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: SelectableText(repository.toString())));
    }
  }

  Widget settingsFooter() => Row(
    mainAxisAlignment: MainAxisAlignment.spaceBetween,
    children: [
      Flexible(
        child: Text(
          versionLabel,
          style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
        ),
      ),
      Tooltip(
        message: repository.toString(),
        child: TextButton.icon(
          style: TextButton.styleFrom(foregroundColor: colors.onSurface),
          icon: Image.asset(
            'assets/github.png',
            width: 18,
            height: 18,
            color: colors.onSurface,
          ),
          label: const Text('GitHub'),
          onPressed: openRepository,
        ),
      ),
    ],
  );

  Widget controlFeedback() {
    final s = session!;
    return Column(
      children: [
        if (s.busy) const LinearProgressIndicator(),
        if (s.error != null)
          Text(s.error!, style: TextStyle(color: colors.error)),
        if (pending != null && confirmTemperature) ...[
          Text(
            '${s.pod.name} · ${names[selected]} · Set target to ${signed(pending!)}?',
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
                        s.change(reading, level: level);
                      }
                    : null,
                child: const Text('Apply to Pod'),
              ),
            ],
          ),
        ],
      ],
    );
  }

  ColorScheme get colors => Theme.of(context).colorScheme;
  bool get day => colors.brightness == Brightness.light;
  @override
  Widget build(BuildContext context) {
    final s = session;
    if (s == null) {
      if (signingOut) {
        return const Scaffold(body: Center(child: CircularProgressIndicator()));
      }
      return SignInPage(
        store: store,
        restore: restore,
        locked: locked,
        stay: stay,
        onStay: (value) {
          setState(() => stay = value);
          saveSettings();
        },
        clientFactory: widget.clientFactory,
        onConnected: connected,
      );
    }
    final historyTab = tab == 2 || tab == 3;
    final labels = [
      '${s.pod.name} Controls',
      'Status',
      'Charts',
      'Summary',
      'Settings',
    ];
    return Listener(
      onPointerDown: (_) => activity(),
      onPointerSignal: (_) => activity(),
      child: Focus(
        onKeyEvent: (_, event) {
          activity();
          return KeyEventResult.ignored;
        },
        child: Scaffold(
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
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 640),
                      child: Column(
                        children: [
                          LayoutBuilder(
                            builder: (ctx, c) {
                              final compact =
                                  c.maxWidth < 520 ||
                                  MediaQuery.textScalerOf(ctx).scale(14) > 18;
                              return Wrap(
                                spacing: 4,
                                runSpacing: 4,
                                children: [
                                  for (var i = 0; i < labels.length; i++)
                                    SizedBox(
                                      width: compact
                                          ? i == 0
                                                ? c.maxWidth
                                                : (c.maxWidth - 4) / 2
                                          : (c.maxWidth - 16) / 5,
                                      height: compact ? 46 : 52,
                                      child: Semantics(
                                        selected: tab == i,
                                        child: TextButton(
                                          style: TextButton.styleFrom(
                                            side: BorderSide(
                                              color: i == tab
                                                  ? (day
                                                        ? const Color(
                                                            0xff1b426b,
                                                          )
                                                        : const Color(
                                                            0xff96c6f8,
                                                          ))
                                                  : (day
                                                        ? const Color(
                                                            0xff788597,
                                                          )
                                                        : const Color(
                                                            0xff74839a,
                                                          )),
                                              width: 1.2,
                                            ),
                                            backgroundColor: i == tab
                                                ? colors.primary
                                                : colors.surfaceContainer,
                                            foregroundColor: i == tab
                                                ? Colors.white
                                                : colors.onSurfaceVariant,
                                            minimumSize: const Size(0, 44),
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                            ),
                                            shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                            ),
                                          ),
                                          onPressed: () => setState(() {
                                            tab = i;
                                            pending = null;
                                          }),
                                          child: Text(
                                            labels[i],
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            textAlign: TextAlign.center,
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              );
                            },
                          ),
                          const SizedBox(height: 10),
                          Expanded(
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                minWidth: double.infinity,
                              ),
                              child: box(
                                LayoutBuilder(
                                  builder: (context, bounds) =>
                                      SingleChildScrollView(
                                        key: ValueKey(
                                          'panel-${historyTab ? 2 : tab}',
                                        ),
                                        primary: false,
                                        child: ConstrainedBox(
                                          constraints: BoxConstraints(
                                            minHeight: bounds.maxHeight,
                                          ),
                                          child: Padding(
                                            padding: const EdgeInsets.fromLTRB(
                                              20,
                                              18,
                                              20,
                                              12,
                                            ),
                                            child: Column(
                                              mainAxisAlignment:
                                                  MainAxisAlignment
                                                      .spaceBetween,
                                              children: [
                                                Column(
                                                  children: [
                                                    if (tab == 0) header(),
                                                    if (tab == 0)
                                                      const SizedBox(
                                                        height: 16,
                                                      ),
                                                    if ((tab == 0 ||
                                                            historyTab) &&
                                                        names.length > 1)
                                                      sideSelector(),
                                                    if (historyTab)
                                                      const SizedBox(height: 4),
                                                    switch (tab) {
                                                      0 => controls(),
                                                      1 => statusTab(),
                                                      2 || 3 => SessionsTab(
                                                        key: ValueKey(
                                                          reading.historyKey,
                                                        ),
                                                        session: s,
                                                        charts: tab == 2,
                                                        onActivity: activity,
                                                        prefs: chartPrefs,
                                                        savePrefs: () =>
                                                            saveSettings(),
                                                        fahrenheit:
                                                            unit != "°C",
                                                        reading: reading,
                                                      ),
                                                      _ => preferences(),
                                                    },
                                                    const SizedBox(height: 10),
                                                  ],
                                                ),
                                                Column(
                                                  children: [
                                                    controlFeedback(),
                                                    if (tab == 4) ...[
                                                      const Divider(height: 1),
                                                      settingsFooter(),
                                                    ],
                                                  ],
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget controls() => Column(
    children: [
      if (reading.target == null)
        const Padding(
          padding: EdgeInsets.all(64),
          child: Text('Target unavailable'),
        )
      else
        LevelControl(
          side: side,
          current: current,
          unit: unit,
          onFinish: confirmTemperature
              ? null
              : (n) {
                  if (!mounted ||
                      tab != 0 ||
                      session == null ||
                      !writable ||
                      pending == null) {
                    return;
                  }
                  setState(() => pending = null);
                  if (n != reading.target) session!.change(reading, level: n);
                },
          onChange: !writable
              ? null
              : (n) {
                  setState(() => pending = n == reading.target ? null : n);
                },
        ),
      const SizedBox(height: 25),
      const Divider(height: 1),
      const SizedBox(height: 16),
      footer(),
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
              session!.pod.name,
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
            reading.power == null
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
    child: Material(type: MaterialType.transparency, child: content),
  );

  static const idleOptions = {
    0: 'Never',
    5: '5 minutes',
    15: '15 minutes',
    30: '30 minutes',
    60: '60 minutes',
  };
  bool customIdle = false;
  Widget idleChoice() => DropdownButton<int>(
    value: customIdle || !idleOptions.containsKey(idle) ? -1 : idle,
    items: [
      for (final option in idleOptions.entries)
        DropdownMenuItem(value: option.key, child: Text(option.value)),
      const DropdownMenuItem(value: -1, child: Text('Custom…')),
    ],
    onChanged: (v) {
      if (v == null) return;
      setState(() => customIdle = v == -1);
      if (v >= 0) changeIdle(v);
    },
  );
  Widget preferences() {
    Widget toggle(String label, bool value, ValueChanged<bool> setValue) =>
        SwitchListTile(
          key: ValueKey(label),
          contentPadding: EdgeInsets.zero,
          title: Text(
            label,
            style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
          ),
          value: value,
          activeTrackColor: colors.primary,
          activeThumbColor: Colors.white,
          inactiveThumbColor: day
              ? const Color(0xff455469)
              : const Color(0xffe0e7f2),
          inactiveTrackColor: day
              ? const Color(0xffdfe5ee)
              : const Color(0xff384557),
          trackOutlineColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? Colors.transparent
                : day
                ? const Color(0xff75849a)
                : const Color(0xff8d9eb6),
          ),
          onChanged: (v) {
            setState(() => setValue(v));
            saveSettings();
          },
        );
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
                child: Text(label),
              ),
            ),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        children: [
          if (storageNotice != null) SelectableText(storageNotice!),
          if (settingsProblem != null)
            Text(settingsProblem!, style: TextStyle(color: colors.error)),
          row(
            'Color',
            Wrap(
              children: [
                for (final entry in accents.entries)
                  IconButton(
                    tooltip: entry.key,
                    style: IconButton.styleFrom(
                      minimumSize: const Size.square(40),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      padding: const EdgeInsets.all(3),
                    ),
                    onPressed: () {
                      widget.onAccent(entry.value);
                      saveSettings(accent: entry.value);
                    },
                    icon: Container(
                      width: 34,
                      height: 34,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          width: 2,
                          color: colors.primary == entry.value
                              ? entry.value
                              : Colors.transparent,
                        ),
                      ),
                      child: CircleAvatar(
                        radius: 13,
                        backgroundColor: entry.value,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          row(
            'Temperature',
            group(['Off', '°C', '°F'], unit, (v) {
              setState(() => unit = v);
              saveSettings();
            }),
          ),
          row(
            'Display mode',
            group(displayModes.keys.toList(), displayMode, (v) {
              displayMode = v;
              widget.onMode(displayModes[v]!);
              saveSettings();
            }),
          ),
          toggle(
            'Confirm before turning Pod on or off',
            confirmPower,
            (v) => confirmPower = v,
          ),
          toggle(
            'Confirm temperature changes',
            confirmTemperature,
            (v) => confirmTemperature = v,
          ),
          row('Sign out when idle', idleChoice()),
          if (customIdle || !idleOptions.containsKey(idle))
            TextFormField(
              initialValue: idle == 0 ? '' : idle.toString(),
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Custom minutes (5–1440)',
              ),
              autovalidateMode: AutovalidateMode.onUserInteraction,
              validator: (text) {
                final n = int.tryParse(text ?? '');
                return n != null && n >= 5 && n <= 1440
                    ? null
                    : 'Enter 5 to 1440 minutes';
              },
              onChanged: (text) {
                final n = int.tryParse(text);
                if (n != null && n >= 5 && n <= 1440) changeIdle(n);
              },
            ),
          row(
            'Account',
            OutlinedButton.icon(
              onPressed: session!.busy ? null : signOut,
              icon: const Icon(Icons.logout, size: 18),
              label: const Text('Sign out'),
            ),
          ),
        ],
      ),
    );
  }

  Widget statusTab() {
    final pod = session!.pod;
    final info = pod.details;
    String when(DateTime t) {
      final local = t.toLocal();
      return '${MaterialLocalizations.of(context).formatCompactDate(local)} · ${TimeOfDay.fromDateTime(local).format(context)}';
    }

    String? stamp(String key) {
      final t = DateTime.tryParse(info[key]?.toString() ?? '');
      return t == null ? null : when(t);
    }

    String? flag(dynamic v, [String yes = 'Yes', String no = 'No']) =>
        v is bool ? (v ? yes : no) : null;
    Widget section(
      String heading,
      Map<String, String?> values, {
      bool refresh = false,
    }) {
      final rows = values.entries
          .where((e) => e.value != null && e.value!.isNotEmpty)
          .toList();
      if (rows.isEmpty) return const SizedBox.shrink();
      return Container(
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: colors.surfaceContainer,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    heading,
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 16,
                    ),
                  ),
                ),
                if (refresh)
                  IconButton(
                    tooltip: 'Refresh Pod',
                    onPressed: session!.busy ? null : session!.refresh,
                    icon: const Icon(Icons.refresh),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            LayoutBuilder(
              builder: (context, c) {
                final columns =
                    c.maxWidth >= 420 &&
                        MediaQuery.textScalerOf(context).scale(14) <= 18
                    ? 2
                    : 1;
                return Wrap(
                  spacing: 14,
                  runSpacing: 8,
                  children: [
                    for (final row in rows)
                      SizedBox(
                        width: (c.maxWidth - (columns - 1) * 14) / columns,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              row.key,
                              style: TextStyle(
                                color: colors.onSurfaceVariant,
                                fontSize: 12,
                              ),
                            ),
                            Text(
                              row.value!,
                              style: const TextStyle(
                                fontWeight: FontWeight.w500,
                                fontSize: 15,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                );
              },
            ),
          ],
        ),
      );
    }

    return Column(
      children: [
        section('Pod hardware', {
          'Model': pod.model,
          'Bed size': info['bedSize']?.toString(),
          'Water':
              flag(pod.water, 'Water present', 'Low or absent') ?? 'Unknown',
          'Temperature control': flag(
            info['isTemperatureAvailable'],
            'Available',
            'Unavailable',
          ),
          'Priming': flag(info['priming'], 'In progress', 'Not running'),
          'Needs priming': flag(info['needsPriming']),
          'Last primed': stamp('lastPrime'),
        }, refresh: true),
        section('Connectivity & firmware', {
          'Connection': session!.error != null
              ? 'Stale'
              : flag(pod.online, 'Online', 'Offline') ?? 'Unknown',
          'Last heard': stamp('lastHeard'),
          'Firmware': info['firmwareVersion']?.toString(),
          'Firmware updating': flag(info['firmwareUpdating']),
          'Pod time zone': info['timezone']?.toString(),
        }),
      ],
    );
  }
}
