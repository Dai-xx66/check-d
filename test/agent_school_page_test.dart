import 'dart:convert';

import 'package:check_d/features/agent/domain/agent_models.dart';
import 'package:check_d/features/agent/application/school_timetable_import.dart';
import 'package:check_d/features/agent/presentation/agent_school_page.dart';
import 'package:check_d/features/agent/presentation/school/agent_school_browser.dart';
import 'package:check_d/features/agent/presentation/school/agent_school_navigation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _SchoolBrowser implements AgentSchoolBrowser {
  _SchoolBrowser({this.canExtract = true});
  @override
  final bool canExtract;
  final openedAddresses = <Uri>[];
  int get opens => openedAddresses.length;
  int extractions = 0;
  int? academicYear;
  int? semester;
  FormatException? extractionError;
  bool incomplete = false;
  bool disposed = false;
  @override
  String get capabilityNote => canExtract ? '本机主动提取' : '跨域隔离，请粘贴文本';
  @override
  Widget buildView() => const Center(child: Text('本机教务网页'));
  @override
  Future<void> open(Uri url) async => openedAddresses.add(url);
  @override
  Future<Object?> extract({int? academicYear, int? semester}) async {
    extractions++;
    this.academicYear = academicYear;
    this.semester = semester;
    if (extractionError case final error?) throw error;
    return jsonEncode({
      'text': '2026-11-23至2026-11-29\n周一\tEnglish\t09:00-10:00',
      'truncated': incomplete,
    });
  }

  @override
  void dispose() => disposed = true;
}

void main() {
  test('explicit term selection is restricted to the known school page', () async {
    var evaluations = 0;
    await selectSchoolSemester(
      academicYear: 2026,
      semester: 1,
      readLocation: () async =>
          'https://jwx.gzmtu.edu.cn/jwglxt/kbcx/xskbcxMobile_cxTimeTableIndex.html',
      evaluate: (script) async {
        evaluations++;
        expect(script, contains("xnm:'2026'"));
        expect(script, contains("xqm:'3'"));
        return 'true';
      },
    );
    expect(evaluations, 1);
    await expectLater(
      () => selectSchoolSemester(
        academicYear: 2026,
        semester: 1,
        readLocation: () async => 'https://other.example.edu.cn/timetable',
        evaluate: (_) async => fail('must not run on another school'),
      ),
      throwsFormatException,
    );
    await expectLater(
      () => selectSchoolSemester(
        academicYear: 2026,
        semester: 1,
        readLocation: () async =>
            'https://jwx.gzmtu.edu.cn/jwglxt/kbcx/xskbcxMobile_cxTimeTableIndex.html',
        evaluate: (_) async => 'false',
      ),
      throwsFormatException,
    );
  });

  testWidgets('known school sends explicitly selected term to extraction', (
    tester,
  ) async {
    final browser = _SchoolBrowser();
    await tester.pumpWidget(
      MaterialApp(
        home: AgentSchoolPage(
          initialUrl: 'https://jwx.gzmtu.edu.cn/jwglxt',
          browserFactory: () => browser,
        ),
      ),
    );
    await tester.tap(find.text('打开个人课表'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('school-academic-year')),
      '2026',
    );
    await tester.tap(find.byKey(const ValueKey('school-semester')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('第 1 学期').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('一键提取课表'));
    await tester.pumpAndSettle();
    expect(browser.academicYear, 2026);
    expect(browser.semester, 1);
    expect(browser.extractions, 1);
    expect(tester.takeException(), isNull);
  });

  test(
    'school address allows public HTTPS and excludes local or credential URLs',
    () {
      expect(
        validateSchoolUrl('https://jw.example.edu.cn/course?term=2026').host,
        'jw.example.edu.cn',
      );
      for (final value in [
        'http://jw.example.edu.cn',
        'https://user:pass@school.edu.cn',
        'https://127.0.0.1',
        'https://192.168.1.1',
        'https://[::1]',
        'https://school.local',
        'https://school.internal',
        'https://localhost',
        'file:///etc/passwd',
        'javascript:alert(1)',
        'https://school.edu.cn:9443',
      ]) {
        expect(
          () => validateSchoolUrl(value),
          throwsFormatException,
          reason: value,
        );
      }
    },
  );

  test(
    'table extraction handles platform JSON escaping, empty grids and truncation',
    () {
      final response = jsonEncode({
        'text': '周一\t09:00\tEnglish',
        'truncated': true,
      });
      final decoded = decodeSchoolExtraction(jsonEncode(response));
      expect(decoded.text, contains('English'));
      expect(decoded.truncated, isTrue);
      expect(
        () => decodeSchoolExtraction('{"text":""}'),
        throwsFormatException,
      );
      expect(() => decodeSchoolExtraction('not JSON'), throwsFormatException);
      expect(
        decodeSchoolExtraction({
          'text': List.filled(60001, '字').join(),
        }).text.length,
        60000,
      );
    },
  );

  test(
    'one-click import waits for a delayed menu and same-page timetable',
    () async {
      var reads = 0;
      var menuLookups = 0;

      final result = await readSchoolTimetable(
        evaluate: (script) async {
          if (script.contains(agentSchoolExtractionScript)) {
            reads++;
            return reads < 3
                ? '{"text":""}'
                : '{"text":"周一\\t高等数学\\t09:00-10:00"}';
          }
          menuLookups++;
          return switch (menuLookups) {
            1 => '{"openedDisclosure":true}',
            2 => 'null',
            3 => '{"activatedTimetable":true}',
            _ => fail('The timetable menu must only be activated once'),
          };
        },
        readLocation: () async => 'https://jw.example.edu.cn/home',
        navigate: (_) async => fail('The menu rendered the timetable in place'),
        isDisposed: () => false,
      );

      expect(decodeSchoolExtraction(result).text, contains('高等数学'));
      expect(reads, 3);
      expect(menuLookups, 3);
    },
  );

  test('one-click import waits on the timetable page without a menu', () async {
    var reads = 0;
    var menuLookups = 0;

    final result = await readSchoolTimetable(
      evaluate: (script) async {
        if (script.contains(agentSchoolExtractionScript)) {
          reads++;
          return reads == 1 ? '{"text":""}' : '{"text":"节次\\t星期一\\n1\\t高等数学"}';
        }
        menuLookups++;
        return 'null';
      },
      readLocation: () async => 'https://jw.example.edu.cn/personal-timetable',
      navigate: (_) async => fail('The user already opened the timetable'),
      isDisposed: () => false,
    );

    expect(decodeSchoolExtraction(result).text, contains('高等数学'));
    expect(reads, 2);
    expect(menuLookups, 1);
  });

  testWidgets('recognized school opens its timetable or the entered homepage', (
    tester,
  ) async {
    final browser = _SchoolBrowser();
    const school = 'https://jwx.gzmtu.edu.cn/jwglxt';
    await tester.pumpWidget(
      MaterialApp(
        home: AgentSchoolPage(
          initialUrl: school,
          browserFactory: () => browser,
        ),
      ),
    );

    await tester.tap(find.text('打开个人课表'));
    await tester.pumpAndSettle();
    final direct = browser.openedAddresses.single;
    expect(direct.origin, Uri.parse(school).origin);
    expect(direct.path, endsWith('/xskbcxMobile_cxTimeTableIndex.html'));
    expect(direct.queryParameters, const {'_refluxos': 'a10'});

    await tester.tap(find.text('打开教务首页'));
    await tester.pumpAndSettle();
    expect(browser.openedAddresses.last, Uri.parse(school));

    final address = find.byType(TextFormField);
    const otherSchool = 'https://other.example.edu.cn/jwglxt';
    await tester.enterText(address, otherSchool);
    await tester.pumpAndSettle();
    expect(find.text('打开个人课表'), findsNothing);
    expect(find.text('打开教务首页'), findsNothing);
    await tester.tap(find.text('打开并自行登录'));
    await tester.pumpAndSettle();
    expect(browser.openedAddresses.last, Uri.parse(otherSchool));
    expect(browser.extractions, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'school import stays local until reviewed attachment is explicitly returned on mobile',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final browser = _SchoolBrowser();
      AgentAttachment? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await Navigator.push<AgentAttachment>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => AgentSchoolPage(
                        initialUrl: 'https://jw.example.edu.cn',
                        browserFactory: () => browser,
                      ),
                    ),
                  );
                },
                child: const Text('导入'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('导入'));
      await tester.pumpAndSettle();
      expect(browser.opens, 0);
      expect(browser.extractions, 0);
      await tester.tap(find.text('打开并自行登录'));
      await tester.pumpAndSettle();
      expect(browser.opens, 1);
      expect(browser.extractions, 0);
      expect(result, isNull);
      browser.extractionError = const FormatException('没有找到个人课表。');
      await tester.tap(find.text('一键提取课表'));
      await tester.pumpAndSettle();
      expect(browser.extractions, 1);
      expect(find.text('没有找到个人课表。'), findsOneWidget);
      expect(find.text('用系统浏览器打开'), findsOneWidget);
      expect(result, isNull);

      browser.extractionError = null;
      await tester.tap(find.text('一键提取课表'));
      await tester.pumpAndSettle();
      expect(browser.opens, 1);
      expect(browser.extractions, 2);
      expect(find.text('用系统浏览器打开'), findsNothing);
      expect(result, isNull);
      await tester.ensureVisible(find.text('添加到本次对话'));
      await tester.tap(find.text('添加到本次对话'));
      await tester.pumpAndSettle();
      expect(result?.text, contains('English'));
      expect(result?.note, contains('有效起止日期'));
      expect(result?.name, contains('jw.example.edu.cn'));
      expect(browser.disposed, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'incomplete extraction keeps its warning through attachment to parser',
    (tester) async {
      final browser = _SchoolBrowser()..incomplete = true;
      AgentAttachment? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await Navigator.push<AgentAttachment>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => AgentSchoolPage(
                        initialUrl: 'https://jw.example.edu.cn',
                        browserFactory: () => browser,
                      ),
                    ),
                  );
                },
                child: const Text('导入'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('导入'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开并自行登录'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('一键提取课表'));
      await tester.pumpAndSettle();
      expect(find.textContaining('课表提取不完整'), findsOneWidget);
      await tester.ensureVisible(find.text('添加到本次对话'));
      await tester.tap(find.text('添加到本次对话'));
      await tester.pumpAndSettle();
      expect(result?.note, contains('课表提取不完整'));
      expect(
        () => buildSchoolTimetableOperations(
          attachment: result!,
          firstWeekMonday: DateTime(2026, 8, 31),
          totalWeeks: 18,
        ),
        throwsA(
          isA<AgentException>().having(
            (error) => error.message,
            'message',
            contains('课表提取不完整'),
          ),
        ),
      );
    },
  );

  testWidgets(
    'fallback shows honest platform capability and sanitizes pasted HTML before adding',
    (tester) async {
      final browser = _SchoolBrowser(canExtract: false);
      await tester.pumpWidget(
        MaterialApp(home: AgentSchoolPage(browserFactory: () => browser)),
      );
      expect(find.text('一键提取课表'), findsNothing);
      expect(find.text('跨域隔离，请粘贴文本'), findsOneWidget);
      final preview = find.byKey(const ValueKey('school-preview'));
      await tester.ensureVisible(preview);
      await tester.enterText(
        preview,
        '<table><tr><td>English</td><td>09:00</td></tr></table><form><input value="SECRET">ACCOUNT</form><script>evil()</script>',
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('整理HTML并预览'));
      await tester.tap(find.text('整理HTML并预览'));
      await tester.pumpAndSettle();
      final text = tester.widget<TextField>(preview).controller!.text;
      expect(text, contains('English'));
      expect(text, isNot(contains('SECRET')));
      expect(text, isNot(contains('ACCOUNT')));
      expect(text, isNot(contains('evil')));
      expect(find.text('添加到本次对话'), findsOneWidget);
      expect(browser.opens, 0);
    },
  );
}
