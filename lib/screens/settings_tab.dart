import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/app_settings.dart';
import '../services/diagnostics.dart';
import '../services/storage.dart';
import '../version.dart';
import '../widgets/theme_helpers.dart';

class SettingsTab extends StatelessWidget {
  const SettingsTab({
    super.key,
    required this.settings,
    required this.storage,
    required this.busy,
    required this.onSignOut,
    required this.customIdle,
    required this.onCustomIdle,
    required this.onIdle,
  });
  final AppSettings settings;
  final Storage storage;
  final bool busy;
  final VoidCallback onSignOut;
  final bool customIdle;
  final ValueChanged<bool> onCustomIdle;
  final ValueChanged<int> onIdle;

  static const _idleOptions = {
    0: 'Never',
    5: '5 minutes',
    15: '15 minutes',
    30: '30 minutes',
    60: '60 minutes',
  };
  Widget _idleChoice() => DropdownButton<int>(
    value: customIdle || !_idleOptions.containsKey(settings.idleMinutes)
        ? -1
        : settings.idleMinutes,
    items: [
      for (final option in _idleOptions.entries)
        DropdownMenuItem(value: option.key, child: Text(option.value)),
      const DropdownMenuItem(value: -1, child: Text('Custom…')),
    ],
    onChanged: (v) {
      if (v == null) return;
      onCustomIdle(v == -1);
      if (v >= 0) onIdle(v);
    },
  );

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final day = context.day;
    Widget toggle(String label, bool value, ValueChanged<bool> setValue) =>
        SwitchListTile(
          key: ValueKey(label),
          contentPadding: EdgeInsets.zero,
          title: Text(
            label,
            style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
          ),
          value: value,
          activeTrackColor: colors.primary,
          activeThumbColor: Colors.white,
          inactiveThumbColor: day
              ? const Color(0xff455469)
              : const Color(0xffe0e7f2),
          inactiveTrackColor: day
              ? const Color(0xffdfe5ee)
              : const Color(0xff384557),
          trackOutlineColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? Colors.transparent
                : day
                ? const Color(0xff75849a)
                : const Color(0xff8d9eb6),
          ),
          onChanged: setValue,
        );
    Widget row(String label, Widget options) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: SizedBox(
        width: double.infinity,
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 10,
          children: [
            Text(
              label,
              style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
            ),
            options,
          ],
        ),
      ),
    );
    Widget group(
      List<String> labels,
      String choice,
      ValueChanged<String> pick,
    ) => DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Wrap(
        children: [
          for (final label in labels)
            Semantics(
              selected: choice == label,
              child: TextButton(
                style: TextButton.styleFrom(
                  minimumSize: const Size(44, 36),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  backgroundColor: choice == label ? colors.primary : null,
                  foregroundColor: choice == label
                      ? Colors.white
                      : colors.onSurfaceVariant,
                ),
                onPressed: () => pick(label),
                child: Text(label),
              ),
            ),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        children: [
          if (storage.notice != null) SelectableText(storage.notice!),
          if (settings.problem != null)
            Text(settings.problem!, style: TextStyle(color: colors.error)),
          row(
            'Color',
            Wrap(
              children: [
                for (final entry in accents.entries)
                  IconButton(
                    tooltip: entry.key,
                    style: IconButton.styleFrom(
                      minimumSize: const Size.square(40),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      padding: const EdgeInsets.all(3),
                    ),
                    onPressed: () => settings.setAccent(entry.value),
                    icon: Container(
                      width: 34,
                      height: 34,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          width: 2,
                          color: colors.primary == entry.value
                              ? entry.value
                              : Colors.transparent,
                        ),
                      ),
                      child: CircleAvatar(
                        radius: 13,
                        backgroundColor: entry.value,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          row(
            'Temperature',
            group(temperatureUnits, settings.unit, settings.setUnit),
          ),
          row(
            'Display mode',
            group(
              displayModes.keys.toList(),
              settings.displayMode,
              settings.setDisplayMode,
            ),
          ),
          toggle(
            'Confirm before turning Pod on or off',
            settings.confirmPower,
            settings.setConfirmPower,
          ),
          if (!settings.isAndroid)
            toggle(
              'Confirm temperature changes',
              settings.confirmTemperature,
              settings.setConfirmTemperature,
            ),
          row(
            'Tab titles:',
            SegmentedButton<TabTitle>(
              segments: const [
                ButtonSegment(value: TabTitle.icons, label: Text('Icons')),
                ButtonSegment(value: TabTitle.text, label: Text('Text')),
              ],
              multiSelectionEnabled: true,
              selected: settings.tabTitles,
              onSelectionChanged: settings.setTabTitles,
            ),
          ),
          row('Sign out when idle', _idleChoice()),
          if (customIdle || !_idleOptions.containsKey(settings.idleMinutes))
            TextFormField(
              initialValue: settings.idleMinutes == 0
                  ? ''
                  : settings.idleMinutes.toString(),
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Custom minutes (5–1440)',
              ),
              autovalidateMode: AutovalidateMode.onUserInteraction,
              validator: (text) {
                final n = int.tryParse(text ?? '');
                return n != null && n >= 5 && n <= 1440
                    ? null
                    : 'Enter 5 to 1440 minutes';
              },
              onChanged: (text) {
                final n = int.tryParse(text);
                if (n != null && n >= 5 && n <= 1440) onIdle(n);
              },
            ),
          row(
            'Account',
            OutlinedButton.icon(
              onPressed: busy ? null : onSignOut,
              icon: const Icon(Icons.logout, size: 18),
              label: const Text('Sign out'),
            ),
          ),
        ],
      ),
    );
  }
}

final repository = Uri.https('github.com', '/d73/d8sleep');

Future<void> openRepository(BuildContext context) async {
  try {
    if (await launchUrl(repository, mode: LaunchMode.externalApplication)) {
      return;
    }
  } on PlatformException {
    // Keep the address available if the system has no browser handler.
  } catch (error, stack) {
    reportUnexpected('Open repository', error, stack);
  }
  if (context.mounted) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: SelectableText(repository.toString())));
  }
}

class SettingsFooter extends StatelessWidget {
  const SettingsFooter({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Flexible(
          child: Text(
            versionLabel,
            style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
          ),
        ),
        Tooltip(
          message: repository.toString(),
          child: TextButton.icon(
            style: TextButton.styleFrom(foregroundColor: colors.onSurface),
            icon: Image.asset(
              'assets/github.png',
              width: 18,
              height: 18,
              color: colors.onSurface,
            ),
            label: const Text('GitHub'),
            onPressed: () => openRepository(context),
          ),
        ),
      ],
    );
  }
}
