/// A side keeps its last target when switched off.
class SideSettings {
  static const minimum = -10;
  static const maximum = 10;

  final int level;
  final bool enabled;

  const SideSettings({this.level = 0, this.enabled = false})
    : assert(level >= minimum && level <= maximum);

  SideSettings withLevel(int value) =>
      SideSettings(level: value.clamp(minimum, maximum), enabled: enabled);

  SideSettings toggle() => SideSettings(level: level, enabled: !enabled);
}
