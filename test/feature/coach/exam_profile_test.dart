/// Exam profile model + persistence: defaults, round-trip, clamping,
/// malformed values and the countdown arithmetic.
library;

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/data/db/app_database.dart';
import 'package:study_companion/data/repositories/study_repository.dart';
import 'package:study_companion/feature/coach/exam_profile.dart';

void main() {
  late AppDatabase db;
  late SettingsRepository settings;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    settings = SettingsRepository(db);
  });

  tearDown(() => db.close());

  test('defaults when nothing is stored', () async {
    final profile = await loadExamProfile(settings);
    expect(profile.track, ExamTrack.neet);
    expect(profile.examDate, isNull);
    expect(profile.dailyQuestionGoal, ExamProfile.defaultDailyQuestionGoal);
  });

  test('round-trips through settings', () async {
    await saveExamProfile(
      settings,
      ExamProfile(
        track: ExamTrack.jeeAdvanced,
        examDate: DateTime(2027, 5, 20),
        dailyQuestionGoal: 40,
      ),
    );
    final loaded = await loadExamProfile(settings);
    expect(loaded.track, ExamTrack.jeeAdvanced);
    expect(loaded.examDate, DateTime(2027, 5, 20));
    expect(loaded.dailyQuestionGoal, 40);
  });

  test('clearing the date removes the stored row', () async {
    await saveExamProfile(
      settings,
      ExamProfile(examDate: DateTime(2027, 1, 1)),
    );
    await saveExamProfile(settings, const ExamProfile());
    expect(await settings.getJson(examDateSettingKey), isNull);
    expect((await loadExamProfile(settings)).examDate, isNull);
  });

  test('malformed values fall back field by field', () async {
    await settings.setJson(examTrackSettingKey, '{"not":"a name"}');
    await settings.setJson(examDateSettingKey, '"not-a-date"');
    await settings.setJson(dailyGoalSettingKey, '"twenty"');
    final profile = await loadExamProfile(settings);
    expect(profile.track, ExamTrack.neet);
    expect(profile.examDate, isNull);
    expect(profile.dailyQuestionGoal, ExamProfile.defaultDailyQuestionGoal);
  });

  test('the daily goal is clamped to its bounds', () async {
    await settings.setJson(dailyGoalSettingKey, '1000');
    expect((await loadExamProfile(settings)).dailyQuestionGoal, 200);
    await settings.setJson(dailyGoalSettingKey, '-5');
    expect((await loadExamProfile(settings)).dailyQuestionGoal, 5);
  });

  test('days left counts calendar days and ignores the time of day', () {
    final now = DateTime(2026, 8, 31, 23, 59);
    expect(const ExamProfile(examDate: null).daysLeft(now), isNull);
    expect(ExamProfile(examDate: DateTime(2026, 9, 10)).daysLeft(now), 10);
    expect(ExamProfile(examDate: DateTime(2026, 8, 31, 0, 1)).daysLeft(now), 0);
    expect(ExamProfile(examDate: DateTime(2026, 8, 30)).daysLeft(now), -1);
  });

  test('the exam date is stored as a plain calendar date', () {
    expect(encodeExamDate(DateTime(2027, 1, 5)), '2027-01-05');
    expect(encodeExamDate(DateTime(2027, 12, 31)), '2027-12-31');
  });
}
