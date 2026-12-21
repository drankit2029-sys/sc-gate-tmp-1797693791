/// The answer key as the student should read it after grading.
///
/// Practice and the quick test each had their own copy (one printed authored
/// option letters the UI never shows, the other resolved display labels), so
/// the same result read differently in the two flows (r94 panel). One
/// implementation keeps the feedback matching what was on screen.
library;

import '../../core/question/option_order.dart';
import '../../core/question/question.dart';

String answerLabel(Question question, QuestionAnswer answer) {
  if (answer is NumericAnswer) return '${answer.value}';
  if (answer is OptionAnswer) {
    final keys = answer.keys.join(', ');
    if (question.options.isEmpty) return keys;
    // The letters the student SAW, not the authored ones: options are
    // displayed rotated, so "A: newton" could name the row shown as D
    // (r90 panel).
    final labels = {
      for (final display in displayOptions(question))
        display.option.key: display.label,
    };
    final texts = [
      for (final o in question.options)
        if (answer.keys.contains(o.key)) '${labels[o.key] ?? o.key}: ${o.text}',
    ];
    return texts.isEmpty ? keys : texts.join('; ');
  }
  if (answer is MatrixAnswer) {
    return [
      for (final entry in answer.mapping.entries)
        '${entry.key} -> ${entry.value.join(', ')}',
    ].join('; ');
  }
  if (answer is StatementGridAnswer) {
    return [
      for (final entry in answer.marks.entries)
        '${entry.key}: ${entry.value ? 'true' : 'false'}',
    ].join('; ');
  }
  if (answer is OrderedAnswer) {
    // The item texts the tiles showed, not the authored keys.
    final byKey = {
      for (final option in question.options) option.key: option.text,
    };
    return answer.items.map((item) => byKey[item] ?? item).join(' -> ');
  }
  if (answer is TextAnswer) return answer.accepted.join(' / ');
  return 'see the worked solution';
}

/// The student's own answer, read back the same way as the key.
///
/// The quick-test result row showed only the correct answer, so a wrong row
/// could not explain the mistake (r102 panel).
String submittedAnswerLabel(Question question, SubmittedAnswer submitted) {
  final keys = submitted.optionKeys;
  if (keys != null) {
    if (keys.isEmpty) return 'nothing';
    if (question.options.isEmpty) return keys.join(', ');
    // The letters the student SAW, matching [answerLabel].
    final labels = {
      for (final display in displayOptions(question))
        display.option.key: display.label,
    };
    final texts = [
      for (final o in question.options)
        if (keys.contains(o.key)) '${labels[o.key] ?? o.key}: ${o.text}',
    ];
    return texts.isEmpty ? keys.join(', ') : texts.join('; ');
  }
  if (submitted.numeric case final value?) return '$value';
  if (submitted.mapping case final mapping?) {
    return [
      for (final entry in mapping.entries)
        '${entry.key} -> ${entry.value.join(', ')}',
    ].join('; ');
  }
  if (submitted.order case final order?) {
    final byKey = {
      for (final option in question.options) option.key: option.text,
    };
    return order.map((item) => byKey[item] ?? item).join(' -> ');
  }
  if (submitted.marks case final marks?) {
    return [
      for (final entry in marks.entries)
        '${entry.key}: ${entry.value ? 'true' : 'false'}',
    ].join('; ');
  }
  if (submitted.text case final text?) return text;
  return 'nothing';
}
