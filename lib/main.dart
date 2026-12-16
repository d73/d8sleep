import 'package:material_ui/material_ui.dart';

import 'side_settings.dart';

void main() => runApp(const SleepApp());

const _mint = Color(0xff83e5cd);
const _muted = Color(0xffafbdcf);

class SleepApp extends StatelessWidget {
  const SleepApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'd8sleep',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      brightness: Brightness.dark,
      colorSchemeSeed: _mint,
      scaffoldBackgroundColor: const Color(0xff0c1421),
    ),
    home: const Dashboard(),
  );
}

class Dashboard extends StatefulWidget {
  const Dashboard({super.key});

  @override
  State<Dashboard> createState() => _DashboardState();
}

class _DashboardState extends State<Dashboard> {
  final sides = [
    const SideSettings(level: -3, enabled: true),
    const SideSettings(level: 2, enabled: true),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 880),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Wrap(
                    spacing: 16,
                    runSpacing: 12,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.nights_stay_rounded,
                            color: _mint,
                            size: 28,
                          ),
                          SizedBox(width: 10),
                          Text(
                            'd8sleep',
                            style: TextStyle(
                              fontSize: 23,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                      Chip(
                        label: Text('Demo mode'),
                        visualDensity: VisualDensity.compact,
                      ),
                    ],
                  ),
                  const SizedBox(height: 36),
                  const Text(
                    'Bed temperature',
                    style: TextStyle(
                      fontSize: 30,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.7,
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Try each side independently. Changes stay on this screen and won’t reach your Pod.',
                    style: TextStyle(color: _muted, fontSize: 15),
                  ),
                  const SizedBox(height: 24),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final width = constraints.maxWidth;
                      final wide =
                          width >= 660 &&
                          MediaQuery.textScalerOf(context).scale(16) <= 21;
                      return Wrap(
                        spacing: 20,
                        runSpacing: 20,
                        children: [
                          for (var i = 0; i < sides.length; i++)
                            SizedBox(
                              width: wide ? (width - 20) / 2 : width,
                              child: SideCard(
                                name: i == 0 ? 'Left' : 'Right',
                                settings: sides[i],
                                onChanged: (value) =>
                                    setState(() => sides[i] = value),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 22),
                  const Text(
                    'Levels range from −10 to +10. Zero is neutral.',
                    style: TextStyle(color: _muted),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class SideCard extends StatelessWidget {
  const SideCard({
    super.key,
    required this.name,
    required this.settings,
    required this.onChanged,
  });
  final String name;
  final SideSettings settings;
  final ValueChanged<SideSettings> onChanged;

  @override
  Widget build(BuildContext context) {
    final level = settings.level;
    final active = settings.enabled;
    final color = !active
        ? _muted
        : level < 0
        ? const Color(0xff86caff)
        : level > 0
        ? const Color(0xffffaf87)
        : _mint;
    final status = !active
        ? 'Off'
        : level < 0
        ? 'Cooling'
        : level > 0
        ? 'Warming'
        : 'Neutral';
    final label = level > 0 ? '+$level' : '$level';
    Widget step(int delta, IconData icon, String hint) => IconButton.outlined(
      tooltip: '$hint $name side',
      onPressed:
          active &&
              level + delta >= SideSettings.minimum &&
              level + delta <= SideSettings.maximum
          ? () => onChanged(settings.withLevel(level + delta))
          : null,
      icon: Icon(icon),
      style: IconButton.styleFrom(
        minimumSize: const Size.square(48),
        foregroundColor: color,
      ),
    );

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(26),
        border: Border.all(color: color.withValues(alpha: 0.22)),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.alphaBlend(
              color.withValues(alpha: 0.12),
              const Color(0xff131e30),
            ),
            const Color(0xff121d2d),
          ],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '$name side',
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Semantics(
                  label: '$name side power',
                  child: Switch(
                    value: active,
                    activeTrackColor: color,
                    onChanged: (_) => onChanged(settings.toggle()),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                step(-1, Icons.remove_rounded, 'Decrease'),
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      active ? label : '—',
                      style: TextStyle(
                        color: color,
                        fontSize: 68,
                        height: 1.2,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
                step(1, Icons.add_rounded, 'Increase'),
              ],
            ),
            Text(status, style: TextStyle(color: color, fontSize: 16)),
            const SizedBox(height: 18),
            Semantics(
              label: '$name side level',
              child: Slider(
                min: SideSettings.minimum.toDouble(),
                max: SideSettings.maximum.toDouble(),
                divisions: SideSettings.maximum - SideSettings.minimum,
                value: level.toDouble(),
                activeColor: color,
                label: label,
                onChanged: active
                    ? (value) => onChanged(settings.withLevel(value.round()))
                    : null,
              ),
            ),
            const Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Icon(Icons.ac_unit_rounded, color: _muted, size: 20),
                Icon(Icons.wb_sunny_outlined, color: _muted, size: 20),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
