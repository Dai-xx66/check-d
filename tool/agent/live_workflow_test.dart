// Explicit opt-in: flutter test --no-pub tool/agent/live_workflow_test.dart
// The local bridge must already be running. All business data is in-memory.
import 'dart:convert';
import 'dart:io';

import 'package:check_d/core/database/app_database.dart';
import 'package:check_d/core/sync/sync_queue_service.dart';
import 'package:check_d/features/agent/data/agent_gateway.dart';
import 'package:check_d/features/agent/data/agent_repository.dart';
import 'package:check_d/features/agent/domain/agent_models.dart';
import 'package:check_d/features/courses/data/course_repository.dart';
import 'package:check_d/features/courses/domain/course_models.dart';
import 'package:check_d/features/tasks/domain/task_models.dart'
    show localDateKey;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

Future<LocalAgentGateway> _liveGateway() async {
  final profile =
      Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'];
  final path =
      Platform.environment['CHECKD_AGENT_TEST_RUNTIME'] ??
      '$profile/.codex/tmp/checkd-agent-runtime.json';
  final runtime = jsonDecode(await File(path).readAsString()) as Map;
  return LocalAgentGateway(
    endpoint: Uri.parse(runtime['endpoint'] as String),
    token: runtime['token'] as String,
  );
}

void main() {
  test(
    'live model proposal → preview → confirm → update → archive → safe undo',
    () async {
      final gateway = await _liveGateway();
      final database = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(database.close);
      final agent = AgentRepository(
        database: database,
        userId: 'live-test-owner',
      );

      Future<AgentProposal> propose(String text) async {
        final context = await agent.buildContext();
        final result = await gateway.propose(
          request: text,
          context: context,
          history: (await agent.loadWorkspace()).messages,
        );
        return agent.prepareProposal(result);
      }

      final created = await propose(
        '添加一个不安排时间的单次事项“联调资料整理”，非计时，备注“先列目录”。只添加这一个事项，不要创建档案或改作息。',
      );
      expect(created.operations.map((o) => o.action), ['create_task']);
      expect(
        await database.select(database.localTasks).get(),
        isEmpty,
        reason: 'model and preview never write business data',
      );
      await agent.applyProposal(created);
      final task = (await database.select(database.localTasks).get()).single;
      expect(task.name, '联调资料整理');
      expect(
        await database.select(database.timerSessionRecords).get(),
        isEmpty,
      );
      expect(
        await database.select(database.taskCompletionRecords).get(),
        isEmpty,
      );

      final renamed = await propose('仅把“联调资料整理”改名为“联调资料归类”，不要改时间、类型或其他资料。');
      expect(renamed.operations.single.entityId, task.id);
      await agent.applyProposal(renamed);
      expect(
        (await database.select(database.localTasks).get()).single.name,
        '联调资料归类',
      );

      final archived = await propose('删除“联调资料归类”，保留历史。不要修改其他数据。');
      expect(archived.operations.single.action, 'archive_task');
      await agent.applyProposal(archived);
      expect(
        (await database.select(database.localTasks).get()).single.status ==
            'archived',
        true,
      );
      await agent.undoLast();
      final restored =
          (await database.select(database.localTasks).get()).single;
      expect(restored.id, task.id);
      expect(restored.status == 'archived', false);
      expect(restored.name, '联调资料归类');
      expect(
        await database.select(database.timerSessionRecords).get(),
        isEmpty,
      );
      expect(
        await database.select(database.taskCompletionRecords).get(),
        isEmpty,
      );

      final query = await propose('我现在有哪些事项？仅查询。');
      expect(query.operations, isEmpty);
      expect(query.reply, contains('联调资料归类'));
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'seven-day study plan survives preview and confirmation in the calendar',
    () async {
      final gateway = await _liveGateway();
      final database = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(database.close);
      const owner = 'week-plan-test';
      final agent = AgentRepository(database: database, userId: owner);
      final today = DateTime.now();
      final start = DateTime(today.year, today.month, today.day + 1);
      final end = start.add(const Duration(days: 6));
      final courseDay = start.add(const Duration(days: 2));
      await agent.saveProfile({
        'confirmedFrom': localDateKey(start),
        'confirmedThrough': localDateKey(end),
        'notes': '这七天的课表已核对，倾向晚间学习。',
      });
      final courses = CourseRepository(
        database: database,
        syncQueue: SyncQueueService(database),
        userId: owner,
      );
      final courseId = await courses.saveCourse(
        CourseDraft(
          name: '示例晚课',
          semester: '测试学期',
          colorValue: 0xFF7799AA,
          semesterStartsOn: start,
          semesterEndsOn: end,
        ),
      );
      await courses.saveScheduleRule(
        CourseScheduleRuleDraft(
          courseId: courseId,
          weekday: courseDay.weekday,
          weekRuleType: CourseWeekRuleType.everyWeek,
          startsAtMinute: 19 * 60,
          endsAtMinute: 21 * 60,
        ),
      );
      final proposal = await gateway.propose(
        request: '七天完成预计七小时的概率论网课，帮我安排闲暇时间',
        context: await agent.buildContext(),
        history: [
          AgentChatMessage(
            role: 'user',
            text: '从明天开始，把任务拆成学习时段写入日历。',
            createdAt: today,
          ),
        ],
      );
      final preview = await agent.prepareProposal(proposal);
      expect(
        preview.questions,
        isEmpty,
        reason: 'The app provides the write confirmation.',
      );
      expect(
        preview.operations.where((op) => op.action == 'create_task'),
        isNotEmpty,
      );
      expect(await database.select(database.localTasks).get(), isEmpty);
      await agent.applyProposal(preview);

      final days = (await agent.buildContext()).data['calendarDays'] as List;
      var total = 0;
      var foundCourse = false;
      for (final day in days) {
        final date = day['date'] as String;
        for (final event in day['events'] as List) {
          if (event['type'] == 'course' && date == localDateKey(courseDay)) {
            foundCourse = true;
          }
          if (event['type'] != 'task') continue;
          expect(date.compareTo(localDateKey(start)), greaterThanOrEqualTo(0));
          expect(date.compareTo(localDateKey(end)), lessThanOrEqualTo(0));
          final from = event['startMinute'] as int;
          final through = event['endMinute'] as int;
          expect(through, greaterThan(from));
          if (date == localDateKey(courseDay)) {
            expect(through <= 19 * 60 || from >= 21 * 60, isTrue);
          }
          total += through - from;
        }
      }
      expect(foundCourse, isTrue);
      expect(total, 420);
      expect(
        await database.select(database.timerSessionRecords).get(),
        isEmpty,
      );
      expect(
        await database.select(database.taskCompletionRecords).get(),
        isEmpty,
      );
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
