import 'package:material_ui/material_ui.dart';
import 'theme_helpers.dart';

class PodHeader extends StatelessWidget {
  const PodHeader({
    super.key,
    required this.podName,
    required this.connection,
    required this.sideName,
    required this.enabled,
    required this.powerKnown,
    required this.onPower,
  });
  final String podName, connection, sideName;
  final bool enabled;
  final bool powerKnown;
  final VoidCallback? onPower;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final day = context.day;
    return Row(
      children: [
        Expanded(
          child: Wrap(
            spacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                podName,
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                  letterSpacing: -.6,
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.circle, size: 7, color: colors.onSurfaceVariant),
                  const SizedBox(width: 7),
                  Text(
                    connection,
                    style: TextStyle(
                      fontSize: 12,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        Semantics(
          toggled: enabled,
          label: '$sideName side power',
          child: OutlinedButton(
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(52, 40),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              padding: const EdgeInsets.symmetric(horizontal: 15),
              backgroundColor: !enabled
                  ? colors.surfaceContainer
                  : day
                  ? const Color(0xffd7eee1)
                  : const Color(0xff31483f),
              foregroundColor: !enabled
                  ? colors.onSurface
                  : day
                  ? const Color(0xff20553a)
                  : const Color(0xffb3e2c9),
              side: BorderSide(
                color: enabled ? const Color(0xff52725f) : colors.primary,
              ),
            ),
            onPressed: onPower,
            child: Text(
              powerKnown == false
                  ? '—'
                  : enabled
                  ? 'On'
                  : 'Off',
            ),
          ),
        ),
      ],
    );
  }
}

class SideSelector extends StatelessWidget {
  const SideSelector({
    super.key,
    required this.names,
    required this.selected,
    required this.onSelect,
  });
  final List<String> names;
  final int selected;
  final ValueChanged<int>? onSelect;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Row(
      spacing: 6,
      children: [
        for (int i = 0; i < names.length; i++)
          Expanded(
            child: Semantics(
              selected: selected == i,
              child: TextButton(
                style: TextButton.styleFrom(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  minimumSize: const Size(0, 38),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  backgroundColor: i == selected
                      ? colors.primary
                      : colors.surfaceContainer,
                  foregroundColor: i == selected
                      ? Colors.white
                      : colors.onSurfaceVariant,
                ),
                onPressed: onSelect == null ? null : () => onSelect!(i),
                child: Text(names[i]),
              ),
            ),
          ),
      ],
    );
  }
}
