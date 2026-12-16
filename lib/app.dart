import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import 'screens/dashboard.dart';
import 'services/app_settings.dart';
import 'services/auth_service.dart';
import 'services/eight_api.dart';
import 'services/history_store.dart';
import 'services/login_store.dart';
import 'services/storage.dart';

class SleepApp extends StatefulWidget {
  const SleepApp({
    super.key,
    this.clientFactory,
    this.loginStore,
    this.settings,
    this.storage = Storage.none,
  });
  final LoginStore? loginStore;
  final Storage storage;
  final AppSettings? settings;
  final http.Client Function()? clientFactory;
  @override
  State<SleepApp> createState() => _SleepAppState();
}

class _SleepAppState extends State<SleepApp> {
  late final loginStore =
      widget.loginStore ?? LoginStore(widget.storage.folder);
  AuthService createAuth() => AuthService(
    EightApi(widget.clientFactory?.call() ?? http.Client()),
    loginStore,
    HistoryStore(widget.storage),
  );

  late final settings =
      widget.settings ?? AppSettings(widget.storage.configFile);

  @override
  void dispose() {
    if (widget.settings == null) settings.dispose();
    super.dispose();
  }

  ThemeData appTheme(bool day) {
    final accent = settings.accent;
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
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) => MaterialApp(
        title: 'd8sleep',
        debugShowCheckedModeBanner: false,
        themeMode: settings.themeMode,
        theme: appTheme(true),
        darkTheme: appTheme(false),
        home: Dashboard(
          loginStore: loginStore,
          createAuth: createAuth,
          settings: settings,
          storage: widget.storage,
        ),
      ),
    );
  }
}
