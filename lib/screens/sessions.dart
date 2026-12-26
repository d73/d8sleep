import 'dart:io' show Platform;

import 'package:material_ui/material_ui.dart';

import '../models/chart_preferences.dart';
import '../models/night.dart';
import '../models/pod.dart';
import '../services/pod_session.dart';
import '../widgets/session_charts.dart';
import 'charts_tab.dart';
import 'summary_tab.dart';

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
          if (!loading && nights.isNotEmpty) ...[content(nights[index])],
        ],
      );
    },
  );

  String label(Night night) {
    final start = night.sleepStart;
    var end = night.sleepEnd;
    if (start != null && end != null && end.isBefore(start)) end = null;

    String twoDigits(int value) => value.toString().padLeft(2, '0');
    String time(DateTime? timestamp) {
      if (timestamp == null) return '—';
      final local = timestamp.toLocal();
      return '${twoDigits(local.hour)}:${twoDigits(local.minute)}';
    }

    final date = (start ?? night.start).toLocal();
    final day =
        '${twoDigits(date.month)}/${twoDigits(date.day)}/${twoDigits(date.year % 100)}';
    if (start == null && end == null) return '$day · Sleep times unavailable';
    return '$day ${time(start)} - ${time(end)}';
  }

  Widget content(Night night) {
    final series = [
      for (final k in widget.prefs.order)
        Series.read(night, k, widget.fahrenheit),
    ];
    return widget.charts
        ? ChartsTab(
            night: night,
            series: series,
            prefs: widget.prefs,
            openPalette: openPalette,
            change: change,
          )
        : SummaryTab(
            night: night,
            series: series,
            prefs: widget.prefs,
            openPalette: openPalette,
          );
  }

  void openPalette() {
    final compact = widget.charts && !Platform.isAndroid;
    showDialog<void>(
      context: context,
      barrierColor: Colors.black26,
      builder: (dialogContext) => Listener(
        onPointerDown: (_) => widget.onActivity(),
        onPointerSignal: (_) => widget.onActivity(),
        child: Dialog(
          alignment: Alignment.topCenter,
          insetPadding: compact
              ? const EdgeInsets.fromLTRB(12, 4, 12, 12)
              : const EdgeInsets.all(12),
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
                padding: compact
                    ? const EdgeInsets.fromLTRB(14, 2, 14, 4)
                    : const EdgeInsets.fromLTRB(14, 6, 14, 12),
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
}
