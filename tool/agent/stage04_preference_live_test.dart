import 'dart:io';

import 'package:check_d/features/agent/data/agent_preference_rpc.dart';
import 'package:check_d/features/agent/domain/agent_models.dart';
import 'package:check_d/features/agent/domain/agent_preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  test(
    'preference transport honors Conflict, clear and account ownership',
    () async {
      final endpoint = Uri.tryParse(_requiredEnv('CHECKD_QA_PREF_LOOPBACK'));
      if (endpoint == null ||
          endpoint.host != '127.0.0.1' ||
          endpoint.scheme != 'http' ||
          endpoint.userInfo.isNotEmpty) {
        throw StateError('Use a disposable loopback Supabase endpoint.');
      }

      Future<SupabaseClient> signIn(String account) async {
        final client = SupabaseClient(
          endpoint.toString(),
          _requiredEnv('CHECKD_QA_PREF_ANON'),
          authOptions: const AuthClientOptions(autoRefreshToken: false),
        );
        addTearDown(client.dispose);
        final response = await client.auth.signInWithPassword(
          email: _requiredEnv('CHECKD_QA_PREF_EMAIL_$account'),
          password: _requiredEnv('CHECKD_QA_PREF_PASSWORD_$account'),
        );
        expect(response.session, isNotNull);
        return client;
      }

      final clientA = await signIn('A');
      final clientB = await signIn('B');
      final ownerA = clientA.auth.currentSession!.user.id;
      final ownerB = clientB.auth.currentSession!.user.id;
      expect(ownerA != ownerB, isTrue);

      AgentPreferenceRpc rpcFor(SupabaseClient client, String owner) =>
          AgentPreferenceRpc.supabase(
            client: client,
            ownerId: owner,
            isCurrentOwner: () => true,
          );
      final a = rpcFor(clientA, ownerA);
      final b = rpcFor(clientB, ownerB);
      final incorrectOwner = rpcFor(clientB, ownerA);

      final initial = await a.read();
      expect(initial.status, AgentPreferenceSnapshotStatus.absent);
      expect(initial.dataVersion, 0);
      expect(initial.preferenceStatus, AgentPreferenceStatus.unset);

      final confirmed = AgentPreferenceProfile(
        preferredSlots: const [
          AgentPreferredSlot(weekday: 2, startMinute: 480, endMinute: 540),
          AgentPreferredSlot(startMinute: 600, endMinute: 660),
        ],
        focusMinutes: 25,
        breakMinutes: 0,
        updatedAt: DateTime.now().toUtc(),
      );

      final receipt = await a.save(
        confirmed,
        expectedVersion: initial.dataVersion,
        baseline: initial,
      );
      expect(receipt.userId == ownerA, isTrue);
      expect(receipt.dataVersion, 1);
      expect(receipt.schemaVersion, 1);
      final stored = await a.read();
      expect(stored.status, AgentPreferenceSnapshotStatus.ok);
      expect(stored.preferenceStatus, AgentPreferenceStatus.active);
      expect(stored.profile?.breakMinutes, 0);
      expect(stored.profile?.preferredSlots.first.weekday, 2);
      expect(stored.profile?.confirmedAt, receipt.confirmedAt);

      try {
        await a.save(
          confirmed,
          expectedVersion: initial.dataVersion,
          baseline: initial,
        );
        fail('stale write unexpectedly succeeded');
      } on AgentPreferenceConflict catch (conflict) {
        expect(conflict.latest.status, AgentPreferenceSnapshotStatus.ok);
        expect(conflict.latest.dataVersion, 1);
        expect(conflict.latest.profile?.focusMinutes, 25);
        expect(conflict.latest.profile?.preferredSlots.first.weekday, 2);
        expect(conflict.latest.profile?.breakMinutes, 0);
      }

      expect((await b.read()).status, AgentPreferenceSnapshotStatus.absent);
      await expectLater(
        incorrectOwner.read(),
        throwsA(
          isA<AgentException>().having(
            (error) => error.code,
            'code',
            'account_changed',
          ),
        ),
      );
      final clear = AgentPreferenceProfile.cloudDraft(
        preferredSlots: const [],
        focusMinutes: null,
        breakMinutes: null,
        updatedAt: DateTime.now().toUtc(),
        confirmClear: true,
      );
      if (!stored.supportsBusinessStatus) {
        await expectLater(
          a.save(clear, expectedVersion: stored.dataVersion, baseline: stored),
          throwsA(
            isA<AgentException>().having(
              (error) => error.code,
              'code',
              'preference_status_unsupported',
            ),
          ),
        );
        expect((await a.read()).profile?.focusMinutes, 25);
        return;
      }
      final clearReceipt = await a.save(
        clear,
        expectedVersion: stored.dataVersion,
        baseline: stored,
      );
      expect(clearReceipt.dataVersion, 2);
      expect(clearReceipt.preferenceStatus, AgentPreferenceStatus.cleared);
      final cleared = await a.read();
      expect(cleared.status, AgentPreferenceSnapshotStatus.ok);
      expect(cleared.preferenceStatus, AgentPreferenceStatus.cleared);
      expect(cleared.dataVersion, 2);
      expect(cleared.profile?.isEmpty, isTrue);
      expect((await b.read()).status, AgentPreferenceSnapshotStatus.absent);
    },
  );
}

String _requiredEnv(String name) {
  final value = Platform.environment[name];
  if (value == null || value.isEmpty) {
    throw StateError('Missing $name for the isolated preference test.');
  }
  return value;
}
