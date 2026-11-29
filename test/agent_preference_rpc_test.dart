import 'dart:async';

import 'package:check_d/features/agent/data/agent_preference_rpc.dart';
import 'package:check_d/features/agent/domain/agent_models.dart';
import 'package:check_d/features/agent/domain/agent_preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _owner = 'e31d8cc7-0035-4c54-afb4-043cd580ec1b';
const _read = 'get_preference_profile';
const _write = 'upsert_preference_profile';
const _localTimestamp = '2026-11-27T08:15:30.123456+08:00';
const _unsafe = 'PRIVATE_SQL_DETAIL';
const _slots = [
  {'weekday': null, 'start_minute': 0, 'end_minute': 60},
  {'weekday': 1, 'start_minute': 1140, 'end_minute': 1440},
];

void main() {
  test(
    'returns absent with version zero and sends no owner parameter',
    () async {
      final rpc = _rpc((function, parameters) async {
        expect(function, _read);
        expect(parameters, isEmpty);
        return {
          'status': 'absent',
          'schema_version': 1,
          'data_version': 0,
          'preferred_slots': [],
          'source': null,
          'confirmed_at': null,
        };
      });

      final snapshot = await rpc.read();
      expect(snapshot.status, AgentPreferenceSnapshotStatus.absent);
      expect(snapshot.dataVersion, 0);
      expect(snapshot.profile, isNull);
    },
  );

  test('can read legacy version zero with a confirmed stored row', () async {
    final rpc = _rpc((_, _) async => _profileRow(version: 0));

    final snapshot = await rpc.read();
    expect(snapshot.status, AgentPreferenceSnapshotStatus.ok);
    expect(snapshot.dataVersion, 0);
    expect(snapshot.profile?.focusMinutes, 25);
  });

  test(
    'confirmed clear remains a versioned empty profile distinct from absent',
    () async {
      var version = 0;
      Map<String, Object?>? stored;
      final writes = <Map<String, Object?>>[];
      final rpc = _rpc((function, parameters) async {
        if (function == _read) {
          if (stored == null) {
            return {'status': 'absent', 'schema_version': 1, 'data_version': 0};
          }
          return {..._profileRow(version: version), ...stored!};
        }
        writes.add(parameters);
        stored = Map<String, Object?>.from(parameters['p_profile']! as Map)
          ..remove('confirm');
        return _receipt(version: ++version);
      });

      final absent = await rpc.read();
      expect(absent.status, AgentPreferenceSnapshotStatus.absent);
      expect(absent.dataVersion, 0);
      expect(absent.profile, isNull);
      final first = await rpc.save(
        _draft(),
        expectedVersion: absent.dataVersion,
      );
      expect(first.dataVersion, 1);

      final clear = await rpc.save(
        AgentPreferenceProfile.cloudDraft(
          preferredSlots: const [],
          focusMinutes: null,
          breakMinutes: null,
          updatedAt: first.confirmedAt,
        ),
        expectedVersion: first.dataVersion,
      );
      expect(clear.dataVersion, 2);
      final empty = await rpc.read();
      expect(empty.status, AgentPreferenceSnapshotStatus.ok);
      expect(empty.dataVersion, clear.dataVersion);
      expect(empty.profile?.isEmpty, isTrue);
      expect(empty.profile?.confirmedAt, clear.confirmedAt);
      expect(writes.last['p_profile'], {
        'preferred_slots': <Object?>[],
        'focus_minutes': null,
        'break_minutes': null,
        'source': 'explicit',
        'confirm': true,
      });

      final next = await rpc.save(_draft(), expectedVersion: empty.dataVersion);
      expect(next.dataVersion, 3);
      expect(writes.map((write) => write['p_expected_version']), [0, 1, 2]);
    },
  );

  for (final source in ['inferred', 'explicit']) {
    test('preserves unconfirmed rows and blocks saving $source', () async {
      final calls = <String>[];
      final rpc = _rpc((function, _) async {
        calls.add(function);
        return _profileRow(version: 3, source: source, status: 'unconfirmed');
      });

      final snapshot = await rpc.read();
      expect(snapshot.status, AgentPreferenceSnapshotStatus.unconfirmed);
      expect(snapshot.dataVersion, 3);
      expect(snapshot.profile?.source, source);
      expect(snapshot.profile?.breakMinutes, 0);
      await expectLater(
        rpc.save(snapshot.profile!, expectedVersion: 3),
        throwsA(_failure('invalid_preference_input')),
      );
      expect(calls, [_read]);
    });
  }

  test(
    'preserves weekdays and zero; sends a confirmed CAS write only',
    () async {
      final calls = <String>[];
      Map<String, Object?>? writeParameters;
      final rpc = _rpc((function, parameters) async {
        calls.add(function);
        if (function == _read) return _profileRow(version: 2);
        writeParameters = parameters;
        return _receipt(version: 3);
      });

      final snapshot = await rpc.read();
      expect(snapshot.status, AgentPreferenceSnapshotStatus.ok);
      expect(snapshot.dataVersion, 2);
      final profile = snapshot.profile!;
      expect(profile.preferredSlots.map((slot) => slot.weekday), [null, 1]);
      expect(profile.breakMinutes, 0);
      final receipt = await rpc.save(profile, expectedVersion: 2);
      expect(receipt.userId, _owner);
      expect(receipt.schemaVersion, 1);
      expect(receipt.dataVersion, 3);
      expect(
        receipt.confirmedAt,
        DateTime.utc(2026, 11, 27, 0, 15, 30, 123, 456),
      );
      expect(calls, [_read, _write]);
      expect(writeParameters, {
        'p_profile': {
          'preferred_slots': [
            {'start_minute': 0, 'end_minute': 60},
            _slots[1],
          ],
          'focus_minutes': 25,
          'break_minutes': 0,
          'source': 'explicit',
          'confirm': true,
        },
        'p_expected_version': 2,
      });
    },
  );

  test('rejects malformed or differently owned snapshots', () async {
    for (final value in [
      null,
      <Object?>[],
      {..._profileRow(), 'status': _unsafe},
      {..._profileRow(), 'user_id': _unsafe},
      {..._profileRow(), 'schema_version': 2},
      {..._profileRow(), 'data_version': '1'},
      {..._profileRow(), 'data_version': -1},
      {..._profileRow(), 'confirmed_at': null},
      {..._profileRow(), 'source': 'inferred'},
      {..._profileRow(), 'preferred_slots': _unsafe},
      {'status': 'absent', 'schema_version': 1, 'data_version': 4},
    ]) {
      await expectLater(
        _rpc((_, _) async => value).read(),
        throwsA(_failure('invalid_preference_snapshot')),
      );
    }
  });

  test('rejects malformed or mismatched save receipts', () async {
    for (final value in [
      null,
      [_receipt()],
      {..._receipt(), 'saved': false},
      {..._receipt(), 'saved': 'true'},
      {..._receipt(), 'user_id': _unsafe},
      {..._receipt(), 'source': 'inferred'},
      {..._receipt(), 'schema_version': '1'},
      {..._receipt(), 'schema_version': 2},
      {..._receipt(), 'data_version': 1.0},
      {..._receipt(), 'data_version': 2},
      {..._receipt(), 'confirmed_at': null},
      {..._receipt(), 'confirmed_at': _unsafe},
      {..._receipt(), 'confirmed_at': '2026-11-27T08:15:00'},
      {..._receipt(), 'confirmed_at': '2026-02-30T08:15:00Z'},
    ]) {
      await expectLater(
        _rpc((_, _) async => value).save(_draft(), expectedVersion: 0),
        throwsA(_failure('invalid_preference_receipt')),
      );
    }
  });

  test(
    'on 40001 it reads once, exposes fresh preferences and never retries',
    () async {
      final calls = <String>[];
      final rpc = _rpc((function, parameters) async {
        calls.add(function);
        if (function == _write) {
          expect(parameters['p_expected_version'], 1);
          throw const PostgrestException(
            message: _unsafe,
            code: '40001',
            details: _unsafe,
          );
        }
        expect(parameters, isEmpty);
        return _profileRow(version: 2);
      });

      await expectLater(
        rpc.save(_draft(), expectedVersion: 1),
        throwsA(
          isA<AgentPreferenceConflict>()
              .having((error) => error.latest.dataVersion, 'latest version', 2)
              .having(
                (error) => error.latest.profile?.focusMinutes,
                'latest focus',
                25,
              )
              .having(
                (error) => error.toString(),
                'message',
                contains('请核对后重新确认'),
              )
              .having(
                (error) => error.toString(),
                'message',
                isNot(contains(_unsafe)),
              ),
        ),
      );
      expect(calls, [_write, _read]);
    },
  );

  test(
    'stale account cannot send requests or reuse an in-flight result',
    () async {
      var active = false;
      final calls = <String>[];
      final response = Completer<Object?>();
      final rpc = _rpc((function, _) {
        calls.add(function);
        return response.future;
      }, isCurrentOwner: () => active);

      await expectLater(rpc.read(), throwsA(_failure('account_changed')));
      await expectLater(
        rpc.save(_draft(), expectedVersion: 0),
        throwsA(_failure('account_changed')),
      );
      expect(calls, isEmpty);

      active = true;
      final result = rpc.save(_draft(), expectedVersion: 0);
      final decision = expectLater(
        result,
        throwsA(_failure('account_changed')),
      );
      expect(calls, [_write]);
      active = false;
      response.complete(_receipt());
      await decision;
    },
  );

  test(
    'account switch before a 40001 response blocks conflict reread',
    () async {
      var active = true;
      final calls = <String>[];
      final rpc = _rpc((function, _) async {
        calls.add(function);
        active = false;
        throw const PostgrestException(message: _unsafe, code: '40001');
      }, isCurrentOwner: () => active);

      await expectLater(
        rpc.save(_draft(), expectedVersion: 0),
        throwsA(_failure('account_changed')),
      );
      expect(calls, [_write]);
    },
  );

  test('RPC error text, detail and code never reach the caller', () async {
    final rpc = _rpc((_, _) async {
      throw const PostgrestException(
        message: _unsafe,
        code: _unsafe,
        details: _unsafe,
        hint: _unsafe,
      );
    });
    await expectLater(rpc.read(), throwsA(_failure('preference_read_failed')));
    await expectLater(
      rpc.save(_draft(), expectedVersion: 0),
      throwsA(_failure('preference_write_failed')),
    );
  });

  test('invalid expected version is rejected before sending a write', () async {
    final rpc = _rpc((_, _) async => fail('unexpected transport invocation'));
    for (final version in [-1, 2147483647]) {
      await expectLater(
        rpc.save(_draft(), expectedVersion: version),
        throwsA(_failure('invalid_preference_version')),
      );
    }
  });
}

AgentPreferenceRpc _rpc(
  AgentPreferenceRpcTransport transport, {
  bool Function()? isCurrentOwner,
}) => AgentPreferenceRpc(
  ownerId: _owner,
  isCurrentOwner: isCurrentOwner ?? () => true,
  transport: transport,
);

AgentPreferenceProfile _draft() => AgentPreferenceProfile(
  preferredSlots: const [],
  focusMinutes: 30,
  breakMinutes: 5,
  updatedAt: DateTime.utc(2026, 11, 27),
);

Map<String, Object?> _profileRow({
  int version = 1,
  String source = 'explicit',
  String status = 'ok',
}) => {
  'status': status,
  'source': source,
  'schema_version': 1,
  'data_version': version,
  'confirmed_at': status == 'ok' ? _localTimestamp : null,
  'updated_at': _localTimestamp,
  'preferred_slots': _slots,
  'focus_minutes': 25,
  'break_minutes': 0,
};

Map<String, Object?> _receipt({int version = 1}) => {
  'saved': true,
  'user_id': _owner,
  'data_version': version,
  'schema_version': 1,
  'confirmed_at': _localTimestamp,
  'source': 'explicit',
};

Matcher _failure(String code) => isA<AgentException>()
    .having((error) => error.code, 'code', code)
    .having((error) => error.toString(), 'message', isNot(contains(_unsafe)));
