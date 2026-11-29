import 'package:check_d/core/database/app_database.dart';
import 'package:check_d/core/sync/sync_queue_service.dart';
import 'package:check_d/features/agent/data/agent_behavior_repository.dart';
import 'package:check_d/features/agent/domain/agent_behavior.dart';
import 'package:check_d/features/agent/domain/agent_models.dart';
import 'package:check_d/features/schedule/data/day_schedule_repository.dart';
import 'package:check_d/features/schedule/domain/day_schedule_models.dart';
import 'package:check_d/features/tasks/data/task_repository.dart';
import 'package:check_d/features/tasks/domain/task_models.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'uses task and temporary timer facts and updates after a new record',
    () async {
      final database = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(database.close);
      final queue = SyncQueueService(database);
      final taskRepository = TaskRepository(
        database: database,
        syncQueue: queue,
        userId: 'a',
      );
      final schedule = DayScheduleRepository(
        database: database,
        syncQueue: queue,
        userId: 'a',
      );
      final summary = AgentBehaviorRepository(
        database: database,
        userId: 'a',
        isCurrentOwner: () => true,
      );
      final today = DateTime.now();
      final start = DateTime.now().toUtc().subtract(const Duration(days: 1));
      final recurring = await taskRepository.saveRecurringTask(_draft(today));
      final oneTime = await taskRepository.saveOneTimeReminder(
        const OneTimeReminderDraft(name: '资料', colorValue: 1),
      );

      await taskRepository.startTimer(recurring, now: start);
      await taskRepository.pauseTimer(
        recurring,
        now: start.add(const Duration(minutes: 20)),
      );
      await taskRepository.resumeTimer(
        recurring,
        now: start.add(const Duration(minutes: 30)),
      );
      await taskRepository.endTimer(
        recurring,
        now: start.add(const Duration(minutes: 70)),
      );

      final underSampled = await summary.load();
      expect(underSampled.focusSampleCount, 2);
      expect(underSampled.completedCount, 0);
      expect(underSampled.durationEstimateMinutes, isNull);
      final changed = summary.watch().firstWhere(
        (value) => value.focusSampleCount == 3,
      );

      final temporary = await schedule.createAdHocTimer(title: '实际临时计时');
      await schedule.startAdHocTimer(temporary, now: start);
      await schedule.endAdHocTimer(
        temporary,
        now: start.add(const Duration(minutes: 30)),
      );
      final updated = await changed.timeout(const Duration(seconds: 8));
      expect(updated.durationEstimateMinutes, 30);
      expect(updated.completedCount, 0);
      expect(
        updated.categories[AgentBehaviorCategory.recurring]?.focusSeconds,
        60 * 60,
      );
      expect(
        updated.categories[AgentBehaviorCategory.adHoc]?.focusSeconds,
        30 * 60,
      );

      await taskRepository.toggleRecurringCompletion(recurring, today);
      await taskRepository.toggleOneTimeCompletion(oneTime);
      await schedule.saveDailyOverride(
        DailyItemOverrideDraft(
          itemType: DayItemType.recurring,
          itemId: recurring,
          localDate: today,
          action: DayOverrideAction.reschedule,
          plannedStartMinute: 600,
          plannedEndMinute: 630,
        ),
      );
      final completed = await summary.load();
      expect(completed.focusSampleCount, 3);
      expect(completed.completedCount, 2);
      expect(completed.rescheduleCount, 1);
      expect(completed.sampleCount, 6);
      expect(
        completed.categories[AgentBehaviorCategory.oneTime]?.completionCount,
        1,
      );
    },
  );

  test(
    'ignores wrong-account parent, out-of-window and impossible durations',
    () async {
      final database = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(database.close);
      final queue = SyncQueueService(database);
      final now = DateTime.utc(2026, 11, 25, 12);
      final ownTasks = TaskRepository(
        database: database,
        syncQueue: queue,
        userId: 'a',
      );
      final foreignTasks = TaskRepository(
        database: database,
        syncQueue: queue,
        userId: 'b',
      );
      final own = await ownTasks.saveRecurringTask(_draft(now));
      final foreign = await foreignTasks.saveRecurringTask(_draft(now));
      var current = true;
      final summary = AgentBehaviorRepository(
        database: database,
        userId: 'a',
        isCurrentOwner: () => current,
        clock: () => now,
      );
      Future<void> insert(
        String id,
        String task,
        DateTime start,
        int activeSeconds,
      ) => database
          .into(database.timerSessionRecords)
          .insert(
            TimerSessionRecordsCompanion.insert(
              id: id,
              taskId: task,
              userId: 'a',
              startedAt: start,
              endedAt: Value(start.add(const Duration(minutes: 15))),
              durationSeconds: Value(activeSeconds),
              state: TimerSessionStatus.finished.name,
              createdAt: start,
              updatedAt: start,
            ),
          );

      await insert(
        'valid',
        own,
        now.subtract(const Duration(minutes: 20)),
        600,
      );
      await insert(
        'foreign-parent',
        foreign,
        now.subtract(const Duration(minutes: 20)),
        600,
      );
      await insert('old', own, now.subtract(const Duration(days: 29)), 600);
      await insert(
        'bad-duration',
        own,
        now.subtract(const Duration(minutes: 20)),
        901,
      );
      await insert(
        'future-end',
        own,
        now.subtract(const Duration(minutes: 5)),
        300,
      );
      expect((await summary.load()).focusSampleCount, 1);

      current = false;
      await expectLater(
        summary.load(),
        throwsA(
          isA<AgentException>().having(
            (e) => e.code,
            'code',
            'account_changed',
          ),
        ),
      );
    },
  );

  test(
    'classifies only explicit temporary sessions and preserves raw rows',
    () async {
      final database = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(database.close);
      final now = DateTime.utc(2026, 11, 25, 12);
      final start = now.subtract(const Duration(minutes: 30));
      final end = start.add(const Duration(minutes: 10));
      final tasks = TaskRepository(
        database: database,
        syncQueue: SyncQueueService(database),
        userId: 'a',
      );
      final taskId = await tasks.saveRecurringTask(_draft(now));

      Future<void> session(
        String id,
        int duration, {
        String? tagId,
        Value<bool> temporary = const Value.absent(),
      }) async {
        await database
            .into(database.timerSessionRecords)
            .insert(
              TimerSessionRecordsCompanion.insert(
                id: id,
                taskId: taskId,
                userId: 'a',
                tagId: Value(tagId),
                startedAt: start,
                endedAt: Value(end),
                durationSeconds: Value(duration),
                isTemporary: temporary,
                state: TimerSessionStatus.finished.name,
                createdAt: start,
                updatedAt: end,
              ),
            );
      }

      await session('historical', 120, tagId: 'temporary');
      await session('explicit', 300, temporary: const Value(true));
      await session('invalid', 29000, temporary: const Value(true));
      await session('measured-long', 540 * 60, temporary: const Value(false));

      final longStart = now.subtract(const Duration(hours: 10));
      await (database.update(database.timerSessionRecords)
            ..where((row) => row.id.equals('measured-long')))
          .write(TimerSessionRecordsCompanion(startedAt: Value(longStart)));

      final summary = await AgentBehaviorRepository(
        database: database,
        userId: 'a',
        isCurrentOwner: () => true,
        clock: () => now,
      ).load();

      expect(summary.focusSampleCount, 3);
      expect(summary.durationEstimateMinutes, 5);
      expect(summary.durationP90Minutes, isNull);
      expect(
        summary.categories[AgentBehaviorCategory.recurring]?.focusSamples,
        2,
      );
      expect(
        summary.categories[AgentBehaviorCategory.recurring]?.focusSeconds,
        32520,
      );
      expect(
        summary.categories[AgentBehaviorCategory.adHoc]?.focusSeconds,
        300,
      );
      final rows = await database.select(database.timerSessionRecords).get();
      expect(rows, hasLength(4));
      expect(
        rows.singleWhere((row) => row.id == 'invalid').durationSeconds,
        29000,
      );
      expect(
        rows.singleWhere((row) => row.id == 'historical').isTemporary,
        isFalse,
      );
    },
  );

  test(
    'adHoc counts only valid ended intervals linked to the owned timer',
    () async {
      final database = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(database.close);
      final now = DateTime.utc(2026, 11, 25, 12);
      final start = now.subtract(const Duration(minutes: 30));
      final end = start.add(const Duration(minutes: 10));

      Future<void> timer(
        String id,
        String owner, {
        bool deleted = false,
      }) async {
        await database
            .into(database.adHocTimerRecords)
            .insert(
              AdHocTimerRecordsCompanion.insert(
                id: id,
                userId: owner,
                title: '临时计时',
                colorValue: 1,
                startedAt: start,
                timerStatus: const Value('running'),
                accumulatedDurationSeconds: const Value(7200),
                createdAt: start,
                updatedAt: start,
                deletedAt: deleted ? Value(end) : const Value.absent(),
              ),
            );
      }

      Future<void> interval(
        String id,
        String parent,
        String owner, {
        DateTime? endedAt,
      }) async {
        await database
            .into(database.adHocTimerIntervalRecords)
            .insert(
              AdHocTimerIntervalRecordsCompanion.insert(
                id: id,
                timerId: parent,
                userId: owner,
                startedAt: start,
                endedAt: Value(endedAt),
                durationSeconds: const Value(600),
                createdAt: start,
                updatedAt: start,
              ),
            );
      }

      await timer('own', 'a');
      await timer('deleted', 'a', deleted: true);
      await timer('other', 'b');
      await interval('closed', 'own', 'a', endedAt: end);
      await interval('still-open', 'own', 'a');
      await interval('deleted-parent', 'deleted', 'a', endedAt: end);
      await interval('foreign-parent', 'other', 'a', endedAt: end);
      await interval('foreign-interval', 'own', 'b', endedAt: end);

      final summary = await AgentBehaviorRepository(
        database: database,
        userId: 'a',
        isCurrentOwner: () => true,
        clock: () => now,
      ).load();
      expect(summary.focusSampleCount, 1);
      expect(summary.completedCount, 0);
      final temporary = summary.categories[AgentBehaviorCategory.adHoc]!;
      expect(temporary.focusSamples, 1);
      expect(temporary.focusSeconds, 600);
      expect(temporary.durationEstimateMinutes, isNull);
      expect(temporary.durationP90Minutes, isNull);
      expect(
        (summary.toJson()['categories']! as Map)['adHoc'],
        temporary.toJson(),
      );
    },
  );
}

RecurringTaskDraft _draft(DateTime today) => RecurringTaskDraft(
  name: '周期练习',
  colorValue: 1,
  executionMode: RecurringExecutionMode.timed,
  targetDurationSeconds: 600,
  schedulePreset: SchedulePreset.daily,
  weekdays: const {1, 2, 3, 4, 5, 6, 7},
  startsOn: today.subtract(const Duration(days: 40)),
  holidayPause: false,
);
