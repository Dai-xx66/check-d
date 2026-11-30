import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/app_providers.dart';
import '../../../core/database/app_database.dart';
import '../../courses/application/course_providers.dart';
import '../../courses/data/course_repository.dart';
import '../../courses/data/semester_repository.dart';
import '../../courses/domain/course_models.dart';
import '../../schedule/application/day_schedule_providers.dart';
import '../../schedule/data/day_schedule_repository.dart';
import '../../schedule/domain/day_schedule_models.dart';
import '../../tasks/application/task_providers.dart';
import '../../tasks/domain/task_models.dart';
import '../domain/calendar_models.dart';
import '../domain/calendar_occurrence_builder.dart';

final courseCancellationServiceProvider = Provider<CourseCancellationService>((
  ref,
) {
  final owner = ref.watch(currentDataOwnerProvider);
  return CourseCancellationService(
    database: ref.watch(appDatabaseProvider),
    courseRepository: ref.watch(courseRepositoryProvider),
    semesterRepository: ref.watch(semesterRepositoryProvider),
    scheduleRepository: ref.watch(dayScheduleRepositoryProvider),
    isCurrentOwner: () =>
        ref.mounted && ref.read(currentDataOwnerProvider) == owner,
  );
});

class CourseCancellationPreview {
  CourseCancellationPreview._(
    this.start,
    this.end,
    List<CalendarOccurrence> lessons,
  ) : lessons = List.unmodifiable(lessons);

  final DateTime start;
  final DateTime end;
  final List<CalendarOccurrence> lessons;

  List<Object> get _checkValues => [
    for (final item in lessons)
      (item.id, item.title, item.startMinute, item.endMinute, item.classroom),
  ];
}

class CourseCancellationChanged implements Exception {
  const CourseCancellationChanged(this.latest);

  final CourseCancellationPreview latest;
}

class CourseCancellationService {
  CourseCancellationService({
    required AppDatabase database,
    required CourseRepository courseRepository,
    required SemesterRepository semesterRepository,
    required DayScheduleRepository scheduleRepository,
    required bool Function() isCurrentOwner,
  }) : _database = database,
       _courses = courseRepository,
       _semesters = semesterRepository,
       _schedule = scheduleRepository,
       _isCurrentOwner = isCurrentOwner;

  final AppDatabase _database;
  final CourseRepository _courses;
  final SemesterRepository _semesters;
  final DayScheduleRepository _schedule;
  final bool Function() _isCurrentOwner;

  Future<CourseCancellationPreview> preview(DateTime start, DateTime end) {
    final first = calendarDateOnly(start);
    final last = calendarDateOnly(end);
    if (last.isBefore(first)) throw ArgumentError('结束日期早于开始日期');
    return _database.transaction(() => _preview(first, last));
  }

  Future<int> apply(CourseCancellationPreview reviewed) =>
      _database.transaction(() async {
        _checkOwner();
        final current = await _preview(reviewed.start, reviewed.end);
        if (!listEquals(current._checkValues, reviewed._checkValues)) {
          throw CourseCancellationChanged(current);
        }
        for (final item in current.lessons) {
          if (item.extraCourseOverrideId case final overrideId?) {
            await _schedule.archiveExtraCourse(overrideId);
          } else {
            await _schedule.saveDailyOverride(
              DailyItemOverrideDraft(
                itemType: DayItemType.course,
                itemId: item.courseRule!.id,
                localDate: item.date,
                action: DayOverrideAction.skip,
              ),
            );
          }
        }
        _checkOwner();
        return current.lessons.length;
      });

  void _checkOwner() {
    if (!_isCurrentOwner()) throw StateError('当前账号已变更');
  }

  Future<CourseCancellationPreview> _preview(
    DateTime first,
    DateTime last,
  ) async {
    _checkOwner();
    final courses = await _courses.loadCourses();
    if (courses.isEmpty) return CourseCancellationPreview._(first, last, []);
    final semesters = await _semesters.loadSemesters();
    final templateIds = <String>{
      for (final course in courses)
        for (final rule in course.rules) ?rule.scheduleTemplateId,
    };
    final templates = (await Future.wait(
      templateIds.map(_courses.loadScheduleTemplate),
    )).whereType<ScheduleTemplateDetails>().toList();
    final overridesByDate = <String, List<DailyItemOverride>>{};
    for (final item in await _schedule.loadCourseOverridesBetween(
      first,
      last,
    )) {
      (overridesByDate[localDateKey(item.localDate)] ??= []).add(item);
    }
    final lessons = <CalendarOccurrence>[];
    for (
      var date = first;
      !date.isAfter(last);
      date = DateTime(date.year, date.month, date.day + 1)
    ) {
      lessons.addAll(
        buildCourseOccurrencesForDate(
          date: date,
          courses: courses,
          overrides: overridesByDate[localDateKey(date)] ?? const [],
          templates: templates,
          semesters: semesters,
        ),
      );
    }
    _checkOwner();
    return CourseCancellationPreview._(first, last, lessons);
  }
}
