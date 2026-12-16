import 'package:material_ui/material_ui.dart';

import 'eight_api.dart';
import 'history.dart';
import 'pod_session.dart';

class SessionsTab extends StatefulWidget {
  const SessionsTab({super.key, required this.session, required this.reading});
  final PodSession session;
  final Reading reading;

  @override
  State<SessionsTab> createState() => _SessionsTabState();
}

class _SessionsTabState extends State<SessionsTab> {
  late Future<({List<Night> nights, String? warning})> result = widget.session
      .history(widget.reading);
  int index = 0;
  String duration(num? seconds) {
    if (seconds == null) return '—';
    final minutes = (seconds / 60).round();
    return minutes < 60 ? '${minutes}m' : '${minutes ~/ 60}h ${minutes % 60}m';
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: result,
    builder: (ctx, snapshot) {
      final data = snapshot.data;
      final loading = snapshot.connectionState == ConnectionState.waiting;
      final nights = data?.nights ?? const <Night>[];
      return Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Sessions · ${widget.reading.name}',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              IconButton(
                tooltip: 'Refresh sessions',
                icon: const Icon(Icons.refresh),
                onPressed: loading
                    ? null
                    : () => setState(() {
                        index = 0;
                        result = widget.session.history(widget.reading);
                      }),
              ),
            ],
          ),
          if (loading) const LinearProgressIndicator(),
          if (snapshot.hasError) const Text('Session history unavailable.'),
          if (data?.warning != null) Text(data!.warning!),
          if (!loading && data != null && nights.isEmpty)
            const Text('No sessions found for this side.'),
          if (!loading && nights.isNotEmpty) ...[
            Row(
              children: [
                IconButton(
                  tooltip: 'Older session',
                  onPressed: index + 1 < nights.length
                      ? () => setState(() => index++)
                      : null,
                  icon: const Icon(Icons.chevron_left),
                ),
                Expanded(
                  child: DropdownButton<int>(
                    isExpanded: true,
                    value: index,
                    menuMaxHeight: 360,
                    itemHeight: null,
                    items: [
                      for (var i = 0; i < nights.length; i++)
                        DropdownMenuItem(
                          value: i,
                          child: Text(
                            label(nights[i]),
                            style: const TextStyle(fontSize: 14),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (value) => setState(() => index = value!),
                  ),
                ),
                IconButton(
                  tooltip: 'Newer session',
                  onPressed: index > 0 ? () => setState(() => index--) : null,
                  icon: const Icon(Icons.chevron_right),
                ),
              ],
            ),
            Text(
              '${index + 1} of ${nights.length}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            summary(nights[index]),
          ],
        ],
      );
    },
  );

  String label(Night night) {
    final start = night.start.toLocal();
    return '${MaterialLocalizations.of(context).formatCompactDate(start)} · ${TimeOfDay.fromDateTime(start).format(context)}';
  }

  Widget summary(Night night) {
    final scheme = Theme.of(context).colorScheme;
    final stages = [
      ('Deep', night.duration('deepDuration'), const Color(0xff5c6bc0)),
      ('REM', night.duration('remDuration'), const Color(0xffba68c8)),
      ('Light', night.duration('lightDuration'), const Color(0xff4fc3f7)),
      ('Awake', night.duration('awakeDuration'), const Color(0xffffb74d)),
    ];
    final score = night.score;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          margin: const EdgeInsets.symmetric(vertical: 14),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: scheme.surfaceContainer,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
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
              if (stages.any((s) => (s.$2 ?? 0) > 0)) ...[
                const SizedBox(height: 20),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Row(
                    children: [
                      for (final s in stages)
                        if ((s.$2 ?? 0) > 0)
                          Expanded(
                            flex: s.$2!.ceil(),
                            child: Container(height: 10, color: s.$3),
                          ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 14,
                  runSpacing: 8,
                  children: [
                    for (final s in stages)
                      if (s.$2 != null)
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.circle, color: s.$3, size: 9),
                            const SizedBox(width: 5),
                            Text('${s.$1} ${duration(s.$2)}'),
                          ],
                        ),
                  ],
                ),
              ],
            ],
          ),
        ),
        Text(
          'Nightly average · min–max',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        for (final metric in const [
          ('heartRate', 'Heart rate', 'bpm'),
          ('hrv', 'HRV', 'ms'),
          ('respiratoryRate', 'Breathing', '/min'),
          ('tempBedC', 'Bed', '°C'),
          ('tempRoomC', 'Room', '°C'),
        ])
          metricRow(night, metric),
      ],
    );
  }

  Widget metricRow(Night night, (String, String, String) metric) {
    var samples = night.values(metric.$1);
    if (metric.$1 == 'respiratoryRate') {
      final hourly = night.values('nemeanRespiratoryRate');
      if (hourly.length > samples.length) samples = hourly;
    }
    if (samples.isEmpty) return const SizedBox.shrink();
    samples.sort();
    final average = samples.fold<double>(0, (v, n) => v + n) / samples.length;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        spacing: 10,
        children: [
          Text(metric.$2),
          Text(
            '${average.toStringAsFixed(1)} ${metric.$3}   ${samples.first.toStringAsFixed(1)}–${samples.last.toStringAsFixed(1)}',
          ),
        ],
      ),
    );
  }
}
