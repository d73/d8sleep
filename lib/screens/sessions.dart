import 'package:material_ui/material_ui.dart';

import '../models/night.dart';
import '../models/pod.dart';
import '../widgets/session_charts.dart';
import '../services/pod_session.dart';

class SessionsTab extends StatefulWidget {
  const SessionsTab({
    super.key,
    required this.session,
    required this.reading,
    required this.prefs,
    required this.charts,
    required this.fahrenheit,
    required this.savePrefs,
    required this.onActivity,
  });
  final ChartPrefs prefs;
  final bool charts, fahrenheit;
  final VoidCallback savePrefs, onActivity;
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
      final header = Row(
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
      );
      final ready = !loading && nights.isNotEmpty;
      final picker = !ready
          ? const SizedBox.shrink()
          : Row(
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
            );
      final count = !ready
          ? const SizedBox.shrink()
          : Text(
              '${index + 1} of ${nights.length}',
              style: Theme.of(context).textTheme.bodySmall,
            );
      return Column(
        children: [
          LayoutBuilder(
            builder: (context, size) {
              if (!ready) return header;
              if (size.maxWidth >= 540 &&
                  MediaQuery.textScalerOf(context).scale(14) <= 16) {
                return Row(
                  children: [
                    Expanded(flex: 4, child: header),
                    Expanded(flex: 6, child: picker),
                    count,
                  ],
                );
              }
              return Column(children: [header, picker, count]);
            },
          ),
          if (loading) const LinearProgressIndicator(),
          if (snapshot.hasError) const Text('Session history unavailable.'),
          if (data?.warning != null) Text(data!.warning!),
          if (!loading && data != null && nights.isEmpty)
            const Text('No sessions found for this side.'),
          if (!loading && nights.isNotEmpty) ...[summary(nights[index])],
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
    final series = [
      for (final k in widget.prefs.order)
        Series.read(night, k, widget.fahrenheit),
    ];
    if (widget.charts) return sessionChart(night, series);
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

  Widget sessionChart(Night night, List<Series> series) {
    final prefs = widget.prefs;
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

  void openPalette() {
    showDialog<void>(
      context: context,
      barrierColor: Colors.black26,
      builder: (dialogContext) => Listener(
        onPointerDown: (_) => widget.onActivity(),
        onPointerSignal: (_) => widget.onActivity(),
        child: Dialog(
          alignment: Alignment.topCenter,
          insetPadding: const EdgeInsets.all(12),
          constraints: const BoxConstraints(maxWidth: 360),
          child: StatefulBuilder(
            builder: (context, rebuild) {
              void update(VoidCallback action) {
                if (!mounted) return;
                change(action);
                rebuild(() {});
              }

              return SingleChildScrollView(
                primary: false,
                padding: const EdgeInsets.fromLTRB(14, 6, 14, 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            widget.charts
                                ? 'Chart colors and order'
                                : 'Sleep stage colors',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                        IconButton(
                          tooltip: widget.charts
                              ? 'Reset chart defaults'
                              : 'Reset sleep stage colors',
                          icon: const Icon(Icons.restore),
                          onPressed: () => update(
                            widget.charts
                                ? widget.prefs.resetCharts
                                : widget.prefs.resetStages,
                          ),
                        ),
                        IconButton(
                          tooltip: widget.charts
                              ? 'Close chart editor'
                              : 'Close sleep stage editor',
                          icon: const Icon(Icons.close),
                          onPressed: () => Navigator.pop(dialogContext),
                        ),
                      ],
                    ),
                    const Divider(height: 1),
                    palette(update),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  void change(VoidCallback action) {
    setState(action);
    widget.savePrefs();
  }

  Widget palette(void Function(VoidCallback) update) {
    final prefs = widget.prefs;
    final order = prefs.order;
    Widget move(int i, int delta) => IconButton(
      tooltip: delta < 0 ? 'Move up' : 'Move down',
      icon: Icon(
        delta < 0 ? Icons.arrow_upward : Icons.arrow_downward,
        size: 17,
      ),
      onPressed: i + delta < 0 || i + delta >= order.length
          ? null
          : () => update(() {
              final item = order.removeAt(i);
              order.insert(i + delta, item);
            }),
    );
    Widget item(String k) => Row(
      children: [
        PopupMenuButton<int>(
          tooltip: 'Choose color',
          icon: Icon(Icons.circle, color: prefs.color(k)),
          onSelected: (color) => update(() => prefs.colors[k] = color),
          itemBuilder: (_) => [
            for (final color in {
              ...defaults.values,
              0xff81c784,
              0xffec407a,
              0xff26c6da,
            })
              PopupMenuItem(
                value: color,
                height: 34,
                child: Container(height: 20, color: Color(color)),
              ),
          ],
        ),
        Expanded(child: Text(metrics[k]?.$1 ?? stages[k]!)),
        if (order.contains(k)) ...[
          move(order.indexOf(k), -1),
          move(order.indexOf(k), 1),
        ],
      ],
    );
    final keys = widget.charts ? order : stages.keys;
    return Theme(
      data: Theme.of(context).copyWith(
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      child: Column(children: [for (final k in keys) item(k)]),
    );
  }

  Widget stageSummary(Night night) {
    final prefs = widget.prefs;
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
