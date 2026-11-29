import 'package:supabase_flutter/supabase_flutter.dart';

import '../domain/agent_models.dart';
import '../domain/agent_preferences.dart';

typedef AgentPreferenceRpcTransport =
    Future<Object?> Function(String function, Map<String, Object?> parameters);

enum AgentPreferenceSnapshotStatus { absent, unconfirmed, ok }

class AgentPreferenceSnapshot {
  const AgentPreferenceSnapshot._({
    required this.status,
    required this.dataVersion,
    this.profile,
    this.supportsBusinessStatus = false,
  });

  final AgentPreferenceSnapshotStatus status;
  final int dataVersion;
  final AgentPreferenceProfile? profile;
  final bool supportsBusinessStatus;

  AgentPreferenceStatus get preferenceStatus =>
      profile?.status ?? AgentPreferenceStatus.unset;
}

class AgentPreferenceReceipt {
  const AgentPreferenceReceipt._({
    required this.userId,
    required this.dataVersion,
    required this.schemaVersion,
    required this.confirmedAt,
    required this.preferenceStatus,
  });

  final String userId;
  final int dataVersion;
  final int schemaVersion;
  final DateTime confirmedAt;
  final AgentPreferenceStatus preferenceStatus;
}

class AgentPreferenceConflict extends AgentException {
  const AgentPreferenceConflict(this.latest)
    : super('偏好已在别处更新。已读取新版本，请核对后重新确认。', code: 'preference_version_conflict');

  final AgentPreferenceSnapshot latest;
}

/// Reads the caller's preferences and saves confirmed updates using CAS.
class AgentPreferenceRpc {
  AgentPreferenceRpc({
    required String ownerId,
    required bool Function() isCurrentOwner,
    required AgentPreferenceRpcTransport transport,
  }) : _ownerId = ownerId,
       _isCurrentOwner = isCurrentOwner,
       _transport = transport;

  factory AgentPreferenceRpc.supabase({
    required SupabaseClient client,
    required String ownerId,
    required bool Function() isCurrentOwner,
  }) {
    return AgentPreferenceRpc(
      ownerId: ownerId,
      isCurrentOwner: () =>
          isCurrentOwner() && client.auth.currentSession?.user.id == ownerId,
      transport: (function, parameters) async {
        final session = client.auth.currentSession;
        if (session == null || session.user.id != ownerId) {
          throw _accountChanged;
        }
        final token = session.accessToken;
        // Pin this request's authorization to the checked account.
        return await client
            .rpc<Object?>(function, params: parameters)
            .setHeader('Authorization', 'Bearer $token')
            .timeout(const Duration(seconds: 12));
      },
    );
  }

  final String _ownerId;
  final bool Function() _isCurrentOwner;
  final AgentPreferenceRpcTransport _transport;

  static const _schemaVersion = 1;
  static const _maximumDataVersion = 2147483647;
  static const _accountChanged = AgentException(
    '账号已切换，请重新打开偏好设置。',
    code: 'account_changed',
  );
  static const _readFailed = AgentException(
    '暂时无法读取云端偏好，请稍后重试。',
    code: 'preference_read_failed',
  );
  static const _writeFailed = AgentException(
    '未取得云端保存回执，请先重新读取偏好。',
    code: 'preference_write_failed',
  );
  static const _invalidSnapshot = AgentException(
    '云端偏好数据格式有误，请稍后重试。',
    code: 'invalid_preference_snapshot',
  );
  static const _invalidReceipt = AgentException(
    '云端保存回执无效，请重新读取偏好并核对。',
    code: 'invalid_preference_receipt',
  );

  Future<AgentPreferenceSnapshot> read() async {
    final value = await _invoke('get_preference_profile', const {});
    _requireOwner();
    if (value is! Map<String, Object?> ||
        value['schema_version'] is! int ||
        value['schema_version'] != _schemaVersion ||
        (value.containsKey('user_id') && value['user_id'] != _ownerId)) {
      throw _invalidSnapshot;
    }
    final version = value['data_version'];
    if (version is! int || version < 0 || version > _maximumDataVersion) {
      throw _invalidSnapshot;
    }
    final source = value['source'];
    final confirmedAt = value['confirmed_at'];
    switch (value['status']) {
      case 'absent':
        final slots = value['preferred_slots'];
        final supportsBusinessStatus = value.containsKey('preference_status');
        if (version != 0 ||
            (supportsBusinessStatus && value['preference_status'] != 'unset') ||
            source != null ||
            confirmedAt != null ||
            value['focus_minutes'] != null ||
            value['break_minutes'] != null ||
            (slots != null && (slots is! List || slots.isNotEmpty))) {
          throw _invalidSnapshot;
        }
        return AgentPreferenceSnapshot._(
          status: AgentPreferenceSnapshotStatus.absent,
          dataVersion: 0,
          supportsBusinessStatus: supportsBusinessStatus,
        );
      case 'unconfirmed':
        if (confirmedAt != null ||
            (source != 'inferred' && source != 'explicit')) {
          throw _invalidSnapshot;
        }
        return _readProfile(
          value,
          AgentPreferenceSnapshotStatus.unconfirmed,
          version,
        );
      case 'ok':
        return _readProfile(value, AgentPreferenceSnapshotStatus.ok, version);
      default:
        throw _invalidSnapshot;
    }
  }

  AgentPreferenceSnapshot _readProfile(
    Map<String, Object?> value,
    AgentPreferenceSnapshotStatus status,
    int version,
  ) {
    try {
      return AgentPreferenceSnapshot._(
        status: status,
        dataVersion: version,
        profile: AgentPreferenceProfile.fromRpc(value),
        supportsBusinessStatus: value.containsKey('preference_status'),
      );
    } catch (_) {
      throw _invalidSnapshot;
    }
  }

  /// Call only after the user confirms the draft being saved.
  Future<AgentPreferenceReceipt> save(
    AgentPreferenceProfile profile, {
    required int expectedVersion,
    AgentPreferenceSnapshot? baseline,
  }) async {
    _requireOwner();
    if (expectedVersion < 0 || expectedVersion >= _maximumDataVersion) {
      throw const AgentException(
        '偏好版本无效，请重新读取后再保存。',
        code: 'invalid_preference_version',
      );
    }
    final Map<String, Object?> profileJson;
    try {
      profileJson = profile.toRpcWriteJson();
    } on FormatException {
      throw const AgentException(
        '请核对并确认偏好内容后再保存。',
        code: 'invalid_preference_input',
      );
    }
    final clearing = profile.status == AgentPreferenceStatus.cleared;
    final snapshot = baseline ?? (clearing ? await read() : null);
    if (snapshot != null && snapshot.dataVersion != expectedVersion) {
      throw AgentPreferenceConflict(snapshot);
    }
    final supportsBusinessStatus = snapshot?.supportsBusinessStatus ?? false;
    if (clearing && !supportsBusinessStatus) {
      throw const AgentException(
        '当前云端版本暂不支持确认清空学习偏好。',
        code: 'preference_status_unsupported',
      );
    }
    if (supportsBusinessStatus) profileJson['status'] = profile.status.name;
    final Object? value;
    try {
      value = await _invoke('upsert_preference_profile', {
        'p_profile': profileJson,
        'p_expected_version': expectedVersion,
      }, isWrite: true);
    } on _RpcVersionConflict {
      // One fresh read; the stale write is never retried here.
      final latest = await read();
      _requireOwner();
      throw AgentPreferenceConflict(latest);
    }
    _requireOwner();
    if (value is! Map<String, Object?> ||
        value['saved'] != true ||
        value['user_id'] != _ownerId ||
        value['source'] != 'explicit' ||
        value['schema_version'] is! int ||
        value['schema_version'] != _schemaVersion ||
        value['data_version'] is! int ||
        value['data_version'] != expectedVersion + 1 ||
        ((supportsBusinessStatus || value.containsKey('preference_status')) &&
            value['preference_status'] != profile.status.name)) {
      throw _invalidReceipt;
    }
    final confirmedAt = _parseTimestamp(value['confirmed_at']);
    if (confirmedAt == null) throw _invalidReceipt;
    return AgentPreferenceReceipt._(
      userId: _ownerId,
      schemaVersion: _schemaVersion,
      dataVersion: expectedVersion + 1,
      confirmedAt: confirmedAt,
      preferenceStatus: profile.status,
    );
  }

  Future<Object?> _invoke(
    String function,
    Map<String, Object?> parameters, {
    bool isWrite = false,
  }) async {
    _requireOwner();
    try {
      return await _transport(function, parameters);
    } catch (error) {
      _requireOwner();
      if (isWrite && error is PostgrestException && error.code == '40001') {
        throw const _RpcVersionConflict();
      }
      throw isWrite ? _writeFailed : _readFailed;
    }
  }

  void _requireOwner() {
    if (_ownerId.trim().isEmpty || !_isCurrentOwner()) throw _accountChanged;
  }
}

class _RpcVersionConflict implements Exception {
  const _RpcVersionConflict();
}

final _timestampFormat = RegExp(
  r'^(\d{4})-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])'
  r'T(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d(?:\.\d{1,6})?'
  r'(?:Z|[+-](?:[01]\d|2[0-3]):[0-5]\d)$',
);

DateTime? _parseTimestamp(Object? value) {
  if (value is! String) return null;
  final match = _timestampFormat.firstMatch(value);
  if (match == null) return null;
  final year = int.parse(match[1]!);
  final month = int.parse(match[2]!);
  final day = int.parse(match[3]!);
  if (year == 0 || day > DateTime.utc(year, month + 1, 0).day) return null;
  return DateTime.tryParse(value);
}
