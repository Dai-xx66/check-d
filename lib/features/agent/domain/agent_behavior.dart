const agentBehaviorWindowDays = 28;
const _minimumFocusSamples = 3;
const _minimumP90FocusSamples = 10;
const _mediumConfidenceFocusSamples = 8;

enum AgentBehaviorCategory { recurring, oneTime, adHoc }

enum AgentBehaviorFactKind { focus, completion, reschedule }

/// Civil time in Beijing, divided at 00:00, 06:00, 12:00 and 18:00.
enum AgentBehaviorSlot { night, morning, afternoon, evening }

enum AgentBehaviorConfidence { unknown, low, medium }

/// An observed event. Only a recorded focus event contributes any duration.
class AgentBehaviorFact {
  const AgentBehaviorFact({
    required this.id,
    required this.kind,
    required this.category,
    required this.occurredAt,
    this.durationSeconds,
  });

  final String id;
  final AgentBehaviorFactKind kind;
  final AgentBehaviorCategory category;
  final DateTime occurredAt;
  final int? durationSeconds;
}

class AgentBehaviorStats {
  const AgentBehaviorStats._({
    required this.focusSeconds,
    required this.focusSamples,
    required this.completionCount,
    required this.rescheduleCount,
    required this.durationEstimateMinutes,
    required this.durationP90Minutes,
  });

  final int focusSeconds;
  final int focusSamples;
  final int completionCount;
  final int rescheduleCount;
  final double? durationEstimateMinutes;
  final double? durationP90Minutes;

  Map<String, Object?> toJson() => {
    'focus_seconds': focusSeconds,
    'focus_samples': focusSamples,
    'completion_count': completionCount,
    'reschedule_count': rescheduleCount,
    'duration_estimate_minutes': durationEstimateMinutes,
    'duration_p90_minutes': durationP90Minutes,
  };
}

class AgentBehaviorSummary {
  const AgentBehaviorSummary._({
    required this.from,
    required this.through,
    required this.sampleCount,
    required this.focusSampleCount,
    required this.completedCount,
    required this.rescheduleCount,
    required this.durationEstimateMinutes,
    required this.durationP90Minutes,
    required this.confidence,
    required this.slots,
    required this.categories,
    required this.slotScores,
    required this.reasons,
  });

  final DateTime from;
  final DateTime through;
  final int sampleCount;
  final int focusSampleCount;
  final int completedCount;
  final int rescheduleCount;
  final double? durationEstimateMinutes;
  final double? durationP90Minutes;
  final AgentBehaviorConfidence confidence;
  final Map<AgentBehaviorSlot, AgentBehaviorStats> slots;
  final Map<AgentBehaviorCategory, AgentBehaviorStats> categories;

  /// Share of recorded focus seconds by start slot. Null means few samples.
  final Map<AgentBehaviorSlot, double?> slotScores;
  final List<String> reasons;

  Map<String, Object?> toJson() => {
    'from': from.toIso8601String(),
    'through': through.toIso8601String(),
    'timezone': 'Asia/Shanghai',
    'sample_count': sampleCount,
    'focus_sample_count': focusSampleCount,
    'completed_count': completedCount,
    'reschedule_count': rescheduleCount,
    'duration_estimate_minutes': durationEstimateMinutes,
    'duration_p90_minutes': durationP90Minutes,
    'confidence': confidence.name,
    'slots': {
      for (final slot in slots.entries) slot.key.name: slot.value.toJson(),
    },
    'categories': {
      for (final entry in categories.entries)
        entry.key.name: entry.value.toJson(),
    },
    'slot_scores': {
      for (final entry in slotScores.entries) entry.key.name: entry.value,
    },
    'reasons': reasons,
  };
}

/// Builds a rolling summary from observed events within the UTC window.
AgentBehaviorSummary summarizeAgentBehavior(
  Iterable<AgentBehaviorFact> facts, {
  required DateTime asOf,
}) {
  final through = asOf.toUtc();
  final from = through.subtract(const Duration(days: agentBehaviorWindowDays));
  final unique = <(AgentBehaviorFactKind, String), AgentBehaviorFact>{};
  for (final fact in facts) {
    final id = fact.id.trim();
    if (id.isEmpty ||
        fact.occurredAt.isBefore(from) ||
        fact.occurredAt.isAfter(through) ||
        (fact.kind == AgentBehaviorFactKind.focus &&
            (fact.durationSeconds ?? 0) <= 0)) {
      continue;
    }
    final key = (fact.kind, id);
    final previous = unique[key];
    if (previous == null || _preferFact(fact, previous)) {
      unique[key] = fact;
    }
  }

  final total = _BehaviorCounts();
  final bySlot = {
    for (final slot in AgentBehaviorSlot.values) slot: _BehaviorCounts(),
  };
  final byCategory = {
    for (final category in AgentBehaviorCategory.values)
      category: _BehaviorCounts(),
  };
  for (final fact in unique.values) {
    // Recent CheckD civil times use UTC+08:00 regardless of the device zone.
    final beijingHour = (fact.occurredAt.toUtc().hour + 8) % 24;
    final slot = AgentBehaviorSlot.values[beijingHour ~/ 6];
    total.add(fact);
    bySlot[slot]!.add(fact);
    byCategory[fact.category]!.add(fact);
  }

  final stats = total.toStats();
  final canEstimate = stats.focusSamples >= _minimumFocusSamples;
  final confidence = !canEstimate
      ? AgentBehaviorConfidence.unknown
      : stats.focusSamples >= _mediumConfidenceFocusSamples
      ? AgentBehaviorConfidence.medium
      : AgentBehaviorConfidence.low;
  return AgentBehaviorSummary._(
    from: from,
    through: through,
    sampleCount: unique.length,
    focusSampleCount: stats.focusSamples,
    completedCount: stats.completionCount,
    rescheduleCount: stats.rescheduleCount,
    durationEstimateMinutes: stats.durationEstimateMinutes,
    durationP90Minutes: stats.durationP90Minutes,
    confidence: confidence,
    slots: Map.unmodifiable({
      for (final entry in bySlot.entries) entry.key: entry.value.toStats(),
    }),
    categories: Map.unmodifiable({
      for (final entry in byCategory.entries) entry.key: entry.value.toStats(),
    }),
    slotScores: Map.unmodifiable({
      for (final entry in bySlot.entries)
        entry.key: canEstimate
            ? entry.value.focusSeconds / stats.focusSeconds
            : null,
    }),
    reasons: List.unmodifiable([
      if (unique.isEmpty) 'no_observations',
      if (!canEstimate) 'insufficient_focus_samples',
      if (canEstimate) 'recorded_focus_median',
      if (stats.completionCount > 0) 'explicit_completions',
      if (stats.rescheduleCount > 0) 'observed_reschedules',
    ]),
  );
}

bool _preferFact(AgentBehaviorFact candidate, AgentBehaviorFact previous) {
  final chronology = candidate.occurredAt.compareTo(previous.occurredAt);
  if (chronology != 0) return chronology > 0;
  // Conflicting copies at the same instant cannot inflate recorded duration.
  if (candidate.kind == AgentBehaviorFactKind.focus) {
    final elapsed = candidate.durationSeconds!.compareTo(
      previous.durationSeconds!,
    );
    if (elapsed != 0) return elapsed < 0;
  }
  return candidate.category.index < previous.category.index;
}

class _BehaviorCounts {
  final _durations = <int>[];
  var focusSeconds = 0;
  var _completions = 0;
  var _reschedules = 0;

  void add(AgentBehaviorFact fact) {
    switch (fact.kind) {
      case AgentBehaviorFactKind.focus:
        final seconds = fact.durationSeconds!;
        _durations.add(seconds);
        focusSeconds += seconds;
      case AgentBehaviorFactKind.completion:
        _completions++;
      case AgentBehaviorFactKind.reschedule:
        _reschedules++;
    }
  }

  AgentBehaviorStats toStats() {
    _durations.sort();
    return AgentBehaviorStats._(
      focusSeconds: focusSeconds,
      focusSamples: _durations.length,
      completionCount: _completions,
      rescheduleCount: _reschedules,
      durationEstimateMinutes: _medianMinutes(),
      durationP90Minutes: _p90Minutes(),
    );
  }

  double? _medianMinutes() {
    if (_durations.length < _minimumFocusSamples) return null;
    final middle = _durations.length ~/ 2;
    if (_durations.length.isOdd) return _durations[middle] / 60;
    return _durations[middle - 1] / 120 + _durations[middle] / 120;
  }

  double? _p90Minutes() {
    final count = _durations.length;
    if (count < _minimumP90FocusSamples) return null;
    // Nearest rank: ceil(0.9 * count), expressed with integer arithmetic.
    final rank = count - count ~/ 10;
    return _durations[rank - 1] / 60;
  }
}
