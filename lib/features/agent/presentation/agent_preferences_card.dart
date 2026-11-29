import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_theme.dart';
import '../../../shared/widgets/check_d_design.dart';
import '../application/agent_providers.dart';
import '../data/agent_preference_rpc.dart';
import '../domain/agent_models.dart';
import '../domain/agent_preferences.dart';

typedef _PreferenceEditorData = ({
  AgentPreferenceProfile? profile,
  AgentPreferenceSnapshot? snapshot,
});

class AgentPreferencesCard extends ConsumerWidget {
  const AgentPreferencesCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rpc = ref.watch(agentPreferenceRpcProvider);
    final preference = rpc == null
        ? ref
              .watch(agentPreferenceProfileProvider)
              .whenData<_PreferenceEditorData>(
                (profile) => (profile: profile, snapshot: null),
              )
        : ref
              .watch(agentCloudPreferenceProvider)
              .whenData<_PreferenceEditorData>(
                (snapshot) => (profile: snapshot.profile, snapshot: snapshot),
              );
    return CheckDSurface(
      level: CheckDSurfaceLevel.glassSoft,
      padding: const EdgeInsets.fromLTRB(16, 4, 12, 12),
      child: preference.when(
        skipLoadingOnReload: false,
        skipLoadingOnRefresh: false,
        data: (data) => _body(
          context,
          action: TextButton(
            onPressed: () => _edit(context, ref, data, rpc),
            child: const Text('编辑偏好'),
          ),
          details: [
            if (rpc != null)
              Text(
                data.snapshot?.status ==
                        AgentPreferenceSnapshotStatus.unconfirmed
                    ? '云端偏好待确认，请核对后保存。'
                    : '云端偏好',
              ),
            if (data.profile?.status == AgentPreferenceStatus.cleared)
              const Text('学习偏好已清空'),
            if (data.profile?.needsCorrection == true)
              const Text('旧偏好已保留，部分内容需要修改后才能重新保存。'),
            Text(
              '${_slotsTitle(data.profile?.preferredSlots)}  ${_slotsLabel(data.profile?.preferredSlots)}',
            ),
            Text(
              '专注  ${_durationLabel(data.profile?.focusMinutes)}'
              '    休息  ${_durationLabel(data.profile?.breakMinutes)}',
            ),
          ],
        ),
        loading: () => _body(context, details: const [Text('正在读取偏好…')]),
        error: (_, _) => _body(
          context,
          action: TextButton(
            onPressed: () {
              if (rpc == null) {
                ref.invalidate(agentPreferenceProfileProvider);
              } else {
                ref.invalidate(agentCloudPreferenceProvider);
              }
            },
            child: const Text('重试'),
          ),
          details: const [Text('暂时无法读取学习偏好。')],
        ),
      ),
    );
  }

  Widget _body(
    BuildContext context, {
    Widget? action,
    required List<Widget> details,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(
        children: [
          const Expanded(
            child: Text('学习偏好', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
          ?action,
        ],
      ),
      DefaultTextStyle.merge(
        style: Theme.of(
          context,
        ).textTheme.bodySmall?.copyWith(color: AppColors.muted, height: 1.65),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: details,
        ),
      ),
    ],
  );

  Future<void> _edit(
    BuildContext context,
    WidgetRef ref,
    _PreferenceEditorData data,
    AgentPreferenceRpc? rpc,
  ) async {
    final owner = ref.read(agentOwnerProvider);
    if (!ref.read(agentOwnerGuardProvider)(owner)) return;
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _PreferenceDialog(
        owner: owner,
        profile: data.profile,
        rpc: rpc,
        snapshot: data.snapshot,
      ),
    );
    if (context.mounted &&
        saved == true &&
        ref.read(agentOwnerGuardProvider)(owner)) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('学习偏好已保存')));
    }
  }
}

class _PreferenceDialog extends ConsumerStatefulWidget {
  const _PreferenceDialog({
    required this.owner,
    required this.profile,
    this.rpc,
    this.snapshot,
  });

  final String owner;
  final AgentPreferenceProfile? profile;
  final AgentPreferenceRpc? rpc;
  final AgentPreferenceSnapshot? snapshot;

  @override
  ConsumerState<_PreferenceDialog> createState() => _PreferenceDialogState();
}

class _PreferenceDialogState extends ConsumerState<_PreferenceDialog> {
  final _form = GlobalKey<FormState>();
  late final List<_SlotDraft> _slots = [
    for (final slot in widget.profile?.preferredSlots ?? <AgentPreferredSlot>[])
      _SlotDraft(
        start: _formatTime(slot.startMinute),
        end: _formatTime(slot.endMinute),
        weekday: slot.weekday,
      ),
  ];
  late String _focus = widget.profile?.focusMinutes?.toString() ?? '';
  late String _break = widget.profile?.breakMinutes?.toString() ?? '';
  bool _saving = false;
  bool _confirmingClear = false;
  bool _needsReload = false;
  bool _removeInvalidSlots = false;
  String? _error;
  bool get _cloud => widget.rpc != null;
  int get _invalidSlotCount => widget.profile?.invalidSlots.length ?? 0;

  @override
  Widget build(BuildContext context) {
    ref.listen(agentOwnerProvider, (_, owner) {
      if (owner != widget.owner) _close();
    });
    if (_confirmingClear) {
      return AlertDialog(
        title: const Text('清空学习偏好？'),
        content: const Text('将移除全部偏好时段、专注时长和休息间隔，并记录为已清空。'),
        actions: [
          TextButton(
            onPressed: _saving
                ? null
                : () => setState(() => _confirmingClear = false),
            child: const Text('返回编辑'),
          ),
          FilledButton(
            onPressed: _saving ? null : () => _save(confirmClear: true),
            child: Text(_saving ? '清空中…' : '确认清空'),
          ),
        ],
      );
    }
    return AlertDialog(
      title: Text(_cloud ? '编辑云端学习偏好' : '编辑学习偏好'),
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      content: SizedBox(
        width: 422,
        child: Form(
          key: _form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _slotsTitle(widget.profile?.preferredSlots),
                style: Theme.of(context).textTheme.titleSmall,
              ),
              const SizedBox(height: 4),
              const Text('用 24 小时格式填写，结束时间可填 24:00。'),
              const SizedBox(height: 12),
              if (_invalidSlotCount != 0)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('移除 $_invalidSlotCount 条无效的旧偏好时段'),
                  value: _removeInvalidSlots,
                  onChanged: _saving
                      ? null
                      : (value) => setState(
                          () => _removeInvalidSlots = value ?? false,
                        ),
                ),
              for (final slot in _slots) _slotFields(slot),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _saving
                      ? null
                      : () => setState(() => _slots.add(_SlotDraft())),
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('添加时段'),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: _field(
                      label: '专注时长',
                      value: _focus,
                      duration: true,
                      onChanged: (value) => _focus = value,
                      validator: (value) =>
                          _durationError(value, min: 5, max: 480),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _field(
                      label: '休息间隔',
                      value: _break,
                      duration: true,
                      onChanged: (value) => _break = value,
                      validator: (value) =>
                          _durationError(value, min: 0, max: 120),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '时长可留空。清空已保存的偏好时需要确认。',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (_error case final error?) ...[
                const SizedBox(height: 12),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    error,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : _close, child: const Text('取消')),
        FilledButton(
          onPressed: _saving || _needsReload ? null : _save,
          child: Text(_saving ? '保存中…' : '保存偏好'),
        ),
      ],
    );
  }

  Widget _slotFields(_SlotDraft slot) => Padding(
    key: ObjectKey(slot),
    padding: const EdgeInsets.only(bottom: 10),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: _field(
            label: slot.weekday == null
                ? '开始时间'
                : '${_weekdayLabel(slot.weekday!)} 开始时间',
            value: slot.start,
            onChanged: (value) => slot.start = value,
            validator: (value) => _slotError(slot, value, end: false),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _field(
            label: slot.weekday == null
                ? '结束时间'
                : '${_weekdayLabel(slot.weekday!)} 结束时间',
            value: slot.end,
            onChanged: (value) => slot.end = value,
            validator: (value) => _slotError(slot, value, end: true),
          ),
        ),
        IconButton(
          tooltip: '移除此时段',
          onPressed: _saving ? null : () => setState(() => _slots.remove(slot)),
          icon: const Icon(Icons.remove_circle_outline_rounded),
        ),
      ],
    ),
  );

  Widget _field({
    required String label,
    required String value,
    required ValueChanged<String> onChanged,
    required FormFieldValidator<String> validator,
    bool duration = false,
  }) => TextFormField(
    initialValue: value,
    enabled: !_saving,
    keyboardType: duration ? TextInputType.number : TextInputType.datetime,
    autovalidateMode: AutovalidateMode.onUnfocus,
    onChanged: onChanged,
    validator: validator,
    decoration: InputDecoration(
      labelText: label,
      hintText: duration ? '未设置' : 'HH:mm',
      suffixText: duration ? '分钟' : null,
      border: const OutlineInputBorder(),
      errorMaxLines: 2,
    ),
  );

  String? _slotError(_SlotDraft slot, String? value, {required bool end}) {
    final text = value?.trim() ?? '';
    final other = end ? slot.start : slot.end;
    if (text.isEmpty && other.trim().isEmpty) return null;
    final minute = _parseTime(text, end: end);
    if (minute == null) {
      if (text.isEmpty) return end ? '请填写结束时间' : '请填写开始时间';
      return end ? '请输入 HH:mm 或 24:00' : '请输入 HH:mm';
    }
    if (!end) return null;
    final start = _parseTime(slot.start);
    if (start == null) return null;
    if (minute <= start) return '须晚于开始时间';
    if (_cloud) return null;
    for (final candidate in _slots) {
      if (identical(candidate, slot) || candidate.weekday != slot.weekday) {
        continue;
      }
      final cStart = _parseTime(candidate.start);
      final cEnd = _parseTime(candidate.end, end: true);
      if (cStart != null &&
          cEnd != null &&
          cEnd > cStart &&
          start < cEnd &&
          cStart < minute) {
        return '与其他时段重叠';
      }
    }
    return null;
  }

  Future<void> _save({bool confirmClear = false}) async {
    if (_saving || _needsReload || _confirmingClear != confirmClear) return;
    if (!confirmClear && !_form.currentState!.validate()) return;
    if (!ref.read(agentOwnerGuardProvider)(widget.owner)) {
      _close();
      return;
    }
    final slots = [
      for (final slot in _slots)
        if (slot.start.trim().isNotEmpty)
          AgentPreferredSlot(
            startMinute: _parseTime(slot.start)!,
            endMinute: _parseTime(slot.end, end: true)!,
            weekday: slot.weekday,
          ),
    ];
    final focus = int.tryParse(_focus.trim());
    final rest = int.tryParse(_break.trim());
    if (!confirmClear && slots.isEmpty && focus == null && rest == null) {
      if (widget.profile?.isEmpty == false) {
        setState(() => _confirmingClear = true);
      } else {
        _close();
      }
      return;
    }
    if (!confirmClear && _invalidSlotCount != 0 && !_removeInvalidSlots) {
      setState(() => _error = '请核对是否移除无效的旧偏好时段，再保存。');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      if (widget.rpc case final rpc?) {
        await rpc.save(
          AgentPreferenceProfile.cloudDraft(
            preferredSlots: slots,
            focusMinutes: focus,
            breakMinutes: rest,
            updatedAt: DateTime.now(),
            confirmClear: confirmClear,
          ),
          expectedVersion: widget.snapshot!.dataVersion,
          baseline: widget.snapshot,
        );
        if (mounted && ref.read(agentOwnerGuardProvider)(widget.owner)) {
          ref.invalidate(agentCloudPreferenceProvider);
        }
      } else {
        await ref
            .read(agentRepositoryProvider)
            .savePreferences(
              preferredSlots: slots,
              focusMinutes: focus,
              breakMinutes: rest,
              confirmClear: confirmClear,
            );
      }
      if (mounted && ref.read(agentOwnerGuardProvider)(widget.owner)) {
        _close(true);
      }
    } on Object catch (error) {
      if (!mounted || !ref.read(agentOwnerGuardProvider)(widget.owner)) return;
      final needsReload =
          _cloud &&
          error is AgentException &&
          const {
            'preference_version_conflict',
            'preference_read_failed',
            'preference_write_failed',
            'invalid_preference_snapshot',
            'invalid_preference_receipt',
            'invalid_preference_version',
          }.contains(error.code);
      final message = switch (error) {
        AgentException() => error.message,
        FormatException() => error.message,
        _ => '偏好未保存，请重试。',
      };
      if (error is AgentPreferenceConflict) {
        ref
            .read(agentCloudPreferenceProvider.notifier)
            .showLatest(error.latest);
      } else if (needsReload) {
        ref.invalidate(agentCloudPreferenceProvider);
      }
      setState(() {
        _saving = false;
        _confirmingClear = false;
        _needsReload = needsReload;
        _error = needsReload ? '$message 请关闭窗口后重新编辑。' : message;
      });
    }
  }

  void _close([bool? saved]) {
    if (ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop(saved);
    }
  }
}

class _SlotDraft {
  _SlotDraft({this.start = '', this.end = '', this.weekday});

  String start;
  String end;
  final int? weekday;
}

String? _durationError(String? value, {required int min, required int max}) {
  final text = value?.trim() ?? '';
  if (text.isEmpty) return null;
  final minutes = int.tryParse(text);
  return minutes == null || minutes < min || minutes > max
      ? '请输入 $min–$max 分钟'
      : null;
}

final _clockPattern = RegExp(r'^(?:[01]\d|2[0-3]):[0-5]\d$');
int? _parseTime(String raw, {bool end = false}) {
  final value = raw.trim();
  if (end && value == '24:00') return 1440;
  if (!_clockPattern.hasMatch(value)) return null;
  return int.parse(value.substring(0, 2)) * 60 + int.parse(value.substring(3));
}

String _formatTime(int minute) =>
    '${(minute ~/ 60).toString().padLeft(2, '0')}:${(minute % 60).toString().padLeft(2, '0')}';

String _durationLabel(int? minutes) => minutes == null ? '未设置' : '$minutes 分钟';

String _weekdayLabel(int weekday) => '周${'一二三四五六日'[weekday - 1]}';

String _slotsTitle(List<AgentPreferredSlot>? slots) =>
    slots?.any((slot) => slot.weekday != null) == true ? '偏好时段' : '每天偏好时段';

String _slotsLabel(List<AgentPreferredSlot>? slots) =>
    slots == null || slots.isEmpty
    ? '未设置'
    : slots
          .map(
            (slot) =>
                '${slot.weekday == null ? '' : '${_weekdayLabel(slot.weekday!)} '}'
                '${_formatTime(slot.startMinute)}–${_formatTime(slot.endMinute)}',
          )
          .join('、');
