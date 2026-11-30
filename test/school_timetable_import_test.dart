import 'package:check_d/features/agent/application/school_timetable_import.dart';
import 'package:check_d/core/database/app_database.dart';
import 'package:check_d/core/sync/sync_queue_service.dart';
import 'package:check_d/features/agent/data/agent_repository.dart';
import 'package:check_d/features/agent/domain/agent_models.dart';
import 'package:check_d/features/calendar/domain/calendar_occurrence_builder.dart';
import 'package:check_d/features/courses/data/course_repository.dart';
import 'package:check_d/features/courses/data/semester_repository.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  String hm(int minute) =>
      '${(minute ~/ 60).toString().padLeft(2, '0')}:'
      '${(minute % 60).toString().padLeft(2, '0')}';
  final periods = List.generate(
    10,
    (i) => '${i + 1}节 ${hm(480 + i * 50)}-${hm(525 + i * 50)}',
  ).join('；');
  final rows = List.generate(44, (i) {
    final weeks = i == 0
        ? '1-9周,14-16周'
        : i == 1
        ? '2-8周(双),14周'
        : i == 2
        ? '第11周'
        : '1-18周';
    return '${i ~/ 10 + 1}\t${i % 10 + 1}\t$weeks\t课程$i\t教室$i\t教师$i';
  });
  String content(List<String> body) =>
      '学年：2026-2027学年第1学期\n学期代码：3\n'
      '节次时间：$periods\n星期\t节次\t周次\t课程名称\t教室\t教师\n${body.join('\n')}';
  AgentAttachment attachment(String text, {String note = ''}) =>
      AgentAttachment(name: '课表', kind: '教务课表', text: text, note: note);
  List<AgentOperation> run(
    String text, {
    DateTime? start,
    int weeks = 18,
    String note = '',
  }) => buildSchoolTimetableOperations(
    attachment: attachment(text, note: note),
    firstWeekMonday: start ?? DateTime(2026, 8, 31),
    totalWeeks: weeks,
  );

  test('完整 44 条规则逐条保真并构造同一学期的可确认提案', () {
    final result = run(content(rows));
    expect(result, hasLength(44));
    expect(result.every((op) => op.action == 'create_course'), isTrue);
    expect(
      result.every((op) => op.data['semesterStartsOn'] == '2026-08-31'),
      isTrue,
    );
    expect(
      result.every((op) => op.data['semesterEndsOn'] == '2027-01-03'),
      isTrue,
    );
    final first = result.first.data;
    expect(first['teacher'], '教师0');
    expect(first['classroom'], '教室0');
    final rule = (first['rules'] as List).single as Map;
    expect(rule['weekday'], 1);
    expect(rule['weekNumbers'], [1, 2, 3, 4, 5, 6, 7, 8, 9, 14, 15, 16]);
    expect(rule['startsAtMinute'], 480);
    expect(rule['endsAtMinute'], 525);
    expect(((result[1].data['rules'] as List).single as Map)['weekNumbers'], [
      2,
      4,
      6,
      8,
      14,
    ]);
    expect(((result[2].data['rules'] as List).single as Map)['weekNumbers'], [
      11,
    ]);
  });

  test('同课程不同时间合并规则，不同教师或教室不混合', () {
    final result = run(
      content([
        '1\t1\t1-18周\t数学\tA\t王老师',
        '2\t1\t1-18周\t数学\tA\t王老师',
        '3\t1\t1-18周\t数学\tB\t王老师',
      ]),
    );
    expect(result, hasLength(2));
    expect(result[0].data['rules'], hasLength(2));
    expect(result[1].data['classroom'], 'B');
  });

  test('最后一行空教室和教师被文本 trim 后仍保持为空', () {
    final text = content(['1\t1\t1-18周\t数学\t\t']).trim();
    final data = run(text).single.data;
    expect(data['classroom'], '');
    expect(data['teacher'], '');
  });

  test('缺失或无法识别的周次、节次、星期或学年不生成提案', () {
    for (final bad in [
      '1\t1\t\t课程\tA\tB',
      '1\t1\t某些周\t课程\tA\tB',
      '1\t1\t1-19周\t课程\tA\tB',
      '8\t1\t1-18周\t课程\tA\tB',
      '1\t11\t1-18周\t课程\tA\tB',
      '1\t1\t1-18周\t\tA\tB',
    ]) {
      expect(() => run(content([bad])), throwsA(isA<AgentException>()));
    }
    expect(
      () => run(content(rows), start: DateTime(2026, 9, 1)),
      throwsA(isA<AgentException>()),
    );
    expect(
      () => run(content(rows), note: '原课表超过提取上限，仅保留前部分'),
      throwsA(isA<AgentException>()),
    );
    expect(
      () => run(content(rows), note: '课表提取不完整：可能有超出数量上限或无法识别的课程'),
      throwsA(isA<AgentException>()),
    );
    expect(
      () => run(content(rows).replaceFirst('2026-2027', '2026-2029')),
      throwsA(isA<AgentException>()),
    );
  });

  test('来源重复、时间冲突、周次重复或节次时刻缺失时拒绝整个提案', () {
    final line = '1\t1\t1-18周\t数学\tA\t甲';
    expect(() => run(content([line, line])), throwsA(isA<AgentException>()));
    expect(
      () => run(content([line, '1\t1\t10-12周\t英语\tB\t乙'])),
      throwsA(isA<AgentException>()),
    );
    expect(
      () => run(content(['1\t1\t1-9周,9周\t数学\tA\t甲'])),
      throwsA(isA<AgentException>()),
    );
    expect(
      () => run(content([line]).replaceFirst('1节 08:00-08:45；', '')),
      throwsA(isA<AgentException>()),
    );
  });

  test('44 项预览不写入，确认后事务写入并允许撤销', () async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final repository = AgentRepository(
      database: database,
      userId: 'test-user',
      clock: () => DateTime(2026, 11, 23),
    );
    final candidate = AgentProposal(
      id: 'school-import-test',
      reply: '课表预览',
      contextRevision: (await repository.buildContext()).revision,
      operations: run(content(rows)),
    );
    final prepared = await repository.prepareProposal(candidate);
    expect(await database.select(database.semesterRecords).get(), isEmpty);
    expect(await database.select(database.courseRecords).get(), isEmpty);
    await repository.applyProposal(prepared);
    expect(await database.select(database.courseRecords).get(), hasLength(44));
    expect(
      await database.select(database.courseScheduleRuleRecords).get(),
      hasLength(44),
    );
    final semester =
        (await database.select(database.semesterRecords).get()).single;
    expect(semester.totalWeeks, 18);
    await repository.undoLast();
    final courses = await database.select(database.courseRecords).get();
    expect(courses.where((row) => row.deletedAt == null), isEmpty);
  });

  test('解析后写入的单双周规则在真实日历日期正确回放', () async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final repository = AgentRepository(
      database: database,
      userId: 'test-user',
      clock: () => DateTime(2026, 11, 23),
    );
    final operations = run(
      content(['1\t1\t1-9周,14-16周\t数学\tA\t甲', '2\t2\t2-8周(双),14周\t英语\t\t乙']),
    );
    final proposal = AgentProposal(
      id: 'calendar-roundtrip',
      reply: '课表预览',
      contextRevision: (await repository.buildContext()).revision,
      operations: operations,
    );
    await repository.applyProposal(await repository.prepareProposal(proposal));
    final queue = SyncQueueService(database);
    final courses = await CourseRepository(
      database: database,
      syncQueue: queue,
      userId: 'test-user',
    ).loadCourses();
    final semesters = await SemesterRepository(
      database: database,
      syncQueue: queue,
      userId: 'test-user',
    ).loadSemesters();
    expect(
      courses.where((course) => course.name == '英语').single.classroom,
      isNull,
    );
    List<String> titles(DateTime date) => buildCalendarOccurrencesForDate(
      date: date,
      tasks: [],
      courses: courses,
      overrides: [],
      semesters: semesters,
    ).map((occurrence) => occurrence.title).toList();
    expect(titles(DateTime(2026, 8, 31)), contains('数学'));
    expect(titles(DateTime(2026, 9, 1)), isNot(contains('英语')));
    expect(titles(DateTime(2026, 9, 8)), contains('英语'));
    expect(titles(DateTime(2026, 11, 2)), isNot(contains('数学')));
    expect(titles(DateTime(2026, 11, 30)), contains('数学'));
    expect(titles(DateTime(2026, 12, 1)), contains('英语'));
    expect(titles(DateTime(2026, 12, 21)), isNot(contains('数学')));
  });

  test('同一学期的同一课程规则重复导入被整体阻断，未写入新课程', () async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final repository = AgentRepository(
      database: database,
      userId: 'test-user',
      clock: () => DateTime(2026, 11, 23),
    );
    Future<AgentProposal> candidate(String id, List<String> source) async =>
        AgentProposal(
          id: id,
          reply: '课表预览',
          contextRevision: (await repository.buildContext()).revision,
          operations: run(content(source)),
        );
    const original = '1\t1\t1-9周,14-16周\t数学\tA\t甲';
    await repository.applyProposal(
      await repository.prepareProposal(
        await candidate('first-proposal', [original]),
      ),
    );
    expect(await database.select(database.courseRecords).get(), hasLength(1));
    final second = await candidate('new-proposal', [
      original,
      '2\t2\t1-18周\t英语\tB\t乙',
    ]);
    await expectLater(
      repository.prepareProposal(second),
      throwsA(
        isA<AgentException>().having(
          (e) => e.code,
          'code',
          'duplicate_school_course',
        ),
      ),
    );
    // apply independently rechecks too; a caller cannot bypass preview.
    await expectLater(
      repository.applyProposal(second),
      throwsA(
        isA<AgentException>().having(
          (e) => e.code,
          'code',
          'duplicate_school_course',
        ),
      ),
    );
    expect(await database.select(database.courseRecords).get(), hasLength(1));
    expect(
      await database.select(database.courseScheduleRuleRecords).get(),
      hasLength(1),
    );
    final partial = await candidate('partial-overlap', [
      '1\t1\t9-10周\t数学\tA\t甲',
    ]);
    await expectLater(
      repository.prepareProposal(partial),
      throwsA(
        isA<AgentException>().having(
          (e) => e.code,
          'code',
          'duplicate_school_course',
        ),
      ),
    );
  });

  test('不同周次或不同课程不被误判为重复', () async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final repository = AgentRepository(
      database: database,
      userId: 'test-user',
      clock: () => DateTime(2026, 11, 23),
    );
    Future<void> add(String id, List<String> source) async {
      final p = AgentProposal(
        id: id,
        reply: '课表预览',
        contextRevision: (await repository.buildContext()).revision,
        operations: run(content(source)),
      );
      await repository.applyProposal(await repository.prepareProposal(p));
    }

    await add('first', ['1\t1\t1-9周\t数学\tA\t甲']);
    await add('different-weeks', ['1\t1\t10-18周\t数学\tA\t甲']);
    await add('different-course', ['2\t2\t1-18周\t英语\tB\t乙']);
    expect(await database.select(database.courseRecords).get(), hasLength(3));
  });

  test('另一个账号的相同课表不会阻断当前账号导入', () async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    for (final user in ['user-a', 'user-b']) {
      final repository = AgentRepository(
        database: database,
        userId: user,
        clock: () => DateTime(2026, 11, 23),
      );
      final p = AgentProposal(
        id: 'import-$user',
        reply: '课表预览',
        contextRevision: (await repository.buildContext()).revision,
        operations: run(content(['1\t1\t1-18周\t数学\tA\t甲'])),
      );
      await repository.applyProposal(await repository.prepareProposal(p));
    }
    expect(await database.select(database.courseRecords).get(), hasLength(2));
  });
}
