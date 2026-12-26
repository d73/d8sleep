import 'package:material_ui/material_ui.dart';

import '../models/side_settings.dart';

String signed(num value) {
  final text = value == value.round()
      ? value.round().toString()
      : value.toStringAsFixed(1);
  return value > 0 ? "+$text" : text;
}

// Community estimates used by the original app, in tenths of a level and °F.
String estimate(num level, String unit) {
  const points = [
    (-100, 55),
    (-90, 61),
    (-58, 68),
    (-17, 77),
    (1, 81),
    (17, 86),
    (44, 95),
    (72, 104),
    (92, 110),
    (100, 111),
  ];
  final raw = level * 10;
  for (var i = 1; i < points.length; i++) {
    final (x, y) = points[i];
    if (raw > x) continue;
    final (a, b) = points[i - 1];
    final f = b + (raw - a) * (y - b) / (x - a);
    return '~${(unit == '°F' ? f : (f - 32) * 5 / 9).round()}$unit';
  }
  return '—';
}

class LevelControl extends StatelessWidget {
  const LevelControl({
    super.key,
    required this.side,
    required this.current,
    required this.unit,
    required this.onChange,
    required this.extraGap,
    this.onFinish,
  });
  final double extraGap;
  final SideSettings side;
  final num? current;
  final String unit;
  final ValueChanged<int>? onChange, onFinish;

  @override
  Widget build(BuildContext context) {
    final t = (side.level + 10) / 20;
    final tint = Color.fromARGB(
      255,
      (91 + 151 * t).round(),
      (159 - 57 * t).round(),
      (238 - 121 * t).round(),
    );
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return Column(
      children: [
        SizedBox(height: 24 + extraGap),
        Container(
          width: 160,
          height: 160,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: tint, width: 12),
          ),
          alignment: Alignment.center,
          padding: const EdgeInsets.all(8),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  signed(side.level),
                  style: const TextStyle(
                    fontSize: 58,
                    height: 1,
                    fontWeight: FontWeight.w500,
                    letterSpacing: -3,
                  ),
                ),
                if (unit != 'Off')
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Text(
                      estimate(side.level, unit),
                      style: TextStyle(fontSize: 13, color: muted),
                    ),
                  ),
              ],
            ),
          ),
        ),
        SizedBox(height: 22 + extraGap),
        Opacity(
          opacity: side.enabled ? 1 : .35,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Container(
                  height: 12,
                  decoration: BoxDecoration(
                    color: tint,
                    borderRadius: BorderRadius.circular(6),
                  ),
                ),
              ),
              if (side.enabled && current != null)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Align(
                    alignment: Alignment(current! / 10, 0),
                    child: Container(
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: const Color(0x8010141c),
                        border: Border.all(color: Colors.white, width: 2),
                      ),
                    ),
                  ),
                ),
              Semantics(
                label: 'Target heating level',
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 0,
                    trackShape: const RoundedRectSliderTrackShape(),
                    thumbShape: const _Knob(),
                    overlayShape: SliderComponentShape.noOverlay,
                    tickMarkShape: SliderTickMarkShape.noTickMark,
                    thumbColor: tint,
                    disabledThumbColor: tint,
                    showValueIndicator: ShowValueIndicator.never,
                  ),
                  child: SizedBox(
                    height: 48,
                    child: Slider(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      min: -10,
                      max: 10,
                      divisions: 20,
                      value: side.level.toDouble(),
                      semanticFormatterCallback: (v) => signed(v.round()),
                      onChangeEnd:
                          side.enabled && onChange != null && onFinish != null
                          ? (v) => onFinish!(v.round())
                          : null,
                      onChanged: side.enabled && onChange != null
                          ? (v) => onChange!(v.round())
                          : null,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (var i = 0; i <= 20; i++)
                Container(
                  width: 1,
                  height: i == 10 ? 10 : 6,
                  color: i == 10
                      ? Theme.of(context).colorScheme.primary
                      : muted,
                ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        DefaultTextStyle.merge(
          style: TextStyle(color: muted, fontSize: 10, letterSpacing: 1.2),
          child: const Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [Text('−10'), Text('0'), Text('+10')],
          ),
        ),
      ],
    );
  }
}

class _Knob extends RoundSliderThumbShape {
  const _Knob() : super(enabledThumbRadius: 16, disabledThumbRadius: 16);
  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    context.canvas.drawShadow(
      Path()..addOval(Rect.fromCircle(center: center, radius: 16)),
      Colors.black,
      4,
      true,
    );
    context.canvas.drawCircle(
      center,
      16,
      Paint()..color = const Color(0xfff0f1f6),
    );
    context.canvas.drawCircle(
      center,
      13,
      Paint()..color = sliderTheme.thumbColor!,
    );
  }
}
