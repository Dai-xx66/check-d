import 'dart:convert';

import 'package:check_d/features/agent/domain/agent_behavior.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final through = DateTime.utc(2026, 11, 25, 18);
  final from = through.subtract(const Duration(days: agentBehaviorWindowDays));

  test('empty summaries expose the UTC window and unknown estimates', () {
    final result = summarizeAgentBehavior([], asOf: through.toLocal());

    expect(agentBehaviorWindowDays, 28);
    expect(result.from, from);
    expect(result.through, through);
    expect(result.from.isUtc, isTrue);
    expect(result.through.isUtc, isTrue);
    expect(result.sampleCount, 0);
    expect(result.focusSampleCount, 0);
    expect(result.completedCount, 0);
    expect(result.rescheduleCount, 0);
    expect(result.durationEstimateMinutes, isNull);
    expect(result.confidence, AgentBehaviorConfidence.unknown);
    expect(result.slots.keys, AgentBehaviorSlot.values);
    expect(result.categories.keys, AgentBehaviorCategory.values);
    expect(result.slotScores.values, everyElement(isNull));
    expect(result.reasons, ['no_observations', 'insufficient_focus_samples']);
    const emptyGroup = {
      'focus_seconds': 0,
      'focus_samples': 0,
      'completion_count': 0,
      'reschedule_count': 0,
      'duration_estimate_minutes': null,
      'duration_p90_minutes': null,
    };
    expect(result.toJson(), {
      'from': '2026-10-28T18:00:00.000Z',
      'through': '2026-11-25T18:00:00.000Z',
      'timezone': 'Asia/Shanghai',
      'sample_count': 0,
      'focus_sample_count': 0,
      'completed_count': 0,
      'reschedule_count': 0,
      'duration_estimate_minutes': null,
      'duration_p90_minutes': null,
      'confidence': 'unknown',
      'slots': {
        'night': emptyGroup,
        'morning': emptyGroup,
        'afternoon': emptyGroup,
        'evening': emptyGroup,
      },
      'categories': {
        'recurring': emptyGroup,
        'oneTime': emptyGroup,
        'adHoc': emptyGroup,
      },
      'slot_scores': {
        'night': null,
        'morning': null,
        'afternoon': null,
        'evening': null,
      },
      'reasons': ['no_observations', 'insufficient_focus_samples'],
    });
  });

  test('completions and reschedules never stand in for focus history', () {
    final result = summarizeAgentBehavior([
      _focus('timer-a', from, 900),
      _focus('timer-b', through, 1200, category: AgentBehaviorCategory.adHoc),
      for (var index = 0; index < 8; index++)
        _fact('complete-$index', AgentBehaviorFactKind.completion, through),
      _fact(
        'move-once',
        AgentBehaviorFactKind.reschedule,
        through,
        durationSeconds: 3600,
      ),
    ], asOf: through);

    expect(result.sampleCount, 11);
    expect(result.focusSampleCount, 2);
    expect(result.completedCount, 8);
    expect(result.rescheduleCount, 1);
    expect(result.confidence, AgentBehaviorConfidence.unknown);
    expect(result.durationEstimateMinutes, isNull);
    expect(result.slotScores.values, everyElement(isNull));
    final recurring = result.categories[AgentBehaviorCategory.recurring]!;
    expect(recurring.focusSeconds, 900);
    expect(recurring.focusSamples, 1);
    expect(recurring.completionCount, 8);
    expect(recurring.rescheduleCount, 1);
    expect(recurring.durationEstimateMinutes, isNull);
    expect(result.reasons, [
      'insufficient_focus_samples',
      'explicit_completions',
      'observed_reschedules',
    ]);
    expect(jsonEncode(result.toJson()), isNot(contains('move-once')));
  });

  test('time slots use Beijing start hours on any device timezone', () {
    final inputs = [
      ('00:00:00', 60),
      ('05:59:59', 60),
      ('06:00:00', 120),
      ('11:59:59', 120),
      ('12:00:00', 180),
      ('17:59:59', 180),
      ('18:00:00', 240),
      ('23:59:59', 240),
    ];
    final facts = [
      for (final (time, seconds) in inputs)
        _focus(time, DateTime.parse('2026-11-24T$time+08:00'), seconds),
    ];
    final utcResult = summarizeAgentBehavior(facts, asOf: through);
    final localResult = summarizeAgentBehavior([
      for (final fact in facts)
        _focus(fact.id, fact.occurredAt.toLocal(), fact.durationSeconds!),
    ], asOf: through.toLocal());

    expect(utcResult.confidence, AgentBehaviorConfidence.medium);
    expect(utcResult.completedCount, 0);
    expect(utcResult.rescheduleCount, 0);
    expect(utcResult.durationEstimateMinutes, 2.5);
    expect(utcResult.slots.values.map((value) => value.focusSeconds), [
      120,
      240,
      360,
      480,
    ]);
    expect(
      utcResult.slots.values.map((value) => value.focusSamples),
      everyElement(2),
    );
    expect(utcResult.slotScores, {
      AgentBehaviorSlot.night: 0.1,
      AgentBehaviorSlot.morning: 0.2,
      AgentBehaviorSlot.afternoon: 0.3,
      AgentBehaviorSlot.evening: 0.4,
    });
    expect(localResult.toJson(), utcResult.toJson());
  });

  test('filters invalid facts and deduplicates by kind and event ID', () {
    final earlier = from.add(const Duration(hours: 3));
    final later = from.add(const Duration(hours: 4));
    final facts = [
      _focus('pre-window', from.subtract(const Duration(microseconds: 1)), 300),
      _focus('future', through.add(const Duration(microseconds: 1)), 300),
      _focus('  ', through, 300),
      _focus('zero-seconds', through, 0),
      _focus('negative', through, -60),
      _fact('missing', AgentBehaviorFactKind.focus, through),
      _focus('shared-event', earlier, 300),
      _focus('shared-event', later, 180),
      _focus('shared-event', later, 240),
      _focus(' shared-event ', later, 180),
      _fact('shared-event', AgentBehaviorFactKind.completion, later),
      _focus('lower-bound', from, 60),
      _focus('upper-bound', through, 120),
    ];
    final result = summarizeAgentBehavior(facts, asOf: through);
    final reversed = summarizeAgentBehavior(facts.reversed, asOf: through);

    expect(result.sampleCount, 4);
    expect(result.focusSampleCount, 3);
    expect(result.completedCount, 1);
    expect(result.durationEstimateMinutes, 2);
    expect(result.confidence, AgentBehaviorConfidence.low);
    expect(
      result.categories[AgentBehaviorCategory.recurring]?.focusSeconds,
      360,
    );
    expect(jsonEncode(result.toJson()), jsonEncode(reversed.toJson()));
  });

  test('new observed events update estimates and groups independently', () {
    final morning = DateTime.parse('2026-11-24T09:00:00+08:00');
    final facts = [_focus('a', morning, 60), _focus('b', morning, 120)];
    final before = summarizeAgentBehavior(facts, asOf: through);
    facts.add(_focus('c', morning, 180));
    final firstEstimate = summarizeAgentBehavior(facts, asOf: through);
    facts.add(
      _focus('d', through, 600, category: AgentBehaviorCategory.oneTime),
    );
    facts.add(_fact('done', AgentBehaviorFactKind.completion, morning));
    facts.add(_fact('moved', AgentBehaviorFactKind.reschedule, morning));
    final updated = summarizeAgentBehavior(facts, asOf: through);

    expect(before.confidence, AgentBehaviorConfidence.unknown);
    expect(before.durationEstimateMinutes, isNull);
    expect(before.sampleCount, 2);
    expect(firstEstimate.confidence, AgentBehaviorConfidence.low);
    expect(firstEstimate.durationEstimateMinutes, 2);
    expect(updated.sampleCount, 6);
    expect(updated.durationEstimateMinutes, 2.5);
    expect(updated.completedCount, 1);
    expect(updated.rescheduleCount, 1);
    final morningStats = updated.slots[AgentBehaviorSlot.morning]!;
    expect(morningStats.durationEstimateMinutes, 2);
    expect(morningStats.completionCount, 1);
    expect(morningStats.rescheduleCount, 1);
    expect(
      updated.categories[AgentBehaviorCategory.oneTime]?.focusSeconds,
      600,
    );
    expect(
      updated
          .categories[AgentBehaviorCategory.oneTime]
          ?.durationEstimateMinutes,
      isNull,
    );
    expect(updated.slotScores[AgentBehaviorSlot.afternoon], 0);
    expect(updated.toJson()['sample_count'], 6);
    expect(updated.toJson()['confidence'], 'low');

    facts.addAll([
      for (var index = 0; index < 3; index++)
        _focus('additional-$index', morning, 120),
    ]);
    final sevenTimers = summarizeAgentBehavior(facts, asOf: through);
    expect(sevenTimers.sampleCount, 9);
    expect(sevenTimers.focusSampleCount, 7);
    expect(sevenTimers.confidence, AgentBehaviorConfidence.low);
  });

  test('P90 uses the nearest rank after ten valid focus samples per group', () {
    final morning = DateTime.parse('2026-11-24T09:00:00+08:00');
    final facts = [
      for (var minute = 9; minute >= 1; minute--)
        _focus('focus-$minute', morning, minute * 60),
      _focus('focus-1', morning, 500),
      _focus('zero-seconds', morning, 0),
      _fact(
        'done',
        AgentBehaviorFactKind.completion,
        morning,
        durationSeconds: 3600,
      ),
    ];
    final below = summarizeAgentBehavior(facts, asOf: through);
    expect(below.focusSampleCount, 9);
    expect(below.durationP90Minutes, isNull);
    expect(below.toJson()['duration_p90_minutes'], isNull);

    facts.add(_focus('long-session', morning, 7200));
    final atThreshold = summarizeAgentBehavior(facts, asOf: through);
    expect(atThreshold.durationEstimateMinutes, 5.5);
    expect(atThreshold.durationP90Minutes, 9);
    expect(atThreshold.slots[AgentBehaviorSlot.morning]?.durationP90Minutes, 9);
    expect(
      atThreshold
          .categories[AgentBehaviorCategory.recurring]
          ?.durationP90Minutes,
      9,
    );

    facts.add(
      _focus('ad-hoc', through, 630, category: AgentBehaviorCategory.adHoc),
    );
    final result = summarizeAgentBehavior(facts, asOf: through);
    expect(result.focusSampleCount, 11);
    expect(result.durationEstimateMinutes, 6);
    expect(result.durationP90Minutes, 10.5);
    expect(result.toJson()['duration_p90_minutes'], 10.5);
    expect(
      result.categories[AgentBehaviorCategory.recurring]
          ?.toJson()['duration_p90_minutes'],
      9,
    );
    expect(
      result.categories[AgentBehaviorCategory.adHoc]?.durationP90Minutes,
      isNull,
    );
  });
}

AgentBehaviorFact _focus(
  String id,
  DateTime at,
  int seconds, {
  AgentBehaviorCategory category = AgentBehaviorCategory.recurring,
}) => _fact(
  id,
  AgentBehaviorFactKind.focus,
  at,
  durationSeconds: seconds,
  category: category,
);

AgentBehaviorFact _fact(
  String id,
  AgentBehaviorFactKind kind,
  DateTime at, {
  int? durationSeconds,
  AgentBehaviorCategory category = AgentBehaviorCategory.recurring,
}) => AgentBehaviorFact(
  id: id,
  kind: kind,
  category: category,
  occurredAt: at,
  durationSeconds: durationSeconds,
);
