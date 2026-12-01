import 'package:check_d/core/theme/app_skin.dart';
import 'package:check_d/core/theme/app_theme.dart';
import 'package:check_d/features/agent/application/agent_providers.dart';
import 'package:check_d/features/agent/domain/agent_behavior.dart';
import 'package:check_d/features/agent/domain/agent_models.dart';
import 'package:check_d/features/agent/presentation/agent_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

final _now = DateTime.utc(2026, 11, 25, 16, 30);

void main() {
  for (final width in [390.0, 1280.0]) {
    testWidgets('behavior summary remains readable and expandable at $width', (
      tester,
    ) async {
      const recurring = AgentBehaviorCategory.recurring;
      const oneTime = AgentBehaviorCategory.oneTime;
      const adHoc = AgentBehaviorCategory.adHoc;
      final summary = summarizeAgentBehavior([
        _focus('1', recurring, hour: 1, seconds: 2400),
        _focus('2', oneTime, hour: 2, seconds: 1200),
        _focus('3', adHoc, hour: 10, seconds: 2400),
        AgentBehaviorFact(
          id: 'completed-1',
          kind: AgentBehaviorFactKind.completion,
          category: recurring,
          occurredAt: _now,
        ),
        AgentBehaviorFact(
          id: 'changed-1',
          kind: AgentBehaviorFactKind.reschedule,
          category: oneTime,
          occurredAt: _now,
        ),
      ], asOf: _now);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(_host(summary));
      await tester.pumpAndSettle();
      if (width < 1000) {
        await tester.tap(find.text('目标与资料'));
        await tester.pumpAndSettle();
      }

      expect(find.text('学习行为摘要'), findsOneWidget);
      expect(find.text('本机记录 10月29日–11月26日 · 5 条样本'), findsOneWidget);
      expect(find.text('专注 3 次'), findsOneWidget);
      expect(find.text('完成 1 次'), findsOneWidget);
      expect(find.text('改期 1 次'), findsOneWidget);
      expect(find.text('单次专注约 40 分钟'), findsOneWidget);
      expect(find.text('参考度 低'), findsOneWidget);
      expect(find.text('按事项类型'), findsNothing);

      await _expand(tester);
      expect(find.text('按计时开始时间归类的专注时长占比'), findsOneWidget);
      expect(find.text('上午 06:00–12:00'), findsOneWidget);
      expect(find.text('60%'), findsOneWidget);
      expect(find.text('40%'), findsOneWidget);
      await tester.ensureVisible(find.text('临时计时'));
      await tester.pumpAndSettle();
      expect(find.text('周期任务'), findsOneWidget);
      expect(find.text('单次事项'), findsOneWidget);
      expect(find.text('临时计时').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('check-ins never appear as known focus durations', (
    tester,
  ) async {
    final summary = summarizeAgentBehavior([
      AgentBehaviorFact(
        id: 'completed-only',
        kind: AgentBehaviorFactKind.completion,
        category: AgentBehaviorCategory.recurring,
        occurredAt: _now,
      ),
    ], asOf: _now);
    await tester.pumpWidget(_host(summary));
    await tester.pumpAndSettle();
    await tester.tap(find.text('目标与资料'));
    await tester.pumpAndSettle();
    expect(find.text('专注 0 次'), findsOneWidget);
    expect(find.text('完成 1 次'), findsOneWidget);
    expect(find.text('单次专注时长未知'), findsOneWidget);
    expect(find.text('参考度 未知'), findsOneWidget);

    await _expand(tester);
    expect(find.text('未知'), findsNWidgets(4));
    expect(find.text('0%'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _expand(WidgetTester tester) async {
  final details = find.text('时段与类型');
  await tester.ensureVisible(details);
  await tester.pumpAndSettle();
  await tester.tap(details);
  await tester.pumpAndSettle();
}

AgentBehaviorFact _focus(
  String id,
  AgentBehaviorCategory category, {
  required int hour,
  required int seconds,
}) => AgentBehaviorFact(
  id: id,
  kind: AgentBehaviorFactKind.focus,
  category: category,
  occurredAt: DateTime.utc(2026, 11, 24, hour),
  durationSeconds: seconds,
);

Widget _host(AgentBehaviorSummary summary) => ProviderScope(
  overrides: [
    agentOwnerProvider.overrideWithValue('owner-a'),
    agentWorkspaceProvider.overrideWith(
      (ref) => Stream.value(const AgentWorkspace()),
    ),
    agentPreferenceProfileProvider.overrideWith((ref) => Stream.value(null)),
    agentBehaviorSummaryProvider.overrideWith((ref) => Stream.value(summary)),
  ],
  child: MaterialApp(
    theme: AppTheme.build(AppSkin.slate),
    home: const AgentPage(),
  ),
);
