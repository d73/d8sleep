import 'package:material_ui/material_ui.dart';

import '../models/chart_preferences.dart';
import '../models/night.dart';
import '../widgets/session_charts.dart';

class ChartsTab extends StatelessWidget {
  const ChartsTab({
    super.key,
    required this.night,
    required this.series,
    required this.prefs,
    required this.openPalette,
    required this.change,
  });
  final ValueChanged<VoidCallback> change;
  final Night night;
  final List<Series> series;
  final ChartPrefs prefs;
  final VoidCallback openPalette;

  @override
  Widget build(BuildContext context) {
    final lines = series
        .where((s) => prefs.active.contains(s.key) && s.points.isNotEmpty)
        .toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Session over time',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            IconButton(
              tooltip: 'Chart colors and order',
              onPressed: openPalette,
              icon: const Icon(Icons.tune),
            ),
          ],
        ),

        Wrap(
          spacing: 6,
          children: [
            for (final s in series)
              FilterChip(
                avatar: Icon(Icons.circle, size: 12, color: prefs.color(s.key)),
                label: Text(metrics[s.key]!.$1),
                showCheckmark: false,
                selected: prefs.active.contains(s.key),
                onSelected: (value) => change(
                  () => value
                      ? prefs.active.add(s.key)
                      : prefs.active.remove(s.key),
                ),
              ),
          ],
        ),
        if (lines.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Text(
              prefs.active.isEmpty
                  ? 'Choose an indicator above.'
                  : 'No samples for the selected indicators in this session.',
            ),
          )
        else
          Timeline(
            key: ValueKey((night, lines.map((s) => s.key).join())),
            series: lines,
            prefs: prefs,
          ),
      ],
    );
  }
}
