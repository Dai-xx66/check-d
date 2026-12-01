import 'dart:async';

import 'package:check_d/core/database/app_database.dart';
import 'package:check_d/core/theme/app_skin.dart';
import 'package:check_d/core/theme/app_theme.dart';
import 'package:check_d/features/agent/application/agent_providers.dart';
import 'package:check_d/features/agent/data/agent_gateway.dart';
import 'package:check_d/features/agent/data/agent_preference_rpc.dart';
import 'package:check_d/features/agent/data/agent_repository.dart';
import 'package:check_d/features/agent/domain/agent_models.dart';
import 'package:check_d/features/agent/domain/agent_preferences.dart';
import 'package:check_d/features/agent/presentation/agent_page.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  for (final width in [390.0, 1280.0]) {
    testWidgets(
      'learning preferences save or cancel through the real editor at $width',
      (tester) async {
        final database = AppDatabase.forTesting(NativeDatabase.memory());
        final repository = _FakeRepository(database);
        addTearDown(() async {
          await repository.close();
          await database.close();
        });
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(_host(repository, _FakeGateway()));
        await tester.pumpAndSettle();
        if (width < 1000) {
          await tester.tap(find.text('目标与资料'));
          await tester.pumpAndSettle();
        }

        Future<void> tapText(String text) async {
          final element = find.text(text);
          await tester.ensureVisible(element);
          await tester.tap(element);
          await tester.pumpAndSettle();
        }

        Future<void> enter(String label, String text, {int index = 0}) async {
          final field = find.widgetWithText(TextFormField, label).at(index);
          await tester.ensureVisible(field);
          await tester.enterText(field, text);
          await tester.pumpAndSettle();
        }

        expect(find.text('每天偏好时段  未设置'), findsOneWidget);
        await tapText('编辑偏好');
        await tapText('添加时段');
        await enter('开始时间', '09:00');
        await enter('结束时间', '08:30');
        await tapText('保存偏好');
        expect(find.text('须晚于开始时间'), findsOneWidget);
        expect(await tester.runAsync(repository.loadPreferences), isNull);

        await enter('结束时间', '10:00');
        await tapText('添加时段');
        await enter('开始时间', '21:30', index: 1);
        await enter('结束时间', '24:00', index: 1);
        await enter('专注时长', '40');
        await enter('休息间隔', '0');
        await tapText('保存偏好');
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.textContaining('09:00–10:00、21:30–24:00'), findsOneWidget);
        expect(find.textContaining('40 分钟'), findsOneWidget);
        final saved = await tester.runAsync(repository.loadPreferences);
        expect(saved?.preferredSlots.last.endMinute, 1440);
        expect(saved?.focusMinutes, 40);
        expect(saved?.breakMinutes, 0);

        await tapText('编辑偏好');
        await enter('专注时长', '20');
        await tapText('取消');
        expect(
          (await tester.runAsync(repository.loadPreferences))?.focusMinutes,
          40,
        );

        await tapText('编辑偏好');
        for (var index = 0; index < 2; index++) {
          final remove = find.byTooltip('移除此时段').first;
          await tester.ensureVisible(remove);
          await tester.tap(remove);
          await tester.pumpAndSettle();
        }
        await enter('专注时长', '');
        await enter('休息间隔', '');
        await tapText('保存偏好');
        expect(find.text('清空学习偏好？'), findsOneWidget);
        expect(await tester.runAsync(repository.loadPreferences), isNotNull);
        await tapText('返回编辑');
        expect(find.text('编辑学习偏好'), findsOneWidget);
        final afterCancel = await tester.runAsync(repository.loadPreferences);
        expect(afterCancel?.preferredSlots, hasLength(2));
        expect(afterCancel?.focusMinutes, 40);
        expect(afterCancel?.breakMinutes, 0);
        await tapText('保存偏好');
        await tapText('确认清空');
        expect(find.text('每天偏好时段  未设置'), findsOneWidget);
        expect(find.text('学习偏好已清空'), findsOneWidget);
        final cleared = await tester.runAsync(repository.loadPreferences);
        expect(cleared?.status, AgentPreferenceStatus.cleared);
        expect(cleared?.isEmpty, isTrue);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(Duration.zero);
      },
    );
  }

  testWidgets(
    'cloud preference conflict requires review before save and clear',
    (tester) async {
      final database = AppDatabase.forTesting(NativeDatabase.memory());
      final repository = _FakeRepository(database);
      addTearDown(() async {
        await repository.close();
        await database.close();
      });
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const stamp = '2026-11-28T08:30:00Z';
      var version = 1;
      var preferenceStatus = 'active';
      var stored = <String, Object?>{
        'preferred_slots': [
          {'weekday': 1, 'start_minute': 540, 'end_minute': 600},
        ],
        'focus_minutes': 25,
        'break_minutes': 5,
        'source': 'explicit',
      };
      final writes = <Map<String, Object?>>[];
      var reads = 0;
      final rpc = AgentPreferenceRpc(
        ownerId: 'owner-a',
        isCurrentOwner: () => true,
        transport: (function, arguments) async {
          if (function == 'get_preference_profile') {
            reads++;
            return {
              ...stored,
              'status': 'ok',
              'preference_status': preferenceStatus,
              'schema_version': 1,
              'data_version': version,
              'confirmed_at': stamp,
              'updated_at': stamp,
            };
          }
          writes.add(arguments);
          if (arguments['p_expected_version'] != version) {
            throw const PostgrestException(
              code: '40001',
              message: 'VERSION_CONFLICT',
            );
          }
          stored = Map<String, Object?>.from(arguments['p_profile']! as Map)
            ..remove('confirm');
          preferenceStatus = stored.remove('status')! as String;
          return {
            'saved': true,
            'user_id': 'owner-a',
            'source': 'explicit',
            'data_version': ++version,
            'schema_version': 1,
            'confirmed_at': stamp,
            'preference_status': preferenceStatus,
          };
        },
      );
      await tester.pumpWidget(
        _host(repository, _FakeGateway(), preferenceRpc: rpc),
      );
      await tester.pumpAndSettle();

      Future<void> tap(Finder element) async {
        await tester.ensureVisible(element);
        await tester.tap(element);
        await tester.pumpAndSettle();
      }

      Future<void> tapText(String text) => tap(find.text(text));
      Finder field(String label) => find.widgetWithText(TextFormField, label);

      Future<void> enter(String label, String value) async {
        await tester.ensureVisible(field(label));
        await tester.enterText(field(label), value);
        await tester.pumpAndSettle();
      }

      String? displayedValue(String label) =>
          tester.widget<TextFormField>(field(label)).initialValue;

      await tapText('目标与资料');
      await tapText('编辑偏好');
      expect(reads, 1);
      expect(displayedValue('专注时长'), '25');
      expect(displayedValue('周一 开始时间'), '09:00');
      await enter('专注时长', '45');
      // The same account saves from another device while this draft is open.
      version = 2;
      stored = {
        ...stored,
        'preferred_slots': [
          {'weekday': 3, 'start_minute': 1080, 'end_minute': 1140},
        ],
        'focus_minutes': 35,
        'break_minutes': 0,
      };
      await tapText('保存偏好');
      expect(find.textContaining('已读取新版本，请核对后重新确认'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '保存偏好'))
            .onPressed,
        isNull,
      );
      expect(writes.map((write) => write['p_expected_version']), [1]);
      expect(reads, 2);

      await tapText('取消');
      await tapText('编辑偏好');
      expect(displayedValue('专注时长'), '35');
      expect(displayedValue('休息间隔'), '0');
      expect(displayedValue('周三 开始时间'), '18:00');
      await enter('专注时长', '40');
      await tapText('保存偏好');
      expect(find.byType(AlertDialog), findsNothing);
      expect(writes.map((write) => write['p_expected_version']), [1, 2]);
      expect(writes.last['p_profile'], {
        'preferred_slots': [
          {'weekday': 3, 'start_minute': 1080, 'end_minute': 1140},
        ],
        'focus_minutes': 40,
        'break_minutes': 0,
        'source': 'explicit',
        'confirm': true,
        'status': 'active',
      });

      await tapText('编辑偏好');
      await tap(find.byTooltip('移除此时段'));
      await enter('专注时长', '');
      await enter('休息间隔', '');
      await tapText('保存偏好');
      expect(find.text('清空学习偏好？'), findsOneWidget);
      expect(writes, hasLength(2));
      await tapText('返回编辑');
      expect(writes, hasLength(2));
      await tapText('保存偏好');
      await tapText('确认清空');
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('学习偏好已清空'), findsOneWidget);
      expect(writes.map((write) => write['p_expected_version']), [1, 2, 3]);
      expect(writes.last['p_profile'], {
        'preferred_slots': <Object?>[],
        'focus_minutes': null,
        'break_minutes': null,
        'source': 'explicit',
        'confirm': true,
        'status': 'cleared',
      });
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
    },
  );

  for (final confirmingClear in [false, true]) {
    testWidgets(
      confirmingClear
          ? 'changing accounts dismisses pending preference clear confirmation'
          : 'changing accounts closes the preference editor and hides its draft',
      (tester) async {
        final database = AppDatabase.forTesting(NativeDatabase.memory());
        final firstAccount = AgentRepository(
          database: database,
          userId: 'owner-a',
        );
        addTearDown(database.close);
        await tester.runAsync(
          () => firstAccount.savePreferences(
            preferredSlots: const [],
            focusMinutes: 42,
            breakMinutes: null,
          ),
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              agentOwnerProvider.overrideWith(
                (ref) => ref.watch(_testOwnerProvider),
              ),
              agentOwnerGuardProvider.overrideWith(
                (ref) =>
                    (owner) => owner == ref.read(agentOwnerProvider),
              ),
              agentRepositoryProvider.overrideWith((ref) {
                final owner = ref.watch(agentOwnerProvider);
                return AgentRepository(
                  database: database,
                  userId: owner,
                  isCurrentOwner: () =>
                      ref.read(agentOwnerGuardProvider)(owner),
                );
              }),
              agentWorkspaceProvider.overrideWith(
                (ref) => Stream.value(const AgentWorkspace()),
              ),
            ],
            child: MaterialApp(
              theme: AppTheme.build(AppSkin.slate),
              home: const AgentPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final container = ProviderScope.containerOf(
          tester.element(find.byType(AgentPage)),
        );
        await tester.tap(find.text('目标与资料'));
        await tester.pumpAndSettle();
        expect(find.textContaining('42 分钟'), findsOneWidget);
        await tester.tap(find.text('编辑偏好'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextFormField, '专注时长'),
          confirmingClear ? '' : '70',
        );
        if (confirmingClear) {
          await tester.tap(find.text('保存偏好'));
          await tester.pumpAndSettle();
          expect(find.text('清空学习偏好？'), findsOneWidget);
        }
        container.read(_testOwnerProvider.notifier).change('owner-b');
        await tester.pumpAndSettle();
        expect(find.byType(AgentPage), findsOneWidget);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.textContaining('42 分钟'), findsNothing);
        expect(find.text('确认清空'), findsNothing);
        expect(find.textContaining('70 分钟'), findsNothing);
        expect(
          (await tester.runAsync(firstAccount.loadPreferences))?.focusMinutes,
          42,
        );
        expect(
          await tester.runAsync(
            container.read(agentRepositoryProvider).loadPreferences,
          ),
          isNull,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(Duration.zero);
      },
    );
  }

  for (final width in [390.0, 1280.0]) {
    testWidgets(
      'agent fits original app theme at $width and keeps changes pending',
      (tester) async {
        final database = AppDatabase.forTesting(NativeDatabase.memory());
        final repository = _FakeRepository(database);
        final gateway = _FakeGateway();
        addTearDown(() async {
          await repository.close();
          await database.close();
        });
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(_host(repository, gateway));
        await tester.pumpAndSettle();
        expect(find.text('CheckD 智能体'), findsOneWidget);
        expect(find.text('先说说，你想完成什么？'), findsOneWidget);
        await tester.tap(
          find.text(width < 600 ? 'WorkBuddy 指南' : '在 WorkBuddy 使用 CheckD'),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('CheckD 专属专家'), findsOneWidget);
        await tester.tap(find.text('知道了'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('智能导入课表'));
        await tester.pumpAndSettle();
        expect(find.text('导入教务课表'), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(gateway.calls, 0);
        expect(tester.takeException(), isNull);

        await tester.enterText(
          find.byKey(const ValueKey('agent-composer')),
          '创建一个学习事项',
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('agent-send')));
        await tester.pumpAndSettle();
        expect(gateway.calls, 1);
        expect(repository.applies, 0);
        expect(find.textContaining('待确认的改动'), findsOneWidget);
        await tester.ensureVisible(find.byKey(const ValueKey('agent-confirm')));
        await tester.tap(find.byKey(const ValueKey('agent-confirm')));
        await tester.pumpAndSettle();
        expect(repository.applies, 1);
        expect(find.byKey(const ValueKey('agent-confirm')), findsNothing);
        expect(find.text('已创建学习事项'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(Duration.zero);
      },
    );
  }

  testWidgets('school import verifies semester dates and asks before writing', (
    tester,
  ) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    final repository = _FakeRepository(database);
    final gateway = _FakeGateway()
      ..operations = const [
        AgentOperation(
          action: 'create_course',
          data: {
            'name': '高等数学',
            'semester': '2026-2027学年第一学期',
            'semesterStartsOn': '2026-09-07',
            'semesterEndsOn': '2027-01-08',
          },
        ),
      ];
    addTearDown(() async {
      await repository.close();
      await database.close();
    });
    await tester.pumpWidget(_host(repository, gateway));
    await tester.pumpAndSettle();
    await tester.tap(find.text('智能导入课表'));
    await tester.pumpAndSettle();
    final preview = find.byKey(const ValueKey('school-preview'));
    await tester.ensureVisible(preview);
    await tester.enterText(preview, '2026-2027学年第一学期\n周一 高等数学');
    await tester.pumpAndSettle();
    final attach = find.text('添加到本次对话');
    await tester.ensureVisible(attach);
    await tester.tap(attach);
    await tester.pumpAndSettle();
    expect(gateway.calls, 0);
    await tester.tap(find.text('AI 提取课程'));
    await tester.pumpAndSettle();
    expect(find.textContaining('请补充学年'), findsOneWidget);
    expect(find.byKey(const ValueKey('agent-confirm')), findsNothing);
    expect(repository.applies, 0);

    await tester.enterText(
      find.byKey(const ValueKey('agent-composer')),
      '第一周从 2026 年 9 月 7 日开始，学期结束日期为 2027/1/8。',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('agent-send')));
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(AgentPage)),
    );
    final operation = container
        .read(agentInteractionProvider)
        .pending!
        .operations
        .single;
    expect(operation.data['verifiedSchoolSemester'], isTrue);
    expect(operation.data['schoolCourseImport'], isTrue);
    expect(repository.applies, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final width in [390.0, 1280.0]) {
    testWidgets('structured school timetable makes a local preview at $width', (
      tester,
    ) async {
      final database = AppDatabase.forTesting(NativeDatabase.memory());
      final repository = _FakeRepository(database);
      final gateway = _FakeGateway();
      addTearDown(() async {
        await repository.close();
        await database.close();
      });
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(_host(repository, gateway));
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(AgentPage)),
      );
      container.read(agentInteractionProvider.notifier).addAttachments([
        const AgentAttachment(
          name: '学校课表',
          kind: '教务课表',
          text:
              '学年：2026-2027学年第1学期\n'
              '节次时间：1节 08:10-08:55；2节 09:05-09:50\n'
              '星期\t节次\t周次\t课程名称\t教室\t教师\n'
              '1\t1-2\t1-9周,14-16周\t高等数学\tA101\t老师',
        ),
      ]);
      await tester.pumpAndSettle();
      final button = find.byKey(const ValueKey('local-school-preview'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('school-first-monday')),
        '2026-09-01',
      );
      await tester.enterText(
        find.byKey(const ValueKey('school-week-count')),
        '18',
      );
      await tester.tap(
        find.byKey(const ValueKey('school-preview-confirm-dates')),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('第一周周一日期'), findsWidgets);
      expect(container.read(agentInteractionProvider).pending, isNull);
      expect(repository.applies, 0);
      await tester.enterText(
        find.byKey(const ValueKey('school-first-monday')),
        '2026-08-31',
      );
      await tester.tap(
        find.byKey(const ValueKey('school-preview-confirm-dates')),
      );
      await tester.pumpAndSettle();
      final pending = container.read(agentInteractionProvider).pending;
      expect(pending, isNotNull);
      expect(pending!.operations.single.action, 'create_course');
      expect(pending.operations.single.data['name'], '高等数学');
      expect(pending.operations.single.data['semesterStartsOn'], '2026-08-31');
      expect(pending.operations.single.data['semesterEndsOn'], '2027-01-03');
      expect(gateway.calls, 0);
      expect(repository.applies, 0);
      expect(
        container.read(agentInteractionProvider).attachments,
        hasLength(1),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  }

  testWidgets(
    'structured timetable confirmed in chat creates local preview only',
    (tester) async {
      final database = AppDatabase.forTesting(NativeDatabase.memory());
      final repository = _FakeRepository(database);
      repository.workspace = const AgentWorkspace(profile: {'autoApply': true});
      final gateway = _FakeGateway()..operations = const [];
      addTearDown(() async {
        await repository.close();
        await database.close();
      });
      await tester.pumpWidget(_host(repository, gateway));
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(AgentPage)),
      );
      final controller = container.read(agentInteractionProvider.notifier);
      controller.addAttachments(const [
        AgentAttachment(
          name: '课表',
          kind: '教务课表',
          text:
              '学年：2026-2027学年第1学期\n'
              '节次时间：1节 08:10-08:55；2节 09:05-09:50\n'
              '星期\t节次\t周次\t课程名称\t教室\t教师\n'
              '1\t1-2\t1-9周,14-16周\t高等数学\tA101\t老师',
        ),
      ]);
      await controller.send('2026年8月31日开始');
      await tester.pumpAndSettle();
      final callsBefore = gateway.calls;
      expect(await controller.send('共十八周没错'), isTrue);
      await tester.pumpAndSettle();
      final pending = container.read(agentInteractionProvider).pending!;
      expect(gateway.calls, callsBefore);
      expect(repository.applies, 0);
      expect(pending.operations.single.data['semesterStartsOn'], '2026-08-31');
      expect(pending.operations.single.data['semesterEndsOn'], '2027-01-03');
      expect(
        (pending.operations.single.data['rules'] as List).single['weekNumbers'],
        [1, 2, 3, 4, 5, 6, 7, 8, 9, 14, 15, 16],
      );
      expect(
        container.read(agentInteractionProvider).attachments,
        hasLength(1),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'invalid structured timetable does not fall back to model or write',
    (tester) async {
      final database = AppDatabase.forTesting(NativeDatabase.memory());
      final repository = _FakeRepository(database);
      final gateway = _FakeGateway()..operations = const [];
      addTearDown(() async {
        await repository.close();
        await database.close();
      });
      await tester.pumpWidget(_host(repository, gateway));
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(AgentPage)),
      );
      final controller = container.read(agentInteractionProvider.notifier);
      controller.addAttachments(const [
        AgentAttachment(
          name: '课表',
          kind: '教务课表',
          text:
              '学年：2026-2027学年第1学期\n'
              '节次时间：1节 08:10-08:55\n'
              '星期\t节次\t周次\t课程名称\t教室\t教师\n'
              '1\t1\t\t数学\tA101\t老师',
        ),
      ]);
      await controller.send('2026年8月31日开始');
      final before = gateway.calls;
      expect(await controller.send('共十八周没错'), isFalse);
      expect(gateway.calls, before);
      expect(container.read(agentInteractionProvider).pending, isNull);
      expect(container.read(agentInteractionProvider).error, contains('周次'));
      expect(
        container.read(agentInteractionProvider).attachments,
        hasLength(1),
      );
      expect(repository.applies, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('multiple timetables or ordinary questions do not auto import', (
    tester,
  ) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    final repository = _FakeRepository(database);
    final gateway = _FakeGateway()..operations = const [];
    addTearDown(() async {
      await repository.close();
      await database.close();
    });
    await tester.pumpWidget(_host(repository, gateway));
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(AgentPage)),
    );
    final controller = container.read(agentInteractionProvider.notifier);
    const timetable = AgentAttachment(
      name: '课表',
      kind: '教务课表',
      text:
          '学年：2026-2027学年第1学期\n'
          '节次时间：1节 08:10-08:55\n'
          '星期\t节次\t周次\t课程名称\t教室\t教师\n'
          '1\t1\t1-18周\t数学\tA101\t老师',
    );
    controller.addAttachments(const [timetable, timetable]);
    await controller.send('2026年8月31日开始');
    final before = gateway.calls;
    await controller.send('共十八周没错');
    expect(gateway.calls, before + 1);
    expect(container.read(agentInteractionProvider).pending, isNull);
    expect(repository.applies, 0);
    controller.removeAttachment(1);
    await controller.send('2026年8月31日开始');
    final beforeQuestion = gateway.calls;
    await controller.send('现在是第几周？');
    expect(gateway.calls, beforeQuestion + 1);
    expect(container.read(agentInteractionProvider).pending, isNull);
    expect(repository.applies, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('school semester confirmation spans user turns without writing', (
    tester,
  ) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    final repository = _FakeRepository(database);
    final gateway = _FakeGateway()
      ..operations = const [
        AgentOperation(
          action: 'create_course',
          data: {
            'name': '高等数学',
            'semester': '2026-2027学年第一学期',
            'semesterStartsOn': '2026-08-31',
            'semesterEndsOn': '2027-01-03',
          },
        ),
      ];
    addTearDown(() async {
      await repository.close();
      await database.close();
    });
    await tester.pumpWidget(_host(repository, gateway));
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(AgentPage)),
    );
    final controller = container.read(agentInteractionProvider.notifier);
    controller.addAttachments(const [
      AgentAttachment(name: '课表', kind: '教务课表', text: '周一 高等数学'),
    ]);
    await tester.pump();
    await controller.send('2026年8月31日开始');
    await tester.pumpAndSettle();
    expect(container.read(agentInteractionProvider).pending, isNull);
    await controller.send('共十八周没错');
    await tester.pumpAndSettle();
    final operation = container
        .read(agentInteractionProvider)
        .pending!
        .operations
        .single;
    expect(operation.data['verifiedSchoolSemester'], isTrue);
    expect(repository.applies, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('replacing timetable does not reuse prior user confirmation', (
    tester,
  ) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    final repository = _FakeRepository(database);
    final gateway = _FakeGateway()
      ..operations = const [
        AgentOperation(
          action: 'create_course',
          data: {
            'name': '高等数学',
            'semester': '2026-2027学年第一学期',
            'semesterStartsOn': '2026-08-31',
            'semesterEndsOn': '2027-01-03',
          },
        ),
      ];
    addTearDown(() async {
      await repository.close();
      await database.close();
    });
    await tester.pumpWidget(_host(repository, gateway));
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(AgentPage)),
    );
    final controller = container.read(agentInteractionProvider.notifier);
    controller.addAttachments(const [
      AgentAttachment(name: '旧课表', kind: '教务课表', text: '周一 数学'),
    ]);
    await controller.send('2026年8月31日开始');
    await tester.pumpAndSettle();
    controller.removeAttachment(0);
    controller.addAttachments(const [
      AgentAttachment(name: '新课表', kind: '教务课表', text: '周一 数学'),
    ]);
    await controller.send('共十八周没错');
    await tester.pumpAndSettle();
    expect(container.read(agentInteractionProvider).pending, isNull);
    expect(repository.applies, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test(
    'a truncated reply offers local preview only for a structured timetable',
    () async {
      final database = AppDatabase.forTesting(NativeDatabase.memory());
      final repository = _FakeRepository(database);
      final gateway = _FakeGateway()
        ..failure = const AgentException(
          '模型回复不完整。',
          code: 'truncated_proposal',
        );
      final container = ProviderContainer(
        overrides: [
          agentOwnerProvider.overrideWithValue('owner-a'),
          agentOwnerGuardProvider.overrideWithValue((_) => true),
          agentRepositoryProvider.overrideWithValue(repository),
          agentGatewayProvider.overrideWithValue(gateway),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await repository.close();
        await database.close();
      });
      final controller = container.read(agentInteractionProvider.notifier);
      expect(await controller.send('未来七天共安排七小时学习'), isFalse);
      expect(container.read(agentInteractionProvider).error, '模型回复不完整。');
      controller.addAttachments(const [
        AgentAttachment(name: '网页摘录', kind: '教务课表', text: '周一 高等数学'),
      ]);
      expect(await controller.send('提取课程'), isFalse);
      expect(container.read(agentInteractionProvider).error, '模型回复不完整。');
      controller.addAttachments(const [
        AgentAttachment(
          name: '教务网页课表',
          kind: '教务课表',
          text: '星期\t节次\t周次\t课程名称\t教室\t教师\n1\t1\t1-18周\t数学\tA101\t老师',
        ),
      ]);
      expect(await controller.send('提取课程'), isFalse);
      final failed = container.read(agentInteractionProvider);
      expect(failed.error, contains('本地生成课表预览'));
      expect(failed.attachments, hasLength(2));
      expect(failed.pending, isNull);
      expect(repository.applies, 0);
    },
  );

  for (final replyFails in [false, true]) {
    testWidgets(
      'mobile composer clears accepted text and preserves a new draft on '
      '${replyFails ? 'gateway failure' : 'reply'}',
      (tester) async {
        final database = AppDatabase.forTesting(NativeDatabase.memory());
        final repository = _FakeRepository(database);
        final reply = Completer<AgentProposal>();
        final gateway = _FakeGateway()..completion = reply;
        addTearDown(() async {
          await repository.close();
          await database.close();
        });
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(_host(repository, gateway));
        await tester.pumpAndSettle();
        final container = ProviderScope.containerOf(
          tester.element(find.byType(AgentPage)),
        );
        container.read(agentInteractionProvider.notifier).addAttachments(const [
          AgentAttachment(name: '课程说明.txt', kind: 'TXT', text: '课程资料'),
        ]);
        await tester.pump();
        final field = find.byKey(const ValueKey('agent-composer'));
        final send = find.byKey(const ValueKey('agent-send'));
        const request = '把七小时的复习安排到七天里';
        await tester.enterText(field, request);
        await tester.pump();
        await tester.tap(send);
        await tester.tap(send);
        await tester.pump();
        expect(repository.workspace.messages.map((m) => m.text), [request]);
        expect(gateway.calls, 1);
        expect(tester.widget<TextField>(field).controller!.text, isEmpty);
        expect(tester.widget<TextField>(field).enabled, isNot(false));

        // A new draft can even contain exactly the same text as the last send.
        await tester.enterText(field, request);
        await tester.pump();
        expect(tester.widget<IconButton>(send).onPressed, isNull);
        const failure = '服务暂时不可用，请重试。';
        if (replyFails) {
          reply.completeError(const AgentException(failure));
        } else {
          reply.complete(
            const AgentProposal(id: 'p1', reply: '已核对', contextRevision: 'r1'),
          );
        }
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(field).controller!.text, request);
        expect(tester.widget<IconButton>(send).onPressed, isNotNull);
        expect(repository.applies, 0);
        expect(find.text('课程说明.txt'), findsOneWidget);
        if (replyFails) {
          expect(repository.workspace.messages.map((m) => m.text), [request]);
          expect(
            find.ancestor(
              of: find.text(failure),
              matching: find.byType(SelectableText),
            ),
            findsOneWidget,
          );
        } else {
          expect(repository.workspace.messages.map((m) => m.text), [
            request,
            '已核对',
          ]);
        }
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('refused message write retains the unsent draft for retry', (
    tester,
  ) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    final repository = _FakeRepository(database)
      ..writeFailure = const AgentException('消息未能保存');
    final gateway = _FakeGateway();
    addTearDown(() async {
      await repository.close();
      await database.close();
    });
    await tester.pumpWidget(_host(repository, gateway));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('agent-composer'));
    final send = find.byKey(const ValueKey('agent-send'));
    const draft = '请先看看这些资料';
    await tester.enterText(field, draft);
    await tester.pump();
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, draft);
    expect(repository.workspace.messages, isEmpty);
    expect(gateway.calls, 0);
    expect(find.text('消息未能保存'), findsOneWidget);

    repository.writeFailure = null;
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    expect(
      repository.workspace.messages
          .where((m) => m.role == 'user')
          .map((m) => m.text),
      [draft],
    );
    expect(gateway.calls, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'a planning draft with a question becomes confirmable after an answer',
    (tester) async {
      final database = AppDatabase.forTesting(NativeDatabase.memory());
      final repository = _FakeRepository(database);
      const question = '哪天适合开始第一次复习？';
      final gateway = _FakeGateway()..questions = const [question];
      addTearDown(() async {
        await repository.close();
        await database.close();
      });
      await tester.pumpWidget(_host(repository, gateway));
      await tester.pumpAndSettle();
      final controller = ProviderScope.containerOf(
        tester.element(find.byType(AgentPage)),
      ).read(agentInteractionProvider.notifier);
      final field = find.byKey(const ValueKey('agent-composer'));
      final send = find.byKey(const ValueKey('agent-send'));
      final confirm = find.byKey(const ValueKey('agent-confirm'));
      await tester.enterText(field, '把七小时的复习安排到七天里');
      await tester.pump();
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(find.text(question), findsOneWidget);
      expect(find.textContaining('待补充的草稿'), findsOneWidget);
      expect(confirm, findsNothing);
      expect(await controller.apply(), isNull);
      expect(repository.applies, 0);

      gateway.questions = const [];
      await tester.enterText(field, '周一开始');
      await tester.pump();
      await tester.tap(send);
      await tester.pumpAndSettle();
      await tester.ensureVisible(confirm);
      expect(repository.applies, 0);
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(repository.applies, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'ordinary response never offers apply and preserves clarification material',
    (tester) async {
      final database = AppDatabase.forTesting(NativeDatabase.memory());
      final repository = _FakeRepository(database);
      final gateway = _FakeGateway()
        ..operations = const []
        ..warnings = const ['课表覆盖范围尚未确认。'];
      addTearDown(() async {
        await repository.close();
        await database.close();
      });
      await tester.pumpWidget(_host(repository, gateway));
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(AgentPage)),
      );
      container.read(agentInteractionProvider.notifier).addAttachments([
        const AgentAttachment(name: '日期待确认.txt', kind: 'TXT', text: '等待日期'),
      ]);
      await tester.enterText(
        find.byKey(const ValueKey('agent-composer')),
        '帮我核对课表',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('agent-send')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('agent-confirm')), findsNothing);
      expect(find.text('日期待确认.txt'), findsOneWidget);
      expect(find.textContaining('提醒：课表覆盖范围尚未确认。'), findsOneWidget);
      expect(repository.applies, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final (size, scale, keyboard) in [
    (const Size(390, 844), 1.0, 328.0),
    (const Size(360, 740), 2.0, 320.0),
  ]) {
    testWidgets(
      'phone keeps conversation and composer usable at $size / $scale',
      (tester) async {
        final database = AppDatabase.forTesting(NativeDatabase.memory());
        final repository = _FakeRepository(database);
        final gateway = _FakeGateway();
        repository.workspace = AgentWorkspace(
          messages: [
            AgentChatMessage(
              role: 'assistant',
              text: '明天想安排什么？',
              createdAt: DateTime(2026),
            ),
          ],
        );
        addTearDown(() async {
          await repository.close();
          await database.close();
        });
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        tester.view.padding = const FakeViewPadding(top: 28, bottom: 16);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetViewInsets);
        addTearDown(tester.view.resetPadding);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpWidget(_host(repository, gateway));
        await tester.pumpAndSettle();
        final field = find.byKey(const ValueKey('agent-composer'));
        final send = find.byKey(const ValueKey('agent-send'));
        final tools = find.byTooltip('对话工具');
        final messages = find.byKey(const ValueKey('agent-messages'));
        expect(find.text('目标与资料'), findsOneWidget);
        expect(
          tester.getSize(messages).height,
          greaterThan(size.height * 0.55),
        );
        expect(tester.getSize(tools).width, greaterThanOrEqualTo(48));
        expect(tester.getSize(send).height, greaterThanOrEqualTo(48));
        await tester.enterText(field, '安排复习\n重点是第一章\n吃晚饭前完成');
        tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
        tester.view.padding = const FakeViewPadding(top: 28);
        await tester.pumpAndSettle();
        final messageRect = tester.getRect(messages);
        final fieldRect = tester.getRect(field);
        expect(
          tester.getRect(send).bottom,
          lessThanOrEqualTo(size.height - keyboard),
        );
        expect(messageRect.bottom, lessThanOrEqualTo(fieldRect.top));
        expect(
          messageRect.height,
          greaterThan((size.height - keyboard) * 0.38),
        );
        expect(find.text('目标与资料'), findsNothing);
        expect(find.byTooltip('收起键盘'), findsOneWidget);
        expect(find.text('明天想安排什么？').hitTestable(), findsOneWidget);
        await tester.tap(tools);
        await tester.pumpAndSettle();
        for (final name in ['添加附件', '智能导入课表', '临时有事', '反馈进度']) {
          expect(find.text(name), findsOneWidget);
        }
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await tester.tap(send);
        await tester.pumpAndSettle();
        expect(gateway.calls, 1);
        expect(repository.applies, 0);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  test(
    'late response after owner changes cannot save reply or apply a proposal',
    () async {
      final database = AppDatabase.forTesting(NativeDatabase.memory());
      final repository = _FakeRepository(database);
      final gateway = _FakeGateway()..completion = Completer<AgentProposal>();
      var ownerValid = true;
      final container = ProviderContainer(
        overrides: [
          agentOwnerProvider.overrideWithValue('owner-a'),
          agentOwnerGuardProvider.overrideWithValue((_) => ownerValid),
          agentRepositoryProvider.overrideWithValue(repository),
          agentGatewayProvider.overrideWithValue(gateway),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await repository.close();
        await database.close();
      });
      final action = container
          .read(agentInteractionProvider.notifier)
          .send('更新日程');
      await Future<void>.delayed(Duration.zero);
      ownerValid = false;
      gateway.completion!.complete(
        const AgentProposal(
          id: 'late',
          reply: '不应写入',
          contextRevision: 'r1',
          operations: [
            AgentOperation(action: 'create_task', data: {'name': '不应创建'}),
          ],
        ),
      );
      expect(await action, isFalse);
      expect(
        repository.workspace.messages.where((m) => m.role == 'assistant'),
        isEmpty,
      );
      expect(repository.applies, 0);
      expect(container.read(agentInteractionProvider).pending, isNull);
    },
  );

  testWidgets(
    'switching account closes private forms and clears draft materials',
    (tester) async {
      final database = AppDatabase.forTesting(NativeDatabase.memory());
      final repository = _FakeRepository(database);
      addTearDown(() async {
        await repository.close();
        await database.close();
      });
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            agentOwnerProvider.overrideWith(
              (ref) => ref.watch(_testOwnerProvider),
            ),
            agentOwnerGuardProvider.overrideWithValue((_) => true),
            agentRepositoryProvider.overrideWithValue(repository),
            agentGatewayProvider.overrideWithValue(_FakeGateway()),
          ],
          child: MaterialApp(
            theme: AppTheme.build(AppSkin.slate),
            home: const AgentPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(AgentPage)),
      );
      await tester.enterText(
        find.byKey(const ValueKey('agent-composer')),
        '账号A的私有草稿',
      );
      container.read(agentInteractionProvider.notifier).addAttachments([
        const AgentAttachment(name: '账号A.txt', kind: 'TXT', text: '私有内容'),
      ]);
      await tester.tap(find.byTooltip('智能体选项'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('作息与时间预算'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      container.read(_testOwnerProvider.notifier).change('owner-b');
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('账号A.txt'), findsNothing);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('agent-composer')))
            .controller!
            .text,
        isEmpty,
      );
      expect(repository.applies, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final scenario in ['apply', 'course', 'questions', 'failure']) {
    test('optional automatic apply is bounded: $scenario', () async {
      final database = AppDatabase.forTesting(NativeDatabase.memory());
      final repository = _FakeRepository(database)
        ..workspace = const AgentWorkspace(profile: {'autoApply': true})
        ..failApply = scenario == 'failure';
      final gateway = _FakeGateway();
      if (scenario == 'course') {
        gateway.operations = const [
          AgentOperation(action: 'create_course', data: {'name': '英语'}),
        ];
      }
      if (scenario == 'questions') gateway.questions = const ['请先确认日期'];
      final container = ProviderContainer(
        overrides: [
          agentOwnerProvider.overrideWithValue('owner-a'),
          agentOwnerGuardProvider.overrideWithValue((_) => true),
          agentRepositoryProvider.overrideWithValue(repository),
          agentGatewayProvider.overrideWithValue(gateway),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await repository.close();
        await database.close();
      });
      final controller = container.read(agentInteractionProvider.notifier);
      controller.addAttachments([
        const AgentAttachment(name: '材料.txt', kind: 'TXT', text: '保留'),
      ]);
      final success = await controller.send('安排学习');
      final result = container.read(agentInteractionProvider);
      expect(repository.applies, scenario == 'apply' ? 1 : 0);
      expect(result.pending == null, scenario == 'apply');
      expect(result.appliedSummary != null, scenario == 'apply');
      expect(success, scenario != 'failure');
      if (scenario == 'failure') expect(result.attachments, hasLength(1));
    });
  }

  testWidgets(
    'structured feedback can link its learning task without applying it',
    (tester) async {
      final database = AppDatabase.forTesting(NativeDatabase.memory());
      final repository = _FakeRepository(database)
        ..workspace = const AgentWorkspace(
          taskLinks: [
            {'taskId': 'listening', 'title': '听力训练'},
          ],
        );
      addTearDown(() async {
        await repository.close();
        await database.close();
      });
      await tester.pumpWidget(_host(repository, _FakeGateway()));
      await tester.pumpAndSettle();
      await tester.tap(find.text('反馈进度'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('听力训练').last);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField).at(2), '完成一套听力，定位题较难');
      await tester.tap(find.text('查看记录预览'));
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(AgentPage)),
      );
      expect(
        container
            .read(agentInteractionProvider)
            .pending
            ?.operations
            .single
            .data['taskId'],
        'listening',
      );
      expect(repository.applies, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}

final _testOwnerProvider = NotifierProvider<_TestOwner, String>(_TestOwner.new);

class _TestOwner extends Notifier<String> {
  @override
  String build() => 'owner-a';
  void change(String value) => state = value;
}

Widget _host(
  _FakeRepository repository,
  _FakeGateway gateway, {
  AgentPreferenceRpc? preferenceRpc,
}) => ProviderScope(
  overrides: [
    agentOwnerProvider.overrideWithValue('owner-a'),
    agentOwnerGuardProvider.overrideWithValue((_) => true),
    agentRepositoryProvider.overrideWithValue(repository),
    agentGatewayProvider.overrideWithValue(gateway),
    if (preferenceRpc != null)
      agentPreferenceRpcProvider.overrideWithValue(preferenceRpc),
  ],
  child: MaterialApp(
    theme: AppTheme.build(AppSkin.slate),
    home: const AgentPage(),
  ),
);

class _FakeRepository extends AgentRepository {
  _FakeRepository(AppDatabase database)
    : super(database: database, userId: 'owner-a');
  AgentWorkspace workspace = const AgentWorkspace();
  final _changes = StreamController<AgentWorkspace>.broadcast();
  int applies = 0;
  bool failApply = false;
  AgentException? writeFailure;
  void _emit() {
    if (!_changes.isClosed) _changes.add(workspace);
  }

  Future<void> close() => _changes.close();
  @override
  Future<AgentWorkspace> loadWorkspace() async => workspace;
  @override
  Stream<AgentWorkspace> watchWorkspace() async* {
    yield workspace;
    yield* _changes.stream;
  }

  @override
  Future<AgentContext> buildContext() async =>
      const AgentContext(ownerId: 'owner-a', revision: 'r1', data: {});
  @override
  Future<void> appendMessage(AgentChatMessage message) async {
    if (writeFailure case final error?) throw error;
    workspace = workspace.copyWith(messages: [...workspace.messages, message]);
    _emit();
  }

  @override
  Future<AgentProposal> prepareProposal(AgentProposal proposal) async =>
      proposal;
  @override
  Future<AgentApplyResult> applyProposal(AgentProposal proposal) async {
    if (failApply) throw const AgentException('数据已变化，请重新预览。');
    applies++;
    return const AgentApplyResult(summary: '已创建学习事项', changedCount: 1);
  }
}

class _FakeGateway implements AgentGateway {
  AgentException? failure;
  int calls = 0;
  Completer<AgentProposal>? completion;
  List<String> warnings = const [];
  List<String> questions = const [];
  List<AgentOperation> operations = const [
    AgentOperation(
      action: 'create_task',
      data: {'name': '阅读练习', 'kind': 'oneTime'},
    ),
  ];
  @override
  Future<String> diagnose() async => '连接正常';
  @override
  Future<AgentProposal> propose({
    required String request,
    required AgentContext context,
    required List<AgentChatMessage> history,
    List<AgentAttachment> attachments = const [],
  }) async {
    calls++;
    if (failure case final error?) throw error;
    if (completion != null) return completion!.future;
    return AgentProposal(
      id: 'proposal-1',
      reply: '已核对。请先确认下面的改动。',
      contextRevision: context.revision,
      operations: operations,
      warnings: warnings,
      questions: questions,
    );
  }
}
