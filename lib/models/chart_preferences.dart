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
