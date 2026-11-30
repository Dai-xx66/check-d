import '../domain/agent_models.dart';

/// Converts the tab-separated school timetable into reviewable operations.
/// The caller must obtain the semester dates through an explicit confirmation.
/// No model call or database write happens here.
List<AgentOperation> buildSchoolTimetableOperations({
  required AgentAttachment attachment,
  required DateTime firstWeekMonday,
  required int totalWeeks,
}) {
  Never invalid(String detail) => throw AgentException('课表无法完整导入：$detail');

  if (attachment.kind != '教务课表' || attachment.images.isNotEmpty) {
    invalid('请使用教务网页提取的文本课表。');
  }
  if (attachment.note.contains('截断') ||
      attachment.note.contains('超过提取上限') ||
      attachment.note.contains('课表提取不完整')) {
    invalid('课表提取不完整，请核对学校网页并补充。');
  }
  if (totalWeeks < 1 ||
      totalWeeks > 60 ||
      firstWeekMonday.weekday != DateTime.monday) {
    invalid('请确认第一周的周一和 1 至 60 周的学期长度。');
  }
  final start = DateTime.utc(
    firstWeekMonday.year,
    firstWeekMonday.month,
    firstWeekMonday.day,
  );
  final end = start.add(Duration(days: totalWeeks * 7 - 1));
  String date(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  final lines = attachment.text.replaceAll('\r\n', '\n').split('\n');
  final headers = lines.where((line) => line.trim().startsWith('学年：')).toList();
  if (headers.length != 1) invalid('缺少明确的学年与学期。');
  final semester = headers.single.trim().substring(3).trim();
  final term = RegExp(
    r'^(20\d{2})[-－—–−/](20\d{2})学年第?([一二12])学期$',
  ).firstMatch(semester);
  if (term == null ||
      int.parse(term.group(2)!) != int.parse(term.group(1)!) + 1) {
    invalid('学年与学期格式无法识别。');
  }
  final timeLines = lines
      .where((line) => line.trim().startsWith('节次时间：'))
      .toList();
  if (timeLines.length != 1) invalid('缺少完整的节次起止时间。');
  final periods = <int, (int, int)>{};
  int minute(String hour, String min) {
    final h = int.parse(hour), m = int.parse(min);
    if (h > 23 || m > 59) invalid('节次时间无效。');
    return h * 60 + m;
  }

  for (final part
      in timeLines.single.trim().substring(5).split(RegExp(r'[；;]'))) {
    final match = RegExp(
      r'^\s*(\d{1,2})节\s+(\d{1,2}):(\d{2})\s*[-–—~～至]\s*(\d{1,2}):(\d{2})\s*$',
    ).firstMatch(part);
    if (match == null) invalid('节次起止时间不完整。');
    final number = int.parse(match.group(1)!);
    final begin = minute(match.group(2)!, match.group(3)!);
    final finish = minute(match.group(4)!, match.group(5)!);
    if (number < 1 ||
        number > 30 ||
        begin >= finish ||
        periods.containsKey(number)) {
      invalid('节次时间重复或无效。');
    }
    periods[number] = (begin, finish);
  }

  final headerIndexes = <int>[];
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].trim() == '星期\t节次\t周次\t课程名称\t教室\t教师') headerIndexes.add(i);
  }
  if (headerIndexes.length != 1) invalid('未找到唯一的结构化课程表头。');
  final groups = <String, Map<String, Object?>>{};
  final seen = <String>{};
  final occupied = <(int, int), List<(int, int)>>{};
  var count = 0;
  for (var i = headerIndexes.single + 1; i < lines.length; i++) {
    final line = lines[i];
    if (line.trim().isEmpty) continue;
    final fields = line.split('\t').map((v) => v.trim()).toList();
    // AgentSchoolPage trims the complete preview, removing empty final room
    // or teacher tabs only on its last line. Preserve them as unknown.
    if (i == lines.length - 1 && fields.length >= 4 && fields.length < 6) {
      while (fields.length < 6) {
        fields.add('');
      }
    }
    if (fields.length != 6 || fields[3].isEmpty) invalid('第 ${i + 1} 行格式不完整。');
    final weekday = int.tryParse(fields[0]);
    final section = RegExp(
      r'^(\d{1,2})(?:\s*[-–—~～至]\s*(\d{1,2}))?$',
    ).firstMatch(fields[1]);
    if (weekday == null || weekday < 1 || weekday > 7 || section == null) {
      invalid('第 ${i + 1} 行的星期或节次无效。');
    }
    final first = int.parse(section.group(1)!);
    final last = int.parse(section.group(2) ?? section.group(1)!);
    if (first < 1 || last < first || last > 30) invalid('第 ${i + 1} 行的节次范围无效。');
    for (var p = first; p <= last; p++) {
      if (!periods.containsKey(p) ||
          (p > first && periods[p]!.$1 < periods[p - 1]!.$2)) {
        invalid('第 ${i + 1} 行缺少连续、有效的节次时间。');
      }
    }
    final weeks = <int>{};
    final normalizedWeeks = fields[2]
        .replaceAll('，', ',')
        .replaceAll('、', ',')
        .replaceAll(' ', '');
    if (normalizedWeeks.isEmpty) invalid('第 ${i + 1} 行缺少周次。');
    for (final part in normalizedWeeks.split(',')) {
      final m = RegExp(
        r'^(?:第)?(\d{1,2})(?:[-–—~～至](\d{1,2}))?周?(?:[（(](单|双)周?[）)])?$',
      ).firstMatch(part);
      if (m == null) invalid('第 ${i + 1} 行的周次无法识别。');
      final from = int.parse(m.group(1)!);
      final to = int.parse(m.group(2) ?? m.group(1)!);
      if (from < 1 || to < from || to > totalWeeks) {
        invalid('第 ${i + 1} 行的周次超出学期。');
      }
      for (var w = from; w <= to; w++) {
        if (m.group(3) == '单' && w.isEven || m.group(3) == '双' && w.isOdd) {
          continue;
        }
        if (!weeks.add(w)) invalid('第 ${i + 1} 行包含重复周次。');
      }
    }
    if (weeks.isEmpty) invalid('第 ${i + 1} 行没有有效周次。');
    final begin = periods[first]!.$1, finish = periods[last]!.$2;
    final rowKey = fields.join('\u0000');
    if (!seen.add(rowKey)) invalid('第 ${i + 1} 行与其他课程记录重复。');
    for (final week in weeks) {
      final slots = occupied.putIfAbsent((weekday, week), () => []);
      if (slots.any((slot) => begin < slot.$2 && finish > slot.$1)) {
        invalid('第 ${i + 1} 行与另一条课程时间冲突，请先核对。');
      }
      slots.add((begin, finish));
    }
    final key = '${fields[3]}\u0000${fields[4]}\u0000${fields[5]}';
    final group = groups.putIfAbsent(
      key,
      () => {
        'name': fields[3],
        'classroom': fields[4],
        'teacher': fields[5],
        'semester': semester,
        'semesterStartsOn': date(start),
        'semesterEndsOn': date(end),
        'schoolCourseImport': true,
        'verifiedSchoolSemester': true,
        'rules': <Map<String, Object?>>[],
      },
    );
    (group['rules'] as List<Map<String, Object?>>).add({
      'weekday': weekday,
      'weekRuleType': 'custom',
      'weekNumbers': weeks.toList()..sort(),
      'startsAtMinute': begin,
      'endsAtMinute': finish,
    });
    count++;
  }
  if (count == 0 || groups.length > 80) invalid('课程数量为空或超过单次预览上限。');
  return [
    for (final data in groups.values)
      AgentOperation(action: 'create_course', data: data),
  ];
}
