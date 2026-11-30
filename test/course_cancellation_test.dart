import 'dart:convert';

import 'package:check_d/app/app_providers.dart';
import 'package:check_d/core/database/app_database.dart';
import 'package:check_d/core/sync/sync_queue_service.dart';
import 'package:check_d/features/calendar/application/course_cancellation_service.dart';
import 'package:check_d/features/calendar/presentation/calendar_workspace.dart';
import 'package:check_d/features/courses/data/course_repository.dart';
import 'package:check_d/features/courses/data/semester_repository.dart';
import 'package:check_d/features/courses/domain/course_models.dart';
import 'package:check_d/features/schedule/data/day_schedule_repository.dart';
import 'package:check_d/features/schedule/domain/day_schedule_models.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

void main() {
  late AppDatabase database;
  late CourseRepository courses;
  late DayScheduleRepository schedule;
  late CourseCancellationService service;

  setUpAll(() => initializeDateFormatting('zh_CN'));

  setUp(() {
    database = AppDatabase.forTesting(NativeDatabase.memory());
    final queue = SyncQueueService(database);
    courses = CourseRepository(
      database: database,
      syncQueue: queue,
      userId: 'offline-user',
    );
    schedule = DayScheduleRepository(
      database: database,
      syncQueue: queue,
      userId: 'offline-user',
    );
    service = CourseCancellationService(
      database: database,
      courseRepository: courses,
      semesterRepository: SemesterRepository(
        database: database,
        syncQueue: queue,
        userId: 'offline-user',
      ),
      scheduleRepository: schedule,
      isCurrentOwner: () => true,
    );
  });

  tearDown(() => database.close());

  Future<String> addClass() => courses.saveCourse(
    const CourseDraft(name: '语言与表达', colorValue: 0xffaabbcc),
  );

  Future<String> addRule(String courseId, int weekday) =>
      courses.saveScheduleRule(
        CourseScheduleRuleDraft(
          courseId: courseId,
          weekday: weekday,
          weekRuleType: CourseWeekRuleType.everyWeek,
          startsAtMinute: 480,
          endsAtMinute: 540,
        ),
      );

  test(
    'week cancellation preserves other dates and queues both override kinds',
    () async {
      final monday = DateTime(2026, 11, 2);
      final sunday = DateTime(2026, 11, 8);
      final nextMonday = DateTime(2026, 11, 9);
      final course = await addClass();
      final rule = await addRule(course, DateTime.monday);
      final changed = await schedule.saveDailyOverride(
        DailyItemOverrideDraft(
          itemType: DayItemType.course,
          itemId: rule,
          localDate: monday,
          action: DayOverrideAction.courseChange,
          plannedStartMinute: 600,
          plannedEndMinute: 660,
        ),
      );
      final extra = await schedule.saveDailyOverride(
        DailyItemOverrideDraft(
          itemType: DayItemType.course,
          itemId: course,
          localDate: DateTime(2026, 11, 4),
          action: DayOverrideAction.extraCourse,
          plannedStartMinute: 600,
          plannedEndMinute: 660,
        ),
      );
      final other = await schedule.saveDailyOverride(
        DailyItemOverrideDraft(
          itemType: DayItemType.oneTime,
          itemId: 'task-1',
          localDate: monday,
          action: DayOverrideAction.reschedule,
          plannedStartMinute: 600,
          plannedEndMinute: 660,
        ),
      );
      final week = await service.preview(monday, sunday);
      expect(week.lessons, hasLength(2));
      expect(week.lessons.first.startMinute, 600);
      expect(week.lessons.last.extraCourseOverrideId, extra);
      expect(
        (await service.preview(monday, DateTime(2026, 11, 30))).lessons,
        hasLength(6),
      );

      expect(await service.apply(week), 2);
      expect((await service.preview(monday, sunday)).lessons, isEmpty);
      expect(
        (await service.preview(nextMonday, nextMonday)).lessons,
        hasLength(1),
      );
      expect((await courses.loadCourses()).single.rules.single.id, rule);
      final overrides = await schedule.loadOverridesForDate(monday);
      expect(
        overrides.map((item) => item.id),
        unorderedEquals([changed, other]),
      );
      expect(
        overrides.firstWhere((item) => item.id == changed).action,
        DayOverrideAction.skip,
      );
      final queued = await database.select(database.syncOperations).get();
      expect(
        queued.any((op) => op.entityId == extra && op.operation == 'archive'),
        isTrue,
      );
      expect(
        queued.any(
          (op) =>
              op.entityId == changed &&
              jsonDecode(op.payloadJson)['action'] == 'skip',
        ),
        isTrue,
      );
    },
  );

  test('changed course set awaits a fresh confirmation', () async {
    final date = DateTime(2026, 11, 2);
    final course = await addClass();
    await addRule(course, DateTime.monday);
    final before = await service.preview(date, date);
    await addRule(await addClass(), DateTime.monday);

    await expectLater(
      service.apply(before),
      throwsA(
        isA<CourseCancellationChanged>().having(
          (error) => error.latest.lessons.length,
          'new course count',
          2,
        ),
      ),
    );
    expect(await schedule.loadOverridesForDate(date), isEmpty);
    final reviewed = await service.preview(date, date);
    expect(await service.apply(reviewed), 2);
  });

  for (final width in [390.0, 1280.0]) {
    testWidgets('calendar opens the range preview at width $width', (
      tester,
    ) async {
      tester.view
        ..physicalSize = Size(width, 844)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final today = DateTime.now();
      await tester.runAsync(() async {
        await addRule(await addClass(), today.weekday);
      });
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(database),
            supabaseClientProvider.overrideWithValue(null),
          ],
          child: const MaterialApp(home: Scaffold(body: CalendarWorkspace())),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, '批量取消课程'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.widgetWithText(FilledButton, '确认取消课程'), findsOneWidget);
      expect(find.text('将取消 1 节课'), findsOneWidget);
      expect(find.textContaining('语言与表达'), findsWidgets);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('所选月'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '所选月'))
            .selected,
        isTrue,
      );
      await tester.tap(find.text('所选周'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '确认取消课程'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('已取消 1 节课'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  }
}
