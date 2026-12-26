import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';

import '../controllers/dashboard_controller.dart';
import '../models/side_settings.dart';
import '../services/app_settings.dart';
import '../services/auth_service.dart';
import '../services/login_store.dart';
import '../services/pod_session.dart';
import '../services/storage.dart';
import '../widgets/dashboard_chrome.dart';
import '../widgets/pod_header.dart';
import '../widgets/theme_helpers.dart';
import 'controls_tab.dart';
import 'sessions.dart';
import 'settings_tab.dart';
import 'sign_in.dart';
import 'status_tab.dart';

class Dashboard extends StatefulWidget {
  final LoginStore loginStore;
  final AuthService Function() createAuth;
  const Dashboard({
    required this.loginStore,
    super.key,
    required this.createAuth,
    required this.settings,
    required this.storage,
  });
  final AppSettings settings;
  final Storage storage;
  @override
  State<Dashboard> createState() => _DashboardState();
}

class _DashboardState extends State<Dashboard> {
  int tab = 0;
  bool customIdle = false;
  AppSettings get settings => widget.settings;
  late final controller = DashboardController(
    settings,
    widget.loginStore,
    pollingAllowed: () =>
        defaultTargetPlatform == TargetPlatform.windows ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
    dismissDialogs: () =>
        Navigator.of(context).popUntil((route) => route.isFirst),
    onClearFailure: () => ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Could not remove saved session. Automatic sign-in disabled.',
        ),
      ),
    ),
  );

  @override
  void initState() {
    super.initState();
    controller.addListener(refresh);
  }

  void refresh() {
    setState(() {
      if (controller.session == null) {
        tab = 0;
        customIdle = false;
      }
    });
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  Future<bool> confirmPower(String side, String pod, bool next) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Turn $side ${next ? "on" : "off"}?'),
        content: Text(
          'This changes $pod.${next ? " Smart mode will start." : ""}',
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

    return ok == true;
  }

  @override
  Widget build(BuildContext context) {
    final s = controller.session;
    if (s == null) {
      if (controller.signingOut) {
        return const Scaffold(body: Center(child: CircularProgressIndicator()));
      }
      return SignInPage(
        createAuth: widget.createAuth,
        restore: controller.restore,
        storage: widget.storage,
        idleSignedOut: controller.idleSignedOut,
        stay: settings.stayLoggedIn,
        onStay: settings.setStayLoggedIn,
        onConnected: controller.connected,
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
    void selectTab(int i) {
      tab = i;
      controller.preview(null);
    }

    return Listener(
      onPointerDown: (_) => controller.activity(),
      onPointerSignal: (_) => controller.activity(),
      child: Focus(
        onKeyEvent: (_, event) {
          controller.activity();
          return KeyEventResult.ignored;
        },
        child: Scaffold(
          bottomNavigationBar: settings.isAndroid
              ? SafeArea(
                  top: false,
                  child: Row(
                    children: [
                      for (var i = 0; i < labels.length; i++)
                        Expanded(
                          child: Semantics(
                            selected: tab == i,
                            child: TextButton(
                              style: TextButton.styleFrom(
                                padding: EdgeInsets.symmetric(
                                  vertical: settings.tabTitles.length == 2
                                      ? 8
                                      : 16,
                                ),
                                foregroundColor: tab == i
                                    ? context.colors.primary
                                    : context.colors.onSurfaceVariant,
                              ),
                              onPressed: () => selectTab(i),
                              child: dashboardTabTitle(
                                i,
                                i == 0 ? 'Controls' : labels[i],
                                settings.tabTitles,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                )
              : null,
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
                          if (!settings.isAndroid) ...[
                            DashboardTabs(
                              labels: labels,
                              titles: settings.tabTitles,
                              selected: tab,
                              onSelect: selectTab,
                            ),
                            const SizedBox(height: 10),
                          ],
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
                                            child: panel(
                                              s,
                                              historyTab,
                                              bounds.maxHeight,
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

  Widget panel(PodSession s, bool historyTab, double panelHeight) {
    final reading = controller.reading;
    final names = controller.names;
    final pending = controller.pending;
    final writable = controller.writable;
    final side = SideSettings(
      level: controller.displayedLevel ?? 0,
      enabled: reading.power == true,
    );
    final connection = s.error != null
        ? 'Stale'
        : s.pod.online == false
        ? 'Offline'
        : 'Live';
    return Column(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Column(
          children: [
            if (tab == 0) ...[
              PodHeader(
                podName: s.pod.name,
                connection: connection,
                sideName: reading.name,
                enabled: side.enabled,
                powerKnown: reading.power != null,
                onPower: writable && pending == null
                    ? () => s.togglePower(
                        reading,
                        confirm: settings.confirmPower
                            ? (next) =>
                                  confirmPower(reading.name, s.pod.name, next)
                            : null,
                      )
                    : null,
              ),
              const SizedBox(height: 16),
            ],
            if ((tab == 0 || historyTab) && names.length > 1)
              SideSelector(
                names: names,
                selected: controller.selected,
                onSelect: pending != null || s.busy
                    ? null
                    : controller.selectSide,
              ),
            if (historyTab) const SizedBox(height: 4),
            switch (tab) {
              0 => ControlsTab(
                extraGap: ((panelHeight - (names.length > 1 ? 550 : 500)) / 4)
                    .clamp(0.0, 90.0)
                    .toDouble(),
                hasTarget: reading.target != null,
                side: side,
                current: reading.current,
                unit: settings.unit,
                onFinish: settings.confirmTemperature ? null : controller.apply,
                onChange: writable ? controller.preview : null,
              ),
              1 => StatusTab(session: s),
              2 || 3 => SessionsTab(
                key: ValueKey(reading.historyKey),
                session: s,
                charts: tab == 2,
                onActivity: controller.activity,
                prefs: settings.chartPrefs,
                savePrefs: settings.save,
                fahrenheit: settings.unit != "°C",
                reading: reading,
              ),
              _ => SettingsTab(
                settings: settings,
                storage: widget.storage,
                busy: s.busy,
                onSignOut: controller.signOut,
                customIdle: customIdle,
                onCustomIdle: (v) => setState(() => customIdle = v),
                onIdle: controller.changeIdle,
              ),
            },
            const SizedBox(height: 10),
          ],
        ),
        Column(
          children: [
            ControlFeedback(
              session: s,
              sideName: reading.name,
              pending: pending,
              confirmTemperature: settings.confirmTemperature,
              writable: writable,
              onCancel: () => controller.preview(null),
              onApply: () => controller.apply(pending!),
            ),
            if (tab == 4) ...[const Divider(height: 1), const SettingsFooter()],
          ],
        ),
      ],
    );
  }
}
