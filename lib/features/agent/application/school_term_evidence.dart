/// Returns a term only for a plain, explicit total-week confirmation in the
/// active import conversation. No assistant messages or attachment data are
/// used. Ambiguity leaves the normal conversation flow intact.
({DateTime firstWeekMonday, int totalWeeks})? explicitSchoolTermFromTurns(
  List<String> userTurns,
) {
  if (userTurns.isEmpty) return null;
  final currentWeeks = _confirmedWeekCount(userTurns.last);
  if (currentWeeks == null || currentWeeks < 1 || currentWeeks > 60) {
    return null;
  }
  final starts = <DateTime>{};
  final weekCounts = <int>{};
  for (final turn in userTurns) {
    // Never infer approval when dates or weeks have been questioned/corrected.
    if (RegExp(
          r'不是|不对|不正确|错误|不确定|不清楚|可能|也许|暂定|取消|撤销|改为|改成|更正',
        ).hasMatch(turn) &&
        RegExp(
          r'学期|开学|第一周|第1周|周数|总周|\d{4}|\d+周|[一二两三四五六七八九十]+周',
        ).hasMatch(turn)) {
      return null;
    }
    final weeks = _confirmedWeekCount(turn);
    if (weeks != null) weekCounts.add(weeks);
    final mentionsStart = RegExp(r'第一周|第1周|开学|起始|开始').hasMatch(turn);
    final dates = RegExp(
      r'(?<!\d)\d{4}\s*(?:[-/.]|年)\s*\d{1,2}\s*(?:[-/.]|月)\s*\d{1,2}(?!\d)',
    ).allMatches(turn).toList();
    if (!mentionsStart || dates.isEmpty) continue;
    // Two dates in one message cannot safely identify the first week.
    if (dates.length != 1) return null;
    final explicitStart = RegExp(
      r'^\s*(?:(?:第一周|第1周|学期|开学)(?:的)?(?:周一|开始|起始日|第一天)?(?:从|是|为)?\s*)?'
      r'\d{4}\s*(?:[-/.]|年)\s*\d{1,2}\s*(?:[-/.]|月)\s*\d{1,2}\s*日?\s*(?:开始|开学|起始)\s*[。.!！,，\s]*$',
    ).hasMatch(turn);
    if (!explicitStart) return null;
    final date = _firstDate(turn);
    if (date == null) return null;
    starts.add(date);
  }
  if (weekCounts.length != 1 || starts.length != 1) return null;
  final start = starts.single;
  if (start.weekday != DateTime.monday) return null;
  return (firstWeekMonday: start, totalWeeks: currentWeeks);
}

/// Checks dates against user-provided evidence for the active timetable import.
/// Model messages never count as confirmation.
bool schoolTermDatesConfirmed({
  required Object? startValue,
  required Object? endValue,
  required String request,
  required Iterable<String> schoolAttachments,
  required Iterable<String> userTurns,
}) {
  final start = _validDate(startValue);
  final end = _validDate(endValue);
  if (start == null || end == null || end.isBefore(start)) return false;

  final turns = [...userTurns, request];
  // A correction or uncertainty requires a fresh explicit confirmation.
  if (turns.any(
    (turn) =>
        RegExp(
          r'不是|不对|不正确|错误|不确定|不清楚|可能|也许|暂定|取消|撤销|改为|改成|更正',
        ).hasMatch(turn) &&
        RegExp(
          r'学期|开学|第一周|第1周|周数|总周|\d{4}|\d+周|[一二两三四五六七八九十]+周',
        ).hasMatch(turn),
  )) {
    return false;
  }
  // Earlier turns must be related to semester dates, not arbitrary discussion.
  final relevantTurns = turns.where(
    (turn) =>
        RegExp(r'第一周|第1周|开学|学期|起始|开始|结束|^\s*\d{4}\s*[-/.年]').hasMatch(turn),
  );
  final userStarts = turns
      .where(
        (turn) => RegExp(r'第一周|第1周|开学|起始|开始|^\s*\d{4}\s*[-/.年]').hasMatch(turn),
      )
      .map(_firstDate)
      .whereType<DateTime>()
      .toSet();
  if (userStarts.length > 1 ||
      (userStarts.isNotEmpty && !userStarts.contains(start))) {
    return false;
  }
  final direct = [request, ...schoolAttachments, ...relevantTurns].join('\n');
  if (!_containsDate(direct, start)) return false;
  if (_containsDate(direct, end)) return true;

  // A total explicitly affirmed by the user is enough to calculate the final
  // day from the confirmed first day. Conflicting confirmations fail closed.
  final weekCounts = turns.map(_confirmedWeekCount).whereType<int>().toSet();
  if (weekCounts.length != 1) return false;
  final weeks = weekCounts.single;
  if (weeks < 1 || weeks > 60) return false;
  final calculated = DateTime.utc(
    start.year,
    start.month,
    start.day,
  ).add(Duration(days: weeks * 7 - 1));
  return calculated == DateTime.utc(end.year, end.month, end.day);
}

DateTime? _validDate(Object? value) {
  if (value is! String || !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) {
    return null;
  }
  final date = DateTime.tryParse(value);
  return date != null && date.toIso8601String().split('T').first == value
      ? date
      : null;
}

DateTime? _firstDate(String source) {
  final match = RegExp(
    r'(?<!\d)(\d{4})\s*(?:[-/.]|年)\s*(\d{1,2})\s*(?:[-/.]|月)\s*(\d{1,2})(?!\d)',
  ).firstMatch(source);
  if (match == null) return null;
  return _validDate(
    '${match[1]}-${match[2]!.padLeft(2, '0')}-${match[3]!.padLeft(2, '0')}',
  );
}

bool _containsDate(String source, DateTime date) => RegExp(
  '(?<!\\d)${date.year}\\s*(?:[-/.]|年)\\s*0?${date.month}'
  '\\s*(?:[-/.]|月)\\s*0?${date.day}(?!\\d)',
).hasMatch(source);

int? _confirmedWeekCount(String text) {
  final match = RegExp(
    r'^\s*(?:(?:是的?|对|确认|没错)[，,。!！\s]*)?(?:(?:本学期|这学期|学期)?(?:一共|总共|共|总计))([0-9一二两三四五六七八九十]{1,3})\s*周(?:没错|对|是的|即可|正确)?[。.!！,，\s]*$',
  ).firstMatch(text);
  if (match == null) return null;
  final value = match[1]!;
  final number = int.tryParse(value);
  if (number != null) return number;
  const digits = {
    '一': 1,
    '二': 2,
    '两': 2,
    '三': 3,
    '四': 4,
    '五': 5,
    '六': 6,
    '七': 7,
    '八': 8,
    '九': 9,
  };
  if (!value.contains('十')) return digits[value];
  final parts = value.split('十');
  if (parts.length != 2 || parts[0].length > 1 || parts[1].length > 1) {
    return null;
  }
  final tens = parts[0].isEmpty ? 1 : digits[parts[0]];
  final ones = parts[1].isEmpty ? 0 : digits[parts[1]];
  if (tens == null || ones == null) return null;
  return tens * 10 + ones;
}
