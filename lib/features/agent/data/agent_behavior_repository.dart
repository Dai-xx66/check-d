import 'package:drift/drift.dart';

import '../../../core/database/app_database.dart';
import '../../schedule/domain/day_schedule_models.dart';
import '../../tasks/domain/task_models.dart';
import '../domain/agent_behavior.dart';
import '../domain/agent_models.dart';

/// Reads bounded, account-scoped records without altering task or timer state.
class AgentBehaviorRepository {
  AgentBehaviorRepository({
    required AppDatabase database,
    required String userId,
    required bool Function() isCurrentOwner,
    DateTime Function()? clock,
  }) : _database = database,
       _userId = userId,
       _isCurrentOwner = isCurrentOwner,
       _clock = clock ?? DateTime.now;

  final AppDatabase _database;
  final String _userId;
  final bool Function() _isCurrentOwner;
  final DateTime Function() _clock;

  Stream<AgentBehaviorSummary> watch() => _database
      .customSelect(
        'SELECT 1',
        readsFrom: {
          _database.localTasks,
          _database.taskCompletionRecords,
          _database.oneTimeReminderRecords,
          _database.timerSessionRecords,
          _database.adHocTimerRecords,
          _database.adHocTimerIntervalRecords,
          _database.dailyItemOverrideRecords,
        },
      )
      .watch()
      .asyncMap((_) => load());

  Future<AgentBehaviorSummary> load() => _database.transaction(() async {
    _assertOwner();
    final now = _clock().toUtc();
    final start = now.subtract(const Duration(days: agentBehaviorWindowDays));
    final tasks = await (_database.select(
      _database.localTasks,
    )..where((r) => r.userId.equals(_userId))).get();
    final categories = <String, AgentBehaviorCategory>{
      for (final task in tasks)
        if (_category(task.taskType) case final AgentBehaviorCategory category)
          task.id: category,
    };
    final sessions =
        await (_database.select(_database.timerSessionRecords)..where(
              (r) =>
                  r.userId.equals(_userId) &
                  r.startedAt.isBiggerOrEqualValue(start) &
                  r.endedAt.isNotNull() &
                  r.state.isIn([
                    TimerSessionStatus.finished.name,
                    TimerSessionStatus.paused.name,
                  ]),
            ))
            .get();
    final completions =
        await (_database.select(_database.taskCompletionRecords)..where(
              (r) =>
                  r.userId.equals(_userId) &
                  r.completedAt.isBiggerOrEqualValue(start) &
                  r.isSuccess.equals(true) &
                  r.exclusionReason.isNull(),
            ))
            .get();
    final oneTimeCompletions =
        await (_database.select(_database.oneTimeReminderRecords)..where(
              (r) =>
                  r.userId.equals(_userId) &
                  r.completedAt.isBiggerOrEqualValue(start),
            ))
            .get();
    final overrides =
        await (_database.select(_database.dailyItemOverrideRecords)..where(
              (r) =>
                  r.userId.equals(_userId) &
                  r.updatedAt.isBiggerOrEqualValue(start) &
                  r.action.equals(DayOverrideAction.reschedule.name) &
                  r.deletedAt.isNull(),
            ))
            .get();

    final interval = _database.adHocTimerIntervalRecords;
    final timer = _database.adHocTimerRecords;
    final adHocRows =
        await (_database.select(interval).join([
              innerJoin(
                timer,
                timer.id.equalsExp(interval.timerId) &
                    timer.userId.equals(_userId) &
                    timer.deletedAt.isNull(),
              ),
            ])..where(
              interval.userId.equals(_userId) &
                  interval.startedAt.isBiggerOrEqualValue(start) &
                  interval.endedAt.isNotNull(),
            ))
            .map((row) => row.readTable(interval))
            .get();
    _assertOwner();

    return summarizeAgentBehavior([
      for (final row in sessions)
        if (categories[row.taskId] case final AgentBehaviorCategory category)
          if (_validTiming(
            row.startedAt,
            row.endedAt,
            row.durationSeconds,
            now,
          ))
            AgentBehaviorFact(
              id: 'task:${row.id}',
              kind: AgentBehaviorFactKind.focus,
              category: row.isTemporary
                  ? AgentBehaviorCategory.adHoc
                  : category,
              occurredAt: row.startedAt,
              durationSeconds: row.durationSeconds,
            ),
      for (final row in adHocRows)
        if (_validTiming(row.startedAt, row.endedAt, row.durationSeconds, now))
          AgentBehaviorFact(
            id: 'interval:${row.id}',
            kind: AgentBehaviorFactKind.focus,
            category: AgentBehaviorCategory.adHoc,
            occurredAt: row.startedAt,
            durationSeconds: row.durationSeconds,
          ),
      for (final row in completions)
        if (categories[row.taskId] == AgentBehaviorCategory.recurring)
          AgentBehaviorFact(
            id: 'recurring:${row.id}',
            kind: AgentBehaviorFactKind.completion,
            category: AgentBehaviorCategory.recurring,
            occurredAt: row.completedAt!,
          ),
      for (final row in oneTimeCompletions)
        if (categories[row.taskId] == AgentBehaviorCategory.oneTime)
          AgentBehaviorFact(
            id: 'one-time:${row.taskId}',
            kind: AgentBehaviorFactKind.completion,
            category: AgentBehaviorCategory.oneTime,
            occurredAt: row.completedAt!,
          ),
      for (final row in overrides)
        if (categories[row.itemId] case final AgentBehaviorCategory category)
          if (row.itemType == category.name)
            AgentBehaviorFact(
              id: row.id,
              kind: AgentBehaviorFactKind.reschedule,
              category: category,
              occurredAt: row.updatedAt,
            ),
    ], asOf: now);
  });

  void _assertOwner() {
    if (_userId.isEmpty || !_isCurrentOwner()) {
      throw const AgentException('账号已变化，请重新打开智能体。', code: 'account_changed');
    }
  }
}

AgentBehaviorCategory? _category(String type) {
  if (type == TaskKind.recurring.name) return AgentBehaviorCategory.recurring;
  if (type == TaskKind.oneTime.name) return AgentBehaviorCategory.oneTime;
  return null;
}

bool _validTiming(DateTime start, DateTime? end, int seconds, DateTime now) =>
    end != null &&
    !end.isAfter(now) &&
    seconds > 0 &&
    seconds <= end.difference(start).inSeconds;
