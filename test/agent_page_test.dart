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
        expect(tester.takeException(), isNull);

        await tester.enterText(
          find.byKey(const ValueKey('agent-composer')),
          '创建一个学习事项',
        );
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

  testWidgets('failed request retains composer and locally added attachment', (
    tester,
  ) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    final repository = _FakeRepository(database);
    final gateway = _FakeGateway()..fail = true;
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
      const AgentAttachment(name: '课程说明.txt', kind: 'TXT', text: '资料只作为数据'),
    ]);
    await tester.pump();
    expect(gateway.calls, 0);
    await tester.enterText(
      find.byKey(const ValueKey('agent-composer')),
      '请先看看这些资料',
    );
    await tester.tap(find.byKey(const ValueKey('agent-send')));
    await tester.pumpAndSettle();
    expect(find.text('课程说明.txt'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('agent-composer')))
          .controller!
          .text,
      '请先看看这些资料',
    );
    expect(repository.applies, 0);
    expect(find.text('服务暂时不可用，请重试。'), findsOneWidget);
    gateway.fail = false;
    await tester.tap(find.byKey(const ValueKey('agent-send')));
    await tester.pumpAndSettle();
    expect(gateway.calls, 2);
    expect(repository.applies, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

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
      await tester.tap(find.byKey(const ValueKey('agent-send')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('agent-confirm')), findsNothing);
      expect(find.text('日期待确认.txt'), findsOneWidget);
      expect(find.textContaining('提醒：课表覆盖范围尚未确认。'), findsOneWidget);
      expect(repository.applies, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('phone composer remains visible above keyboard', (tester) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    final repository = _FakeRepository(database);
    addTearDown(() async {
      await repository.close();
      await database.close();
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpWidget(_host(repository, _FakeGateway()));
    await tester.pumpAndSettle();
    expect(
      tester.getRect(find.byKey(const ValueKey('agent-send'))).bottom,
      lessThanOrEqualTo(544),
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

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
  bool fail = false;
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
    if (fail) throw const AgentException('服务暂时不可用，请重试。');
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
