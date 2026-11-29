import 'dart:io';

import 'package:check_d/core/database/app_database.dart';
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
        a.savePreferences(preferredSlots: const []),
        throwsA(
          isA<AgentException>().having(
            (e) => e.code,
            'code',
            'account_changed',
          ),
        ),
      );
      active = true;
      expect(await a.savePreferences(preferredSlots: const []), isNull);
      expect(await a.loadPreferences(), isNull);
      expect((await b.loadPreferences())?.focusMinutes, 25);
    },
  );
}
