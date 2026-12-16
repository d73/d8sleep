import '../services/login_store.dart';
import '../services/app_settings.dart';
import 'sessions.dart';
import 'dart:async';
import 'package:http/http.dart' as http;
import '../models/pod.dart';
import '../services/pod_session.dart';
import 'sign_in.dart';
import 'controls_tab.dart';
import '../widgets/dashboard_chrome.dart';
import '../widgets/pod_header.dart';
import 'settings_tab.dart';
import 'status_tab.dart';
import '../services/storage.dart';
import '../widgets/theme_helpers.dart';
import 'package:material_ui/material_ui.dart';

import '../models/side_settings.dart';

class Dashboard extends StatefulWidget {
  final LoginStore? loginStore;
  final http.Client Function()? clientFactory;
  const Dashboard({
    this.loginStore,
    super.key,
    this.clientFactory,
    required this.settings,
    required this.storage,
  });
  final AppSettings settings;
  final Storage storage;
  @override
  State<Dashboard> createState() => _DashboardState();
}

class _DashboardState extends State<Dashboard> {
  int selected = 0;
  int tab = 0;
  Timer? idleTimer;
  late bool idleSignedOut = settings.idleLocked;
  late final store = widget.loginStore ?? LoginStore(widget.storage.folder);
  bool restore = true;
  bool signingOut = false;
  AppSettings get settings => widget.settings;

  @override
  void initState() {
    super.initState();
    settings.addListener(refresh);
  }

  void refresh() {
    if (mounted) setState(() {});
  }

  void activity() {
    idleTimer?.cancel();
    if (settings.idleMinutes == 0 || session == null) return;
    idleTimer = Timer(Duration(minutes: settings.idleMinutes), () {
      if (!mounted || session == null) return;
      Navigator.of(context).popUntil((route) => route.isFirst);
      idleSignedOut = true;
      signOut();
    });
  }

  bool customIdle = false;

  void finishLevel(int n) {
    if (!mounted ||
        tab != 0 ||
        session == null ||
        !writable ||
        pending == null) {
      return;
    }
    setState(() => pending = null);
    if (n != reading.target) session!.change(reading, level: n);
  }

  void changeLevel(int n) {
    setState(() => pending = n == reading.target ? null : n);
  }

  void changeIdle(int value) {
    settings.setIdleMinutes(value);
    activity();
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
    if (idleSignedOut) {
      idleSignedOut = false;
      settings.save();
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
      settings.setStayLoggedIn(false);
      if (mounted) {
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
    settings.removeListener(refresh);
    disconnect();
    super.dispose();
  }

  Future<void> power() async {
    final s = session!;
    final r = reading;
    final next = !side.enabled;
    if (!settings.confirmPower) {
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
        storage: widget.storage,
        idleSignedOut: idleSignedOut,
        stay: settings.stayLoggedIn,
        onStay: settings.setStayLoggedIn,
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
                  context.day
                      ? const Color(0xffdce6f6)
                      : const Color(0xff28334a),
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
                          DashboardTabs(
                            labels: labels,
                            selected: tab,
                            onSelect: (i) => setState(() {
                              tab = i;
                              pending = null;
                            }),
                          ),
                          const SizedBox(height: 10),
                          Expanded(
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                minWidth: double.infinity,
                              ),
                              child: Panel(
                                child: LayoutBuilder(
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
                                                    if (tab == 0)
                                                      PodHeader(
                                                        podName: s.pod.name,
                                                        connection: connection,
                                                        sideName:
                                                            names[selected],
                                                        enabled: side.enabled,
                                                        powerKnown:
                                                            reading.power !=
                                                            null,
                                                        onPower:
                                                            writable &&
                                                                pending == null
                                                            ? power
                                                            : null,
                                                      ),
                                                    if (tab == 0)
                                                      const SizedBox(
                                                        height: 16,
                                                      ),
                                                    if ((tab == 0 ||
                                                            historyTab) &&
                                                        names.length > 1)
                                                      SideSelector(
                                                        names: names,
                                                        selected: selected,
                                                        onSelect:
                                                            pending != null ||
                                                                session?.busy ==
                                                                    true
                                                            ? null
                                                            : (i) => setState(
                                                                () {
                                                                  selected = i;
                                                                  selectedName =
                                                                      names[i];
                                                                },
                                                              ),
                                                      ),
                                                    if (historyTab)
                                                      const SizedBox(height: 4),
                                                    switch (tab) {
                                                      0 => ControlsTab(
                                                        hasTarget:
                                                            reading.target !=
                                                            null,
                                                        side: side,
                                                        current: current,
                                                        unit: settings.unit,
                                                        onFinish:
                                                            settings
                                                                .confirmTemperature
                                                            ? null
                                                            : finishLevel,
                                                        onChange: !writable
                                                            ? null
                                                            : changeLevel,
                                                      ),
                                                      1 => StatusTab(
                                                        session: s,
                                                      ),
                                                      2 || 3 => SessionsTab(
                                                        key: ValueKey(
                                                          reading.historyKey,
                                                        ),
                                                        session: s,
                                                        charts: tab == 2,
                                                        onActivity: activity,
                                                        prefs:
                                                            settings.chartPrefs,
                                                        savePrefs:
                                                            settings.save,
                                                        fahrenheit:
                                                            settings.unit !=
                                                            "°C",
                                                        reading: reading,
                                                      ),
                                                      _ => SettingsTab(
                                                        settings: settings,
                                                        storage: widget.storage,
                                                        busy: s.busy,
                                                        onSignOut: signOut,
                                                        customIdle: customIdle,
                                                        onCustomIdle: (v) =>
                                                            setState(
                                                              () => customIdle =
                                                                  v,
                                                            ),
                                                        onIdle: changeIdle,
                                                      ),
                                                    },
                                                    const SizedBox(height: 10),
                                                  ],
                                                ),
                                                Column(
                                                  children: [
                                                    ControlFeedback(
                                                      session: s,
                                                      sideName: names[selected],
                                                      pending: pending,
                                                      confirmTemperature: settings
                                                          .confirmTemperature,
                                                      writable: writable,
                                                      onCancel: () => setState(
                                                        () => pending = null,
                                                      ),
                                                      onApply: () {
                                                        final level = pending!;
                                                        setState(
                                                          () => pending = null,
                                                        );
                                                        s.change(
                                                          reading,
                                                          level: level,
                                                        );
                                                      },
                                                    ),
                                                    if (tab == 4) ...[
                                                      const Divider(height: 1),
                                                      const SettingsFooter(),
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
}
