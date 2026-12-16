import 'package:material_ui/material_ui.dart';
import '../services/pod_session.dart';
import '../widgets/theme_helpers.dart';

class StatusTab extends StatelessWidget {
  const StatusTab({super.key, required this.session});
  final PodSession session;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final pod = session.pod;
    final info = pod.details;
    String when(DateTime t) {
      final local = t.toLocal();
      return '${MaterialLocalizations.of(context).formatCompactDate(local)} · ${TimeOfDay.fromDateTime(local).format(context)}';
    }

    String? stamp(String key) {
      final t = DateTime.tryParse(info[key]?.toString() ?? '');
      return t == null ? null : when(t);
    }

    String? flag(dynamic v, [String yes = 'Yes', String no = 'No']) =>
        v is bool ? (v ? yes : no) : null;
    Widget section(
      String heading,
      Map<String, String?> values, {
      bool refresh = false,
    }) {
      final rows = values.entries
          .where((e) => e.value != null && e.value!.isNotEmpty)
          .toList();
      if (rows.isEmpty) return const SizedBox.shrink();
      return Container(
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: colors.surfaceContainer,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    heading,
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 16,
                    ),
                  ),
                ),
                if (refresh)
                  IconButton(
                    tooltip: 'Refresh Pod',
                    onPressed: session.busy ? null : session.refresh,
                    icon: const Icon(Icons.refresh),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            LayoutBuilder(
              builder: (context, c) {
                final columns =
                    c.maxWidth >= 420 &&
                        MediaQuery.textScalerOf(context).scale(14) <= 18
                    ? 2
                    : 1;
                return Wrap(
                  spacing: 14,
                  runSpacing: 8,
                  children: [
                    for (final row in rows)
                      SizedBox(
                        width: (c.maxWidth - (columns - 1) * 14) / columns,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              row.key,
                              style: TextStyle(
                                color: colors.onSurfaceVariant,
                                fontSize: 12,
                              ),
                            ),
                            Text(
                              row.value!,
                              style: const TextStyle(
                                fontWeight: FontWeight.w500,
                                fontSize: 15,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                );
              },
            ),
          ],
        ),
      );
    }

    return Column(
      children: [
        section('Pod hardware', {
          'Model': pod.model,
          'Bed size': info['bedSize']?.toString(),
          'Water':
              flag(pod.water, 'Water present', 'Low or absent') ?? 'Unknown',
          'Temperature control': flag(
            info['isTemperatureAvailable'],
            'Available',
            'Unavailable',
          ),
          'Priming': flag(info['priming'], 'In progress', 'Not running'),
          'Needs priming': flag(info['needsPriming']),
          'Last primed': stamp('lastPrime'),
        }, refresh: true),
        section('Connectivity & firmware', {
          'Connection': session.error != null
              ? 'Stale'
              : flag(pod.online, 'Online', 'Offline') ?? 'Unknown',
          'Last heard': stamp('lastHeard'),
          'Firmware': info['firmwareVersion']?.toString(),
          'Firmware updating': flag(info['firmwareUpdating']),
          'Pod time zone': info['timezone']?.toString(),
        }),
      ],
    );
  }
}
