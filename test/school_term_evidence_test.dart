import 'package:check_d/features/agent/application/school_term_evidence.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('auto preview requires current explicit week count and one Monday', () {
    final term = explicitSchoolTermFromTurns(['2026年8月31日开始', '共十八周没错']);
    expect(term?.firstWeekMonday, DateTime(2026, 8, 31));
    expect(term?.totalWeeks, 18);
    for (final turns in <List<String>>[
      ['2026年8月31日开始', '第十八周'],
      ['2026年8月31日开始', '多少周开始上课？'],
      ['2026年8月31日开始', '可能是十八周', '共十八周没错'],
      ['2026年8月31日开始', '共十七周', '共十八周没错'],
      ['2026年8月31日开始', '2026年9月7日开始', '共十八周没错'],
      ['2026年9月1日开始', '共十八周没错'],
      ['朋友的生日是2026年8月31日', '共十八周没错'],
      ['2026年8月31日开始吗？', '共十八周没错'],
      ['共十八周没错'],
    ]) {
      expect(
        explicitSchoolTermFromTurns(turns),
        isNull,
        reason: turns.toString(),
      );
    }
  });
  bool check({
    String start = '2026-08-31',
    String end = '2027-01-03',
    String request = '共十八周没错',
    List<String> turns = const ['2026年8月31日开始'],
    List<String> attachments = const ['2026-2027学年第一学期\n周一 数学'],
  }) => schoolTermDatesConfirmed(
    startValue: start,
    endValue: end,
    request: request,
    schoolAttachments: attachments,
    userTurns: turns,
  );

  test('derives final day from user-confirmed first day and total weeks', () {
    expect(check(), isTrue);
    expect(check(request: '共18周'), isTrue);
    expect(check(end: '2027-01-04'), isFalse);
  });

  test('accepts explicitly supplied dates across user turns', () {
    expect(check(request: '学期结束日期是2027年1月3日'), isTrue);
  });

  test(
    'does not accept unrelated historical dates or only model suggestions',
    () {
      expect(check(turns: ['朋友的生日是2026年8月31日']), isFalse);
      expect(check(turns: const []), isFalse);
      expect(check(request: '好的', turns: ['2026年8月31日开始']), isFalse);
    },
  );

  test('rejects uncertain, contradictory or unconfirmed durations', () {
    expect(check(request: '不是十八周'), isFalse);
    expect(check(request: '可能共十八周'), isFalse);
    expect(check(turns: ['2026年8月31日开始', '共十七周']), isFalse);
    expect(check(request: '第十八周'), isFalse);
    expect(check(turns: ['2026年8月31日开始', '第一周2026年9月7日开始']), isFalse);
    expect(check(request: '第一周改为2026年9月7日'), isFalse);
  });

  test(
    'rejects invalid dates and preserves direct attachment verification',
    () {
      expect(check(start: '2026-02-30'), isFalse);
      expect(check(end: '2026-08-30'), isFalse);
      expect(
        check(
          request: '导入课表',
          turns: const [],
          attachments: ['第一周2026-08-31，学期结束2027-01-03'],
        ),
        isTrue,
      );
    },
  );
}
