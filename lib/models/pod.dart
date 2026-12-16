import 'night.dart';

typedef Json = Map<String, dynamic>;

class Reading {
  const Reading(this.name, this.userPath, this.mode, this.target, this.current);
  final String name, userPath;
  final String? mode;
  final num? target, current;
  String get historyKey => archiveKey(userPath, name);
  String get userId => Uri.decodeComponent(userPath);

  bool? get power => mode == null ? null : mode != 'off';

  factory Reading.parse(String side, String user, Json data) {
    num? level(dynamic value) =>
        value is num && value >= -100 && value <= 100 ? value / 10 : null;
    final state = data['currentState'];
    final mode = state is Json ? state['type'] : null;
    return Reading(
      side,
      user,
      mode is String && mode.isNotEmpty ? mode : null,
      level(data['currentLevel']),
      level(data['currentDeviceLevel']),
    );
  }
}

class Pod {
  const Pod(
    this.id,
    this.model,
    this.sides,
    this.online,
    this.water, {
    this.label,
    this.details = const {},
  });
  final String? label;
  String get name => label ?? model;
  final Json details;
  final String id, model;
  final List<Reading> sides;
  final bool? online, water;
}
