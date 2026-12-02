import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../tasks/application/task_providers.dart';
import '../application/course_cancellation_service.dart';
import '../domain/calendar_models.dart';

class CourseCancellationDialog extends ConsumerStatefulWidget {
  const CourseCancellationDialog({required this.anchor, super.key});

  final DateTime anchor;

  @override
  ConsumerState<CourseCancellationDialog> createState() =>
      _CourseCancellationDialogState();
}

class _CourseCancellationDialogState
    extends ConsumerState<CourseCancellationDialog> {
  late final String _owner;
  late final DateTimeRange _week;
  late final DateTimeRange _month;
  late DateTimeRange _range;
  late Future<CourseCancellationPreview> _preview;
  bool _applying = false;
  String? _notice;

  @override
  void initState() {
    super.initState();
    _owner = ref.read(currentDataOwnerProvider);
    final date = widget.anchor;
    final monday = date.day - date.weekday + DateTime.monday;
    _week = DateTimeRange(
      start: DateTime(date.year, date.month, monday),
      end: DateTime(date.year, date.month, monday + 6),
    );
    _month = DateTimeRange(
      start: DateTime(date.year, date.month),
      end: DateTime(date.year, date.month + 1, 0),
    );
    _range = _week;
    _preview = _loadPreview(_range);
  }

  Future<CourseCancellationPreview> _loadPreview(DateTimeRange range) => ref
      .read(courseCancellationServiceProvider)
      .preview(range.start, range.end);

  void _select(DateTimeRange range) {
    setState(() {
      _range = range;
      _notice = null;
      _preview = _loadPreview(range);
    });
  }

  Future<void> _pickRange() async {
    final result = await showDateRangePicker(
      context: context,
      firstDate: DateTime(1900),
      lastDate: DateTime(2200, 12, 31),
      initialDateRange: _range,
      confirmText: '查看课次',
    );
    if (!mounted || result == null) return;
    if (ref.read(currentDataOwnerProvider) == _owner) _select(result);
  }

  Future<void> _apply(CourseCancellationPreview reviewed) async {
    if (_applying || ref.read(currentDataOwnerProvider) != _owner) return;
    setState(() {
      _applying = true;
      _notice = null;
    });
    try {
      final count = await ref
          .read(courseCancellationServiceProvider)
          .apply(reviewed);
      if (mounted) Navigator.of(context).pop(count);
    } on CourseCancellationChanged catch (change) {
      if (!mounted) return;
      setState(() {
        _applying = false;
        _preview = Future.value(change.latest);
        _notice = '课表已有变化，请核对更新后的课次。';
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _applying = false;
        _notice = '保存失败，请重试。';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (ref.watch(currentDataOwnerProvider) != _owner) {
      return AlertDialog(
        title: const Text('批量取消课程'),
        content: const Text('账号已切换，请重新打开批量取消。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('关闭'),
          ),
        ],
      );
    }
    return PopScope(
      canPop: !_applying,
      child: FutureBuilder<CourseCancellationPreview>(
        future: _preview,
        builder: (context, snapshot) {
          final ready = snapshot.connectionState == ConnectionState.done;
          final reviewed = ready ? snapshot.data : null;
          final lessons = reviewed?.lessons ?? const <CalendarOccurrence>[];
          final dateFormat = DateFormat('yyyy年M月d日');
          return AlertDialog(
            scrollable: true,
            title: const Text('批量取消课程'),
            content: SizedBox(
              width: 440,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      ChoiceChip(
                        label: const Text('所选周'),
                        selected: _range == _week,
                        onSelected: _applying ? null : (_) => _select(_week),
                      ),
                      ChoiceChip(
                        label: const Text('所选月'),
                        selected: _range == _month,
                        onSelected: _applying ? null : (_) => _select(_month),
                      ),
                      TextButton(
                        onPressed: _applying ? null : _pickRange,
                        child: const Text('自选日期'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    '${dateFormat.format(_range.start)} 至 ${dateFormat.format(_range.end)}',
                  ),
                  const SizedBox(height: 6),
                  const Text('取消会从日历移除选定范围内的课次，保留原有排课规则。'),
                  const SizedBox(height: 12),
                  if (!ready || _applying) const LinearProgressIndicator(),
                  if (ready && snapshot.hasError)
                    TextButton(
                      onPressed: () => _select(_range),
                      child: const Text('读取课次失败，点击重试'),
                    ),
                  if (reviewed != null)
                    Text(
                      lessons.isEmpty
                          ? '这个日期范围内没有课程'
                          : '将取消 ${lessons.length} 节课',
                    ),
                  if (lessons.isNotEmpty)
                    SizedBox(
                      height: lessons.length == 1 ? 60 : 160,
                      child: ListView.builder(
                        primary: false,
                        itemCount: lessons.length,
                        itemBuilder: (context, index) {
                          final lesson = lessons[index];
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            child: Text(
                              '${DateFormat('M月d日').format(lesson.date)}  '
                              '${_time(lesson.startMinute!)}–${_time(lesson.endMinute!)}  '
                              '${lesson.title}',
                            ),
                          );
                        },
                      ),
                    ),
                  if (_notice case final notice?)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(notice),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: _applying ? null : () => Navigator.of(context).pop(),
                child: const Text('返回'),
              ),
              FilledButton(
                onPressed: reviewed == null || lessons.isEmpty || _applying
                    ? null
                    : () => _apply(reviewed),
                child: const Text('确认取消课程'),
              ),
            ],
          );
        },
      ),
    );
  }

  String _time(int minute) =>
      '${(minute ~/ 60).toString().padLeft(2, '0')}:${(minute % 60).toString().padLeft(2, '0')}';
}
