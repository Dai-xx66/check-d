import 'package:check_d/app/app.dart';
import 'package:check_d/app/app_providers.dart';
import 'package:check_d/core/config/app_config.dart';
import 'package:check_d/core/database/app_database.dart';
import 'package:check_d/features/reviews/application/review_providers.dart';
import 'package:check_d/features/tasks/application/task_providers.dart';
import 'package:check_d/features/tasks/domain/task_models.dart';
import 'package:check_d/features/tasks/presentation/task_list_page.dart';
import 'package:check_d/shared/widgets/check_d_design.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

void main() {
  setUpAll(() => initializeDateFormatting('zh_CN'));

  testWidgets(
    'Today desktop footer cards share edges and search remains actionable',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 1000);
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
            tasksForDateProvider.overrideWith(
              (ref, date) => Stream.value(const <TaskDetails>[]),
            ),
            dailyTimerStateProvider.overrideWith(
              (ref, date) => Stream.value(
                TaskTimerState(sessions: const [], localDate: date),
              ),
            ),
            reviewProvider.overrideWith((ref, period) => Stream.value(null)),
          ],
          child: const CheckDApp(),
        ),
      );
      await tester.tap(find.widgetWithText(OutlinedButton, '离线体验'));
      await tester.pumpAndSettle();

      const quote = '专注当下，\n也照顾好自己的节奏。';
      final summary = _surfaceFor('今日总结');
      final review = _surfaceFor('今日复盘');
      final motivation = _surfaceFor(quote);
      final rail = _surfaceFor('迷你日历');
      final summaryRect = tester.getRect(summary);
      final reviewRect = tester.getRect(review);
      final motivationRect = tester.getRect(motivation);
      expect(reviewRect.top, summaryRect.top);
      expect(motivationRect.top, summaryRect.top);
      expect(reviewRect.bottom, summaryRect.bottom);
      expect(motivationRect.bottom, summaryRect.bottom);
      expect(motivationRect.left, tester.getRect(rail).left);
      expect(motivationRect.right, tester.getRect(rail).right);

      final search = find
          .ancestor(
            of: find.text('查看课程、事项...'),
            matching: find.byType(CheckDPressable),
          )
          .first;
      expect(tester.getSize(search).height, greaterThanOrEqualTo(44));
      expect(tester.widget<Text>(find.text('查看课程、事项...')).style?.fontSize, 13);
      await tester.tap(search);
      await tester.pumpAndSettle();
      expect(find.byType(TaskListPage), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      tester.view.physicalSize = const Size(1100, 900);
      await tester.pumpAndSettle();
      expect(find.text(quote), findsNothing);
      expect(tester.getRect(summary).bottom, tester.getRect(review).bottom);
      await tester.tap(find.byTooltip('打开日期与专注面板'));
      await tester.pumpAndSettle();
      expect(find.text(quote), findsOneWidget);
      expect(find.text('迷你日历'), findsOneWidget);
      Navigator.of(tester.element(find.text('迷你日历'))).pop();
      await tester.pumpAndSettle();

      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      expect(find.text('今日总结'), findsOneWidget);
      expect(find.text('查看课程、事项...'), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    },
  );
}

Finder _surfaceFor(String label) => find
    .ancestor(of: find.text(label), matching: find.byType(CheckDSurface))
    .first;
