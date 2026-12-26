import 'package:material_ui/material_ui.dart';

import '../models/side_settings.dart';
import '../services/pod_session.dart';
import '../widgets/level_control.dart';
import '../widgets/theme_helpers.dart';

class ControlsTab extends StatelessWidget {
  const ControlsTab({
    super.key,
    required this.hasTarget,
    required this.side,
    required this.current,
    required this.unit,
    required this.onFinish,
    required this.onChange,
    required this.extraGap,
  });
  final bool hasTarget;
  final double extraGap;
  final SideSettings side;
  final num? current;
  final String unit;
  final ValueChanged<int>? onFinish;
  final ValueChanged<int>? onChange;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        if (!hasTarget)
          const Padding(
            padding: EdgeInsets.all(64),
            child: Text('Target unavailable'),
          )
        else
          LevelControl(
            extraGap: extraGap,
            side: side,
            current: current,
            unit: unit,
            onFinish: onFinish,
            onChange: onChange,
          ),
        SizedBox(height: 25 + extraGap),
        const Divider(height: 1),
        const SizedBox(height: 16),
        ControlsFooter(enabled: side.enabled, current: current),
      ],
    );
  }
}

class ControlsFooter extends StatelessWidget {
  const ControlsFooter({
    super.key,
    required this.enabled,
    required this.current,
  });
  final bool enabled;
  final num? current;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Row(
      children: [
        if (enabled && current != null)
          Expanded(
            child: Text.rich(
              TextSpan(
                text: 'Currently at ',
                children: [
                  TextSpan(
                    text: signed(current!),
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: colors.onSurface,
                    ),
                  ),
                ],
              ),
              textAlign: TextAlign.end,
              style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
            ),
          ),
      ],
    );
  }
}

/// Progress, errors, and the confirm prompt shown below every tab.
class ControlFeedback extends StatelessWidget {
  const ControlFeedback({
    super.key,
    required this.session,
    required this.sideName,
    required this.pending,
    required this.confirmTemperature,
    required this.writable,
    required this.onCancel,
    required this.onApply,
  });
  final PodSession session;
  final String sideName;
  final int? pending;
  final bool confirmTemperature;
  final bool writable;
  final VoidCallback onCancel;
  final VoidCallback onApply;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Column(
      children: [
        if (session.busy) const LinearProgressIndicator(),
        if (session.error != null)
          Text(session.error!, style: TextStyle(color: colors.error)),
        if (pending != null && confirmTemperature) ...[
          Text(
            '${session.pod.name} · $sideName · Set target to ${signed(pending!)}?',
          ),
          Wrap(
            children: [
              TextButton(onPressed: onCancel, child: const Text('Cancel')),
              FilledButton(
                onPressed: writable ? onApply : null,
                child: const Text('Apply to Pod'),
              ),
            ],
          ),
        ],
      ],
    );
  }
}
