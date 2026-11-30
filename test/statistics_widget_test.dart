import 'package:check_d/core/theme/app_theme.dart';
import 'package:check_d/features/statistics/application/statistics_providers.dart';
import 'package:check_d/features/statistics/domain/statistics_models.dart';
import 'package:check_d/features/statistics/presentation/statistics_page.dart';
import 'package:check_d/shared/widgets/check_d_design.dart';
import 'package:check_d/shared/widgets/mascot.dart';
import 'package:check_d/features/tasks/application/task_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime.now();
  final start = DateTime(now.year, now.month, now.day);
  final data = StatisticsData(
    tags: const [
      TimeTag('study', '学习', 0xFF3D73E8),
      TimeTag('health', '健康', 0xFF45A77A),
    ],
    sessions: [
      TimeEntry(
        taskId: 'a',
        tagId: 'study',
        start: start,
        end: start.add(const Duration(hours: 1)),
        durationSeconds: 3600,
        running: false,
      ),
      TimeEntry(
        taskId: 'b',
        tagId: 'health',
        start: start.add(const Duration(hours: 1)),
        end: start.add(const Duration(hours: 2)),
        durationSeconds: 3600,
        running: false,
      ),
    ],
    tasks: [
      StatisticsTask(
        id: 'a',
        name: '英语听力与阅读练习',
        iconName: 'headphones',
        colorValue: 0xFF3D73E8,
        days: [
          ExecutionDay(
            date: start,
            success: false,
            targetSeconds: 1800,
            storedTargetReached: true,
          ),
        ],
      ),
    ],
    reminderCompletions: [],
  );
  const emptyData = StatisticsData(
    tags: [],
    sessions: [],
    tasks: [],
    reminderCompletions: [],
  );

  for (final width in [320.0, 390.0, 1280.0]) {
    testWidgets('statistics periods and layout at width $width', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            statisticsDataProvider.overrideWith((ref) => Stream.value(data)),
            timerNowProvider.overrideWith(
              (ref) => Stream.value(start.add(const Duration(hours: 12))),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.light,
            home: const Scaffold(body: StatisticsPage()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('本周主动专注'), findsOneWidget);
      expect(find.text('0/1'), findsOneWidget);
      expectPanelPair(tester, '每日专注时长', '本周专注时间分布', sideBySide: width == 1280);
      expectPanelPair(
        tester,
        '先把目标调得更可持续',
        '周期事项表现',
        sideBySide: width == 1280,
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('年', skipOffstage: false));
      await tester.pumpAndSettle();
      expect(find.text('年度主动专注'), findsOneWidget);
      expect(find.text('12月'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('月', skipOffstage: false));
      await tester.pumpAndSettle();
      expect(find.text('本月主动专注'), findsOneWidget);
      expectPanelPair(tester, '每日专注时长', '本月专注时间分布', sideBySide: width == 1280);
      expect(tester.takeException(), isNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    });
  }

  testWidgets(
    'statistics empty state uses idle sheep without execution action',
    (tester) async {
      tester.view.physicalSize = const Size(390, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            statisticsDataProvider.overrideWith(
              (ref) => Stream.value(emptyData),
            ),
            timerNowProvider.overrideWith((ref) => Stream.value(start)),
          ],
          child: MaterialApp(
            theme: AppTheme.light,
            home: const Scaffold(body: StatisticsPage()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(CheckDSheep), findsOneWidget);
      expect(find.text('开始计时'), findsNothing);
      expect(find.text('这周还没有专注记录'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}

void expectPanelPair(
  WidgetTester tester,
  String leadingTitle,
  String trailingTitle, {
  required bool sideBySide,
}) {
  Rect cardBounds(String title) => tester.getRect(
    find.ancestor(of: find.text(title), matching: find.byType(CheckDSurface)),
  );

  final leading = cardBounds(leadingTitle);
  final trailing = cardBounds(trailingTitle);
  if (sideBySide) {
    expect(leading.right, lessThan(trailing.left));
    expect(leading.top, closeTo(trailing.top, .01));
    expect(leading.bottom, closeTo(trailing.bottom, .01));
  } else {
    expect(leading.bottom, lessThan(trailing.top));
  }
}
