import 'dart:math' as math;
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:material_ui/material_ui.dart';
import '../models/night.dart';

const metrics = {
  'heartRate': ('Heart Rate', 'HR', 'bpm'),
  'hrv': ('HRV', 'HRV', 'ms'),
  'tempBedC': ('Bed Temp', 'Bed', '°C'),
  'respiratoryRate': ('Resp Rate', 'Resp', '/min'),
  'tempRoomC': ('Room Temp', 'Room', '°C'),
};
const stages = {
  'deep': 'Deep',
  'rem': 'REM',
  'light': 'Light',
  'awake': 'Awake',
};
const defaults = {
  'heartRate': 0xffe57373,
  'hrv': 0xff64b5f6,
  'tempBedC': 0xffffb74d,
  'respiratoryRate': 0xff4db6ac,
  'tempRoomC': 0xff9575cd,
  'deep': 0xff5c6bc0,
  'rem': 0xffba68c8,
  'light': 0xff4fc3f7,
  'awake': 0xffffb74d,
};

class ChartPrefs {
  final colors = {...defaults};
  final active = metrics.keys.toSet();
  final order = metrics.keys.toList();
  Color color(String key) => Color(colors[key] ?? 0);
  void resetCharts() {
    for (final key in metrics.keys) {
      colors[key] = defaults[key]!;
    }
    order
      ..clear()
      ..addAll(metrics.keys);
    active
      ..clear()
      ..addAll(metrics.keys);
  }

  void resetStages() {
    for (final key in stages.keys) {
      colors[key] = defaults[key]!;
    }
  }

  void load(dynamic data) {
    if (data is! Map) return;
    for (final key in colors.keys.toList()) {
      final group = data[stages.containsKey(key) ? 'stageColors' : 'colors'];
      final value = group is Map ? group[key] : null;
      if (value is String && RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(value)) {
        colors[key] = 0xff000000 | int.parse(value.substring(1), radix: 16);
      }
    }
    Iterable<String> valid(List keys) =>
        keys.whereType<String>().where(metrics.containsKey);
    if (data['active'] case final List keys) {
      active
        ..clear()
        ..addAll(valid(keys));
    }
    if (data['order'] case final List keys) {
      order
        ..clear()
        ..addAll({...valid(keys), ...metrics.keys});
    }
  }

  Map<String, dynamic> toJson() {
    Map<String, String> palette(Iterable<String> keys) => {
      for (final k in keys) k: '#${colors[k]!.toRadixString(16).substring(2)}',
    };
    return {
      'active': active.toList(),
      'order': order,
      'colors': palette(metrics.keys),
      'stageColors': palette(stages.keys),
    };
  }
}

typedef Sample = ({int time, double value});

class Series {
  Series(this.key, this.points, this.fahrenheit);
  final String key;
  final List<Sample> points;
  final bool fahrenheit;
  String get unit =>
      fahrenheit && key.startsWith('temp') ? '°F' : metrics[key]!.$3;
  late final low = points.map((p) => p.value).reduce(math.min);
  late final high = points.map((p) => p.value).reduce(math.max);
  late final step = _medianStep();
  int _medianStep() {
    if (points.length < 2) return 0;
    final gaps = [
      for (var i = 1; i < points.length; i++)
        points[i].time - points[i - 1].time,
    ]..sort();
    return gaps[gaps.length ~/ 2];
  }

  bool split(int i) =>
      i == 0 ||
      i == points.length ||
      points[i].time - points[i - 1].time > math.max(1800000, 3 * step);
  bool get hasGap => points.asMap().keys.skip(1).any(split);
  Sample? nearest(int time) {
    if (points.isEmpty) return null;
    final p = points.reduce(
      (a, b) => (a.time - time).abs() <= (b.time - time).abs() ? a : b,
    );
    return (p.time - time).abs() <= math.max(600000, step * .6) ? p : null;
  }

  factory Series.read(Night night, String key, bool fahrenheit) {
    final data = night.interval['timeseries'];
    List<Sample> samples(String id) {
      final raw = data is Map ? data[id] : null;
      final result = <Sample>[];
      if (raw is! List) return result;
      for (final pair in raw) {
        if (pair is! List || pair.length < 2 || pair.first is! String) continue;
        final t = DateTime.tryParse(pair.first);
        final v = pair[1];
        if (t == null || v is! num || !v.isFinite) continue;
        result.add((
          time: t.millisecondsSinceEpoch,
          value: fahrenheit && id.startsWith('temp')
              ? v * 1.8 + 32
              : v.toDouble(),
        ));
      }
      return result..sort((a, b) => a.time.compareTo(b.time));
    }

    var points = samples(key);
    if (key == 'respiratoryRate') {
      final alternate = samples('nemeanRespiratoryRate');
      if (alternate.length > points.length) points = alternate;
    }
    return Series(key, points, fahrenheit);
  }
}

class Timeline extends StatefulWidget {
  const Timeline({super.key, required this.series, required this.prefs});
  final List<Series> series;
  final ChartPrefs prefs;
  @override
  State<Timeline> createState() => _TimelineState();
}

class _TimelineState extends State<Timeline> {
  final focus = FocusNode();
  int? cursor;
  double plotHeight = 180;

  // The panel scrolls on small displays. Measure the actual wrapped chips,
  // selector and caption so the plot fills the rest of the viewport.
  void fitPlot(Duration _) {
    if (!mounted) return;
    final box = context.findRenderObject() as RenderBox;
    final viewport = RenderAbstractViewport.of(box);
    final position = Scrollable.of(context).position;
    final top = viewport.getOffsetToReveal(box, 0).offset;
    final caption = box.size.height - plotHeight;
    // Leave the panel's bottom padding and space for a second readout line.
    final available =
        position.viewportDimension -
        top -
        caption -
        22 -
        (cursor == null ? 18 : 0);
    final height = math.max(130.0, available.floorToDouble());
    if ((height - plotHeight).abs() >= 1) setState(() => plotHeight = height);
  }

  @override
  void dispose() {
    focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    MediaQuery.sizeOf(context);
    WidgetsBinding.instance.addPostFrameCallback(fitPlot);
    final lines = widget.series;
    final times = {
      for (final line in lines)
        for (final p in line.points) p.time,
    }.toList()..sort();
    final left = lines.length == 1 ? 44.0 : 8.0;
    final selected = cursor;
    final scheme = Theme.of(context).colorScheme;
    DateTime date(int t) => DateTime.fromMillisecondsSinceEpoch(t);
    String clock(int t) => TimeOfDay.fromDateTime(date(t)).format(context);
    String value(Series s) {
      final p = s.nearest(selected!);
      return p == null
          ? '—'
          : '${p.value.toStringAsFixed(s.key == 'heartRate' || s.key == 'hrv' ? 0 : 1)} ${s.unit}';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Focus(
          focusNode: focus,
          onKeyEvent: (_, event) {
            if (event is KeyUpEvent) return KeyEventResult.ignored;
            final i = selected == null ? -1 : times.indexOf(selected);
            final next = switch (event.logicalKey) {
              LogicalKeyboardKey.arrowLeft => i < 0 ? times.length - 1 : i - 1,
              LogicalKeyboardKey.arrowRight => i + 1,
              LogicalKeyboardKey.home => 0,
              LogicalKeyboardKey.end => times.length - 1,
              _ => null,
            };
            if (next == null) return KeyEventResult.ignored;
            setState(() => cursor = times[next.clamp(0, times.length - 1)]);
            return KeyEventResult.handled;
          },
          child: LayoutBuilder(
            builder: (context, c) {
              void inspect(Offset position) {
                final t =
                    times.first +
                    (times.last - times.first) *
                        (position.dx - left) /
                        math.max(1, c.maxWidth - left - 8);
                final hit = times.reduce(
                  (a, b) => (a - t).abs() < (b - t).abs() ? a : b,
                );
                if (hit != cursor) setState(() => cursor = hit);
              }

              return MouseRegion(
                cursor: SystemMouseCursors.precise,
                onHover: (e) => inspect(e.localPosition),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapDown: (e) {
                    focus.requestFocus();
                    inspect(e.localPosition);
                  },
                  onHorizontalDragUpdate: (e) => inspect(e.localPosition),
                  child: Semantics(
                    label:
                        'Session chart. Use left and right arrow keys to inspect readings.',
                    child: CustomPaint(
                      size: Size(c.maxWidth, plotHeight),
                      painter: _Plot(
                        lines,
                        widget.prefs,
                        scheme,
                        DefaultTextStyle.of(context).style,
                        left,
                        times.first,
                        times.last,
                        selected,
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(clock(times.first)),
            if (times.length > 1) Text(clock(times.last)),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          selected == null
              ? 'Hover, tap or use arrow keys to inspect readings.'
              : '${MaterialLocalizations.of(context).formatCompactDate(date(selected))} · ${clock(selected)}\n${lines.map((s) => "${metrics[s.key]!.$2} ${value(s)}").join(" · ")}',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        if (lines.length > 1)
          const Text(
            'Each indicator uses its own scale.',
            style: TextStyle(fontSize: 12),
          ),
        if (lines.any((s) => s.hasGap))
          const Text(
            'Long gaps in readings are left blank.',
            style: TextStyle(fontSize: 12),
          ),
      ],
    );
  }
}

class _Plot extends CustomPainter {
  _Plot(
    this.lines,
    this.prefs,
    this.scheme,
    this.axisStyle,
    this.left,
    this.first,
    this.last,
    this.cursor,
  );
  final List<Series> lines;
  final ChartPrefs prefs;
  final ColorScheme scheme;
  final TextStyle axisStyle;
  final double left;
  final int first, last;
  final int? cursor;
  @override
  void paint(Canvas canvas, Size size) {
    final span = size.width - left - 8;
    final height = size.height - 24;
    double x(int t) =>
        left + span * (first == last ? 0.5 : (t - first) / (last - first));
    final grid = Paint()..color = scheme.outline;
    for (final f in [0.0, .5, 1.0]) {
      final y = 12 + height * f;
      canvas.drawLine(Offset(left, y), Offset(left + span, y), grid);
    }
    if (cursor != null) {
      final cx = x(cursor!);
      canvas.drawLine(
        Offset(cx, 12),
        Offset(cx, 12 + height),
        grid..color = scheme.onSurfaceVariant,
      );
    }
    for (final s in lines) {
      final pad = lines.length > 1
          ? 0.0
          : math.max(
              (s.high - s.low) * .1,
              s.key == 'heartRate' || s.key == 'hrv' ? 5.0 : .5,
            );
      final range = s.high - s.low + pad * 2;
      Offset at(Sample p) => Offset(
        x(p.time),
        12 + height * (range == 0 ? 0.5 : (s.high + pad - p.value) / range),
      );
      if (lines.length == 1) {
        for (final f in [0.0, .5, 1.0]) {
          final label = TextPainter(
            textDirection: TextDirection.ltr,
            text: TextSpan(
              text: (s.high + pad - range * f).toStringAsFixed(
                range < 10 ? 1 : 0,
              ),
              style: axisStyle.copyWith(
                fontSize: 11,
                color: scheme.onSurfaceVariant,
              ),
            ),
          )..layout();
          label.paint(
            canvas,
            Offset(left - label.width - 6, 12 + height * f - label.height / 2),
          );
          label.dispose();
        }
      }
      final paint = Paint()
        ..color = prefs.color(s.key)
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.round;
      final path = Path();
      for (var i = 0; i < s.points.length; i++) {
        final p = at(s.points[i]);
        if (s.split(i)) {
          path.moveTo(p.dx, p.dy);
        } else {
          path.lineTo(p.dx, p.dy);
        }
        if (s.points.length <= 40 || (s.split(i) && s.split(i + 1))) {
          canvas.drawCircle(p, 2.2, paint);
        }
      }
      canvas.drawPath(path, paint..style = PaintingStyle.stroke);
      if (cursor != null) {
        final hit = s.nearest(cursor!);
        if (hit != null) {
          canvas.drawCircle(at(hit), 4, paint..style = PaintingStyle.fill);
        }
      }
    }
  }

  @override
  bool shouldRepaint(_Plot oldDelegate) => true;
}
