import 'package:check_d/core/database/app_database.dart';
import 'package:check_d/features/agent/data/agent_repository.dart';
import 'package:check_d/features/agent/domain/agent_models.dart';
import 'package:check_d/features/agent/domain/agent_schedule_engine.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'complete occupied intervals and weekly limits shape the daily windows',
    () {
      final result = AgentScheduleEngine.dailyAvailability(
        now: DateTime(2026, 11, 23, 8, 12, 25),
        profile: {
          'confirmedFrom': '2026-11-23',
          'confirmedThrough': '2026-11-30',
          'learningShare': .5,
          'sleepStartMinute': 1380,
          'sleepEndMinute': 450,
          'livingMinutesPerDay': 180,
        },
        calendarDays: [
          {
            'date': '2026-11-23',
            'events': [
              {'type': 'course', 'startMinute': 600, 'endMinute': 660},
              {
                'type': 'task',
                'managed': true,
                'startMinute': 700,
                'endMinute': 720,
              },
              {'type': 'task', 'startMinute': 720, 'endMinute': 750},
            ],
          },
          {'date': '2026-11-24'},
          {'date': '2026-11-25', 'unknownDuration': true},
          {'date': '2026-11-30'},
          {'date': '2026-12-01'},
        ],
        busyPeriods: [
          {'date': '2026-11-23', 'startMinute': 645, 'durationMinutes': 45},
        ],
      );
      expect(result[0], {
        'date': '2026-11-23',
        'status': 'available',
        'windows': [
          [493, 600],
          [690, 700],
          [750, 1380],
        ],
        'weekRemainingMinutes': 670,
      });
      expect(result[1]['weekRemainingMinutes'], 670);
      expect(result[2], {
        'date': '2026-11-25',
        'status': 'unknownDuration',
        'windows': [],
      });
      expect(result[3]['weekRemainingMinutes'], 375);
      expect(result[4], {
        'date': '2026-12-01',
        'status': 'unconfirmed',
        'windows': [],
      });
    },
  );

  test(
    'cloud summary covers the local horizon and never joins omitted gaps',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final agent = AgentRepository(
        database: db,
        userId: 'availability-owner',
        clock: () => DateTime(2026, 11, 23, 8),
      );
      await agent.saveProfile({
        'confirmedFrom': '2026-11-23',
        'confirmedThrough': '2027-01-31',
      });
      const target = '2026-12-20';
      await agent.applyProposal(
        AgentProposal(
          id: 'availability-busy',
          reply: '临时占用',
          contextRevision: (await agent.buildContext()).revision,
          operations: [
            for (var i = 0; i < 52; i++)
              AgentOperation(
                action: 'add_busy_period',
                data: {
                  'date': target,
                  'startMinute': 480 + i * 10,
                  'durationMinutes': 5,
                },
              ),
          ],
        ),
      );
      final context = await agent.buildContext();
      final cloud = context.toJson();
      expect(cloud['calendarTruncated'], isTrue);
      expect(cloud['calendarDays'] as List, hasLength(21));
      expect((cloud['dailyAvailability'] as List).length, 60);
      final full = (context.data['dailyAvailability'] as List).singleWhere(
        (row) => row['date'] == target,
      );
      final sent = (cloud['dailyAvailability'] as List).singleWhere(
        (row) => row['date'] == target,
      );
      expect((full['windows'] as List).length, 53);
      expect(sent['windowsOmitted'], 5);
      expect(sent['windows'], (full['windows'] as List).take(48).toList());
      expect(sent['weekRemainingMinutes'], full['weekRemainingMinutes']);
      expect((cloud['dailyAvailabilityUsage'] as Map)['version'], 1);
    },
  );
}
