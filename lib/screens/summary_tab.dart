import 'package:material_ui/material_ui.dart';

import '../models/chart_preferences.dart';
import '../models/night.dart';
import '../widgets/session_charts.dart';

class SummaryTab extends StatelessWidget {
  const SummaryTab({
    super.key,
    required this.night,
    required this.series,
    required this.prefs,
    required this.openPalette,
  });
  final Night night;
  final List<Series> series;
  final ChartPrefs prefs;
  final VoidCallback openPalette;
  String duration(num? seconds) {
    if (seconds == null) return '—';
    final minutes = (seconds / 60).round();
    return minutes < 60 ? '${minutes}m' : '${minutes ~/ 60}h ${minutes % 60}m';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final score = night.score;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          margin: const EdgeInsets.symmetric(vertical: 8),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: scheme.surfaceContainer,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Wrap(
                      spacing: 18,
                      runSpacing: 10,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Semantics(
                          label: 'Sleep score',
                          child: SizedBox.square(
                            dimension: 66,
                            child: Stack(
                              alignment: Alignment.center,
                              children: [
                                Positioned.fill(
                                  child: CircularProgressIndicator(
                                    value: ((score ?? 0) / 100).clamp(0.0, 1.0),
                                    backgroundColor: scheme.outline,
                                    color: scheme.primary,
                                    strokeWidth: 6,
                                  ),
                                ),
                                Text(
                                  score?.round().toString() ?? '—',
                                  style: Theme.of(context).textTheme.titleLarge,
                                ),
                              ],
                            ),
                          ),
                        ),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              duration(night.duration('sleepDuration')),
                              style: Theme.of(context).textTheme.headlineSmall,
                            ),
                            Text(
                              night.interval['incomplete'] == true
                                  ? 'Asleep · incomplete'
                                  : 'Asleep',
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Sleep stage colors',
                    onPressed: openPalette,
                    icon: const Icon(Icons.tune),
                  ),
                ],
              ),
              stageSummary(night),
            ],
          ),
        ),
        Text(
          'Nightly average · min–max',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        if (series.every((s) => s.points.isEmpty))
          const Text('No readings for this session.'),
        for (final s in series)
          if (s.points.isNotEmpty) metricRow(s),
      ],
    );
  }

  Widget stageSummary(Night night) {
    final raw = night.interval['stages'];
    final blocks = <(String, num)>[];
    final totals = <String, num>{};
    if (raw is List) {
      for (final b in raw) {
        if (b is! Map) continue;
        final key = b['stage'], seconds = b['duration'];
        if (key is! String ||
            seconds is! num ||
            !seconds.isFinite ||
            seconds <= 0) {
          continue;
        }
        blocks.add((key, seconds));
        if (stages.containsKey(key)) totals[key] = (totals[key] ?? 0) + seconds;
      }
    }
    if (totals.isEmpty) {
      for (final key in stages.keys) {
        final seconds = night.duration('${key}Duration');
        if (seconds != null && seconds > 0) totals[key] = seconds;
      }
    }
    final total = totals.values.fold<num>(0, (a, b) => a + b);
    if (total == 0) return const Text('No sleep stages for this night.');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (blocks.isNotEmpty) ...[
          const SizedBox(height: 18),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: Row(
              key: const ValueKey('sleep-stages'),
              children: [
                for (final b in blocks)
                  Expanded(
                    flex: b.$2.ceil(),
                    child: Container(height: 16, color: prefs.color(b.$1)),
                  ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 12),
        Wrap(
          spacing: 14,
          runSpacing: 8,
          children: [
            for (final k in stages.keys)
              if (totals.containsKey(k))
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.circle, color: prefs.color(k), size: 9),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        '${stages[k]} ${duration(totals[k])} · ${(totals[k]! * 100 / total).round()}%',
                      ),
                    ),
                  ],
                ),
          ],
        ),
      ],
    );
  }

  Widget metricRow(Series s) {
    final average =
        s.points.fold<double>(0, (sum, p) => sum + p.value) / s.points.length;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        spacing: 10,
        children: [
          Text(metrics[s.key]!.$1),
          Text(
            '${average.toStringAsFixed(1)} ${s.unit}   ${s.low.toStringAsFixed(1)}–${s.high.toStringAsFixed(1)}',
          ),
        ],
      ),
    );
  }
}
