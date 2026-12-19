/// Pure-Dart model for JEE (Main) Section-B integer entry (M5b).
///
/// The real CBT enters an integer with the mouse on an on-screen numeric
/// keypad, rounded to the nearest integer (research/02 §2.2 and §5 `[J25]`).
/// This model owns the append / backspace / clear / sign rules so the keypad
/// is unit-testable without Flutter, and the CBT screen only renders it.
///
/// Leading-zero decision: the entry is the canonical decimal form of the
/// integer, so a leading zero is replaced by the next digit (`0` then `7`
/// becomes `7`) while a lone `0` stays valid. The grading engine compares
/// integers, so `007` and `7` would grade identically; normalising keeps the
/// displayed value and the graded value the same thing.
///
/// Empty text means the question is unanswered. A lone `-` is also
/// unanswered (no integer value yet) but is shown so the student can type a
/// negative answer. There is no exam-mandated digit cap: [maxDigits] is a
/// plain implementation guard against overflow so `int.tryParse` never
/// silently loses a digit.
library;

/// In-progress numeric entry for one JEE Section-B question.
///
/// Integer by default (JEE Main). [decimal] allows one dot and a capped
/// number of fraction digits: JEE Advanced numerical answers may carry TWO
/// decimal places (official 2026 Paper 1 instructions).
final class NumericEntry {
  const NumericEntry._(this.text, {this.fractionDigits = 0});

  /// Nothing entered (unanswered), integer mode.
  static const NumericEntry empty = NumericEntry._('');

  /// Nothing entered, decimal mode with at most [fractionDigits] after the
  /// dot.
  static NumericEntry decimal({int fractionDigits = 2}) =>
      NumericEntry._('', fractionDigits: fractionDigits);

  /// Fraction digits allowed after the dot; 0 is the integer entry.
  final int fractionDigits;

  /// True when a dot may be entered.
  bool get allowsDecimal => fractionDigits > 0;

  /// Longest magnitude kept (digits only); a 9-digit integer always fits a
  /// 64-bit Dart int. The optional leading `-` does not count toward this.
  static const int maxDigits = 9;

  /// Canonical decimal text, or '' when empty. May be '-' while the student
  /// is mid-entry on a negative number.
  final String text;

  bool get isEmpty => text.isEmpty;

  bool get isNotEmpty => text.isNotEmpty;

  bool get _negative => text.startsWith('-');

  String get _digits => _negative ? text.substring(1) : text;

  /// Entered value, or null when empty / a lone '-' / unparsable.
  int? get value {
    if (text.isEmpty || text == '-') return null;
    return int.tryParse(text);
  }

  /// Entered value as a number (decimal mode included), or null.
  num? get decimalValue {
    if (text.isEmpty || text == '-') return null;
    return num.tryParse(text);
  }

  /// Canonical text for a decimal answer: a trailing dot is dropped ('0.'
  /// is 0).
  String get canonicalText => text.endsWith('.')
      ? text.substring(0, text.length - 1)
      : text;

  /// Appends [digit] (0-9), replacing a leading zero first.
  NumericEntry appendDigit(int digit) {
    if (digit < 0 || digit > 9) {
      throw ArgumentError.value(digit, 'digit', 'must be 0-9');
    }
    final dot = text.indexOf('.');
    if (dot >= 0) {
      // Past the dot only the fraction cap applies.
      if (text.length - dot - 1 >= fractionDigits) return this;
      return NumericEntry._('$text$digit', fractionDigits: fractionDigits);
    }
    final digits = _digits;
    if (digits.length >= maxDigits) return this;
    if (digits == '0') {
      // Replace a lone zero (or "-0") with the digit.
      return NumericEntry._(
        '${_negative ? '-' : ''}$digit',
        fractionDigits: fractionDigits,
      );
    }
    return NumericEntry._('$text$digit', fractionDigits: fractionDigits);
  }

  /// Appends the decimal point in decimal mode; a no-op when there is one
  /// already or the entry is an integer.
  NumericEntry appendDot() {
    if (fractionDigits <= 0 || text.contains('.')) return this;
    if (text.isEmpty) {
      return NumericEntry._('0.', fractionDigits: fractionDigits);
    }
    if (text == '-') {
      return NumericEntry._('-0.', fractionDigits: fractionDigits);
    }
    return NumericEntry._('$text.', fractionDigits: fractionDigits);
  }

  /// Toggles the leading minus sign. '-' alone is shown but has no value.
  /// Rebuilds an entry from stored text ('-12', '007', '-').
  ///
  /// Draft resume used to replay characters through [appendDigit], which
  /// silently dropped a leading '-' (r92 panel); anything unparsable is
  /// treated as no entry.
  static NumericEntry parse(String text, {int fractionDigits = 0}) {
    var entry = fractionDigits > 0
        ? NumericEntry.decimal(fractionDigits: fractionDigits)
        : NumericEntry.empty;
    if (text.startsWith('-')) entry = entry.toggleSign();
    for (final unit in text.codeUnits) {
      if (unit == 0x2D) continue;
      if (unit == 0x2E) {
        entry = entry.appendDot();
        continue;
      }
      final digit = unit - 0x30;
      if (digit < 0 || digit > 9) return NumericEntry.empty;
      entry = entry.appendDigit(digit);
    }
    return entry;
  }

  NumericEntry toggleSign() {
    if (text.isEmpty) {
      return NumericEntry._('-', fractionDigits: fractionDigits);
    }
    if (text == '-') return NumericEntry._('', fractionDigits: fractionDigits);
    if (_negative) {
      return NumericEntry._(_digits, fractionDigits: fractionDigits);
    }
    return NumericEntry._('-$text', fractionDigits: fractionDigits);
  }

  /// Removes the last character; empty stays empty.
  NumericEntry backspace() => text.isEmpty
      ? this
      : NumericEntry._(
          text.substring(0, text.length - 1),
          fractionDigits: fractionDigits,
        );

  /// Clears the entry, keeping the mode.
  NumericEntry clear() => NumericEntry._('', fractionDigits: fractionDigits);

  @override
  bool operator ==(Object other) =>
      other is NumericEntry &&
      other.text == text &&
      other.fractionDigits == fractionDigits;

  @override
  int get hashCode => Object.hash(text, fractionDigits);

  @override
  String toString() => 'NumericEntry($text)';
}
