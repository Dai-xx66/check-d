import 'package:check_d/app/app.dart';
import 'package:check_d/app/app_providers.dart';
import 'package:check_d/core/config/app_config.dart';
import 'package:check_d/core/database/app_database.dart';
import 'package:check_d/core/notifications/notification_providers.dart';
import 'package:check_d/core/notifications/notification_service.dart';
import 'package:check_d/core/sync/sync_queue_service.dart';
import 'package:check_d/features/calendar/presentation/calendar_page.dart';
import 'package:check_d/features/courses/application/course_providers.dart';
import 'package:check_d/features/courses/domain/course_models.dart';
import 'package:check_d/features/reviews/application/review_providers.dart';
import 'package:check_d/features/schedule/application/day_schedule_providers.dart';
import 'package:check_d/features/schedule/domain/day_schedule_models.dart';
import 'package:check_d/features/statistics/application/statistics_providers.dart';
import 'package:check_d/features/statistics/domain/statistics_models.dart';
import 'package:check_d/features/tasks/application/task_providers.dart';
import 'package:check_d/features/tasks/data/task_repository.dart';
import 'package:check_d/features/tasks/domain/task_models.dart';
import 'package:check_d/features/profile/presentation/appearance_settings_page.dart';
import 'package:check_d/features/profile/presentation/my_page.dart';
import 'package:check_d/features/profile/presentation/reminder_settings_page.dart';
import 'package:check_d/shared/widgets/check_d_design.dart';
import 'package:check_d/shared/widgets/mascot.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

void main() {
  setUpAll(() => initializeDateFormatting('zh_CN'));

  testWidgets('offline entry opens the app shell', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appConfigProvider.overrideWithValue(
            const AppConfig(supabaseUrl: '', supabaseAnonKey: ''),
          ),
          appDatabaseProvider.overrideWithValue(database),
          supabaseClientProvider.overrideWithValue(null),
          dailyTimerStateProvider.overrideWith(
            (ref, date) => Stream.value(
              TaskTimerState(sessions: const [], localDate: date),
            ),
          ),
          tasksForDateProvider.overrideWith(
            (ref, date) => Stream.value(const <TaskDetails>[]),
          ),
          reviewProvider.overrideWith((ref, period) => Stream.value(null)),
          coursesSnapshotProvider.overrideWith(
            (ref) => Future.value(const <CourseDetails>[]),
          ),
          dailyOverridesSnapshotProvider.overrideWith(
            (ref, date) => Future.value(const <DailyItemOverride>[]),
          ),
          adHocTimersForDateProvider.overrideWith(
            (ref, date) => Stream.value(const <AdHocTimerDetails>[]),
          ),
        ],
        child: const CheckDApp(),
      ),
    );

    expect(find.text('离线体验'), findsOneWidget);
    await tester.tap(find.widgetWithText(OutlinedButton, '离线体验'));
    await tester.pumpAndSettle();

    expect(find.text('今日待完成'), findsOneWidget);
    expect(find.text('三日日程'), findsOneWidget);
    expect(find.text('今日总结'), findsOneWidget);
    expect(find.text('专注时长'), findsOneWidget);
    expect(find.text('周期任务'), findsNothing);
    expect(find.text('单次事项'), findsNothing);
    expect(find.text('我的'), findsOneWidget);
    expect(find.text('复盘'), findsNothing);

    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();
    final mobilePanel = find
        .descendant(of: find.byType(Dialog), matching: find.byType(Material))
        .first;
    expect(tester.getCenter(mobilePanel), const Offset(195, 422));
    expect(tester.getSize(mobilePanel).width, lessThanOrEqualTo(358));
    await tester.tap(find.text('智能导入课表'));
    await tester.pumpAndSettle();
    expect(find.text('导入教务课表'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('今日待完成'), findsOneWidget);
    await tester.tap(find.text('我的'));
    await tester.pumpAndSettle();
    for (final label in ['学期与课程设置', '管理全部课程', '从课程表导入']) {
      await tester.ensureVisible(find.text(label));
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    expect(find.text('智能体导入'), findsOneWidget);
    expect(find.text('快速导入'), findsOneWidget);
    expect(find.text('文件导入'), findsOneWidget);
    await tester.tap(find.text('智能导入课表'));
    await tester.pumpAndSettle();
    expect(find.text('导入教务课表'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('mobile today splits pending and precisely scheduled items', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final today = dateOnly(DateTime.now());
    final createdAt = DateTime(2026);
    final pending = TaskDetails(
      id: 'pending',
      name: '背单词',
      kind: TaskKind.recurring,
      colorValue: 0xFF9B8BE8,
      status: TaskLifecycle.active,
      createdAt: createdAt,
      updatedAt: createdAt,
      recurringMode: RecurringExecutionMode.timed,
      targetDurationSeconds: 1800,
    );
    final scheduled = TaskDetails(
      id: 'scheduled',
      name: '数据库作业',
      kind: TaskKind.oneTime,
      colorValue: 0xFFEF8FA8,
      status: TaskLifecycle.active,
      createdAt: createdAt,
      updatedAt: createdAt,
      scheduledAt: DateTime(today.year, today.month, today.day, 14),
      oneTimeExecutionMode: OneTimeExecutionMode.untimed,
    );
    final untimedOneOff = TaskDetails(
      id: 'untimed-one-off',
      name: '临时阅读',
      kind: TaskKind.oneTime,
      colorValue: 0xFFF2AB79,
      status: TaskLifecycle.active,
      createdAt: createdAt,
      updatedAt: createdAt,
      availableFrom: today,
      deadline: TaskDeadline.dateOnly(today.add(const Duration(days: 1))),
      oneTimeExecutionMode: OneTimeExecutionMode.timed,
    );
    final carryOver = TaskDetails(
      id: 'carry-over',
      name: '补交实验报告',
      kind: TaskKind.oneTime,
      colorValue: 0xFFF2AB79,
      status: TaskLifecycle.active,
      createdAt: createdAt,
      updatedAt: createdAt,
      plannedDate: today.subtract(const Duration(days: 1)),
      deadline: TaskDeadline.dateOnly(today.add(const Duration(days: 2))),
      oneTimeExecutionMode: OneTimeExecutionMode.untimed,
    );
    final overdue = TaskDetails(
      id: 'overdue',
      name: '逾期论文',
      kind: TaskKind.oneTime,
      colorValue: 0xFFEF8FA8,
      status: TaskLifecycle.active,
      createdAt: createdAt,
      updatedAt: createdAt,
      availableFrom: today.subtract(const Duration(days: 2)),
      deadline: TaskDeadline.dateOnly(today.subtract(const Duration(days: 1))),
      oneTimeExecutionMode: OneTimeExecutionMode.untimed,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appConfigProvider.overrideWithValue(
            const AppConfig(supabaseUrl: '', supabaseAnonKey: ''),
          ),
          appDatabaseProvider.overrideWithValue(database),
          supabaseClientProvider.overrideWithValue(null),
          dailyTimerStateProvider.overrideWith(
            (ref, date) => Stream.value(
              TaskTimerState(sessions: const [], localDate: date),
            ),
          ),
          tasksForDateProvider.overrideWith((ref, date) {
            if (dateOnly(date) == today) {
              return Stream.value([
                pending,
                scheduled,
                untimedOneOff,
                carryOver,
                overdue,
              ]);
            }
            return Stream.value(const <TaskDetails>[]);
          }),
          coursesSnapshotProvider.overrideWith(
            (ref) => Future.value(const <CourseDetails>[]),
          ),
          dailyOverridesSnapshotProvider.overrideWith(
            (ref, date) => Future.value(const <DailyItemOverride>[]),
          ),
          adHocTimersForDateProvider.overrideWith(
            (ref, date) => Stream.value(const <AdHocTimerDetails>[]),
          ),
        ],
        child: const CheckDApp(),
      ),
    );

    await tester.tap(find.widgetWithText(OutlinedButton, '离线体验'));
    await tester.pumpAndSettle();

    expect(find.text('今日待完成'), findsOneWidget);
    expect(find.text('背单词'), findsWidgets);
    expect(find.text('临时阅读'), findsWidgets);
    expect(find.text('补交实验报告'), findsWidgets);
    expect(find.text('逾期论文'), findsWidgets);
    expect(find.text('数据库作业'), findsWidgets);
    expect(find.text('明天截止'), findsOneWidget);
    expect(find.text('计划未完成 · 待重新安排'), findsOneWidget);
    expect(find.text('已逾期 1 天'), findsOneWidget);
    expect(find.text('查看详情'), findsNothing);
    expect(find.byIcon(Icons.radio_button_unchecked_rounded), findsWidgets);
    expect(find.text('周期任务'), findsNothing);
    expect(find.text('单次事项'), findsNothing);
    expect(find.byType(CheckDSheep), findsNWidgets(5));
    expect(tester.takeException(), isNull);

    expect(find.widgetWithText(TextButton, '安排'), findsWidgets);
    await tester.tap(find.widgetWithText(TextButton, '安排').first);
    await tester.pumpAndSettle();
    expect(find.text('今天做'), findsOneWidget);
    expect(find.text('明天做'), findsOneWidget);
    expect(find.text('选择日期'), findsOneWidget);
    expect(find.text('设置具体时间'), findsOneWidget);
    expect(find.text('取消安排'), findsOneWidget);
    expect(find.text('修改截止时间'), findsOneWidget);
    Navigator.of(tester.element(find.text('今天做'))).pop();
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.byType(PageView));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(PageView), const Offset(-140, 0));
    await tester.pumpAndSettle();
    expect(find.text('明日待完成'), findsOneWidget);
    expect(find.text('回到今天'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('desktop width uses the desktop sidebar', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appConfigProvider.overrideWithValue(
            const AppConfig(supabaseUrl: '', supabaseAnonKey: ''),
          ),
          appDatabaseProvider.overrideWithValue(database),
          supabaseClientProvider.overrideWithValue(null),
          dailyTimerStateProvider.overrideWith(
            (ref, date) => Stream.value(
              TaskTimerState(sessions: const [], localDate: date),
            ),
          ),
          tasksForDateProvider.overrideWith(
            (ref, date) => Stream.value(const <TaskDetails>[]),
          ),
          reviewProvider.overrideWith((ref, period) => Stream.value(null)),
        ],
        child: const CheckDApp(),
      ),
    );

    await tester.tap(find.widgetWithText(OutlinedButton, '离线体验'));
    await tester.pumpAndSettle();

    expect(find.text('新建'), findsOneWidget);
    expect(find.text('我的'), findsOneWidget);
    expect(find.text('设置'), findsNothing);
    expect(find.text('立即开始计时'), findsOneWidget);
    expect(find.text('Check D'), findsOneWidget);
    expect(find.text('今日待完成'), findsOneWidget);
    expect(find.text('三日日程'), findsOneWidget);
    expect(find.text('今日时间轴'), findsOneWidget);
    expect(find.text('今日总结'), findsOneWidget);
    expect(find.text('今日复盘'), findsOneWidget);
    expect(find.text('迷你日历'), findsOneWidget);
    expect(find.textContaining('正在进行'), findsOneWidget);
    expect(find.text('近期事项'), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byType(CheckDSheep), findsNWidgets(4));
    expect(tester.takeException(), isNull);

    tester.view.physicalSize = const Size(1100, 800);
    await tester.pumpAndSettle();
    expect(find.text('Check D'), findsOneWidget);
    expect(find.text('三日日程'), findsOneWidget);
    expect(find.text('今日时间轴'), findsOneWidget);
    expect(find.text('周期任务'), findsNothing);
    await tester.tap(find.text('新建'));
    await tester.pumpAndSettle();
    final panel = find
        .descendant(of: find.byType(Dialog), matching: find.byType(Material))
        .first;
    expect(tester.getCenter(panel), const Offset(550, 400));
    expect(tester.getSize(panel).width, lessThanOrEqualTo(540));
    expect(find.text('周期任务'), findsOneWidget);
    await tester.tap(find.text('智能导入课表'));
    await tester.pumpAndSettle();
    expect(find.text('导入教务课表'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pageBack();
    await tester.pumpAndSettle();

    tester.view.physicalSize = const Size(2400, 1200);
    await tester.pumpAndSettle();
    await tester.tap(find.text('我的'));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(MyPage)).width, lessThanOrEqualTo(1280));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('desktop pending timed task starts without opening details', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final repository = TaskRepository(
      database: database,
      syncQueue: SyncQueueService(database),
      userId: 'offline-user',
    );
    final today = dateOnly(DateTime.now());
    await repository.saveRecurringTask(
      RecurringTaskDraft(
        name: '桌面待安排计时',
        colorValue: 0xFF9B8BE8,
        executionMode: RecurringExecutionMode.timed,
        targetDurationSeconds: 1800,
        schedulePreset: SchedulePreset.daily,
        weekdays: WeekdayMask.toDays(WeekdayMask.everyDay),
        startsOn: today,
        holidayPause: false,
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appConfigProvider.overrideWithValue(
            const AppConfig(supabaseUrl: '', supabaseAnonKey: ''),
          ),
          appDatabaseProvider.overrideWithValue(database),
          supabaseClientProvider.overrideWithValue(null),
          taskRepositoryProvider.overrideWithValue(repository),
        ],
        child: const CheckDApp(),
      ),
    );

    await tester.tap(find.widgetWithText(OutlinedButton, '离线体验'));
    await tester.pumpAndSettle();

    expect(find.text('桌面待安排计时'), findsOneWidget);
    expect(find.text('开始'), findsOneWidget);
    await tester.tap(find.text('开始'));
    await tester.pumpAndSettle();

    expect((await repository.getUnfinishedTimers()), hasLength(1));
    expect(find.text('暂停'), findsNWidgets(2));
    expect(find.textContaining('进行中'), findsWidgets);

    await tester.tap(find.text('暂停').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('已暂停'), findsWidgets);
    expect(find.text('继续'), findsNWidgets(2));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('mobile calendar opens the selected day details', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final today = dateOnly(DateTime.now());

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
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
          appConfigProvider.overrideWithValue(
            const AppConfig(supabaseUrl: '', supabaseAnonKey: ''),
          ),
          appDatabaseProvider.overrideWithValue(database),
          supabaseClientProvider.overrideWithValue(null),
          dailyTimerStateProvider.overrideWith(
            (ref, date) => Stream.value(
              TaskTimerState(sessions: const [], localDate: date),
            ),
          ),
          tasksForDateProvider.overrideWith(
            (ref, date) => Stream.value(const <TaskDetails>[]),
          ),
          calendarMonthProvider.overrideWith(
            (ref, month) =>
                Stream.value(CalendarMonthData(month: month, days: const [])),
          ),
        ],
        child: const CheckDApp(),
      ),
    );

    await tester.tap(find.widgetWithText(OutlinedButton, '离线体验'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.calendar_month_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.text('${today.day}').first);
    await tester.pumpAndSettle();

    expect(find.text('当天详情'), findsOneWidget);
    expect(find.text('当天完成度'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('desktop calendar keeps day details beside the month', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final month = DateTime(DateTime.now().year, DateTime.now().month);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coursesProvider.overrideWith((ref) => Stream.value(const <CourseDetails>[])),
          scheduleTemplatesProvider.overrideWith((ref) => Stream.value(const <ScheduleTemplateDetails>[])),
          semestersProvider.overrideWith((ref) => Stream.value(const <SemesterDetails>[])),
          dailyOverridesProvider.overrideWith((ref, date) => Stream.value(const <DailyItemOverride>[])),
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
          calendarMonthProvider.overrideWith(
            (ref, value) =>
                Stream.value(CalendarMonthData(month: value, days: const [])),
          ),
          dailyTimerStateProvider.overrideWith(
            (ref, date) => Stream.value(
              TaskTimerState(sessions: const [], localDate: date),
            ),
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: CalendarPage())),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('日历'), findsOneWidget);
    expect(find.text('${month.year}年 ${month.month}月'), findsOneWidget);
    expect(find.text('当天完成度'), findsOneWidget);
  });

  testWidgets('my page consolidates settings at phone and desktop widths', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);

    for (final size in [
      const Size(320, 720),
      const Size(390, 844),
      const Size(1280, 800),
    ]) {
      tester.view.physicalSize = size;
      await tester.pumpWidget(
        ProviderScope(
          key: ValueKey(size.width),
          overrides: [
            appDatabaseProvider.overrideWithValue(database),
            supabaseClientProvider.overrideWithValue(null),
            notificationPermissionStateProvider.overrideWith(
              (_) async => NotificationPermissionState.granted,
            ),
          ],
          child: const MaterialApp(home: MyPage()),
        ),
      );
      await tester.pumpAndSettle();

      for (final title in [
        '我的小羊',
        'CheckD 智能体',
        '作息模板',
        '学期与课程设置',
        '标签管理',
        '提醒设置',
        '外观设置',
        '账号与同步',
      ]) {
        expect(find.text(title), findsOneWidget);
      }
      for (final title in [
        '通知权限',
        '换皮肤',
        '更换图标',
        '默认事项设置',
        '小羊 / IP 设置',
        '闹钟设置',
        '数据备份',
        '数据与隐私',
        '帮助与反馈',
        '关于 App',
      ]) {
        expect(find.text(title), findsNothing);
      }

      if (size.width >= 900) {
        final scheduleCard = find
            .ancestor(
              of: find.text('作息模板'),
              matching: find.byType(CheckDSurface),
            )
            .first;
        final tagsCard = find
            .ancestor(
              of: find.text('标签管理'),
              matching: find.byType(CheckDSurface),
            )
            .first;
        expect(
          tester.getRect(scheduleCard).bottom,
          tester.getRect(tagsCard).bottom,
        );
      }

      await tester.ensureVisible(find.text('外观设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('外观设置'));
      await tester.pumpAndSettle();
      expect(find.byType(AppearanceSettingsPage), findsOneWidget);
      expect(find.text('换皮肤'), findsOneWidget);
      await tester.tap(find.text('更换图标'));
      await tester.pumpAndSettle();
      expect(find.text('图标可以与任意皮肤搭配。'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('提醒设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('提醒设置'));
      await tester.pumpAndSettle();
      expect(find.byType(ReminderSettingsPage), findsOneWidget);
      expect(find.text('通知权限已开启'), findsOneWidget);
      expect(find.text('默认提醒'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    }
  });
}
