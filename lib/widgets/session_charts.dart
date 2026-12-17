import 'dart:math' as math;

import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/chart_preferences.dart';
import '../models/night.dart';

extension ChartColors on ChartPrefs {
  Color color(String key) => Color(colors[key] ?? 0);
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
  bool showGuide = false;
  double plotHeight = 180;

  void inspectTime(int time) {
    if (cursor == time && showGuide) return;
    setState(() {
      cursor = time;
      showGuide = true;
    });
  }

  // The panel scrolls on small displays. Measure the actual wrapped chips,
  // selector and caption so the plot fills the rest of the viewport.
  void fitPlot(Duration _) {
    if (!mounted) return;
    final box = context.findRenderObject() as RenderBox;
    final viewport = RenderAbstractViewport.of(box);
    final position = Scrollable.of(context).position;
    final top = viewport.getOffsetToReveal(box, 0).offset;
    final caption = box.size.height - plotHeight;
    // Leave the panel's bottom padding.
    final available = position.viewportDimension - top - caption - 22;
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
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    DateTime date(int t) => DateTime.fromMillisecondsSinceEpoch(t);
    String clock(int t) => TimeOfDay.fromDateTime(date(t)).format(context);
    String value(Series s, int time) {
      final p = s.nearest(time);
      return p == null
          ? '—'
          : '${p.value.toStringAsFixed(s.key == 'heartRate' || s.key == 'hrv' ? 0 : 1)} ${s.unit}';
    }

    String readout(int time) =>
        '${MaterialLocalizations.of(context).formatCompactDate(date(time))} · ${clock(time)}\n${lines.map((s) => "${metrics[s.key]!.$2} ${value(s, time)}").join(" · ")}';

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
            inspectTime(times[next.clamp(0, times.length - 1)]);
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
                inspectTime(hit);
              }

              return MouseRegion(
                cursor: SystemMouseCursors.precise,
                onEnter: (e) => inspect(e.localPosition),
                onHover: (e) => inspect(e.localPosition),
                onExit: (_) {
                  if (showGuide) setState(() => showGuide = false);
                },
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
                        showGuide ? selected : null,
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
        _Readout(
          style: theme.textTheme.bodyLarge!,
          color: selected == null ? scheme.onSurfaceVariant : scheme.onSurface,
          selected: selected,
          times: times,
          series: lines,
          format: readout,
        ),
        if (lines.any((s) => s.hasGap))
          Text(
            'Long gaps in readings are left blank.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }
}

class _Readout extends StatefulWidget {
  const _Readout({
    required this.style,
    required this.color,
    required this.selected,
    required this.times,
    required this.series,
    required this.format,
  });

  final TextStyle style;
  final Color color;
  final int? selected;
  final List<int> times;
  final List<Series> series;
  final String Function(int) format;

  @override
  State<_Readout> createState() => _ReadoutState();
}

class _ReadoutState extends State<_Readout> {
  static const prompt = 'Hover, tap or use arrow keys to inspect readings.';
  Object? _layout;
  double _height = 0;

  @override
  Widget build(BuildContext context) {
    final defaults = DefaultTextStyle.of(context);
    final style = defaults.style.merge(widget.style);
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    final locale = Localizations.localeOf(context);
    final localizations = MaterialLocalizations.of(context);
    final use24HourClock = MediaQuery.alwaysUse24HourFormatOf(context);
    final heightBehavior =
        defaults.textHeightBehavior ??
        DefaultTextHeightBehavior.maybeOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final layout = (
          widget.series,
          constraints.maxWidth,
          style,
          scaler,
          direction,
          locale,
          localizations,
          use24HourClock,
          heightBehavior,
        );
        if (_layout != layout) {
          final painter = TextPainter(
            textDirection: direction,
            textScaler: scaler,
            textHeightBehavior: heightBehavior,
            locale: locale,
          );
          double measure(String text) {
            painter.text = TextSpan(text: text, style: style);
            painter.layout(maxWidth: constraints.maxWidth);
            return painter.height;
          }

          // Reserve the tallest possible caption once per layout, including
          // wrapped values at narrow widths or larger accessibility scales.
          _height = math.max(measure('M\nM'), measure(prompt));
          for (final time in widget.times) {
            _height = math.max(_height, measure(widget.format(time)));
          }
          painter.dispose();
          _layout = layout;
        }
        return SizedBox(
          height: _height,
          child: Align(
            alignment: Alignment.topCenter,
            child: Text(
              widget.selected == null
                  ? prompt
                  : widget.format(widget.selected!),
              textAlign: TextAlign.center,
              style: widget.style.copyWith(color: widget.color),
            ),
          ),
        );
      },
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
      final guide = Paint()..color = scheme.onSurface;
      for (var y = 12.0; y <= 12 + height; y += 6) {
        canvas.drawCircle(Offset(cx, y), 1, guide);
      }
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
