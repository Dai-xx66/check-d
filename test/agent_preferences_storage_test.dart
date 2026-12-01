import 'dart:convert';
import 'dart:io';

import 'package:check_d/core/database/app_database.dart';
import 'package:check_d/features/agent/data/agent_preference_rpc.dart';
import 'package:check_d/features/agent/data/agent_repository.dart';
import 'package:check_d/features/agent/domain/agent_models.dart';
import 'package:check_d/features/agent/domain/agent_preferences.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'confirmed preferences survive closing and reopening the database',
    () async {
      final dir = await Directory.systemTemp.createTemp('checkd-preferences-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}${Platform.pathSeparator}checkd.db');
      final time = DateTime.utc(2026, 11, 24, 15);
      var database = AppDatabase.forTesting(NativeDatabase(file));
      try {
        final first = AgentRepository(
          database: database,
          userId: 'account-a',
          clock: () => time,
        );
        await first.saveProfile({'notes': '已有资料'});
        expect(await first.loadPreferences(), isNull);
        await first.savePreferences(
          preferredSlots: const [
            AgentPreferredSlot(startMinute: 1200, endMinute: 1260),
            AgentPreferredSlot(startMinute: 480, endMinute: 540),
          ],
          focusMinutes: 35,
          breakMinutes: 5,
        );
      } finally {
        await database.close();
      }

      database = AppDatabase.forTesting(NativeDatabase(file));
      try {
        final reopened = AgentRepository(
          database: database,
          userId: 'account-a',
        );
        final saved = await reopened.loadPreferences();
        expect(saved?.toJson(), {
          'preferred_slots': [
            {'start_minute': 480, 'end_minute': 540},
            {'start_minute': 1200, 'end_minute': 1260},
          ],
          'focus_minutes': 35,
          'break_minutes': 5,
          'source': 'explicit',
          'updated_at': time.toIso8601String(),
          'schema_version': 1,
          'data_version': null,
          'confirmed_at': time.toIso8601String(),
          'preference_status': 'active',
        });
        expect((await reopened.loadWorkspace()).profile['notes'], '已有资料');
        final other = AgentRepository(database: database, userId: 'account-b');
        expect(await other.loadPreferences(), isNull);
      } finally {
        await database.close();
      }
    },
  );

  test(
    'legacy preference rows keep their values without a server receipt',
    () async {
      final database = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(database.close);
      final legacyTime = DateTime.utc(2026, 11, 24, 15);
      final saveTime = legacyTime.add(const Duration(days: 1));
      await database
          .into(database.appSettings)
          .insert(
            AppSettingsCompanion.insert(
              key: 'agent.v1:account-a:preferences',
              value: jsonEncode({
                'preferred_slots': [
                  {'start_minute': 480, 'end_minute': 540},
                ],
                'focus_minutes': 4,
                'break_minutes': 0,
                'source': 'explicit',
                'updated_at': legacyTime.toIso8601String(),
              }),
              updatedAt: legacyTime,
            ),
          );
      final repository = AgentRepository(
        database: database,
        userId: 'account-a',
        clock: () => saveTime,
      );
      final legacy = (await repository.loadPreferences())!;
      expect(legacy.schemaVersion, 1);
      expect(legacy.dataVersion, isNull);
      expect(legacy.confirmedAt, isNull);
      expect(legacy.updatedAt, legacyTime);
      expect(legacy.focusMinutes, 4);
      expect(legacy.breakMinutes, 0);
      expect(legacy.preferredSlots.single.weekday, isNull);
      expect(() => legacy.toRpcWriteJson(), throwsFormatException);

      expect(legacy.status, AgentPreferenceStatus.active);
      expect(legacy.needsCorrection, isTrue);
      await expectLater(
        repository.savePreferences(
          preferredSlots: legacy.preferredSlots,
          focusMinutes: legacy.focusMinutes,
          breakMinutes: legacy.breakMinutes,
        ),
        throwsA(isA<AgentException>()),
      );
      expect((await repository.loadPreferences())?.toJson(), legacy.toJson());
      await repository.savePreferences(
        preferredSlots: legacy.preferredSlots,
        focusMinutes: 25,
        breakMinutes: legacy.breakMinutes,
      );
      final saved = (await repository.loadPreferences())!;
      expect(saved.confirmedAt, saveTime);
      expect(saved.dataVersion, isNull);
      expect(saved.focusMinutes, 25);
      expect(saved.breakMinutes, 0);
      expect(saved.needsCorrection, isFalse);
    },
  );

  test(
    'legacy local durations outside shared limits are retained and never sent',
    () async {
      final database = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(database.close);
      final legacyTime = DateTime.utc(2026, 11, 24, 15);
      const durations = [
        (1, 5),
        (4, 5),
        (481, 5),
        (1440, 5),
        (25, 121),
        (25, 1440),
      ];
      var rpcCalls = 0;

      for (final (index, (focus, rest)) in durations.indexed) {
        final owner = 'legacy-$index';
        await database
            .into(database.appSettings)
            .insert(
              AppSettingsCompanion.insert(
                key: 'agent.v1:$owner:preferences',
                value: jsonEncode({
                  'preferred_slots': [],
                  'focus_minutes': focus,
                  'break_minutes': rest,
                  'source': 'explicit',
                  'updated_at': legacyTime.toIso8601String(),
                }),
                updatedAt: legacyTime,
              ),
            );
        final repository = AgentRepository(database: database, userId: owner);
        final before = (await repository.loadPreferences())!;
        expect((before.focusMinutes, before.breakMinutes), (focus, rest));
        expect(before.needsCorrection, isTrue);
        final rpc = AgentPreferenceRpc(
          ownerId: owner,
          isCurrentOwner: () => true,
          transport: (_, _) async {
            rpcCalls++;
            return null;
          },
        );
        await expectLater(
          rpc.save(before, expectedVersion: 0),
          throwsA(
            isA<AgentException>().having(
              (error) => error.code,
              'code',
              'invalid_preference_input',
            ),
          ),
        );
        expect((await repository.loadPreferences())?.toJson(), before.toJson());
      }
      expect(rpcCalls, 0);
    },
  );

  test(
    'validation, explicit zero and clearing preserve owner boundaries',
    () async {
      final database = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(database.close);
      var active = true;
      final a = AgentRepository(
        database: database,
        userId: 'a',
        isCurrentOwner: () => active,
      );
      final b = AgentRepository(database: database, userId: 'b');
      await a.savePreferences(preferredSlots: const [], breakMinutes: 0);
      await b.savePreferences(preferredSlots: const [], focusMinutes: 25);
      expect((await a.loadPreferences())?.focusMinutes, isNull);
      expect((await a.loadPreferences())?.breakMinutes, 0);

      await expectLater(
        a.savePreferences(
          preferredSlots: const [
            AgentPreferredSlot(startMinute: 60, endMinute: 180),
            AgentPreferredSlot(startMinute: 120, endMinute: 240),
          ],
        ),
        throwsA(isA<AgentException>()),
      );
      expect((await a.loadPreferences())?.breakMinutes, 0);

      active = false;
      await expectLater(
        a.savePreferences(preferredSlots: const [], confirmClear: true),
        throwsA(
          isA<AgentException>().having(
            (e) => e.code,
            'code',
            'account_changed',
          ),
        ),
      );
      active = true;
      await a.savePreferences(preferredSlots: const []);
      expect((await a.loadPreferences())?.breakMinutes, 0);
      final cleared = await a.savePreferences(
        preferredSlots: const [],
        confirmClear: true,
      );
      expect(cleared?.status, AgentPreferenceStatus.cleared);
      expect(
        (await a.loadPreferences())?.status,
        AgentPreferenceStatus.cleared,
      );
      expect((await a.loadPreferences())?.isEmpty, isTrue);
      expect((await b.loadPreferences())?.focusMinutes, 25);
    },
  );

  test(
    'explicit clear survives a fresh database session and old empty data remains unset',
    () async {
      final dir = await Directory.systemTemp.createTemp('checkd-clear-pref-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}${Platform.pathSeparator}checkd.db');
      final clearedTime = DateTime.utc(2026, 11, 29, 16);
      var database = AppDatabase.forTesting(NativeDatabase(file));
      try {
        final repository = AgentRepository(
          database: database,
          userId: 'a',
          clock: () => clearedTime,
        );
        expect(
          await repository.savePreferences(preferredSlots: const []),
          isNull,
        );
        await repository.savePreferences(
          preferredSlots: const [],
          breakMinutes: 0,
        );
        await repository.savePreferences(
          preferredSlots: const [],
          confirmClear: true,
        );
        await database
            .into(database.appSettings)
            .insert(
              AppSettingsCompanion.insert(
                key: 'agent.v1:b:preferences',
                value: jsonEncode({
                  'preferred_slots': [],
                  'focus_minutes': null,
                  'break_minutes': null,
                  'source': 'explicit',
                  'updated_at': clearedTime.toIso8601String(),
                  'confirmed_at': clearedTime.toIso8601String(),
                }),
                updatedAt: clearedTime,
              ),
            );
      } finally {
        await database.close();
      }
      database = AppDatabase.forTesting(NativeDatabase(file));
      try {
        final a = AgentRepository(database: database, userId: 'a');
        final b = AgentRepository(database: database, userId: 'b');
        final cleared = (await a.loadPreferences())!;
        expect(cleared.status, AgentPreferenceStatus.cleared);
        expect(cleared.isEmpty, isTrue);
        expect(cleared.confirmedAt, clearedTime);
        expect(
          (await b.loadPreferences())?.status,
          AgentPreferenceStatus.unset,
        );
        await a.savePreferences(preferredSlots: const []);
        expect(
          (await a.loadPreferences())?.status,
          AgentPreferenceStatus.cleared,
        );
      } finally {
        await database.close();
      }
    },
  );
}
