/// The student's exam target: which exam, when, and the daily goal.
///
/// Stored in the settings key/value table so it survives restarts and travels
/// with a backup. This file is model + persistence only; the editor UI is
/// `_CoachCard` in `feature/dashboard/dashboard_screen.dart` and the plan
/// lives in `coach_plan.dart`.
library;

import 'dart:convert';

import '../../data/repositories/study_repository.dart';

/// Which exam the student is preparing for.
enum ExamTrack {
  neet('NEET'),
  jeeMain('JEE Main'),
  jeeAdvanced('JEE Advanced');

  const ExamTrack(this.label);

  /// Student-facing name.
  final String label;

  /// The syllabus seed's exam tag ('NEET' or 'JEE'): the seed groups the two
  /// streams, so Main and Advanced share 'JEE'.
  String get syllabusExam => this == ExamTrack.neet ? 'NEET' : 'JEE';

  /// The stored name back to a track, defaulting to [neet].
  static ExamTrack parse(String? name) => ExamTrack.values.firstWhere(
    (track) => track.name == name,
    orElse: () => ExamTrack.neet,
  );
}

/// The exam target the coach plan works from.
class ExamProfile {
  const ExamProfile({
    this.track = ExamTrack.neet,
    this.examDate,
    this.dailyQuestionGoal = defaultDailyQuestionGoal,
  });

  static const int defaultDailyQuestionGoal = 20;
  static const int minDailyQuestionGoal = 5;
  static const int maxDailyQuestionGoal = 200;

  final ExamTrack track;

  /// The exam day as a local calendar date, or null when not set.
  final DateTime? examDate;

  /// Target number of questions answered per day.
  final int dailyQuestionGoal;

  /// Whole days from [now] to the exam date (0 on the exam day, negative
  /// once it has passed), or null without a date.
  int? daysLeft(DateTime now) {
    final date = examDate;
    if (date == null) return null;
    // Calendar dates in UTC: a local day span is 23 or 25 hours across a
    // DST change and inDays truncated the countdown a day short (r97).
    final today = DateTime.utc(now.year, now.month, now.day);
    final day = DateTime.utc(date.year, date.month, date.day);
    return day.difference(today).inDays;
  }

  ExamProfile copyWith({
    ExamTrack? track,
    DateTime? examDate,
    bool clearExamDate = false,
    int? dailyQuestionGoal,
  }) => ExamProfile(
    track: track ?? this.track,
    examDate: clearExamDate ? null : (examDate ?? this.examDate),
    dailyQuestionGoal: dailyQuestionGoal ?? this.dailyQuestionGoal,
  );
}

/// Settings keys of the persisted profile.
const String examTrackSettingKey = 'coach.examTrack';
const String examDateSettingKey = 'coach.examDate';
const String dailyGoalSettingKey = 'coach.dailyGoal';

/// `yyyy-MM-dd` for a calendar date (the stored form of the exam date).
String encodeExamDate(DateTime date) {
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  return '${date.year}-$month-$day';
}

/// Reads the stored profile; unset or malformed values fall back to the
/// defaults field by field.
Future<ExamProfile> loadExamProfile(SettingsRepository settings) async {
  final track = _decodeString(await settings.getJson(examTrackSettingKey));
  final date = _decodeString(await settings.getJson(examDateSettingKey));
  final goal = _decodeInt(await settings.getJson(dailyGoalSettingKey));
  return ExamProfile(
    track: ExamTrack.parse(track),
    examDate: date == null ? null : DateTime.tryParse(date),
    dailyQuestionGoal: _clampGoal(goal ?? ExamProfile.defaultDailyQuestionGoal),
  );
}

/// `int.clamp` is typed `num`, so the bounds are applied by hand.
int _clampGoal(int value) {
  if (value < ExamProfile.minDailyQuestionGoal) {
    return ExamProfile.minDailyQuestionGoal;
  }
  if (value > ExamProfile.maxDailyQuestionGoal) {
    return ExamProfile.maxDailyQuestionGoal;
  }
  return value;
}

/// Writes the whole profile (the exam date row is removed when unset).
Future<void> saveExamProfile(
  SettingsRepository settings,
  ExamProfile profile,
) async {
  await settings.setJson(examTrackSettingKey, jsonEncode(profile.track.name));
  final date = profile.examDate;
  if (date == null) {
    await settings.removeJson(examDateSettingKey);
  } else {
    await settings.setJson(
      examDateSettingKey,
      jsonEncode(encodeExamDate(date)),
    );
  }
  await settings.setJson(
    dailyGoalSettingKey,
    jsonEncode(profile.dailyQuestionGoal),
  );
}

String? _decodeString(String? raw) {
  if (raw == null) return null;
  try {
    final value = jsonDecode(raw);
    return value is String ? value : null;
  } catch (_) {
    return null;
  }
}

int? _decodeInt(String? raw) {
  if (raw == null) return null;
  try {
    final value = jsonDecode(raw);
    return value is int ? value : null;
  } catch (_) {
    return null;
  }
}
