import 'package:material_ui/material_ui.dart';
import '../services/app_settings.dart';
import 'theme_helpers.dart';

Widget dashboardTabTitle(int index, String label, Set<TabTitle> titles) {
  const icons = [
    Icons.tune,
    Icons.monitor_heart_outlined,
    Icons.show_chart,
    Icons.description_outlined,
    Icons.settings_outlined,
  ];
  if (!titles.contains(TabTitle.text)) {
    return Tooltip(message: label, child: Icon(icons[index]));
  }
  return FittedBox(
    fit: BoxFit.scaleDown,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (titles.contains(TabTitle.icons)) Icon(icons[index], size: 20),
        Text(label),
      ],
    ),
  );
}

/// The row of tab buttons at the top of the dashboard.
class DashboardTabs extends StatelessWidget {
  const DashboardTabs({
    super.key,
    required this.labels,
    required this.titles,
    required this.selected,
    required this.onSelect,
  });
  final List<String> labels;
  final Set<TabTitle> titles;
  final int selected;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final day = context.day;
    return LayoutBuilder(
      builder: (ctx, c) {
        final compact =
            titles.contains(TabTitle.text) &&
            (c.maxWidth < 520 || MediaQuery.textScalerOf(ctx).scale(14) > 18);
        return Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            for (var i = 0; i < labels.length; i++)
              SizedBox(
                width: compact
                    ? i == 0
                          ? c.maxWidth
                          : (c.maxWidth - 4) / 2
                    : (c.maxWidth - 16) / 5,
                height: compact ? 46 : 52,
                child: Semantics(
                  selected: selected == i,
                  child: TextButton(
                    style: TextButton.styleFrom(
                      side: BorderSide(
                        color: i == selected
                            ? (day
                                  ? const Color(0xff1b426b)
                                  : const Color(0xff96c6f8))
                            : (day
                                  ? const Color(0xff788597)
                                  : const Color(0xff74839a)),
                        width: 1.2,
                      ),
                      backgroundColor: i == selected
                          ? colors.primary
                          : colors.surfaceContainer,
                      foregroundColor: i == selected
                          ? Colors.white
                          : colors.onSurfaceVariant,
                      minimumSize: const Size(0, 44),
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: () => onSelect(i),
                    child: dashboardTabTitle(i, labels[i], titles),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// The rounded card that holds the active tab.
class Panel extends StatelessWidget {
  const Panel({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final day = context.day;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: colors.outline),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: day ? 0.10 : 0.32),
            offset: const Offset(0, 20),
            blurRadius: 50,
          ),
        ],
      ),
      child: Material(type: MaterialType.transparency, child: child),
    );
  }
}
