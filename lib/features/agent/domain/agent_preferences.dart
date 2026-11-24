/// Daily preference intervals in local wall-clock minutes.
class AgentPreferredSlot {
  const AgentPreferredSlot({
    required this.startMinute,
    required this.endMinute,
  });

  final int startMinute;
  final int endMinute;

  Map<String, int> toJson() => {
    'start_minute': startMinute,
    'end_minute': endMinute,
  };
}

/// Only values the user confirmed. Null durations represent unset preferences.
class AgentPreferenceProfile {
  factory AgentPreferenceProfile({
    required Iterable<AgentPreferredSlot> preferredSlots,
    required int? focusMinutes,
    required int? breakMinutes,
    required DateTime updatedAt,
  }) {
    final slots = preferredSlots.toList()
      ..sort((a, b) => a.startMinute.compareTo(b.startMinute));
    var previousEnd = 0;
    for (final slot in slots) {
      if (slot.startMinute < 0 ||
          slot.endMinute > 1440 ||
          slot.startMinute >= slot.endMinute) {
        throw const FormatException('偏好时段的结束时间须晚于开始时间。');
      }
      if (slot.startMinute < previousEnd) {
        throw const FormatException('偏好时段不能重叠。');
      }
      previousEnd = slot.endMinute;
    }
    if (focusMinutes != null && (focusMinutes < 1 || focusMinutes > 1440)) {
      throw const FormatException('专注时长请输入 1–1440 分钟。');
    }
    if (breakMinutes != null && (breakMinutes < 0 || breakMinutes > 1440)) {
      throw const FormatException('休息间隔请输入 0–1440 分钟。');
    }
    return AgentPreferenceProfile._(
      preferredSlots: List.unmodifiable(slots),
      focusMinutes: focusMinutes,
      breakMinutes: breakMinutes,
      updatedAt: updatedAt.toUtc(),
    );
  }

  const AgentPreferenceProfile._({
    required this.preferredSlots,
    required this.focusMinutes,
    required this.breakMinutes,
    required this.updatedAt,
  });

  final List<AgentPreferredSlot> preferredSlots;
  final int? focusMinutes;
  final int? breakMinutes;
  final DateTime updatedAt;
  String get source => 'explicit';

  bool get isEmpty =>
      preferredSlots.isEmpty && focusMinutes == null && breakMinutes == null;

  factory AgentPreferenceProfile.fromJson(Map<String, Object?> json) {
    final slots = json['preferred_slots'];
    final focus = json['focus_minutes'];
    final rest = json['break_minutes'];
    final stamp = json['updated_at'];
    if (slots is! List ||
        (focus != null && focus is! int) ||
        (rest != null && rest is! int) ||
        stamp is! String ||
        json['source'] != 'explicit') {
      throw const FormatException('偏好画像格式无效。');
    }
    return AgentPreferenceProfile(
      preferredSlots: slots.map((slot) {
        if (slot is! Map ||
            slot['start_minute'] is! int ||
            slot['end_minute'] is! int) {
          throw const FormatException('偏好时段格式无效。');
        }
        return AgentPreferredSlot(
          startMinute: slot['start_minute'] as int,
          endMinute: slot['end_minute'] as int,
        );
      }),
      focusMinutes: focus as int?,
      breakMinutes: rest as int?,
      updatedAt: DateTime.parse(stamp),
    );
  }

  Map<String, Object?> toJson() => {
    'preferred_slots': preferredSlots.map((slot) => slot.toJson()).toList(),
    'focus_minutes': focusMinutes,
    'break_minutes': breakMinutes,
    'source': source,
    'updated_at': updatedAt.toIso8601String(),
  };
}
