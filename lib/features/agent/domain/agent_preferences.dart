/// A preference interval in local wall-clock minutes. Null applies every day.
class AgentPreferredSlot {
  const AgentPreferredSlot({
    required this.startMinute,
    required this.endMinute,
    this.weekday,
  });

  final int startMinute;
  final int endMinute;
  final int? weekday;

  Map<String, int> toJson() => {
    'start_minute': startMinute,
    'end_minute': endMinute,
    'weekday': ?weekday,
  };
}

/// User preferences and metadata from the server, when available.
class AgentPreferenceProfile {
  factory AgentPreferenceProfile({
    required Iterable<AgentPreferredSlot> preferredSlots,
    required int? focusMinutes,
    required int? breakMinutes,
    required DateTime updatedAt,
    DateTime? confirmedAt,
  }) {
    final slots = preferredSlots.toList()
      ..sort((a, b) => a.startMinute.compareTo(b.startMinute));
    final previousEnds = <int?, int>{};
    for (final slot in slots) {
      _validateSlot(slot);
      if (slot.startMinute < (previousEnds[slot.weekday] ?? 0)) {
        throw const FormatException('偏好时段不能重叠。');
      }
      previousEnds[slot.weekday] = slot.endMinute;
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
      confirmedAt: confirmedAt?.toUtc(),
      dataVersion: null,
      source: 'explicit',
    );
  }

  /// Builds the values the user is about to confirm in the cloud editor.
  factory AgentPreferenceProfile.cloudDraft({
    required Iterable<AgentPreferredSlot> preferredSlots,
    required int? focusMinutes,
    required int? breakMinutes,
    required DateTime updatedAt,
  }) {
    final slots = List<AgentPreferredSlot>.unmodifiable(preferredSlots);
    _validateSharedLimits(slots, focusMinutes, breakMinutes);
    return AgentPreferenceProfile._(
      preferredSlots: slots,
      focusMinutes: focusMinutes,
      breakMinutes: breakMinutes,
      updatedAt: updatedAt.toUtc(),
      confirmedAt: null,
      dataVersion: null,
      source: 'explicit',
    );
  }

  const AgentPreferenceProfile._({
    required this.preferredSlots,
    required this.focusMinutes,
    required this.breakMinutes,
    required this.updatedAt,
    required this.confirmedAt,
    required this.dataVersion,
    required this.source,
  });

  static const int currentSchemaVersion = 1;

  final List<AgentPreferredSlot> preferredSlots;
  final int? focusMinutes;
  final int? breakMinutes;
  final DateTime updatedAt;
  final DateTime? confirmedAt;
  final int? dataVersion;
  final String source;

  int get schemaVersion => currentSchemaVersion;

  bool get isEmpty =>
      preferredSlots.isEmpty && focusMinutes == null && breakMinutes == null;

  factory AgentPreferenceProfile.fromJson(Map<String, Object?> json) {
    final schema = json['schema_version'];
    if (json.containsKey('schema_version') &&
        (schema is! int || schema != currentSchemaVersion)) {
      throw const FormatException('不支持此学习偏好版本。');
    }
    if (json['data_version'] != null) {
      return _readServerProfile(json);
    }
    if (json['source'] != 'explicit') {
      throw const FormatException('偏好画像格式无效。');
    }
    return AgentPreferenceProfile(
      preferredSlots: _readSlots(json['preferred_slots']),
      focusMinutes: _readMinutes(json['focus_minutes']),
      breakMinutes: _readMinutes(json['break_minutes']),
      updatedAt: _readTimestamp(json['updated_at']),
      confirmedAt: _readConfirmation(json['confirmed_at']),
    );
  }

  /// Decodes an existing row. An absent row is handled by the caller.
  factory AgentPreferenceProfile.fromRpc(Map<String, Object?> json) {
    final status = json['status'];
    if (status != 'ok' && status != 'unconfirmed') {
      throw const FormatException('偏好画像状态无效。');
    }
    final profile = _readServerProfile(json);
    if ((status == 'ok') != (profile.confirmedAt != null)) {
      throw const FormatException('偏好画像确认状态不一致。');
    }
    return profile;
  }

  static AgentPreferenceProfile _readServerProfile(Map<String, Object?> json) {
    final schema = json['schema_version'];
    final version = json['data_version'];
    final source = json['source'];
    if (schema is! int ||
        schema != currentSchemaVersion ||
        version is! int ||
        version < 0 ||
        (source != 'explicit' && source != 'inferred') ||
        !json.containsKey('focus_minutes') ||
        !json.containsKey('break_minutes') ||
        !json.containsKey('confirmed_at')) {
      throw const FormatException('偏好画像格式无效。');
    }
    final confirmation = _readConfirmation(json['confirmed_at']);
    if (source == 'inferred' && confirmation != null) {
      throw const FormatException('偏好画像确认状态不一致。');
    }
    final slots = _readSlots(json['preferred_slots']);
    final focus = _readMinutes(json['focus_minutes']);
    final rest = _readMinutes(json['break_minutes']);
    _validateSharedLimits(slots, focus, rest);
    return AgentPreferenceProfile._(
      preferredSlots: List.unmodifiable(slots),
      focusMinutes: focus,
      breakMinutes: rest,
      updatedAt: _readTimestamp(json['updated_at'], requireOffset: true),
      confirmedAt: confirmation,
      dataVersion: version,
      source: source as String,
    );
  }

  Map<String, Object?> toJson() => {
    'preferred_slots': preferredSlots.map((slot) => slot.toJson()).toList(),
    'focus_minutes': focusMinutes,
    'break_minutes': breakMinutes,
    'source': source,
    'updated_at': updatedAt.toIso8601String(),
    'confirmed_at': confirmedAt?.toIso8601String(),
    'schema_version': schemaVersion,
    'data_version': dataVersion,
  };

  /// Maps values from an explicit user confirmation to the RPC write body.
  Map<String, Object?> toRpcWriteJson() {
    if (source != 'explicit' || (dataVersion != null && confirmedAt == null)) {
      throw const FormatException('请先确认学习偏好。');
    }
    _validateSharedLimits(preferredSlots, focusMinutes, breakMinutes);
    return {
      'preferred_slots': preferredSlots.map((slot) => slot.toJson()).toList(),
      'focus_minutes': focusMinutes,
      'break_minutes': breakMinutes,
      'source': source,
      'confirm': true,
    };
  }
}

List<AgentPreferredSlot> _readSlots(Object? values) {
  if (values is! List) {
    throw const FormatException('偏好时段格式无效。');
  }
  return [
    for (final value in values)
      if (value case {
        'start_minute': final int start,
        'end_minute': final int end,
      })
        AgentPreferredSlot(
          startMinute: start,
          endMinute: end,
          weekday: _readMinutes(value['weekday']),
        )
      else
        throw const FormatException('偏好时段格式无效。'),
  ];
}

int? _readMinutes(Object? value) {
  if (value == null || value is int) return value as int?;
  throw const FormatException('偏好画像格式无效。');
}

void _validateSlot(AgentPreferredSlot slot) {
  if (slot.startMinute < 0 ||
      slot.endMinute > 1440 ||
      slot.startMinute >= slot.endMinute) {
    throw const FormatException('偏好时段的结束时间须晚于开始时间。');
  }
  final day = slot.weekday;
  if (day != null && (day < 1 || day > 7)) {
    throw const FormatException('偏好时段的星期须为 1–7。');
  }
}

void _validateSharedLimits(
  List<AgentPreferredSlot> slots,
  int? focusMinutes,
  int? breakMinutes,
) {
  if (slots.length > 32) {
    throw const FormatException('最多可保存 32 个偏好时段。');
  }
  slots.forEach(_validateSlot);
  if (focusMinutes != null && (focusMinutes < 5 || focusMinutes > 480)) {
    throw const FormatException('云端专注时长须为 5–480 分钟。');
  }
  if (breakMinutes != null && (breakMinutes < 0 || breakMinutes > 120)) {
    throw const FormatException('云端休息间隔须为 0–120 分钟。');
  }
}

DateTime? _readConfirmation(Object? value) =>
    value == null ? null : _readTimestamp(value, requireOffset: true);

final _serverTimestamp = RegExp(
  r'^(\d{4})-(\d{2})-(\d{2})T(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d'
  r'(?:\.\d{1,6})?(?:Z|[+-](?:[01]\d|2[0-3]):[0-5]\d)$',
);

DateTime _readTimestamp(Object? value, {bool requireOffset = false}) {
  if (value is! String) {
    throw const FormatException('偏好画像时间无效。');
  }
  final time = DateTime.tryParse(value);
  if (time == null) {
    throw const FormatException('偏好画像时间无效。');
  }
  if (requireOffset) {
    final match = _serverTimestamp.firstMatch(value);
    if (match == null) {
      throw const FormatException('偏好画像时间无效。');
    }
    final year = int.parse(match[1]!);
    final month = int.parse(match[2]!);
    final day = int.parse(match[3]!);
    final date = DateTime.utc(year, month, day);
    if (year == 0 || date.month != month || date.day != day) {
      throw const FormatException('偏好画像时间无效。');
    }
  }
  return time.toUtc();
}
