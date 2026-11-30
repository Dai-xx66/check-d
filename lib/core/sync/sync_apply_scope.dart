import 'dart:async';

/// Marks database writes that originate from a cloud reconciliation.
///
/// Repositories normally enqueue every local business change. A download apply
/// must never re-enter that path and create an upload loop.
class SyncApplyScope {
  int _depth = 0;

  /// Whether any restore is in progress. Used to suspend snapshot publication.
  bool get isApplying => _depth > 0;

  /// Whether a write comes from the restore itself.
  bool get isApplyingInCurrentZone => Zone.current[this] == true;

  Future<T> run<T>(Future<T> Function() action) async {
    _depth++;
    try {
      return await runZoned(action, zoneValues: {this: true});
    } finally {
      _depth--;
    }
  }
}
