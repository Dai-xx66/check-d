import 'package:check_d/features/calendar/presentation/daily_detail_page.dart';
import 'package:check_d/features/courses/application/course_providers.dart';
import 'package:check_d/features/courses/domain/course_models.dart';
import 'package:check_d/features/schedule/application/day_schedule_providers.dart';
import 'package:check_d/features/schedule/domain/day_schedule_models.dart';
import 'package:check_d/features/statistics/application/statistics_providers.dart';
import 'package:check_d/features/statistics/domain/statistics_models.dart';
import 'package:check_d/features/tasks/application/task_providers.dart';
import 'package:check_d/features/tasks/domain/task_models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

final day = DateTime(2026, 9, 1);
final course = CourseDetails(
  id: 'course-1',
  name: '测试课程',
  colorValue: 0xffaabbcc,
  status: CourseStatus.active,
  createdAt: day,
  updatedAt: day,
  classroom: 'A101',
  semesterStartsOn: DateTime(2026, 8, 31),
  rules: [
    CourseScheduleRule(
      id: 'rule-1',
      courseId: 'course-1',
      weekday: DateTime.tuesday,
      weekRuleType: CourseWeekRuleType.everyWeek,
      startsAtMinute: 490,
      endsAtMinute: 590,
      createdAt: day,
      updatedAt: day,
    ),
  ],
);
DailyItemOverride exception(DayOverrideAction action, {int? start, int? end}) =>
    DailyItemOverride(
      id: 'override',
      itemType: DayItemType.course,
      itemId: 'rule-1',
      localDate: day,
      action: action,
      plannedStartMinute: start,
      plannedEndMinute: end,
      temporaryClassroom: action == DayOverrideAction.reschedule
          ? 'B202'
          : null,
      createdAt: day,
      updatedAt: day,
    );

Widget host({
  List<DailyItemOverride> exceptions = const [],
  List<TaskDetails> tasks = const [],
  bool error = false,
}) => ProviderScope(
  overrides: [
    calendarMonthProvider.overrideWith(
      (ref, month) => Stream.value(
        CalendarMonthData(
          month: month,
          days: [CalendarDayData(date: day, tasks: tasks)],
        ),
      ),
    ),
    coursesProvider.overrideWith(
      (ref) =>
          error ? Stream.error(StateError('failed')) : Stream.value([course]),
    ),
    scheduleTemplatesProvider.overrideWith(
      (ref) => Stream.value(const <ScheduleTemplateDetails>[]),
    ),
    semestersProvider.overrideWith(
      (ref) => Stream.value(const <SemesterDetails>[]),
    ),
    dailyOverridesProvider.overrideWith(
      (ref, date) => Stream.value(exceptions),
    ),
    statisticsDataProvider.overrideWith(
      (ref) => Stream.value(
        const StatisticsData(
          tags: [],
          sessions: [],
          tasks: [],
          reminderCompletions: [],
        ),
      ),
    ),
  ],
  child: MaterialApp(
    home: Scaffold(body: DailyDetailPanel(date: day)),
  ),
);

void main() {
  setUpAll(() => initializeDateFormatting('zh_CN'));
  for (final size in [const Size(390, 844), const Size(1280, 800)]) {
    testWidgets('课程单独显示且不计入任务统计 $size', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(host());
      await tester.pumpAndSettle();
      expect(find.text('测试课程'), findsOneWidget);
      expect(find.textContaining('08:10–09:50'), findsOneWidget);
      expect(find.text('当天没有安排'), findsNothing);
      expect(find.text('完成 0/0'), findsOneWidget);
      expect(find.text('计时 00:00'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('停课后不显示课程，不把该天说成有课', (tester) async {
    await tester.pumpWidget(
      host(exceptions: [exception(DayOverrideAction.skip)]),
    );
    await tester.pumpAndSettle();
    expect(find.text('测试课程'), findsNothing);
    expect(find.text('当天没有安排'), findsOneWidget);
  });
  testWidgets('临时调课展示调整后的时间和教室', (tester) async {
    await tester.pumpWidget(
      host(
        exceptions: [
          exception(DayOverrideAction.reschedule, start: 840, end: 920),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('测试课程'), findsOneWidget);
    expect(find.textContaining('14:00–15:20'), findsOneWidget);
    expect(find.textContaining('B202'), findsOneWidget);
    expect(find.textContaining('08:10–09:50'), findsNothing);
  });
  testWidgets('课程和任务一起显示，完成度仍只算任务', (tester) async {
    final task = TaskDetails(
      id: 'task-1',
      name: '测试事项',
      kind: TaskKind.oneTime,
      colorValue: 0xffcbaabc,
      status: TaskLifecycle.active,
      createdAt: day,
      updatedAt: day,
    );
    await tester.pumpWidget(host(tasks: [task]));
    await tester.pumpAndSettle();
    expect(find.text('测试课程'), findsOneWidget);
    expect(find.text('测试事项'), findsOneWidget);
    expect(find.text('完成 0/1'), findsOneWidget);
  });
  testWidgets('课程加载失败时明确提示，不误称无安排', (tester) async {
    await tester.pumpWidget(host(error: true));
    await tester.pumpAndSettle();
    expect(find.text('当天记录或课程加载失败，请稍后重试。'), findsOneWidget);
    expect(find.text('当天没有安排'), findsNothing);
  });
}
