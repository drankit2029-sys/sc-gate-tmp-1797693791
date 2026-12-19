// Keypad-entry model tests for JEE Section B (M5b): append, backspace, clear,
// leading-zero canonicalisation, multi-digit values and the overflow guard.

import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/feature/omr/numeric_entry.dart';

NumericEntry _digits(String digits) {
  var entry = NumericEntry.empty;
  for (final char in digits.split('')) {
    entry = entry.appendDigit(int.parse(char));
  }
  return entry;
}

void main() {
  test('empty entry is unanswered', () {
    expect(NumericEntry.empty.isEmpty, isTrue);
    expect(NumericEntry.empty.value, isNull);
    expect(NumericEntry.empty.text, '');
  });

  test('single digit and multi-digit values', () {
    expect(_digits('7').text, '7');
    expect(_digits('7').value, 7);
    expect(_digits('123').text, '123');
    expect(_digits('123').value, 123);
  });

  test('a lone zero is valid but a leading zero is replaced', () {
    expect(_digits('0').text, '0');
    expect(_digits('0').value, 0);

    // Documented decision: 0 then 7 is 7, never 07.
    expect(_digits('07').text, '7');
    expect(_digits('007').text, '7');
    expect(_digits('102').text, '102');
  });

  test('backspace removes one digit and stops at empty', () {
    var entry = _digits('123');
    entry = entry.backspace();
    expect(entry.text, '12');
    entry = entry.backspace();
    expect(entry.text, '1');
    entry = entry.backspace();
    expect(entry, NumericEntry.empty);
    expect(entry.backspace(), NumericEntry.empty);
  });

  test('clear resets the entry', () {
    expect(_digits('45').clear(), NumericEntry.empty);
  });

  test('the digit guard stops growth without losing the value', () {
    final entry = _digits('123456789');
    expect(entry.text.length, NumericEntry.maxDigits);
    expect(entry.appendDigit(0), entry);
    expect(entry.value, 123456789);
  });

  test('non-digit input is rejected', () {
    expect(() => NumericEntry.empty.appendDigit(10), throwsArgumentError);
    expect(() => NumericEntry.empty.appendDigit(-1), throwsArgumentError);
  });

  test('value equality', () {
    expect(_digits('42'), _digits('42'));
    expect(_digits('42').hashCode, _digits('42').hashCode);
    expect(_digits('42'), isNot(_digits('24')));
  });

  test('toggle sign supports negative integer entry (R2-4)', () {
    var e = NumericEntry.empty.toggleSign();
    expect(e.text, '-');
    expect(e.value, isNull); // mid-entry, not a number yet
    e = e.appendDigit(5);
    expect(e.text, '-5');
    expect(e.value, -5);
    e = e.appendDigit(0);
    expect(e.text, '-50');
    expect(e.value, -50);
    // toggle back to positive
    e = e.toggleSign();
    expect(e.text, '50');
    expect(e.value, 50);
    // toggle on a value
    expect(_digits('12').toggleSign().text, '-12');
    expect(_digits('12').toggleSign().toggleSign().text, '12');
    // lone minus clears on toggle
    expect(NumericEntry.empty.toggleSign().toggleSign(), NumericEntry.empty);
    // backspace removes the minus
    expect(NumericEntry.empty.toggleSign().backspace(), NumericEntry.empty);
  });

  test('parse keeps the sign and normalises digits', () {
    // Draft resume used to drop the leading minus (r92 panel).
    expect(NumericEntry.parse('-12').text, '-12');
    expect(NumericEntry.parse('-12').value, -12);
    expect(NumericEntry.parse('007').text, '7');
    expect(NumericEntry.parse('-').text, '-');
    expect(NumericEntry.parse('').isEmpty, isTrue);
    expect(NumericEntry.parse('4x2').isEmpty, isTrue);
    expect(NumericEntry.parse('1234567890123').text, '123456789');
  });

  group('decimal mode (JEE Advanced)', () {
    NumericEntry typed(String units) {
      var entry = NumericEntry.decimal();
      for (final unit in units.codeUnits) {
        entry = unit == 0x2E
            ? entry.appendDot()
            : entry.appendDigit(unit - 0x30);
      }
      return entry;
    }

    test('a dot and two fraction digits are kept', () {
      final entry = typed('0.25');
      expect(entry.text, '0.25');
      expect(entry.decimalValue, 0.25);
      expect(entry.value, isNull, reason: 'not an int');
    });

    test('the fraction is capped at two digits', () {
      expect(typed('1.234').text, '1.23');
    });

    test('one dot only', () {
      expect(typed('1..5').text, '1.5');
    });

    test('a leading dot starts at zero', () {
      expect(typed('.5').text, '0.5');
    });

    test('a dot after a lone sign is -0.', () {
      var entry = NumericEntry.decimal().toggleSign();
      entry = entry.appendDot();
      expect(entry.text, '-0.');
      expect(entry.decimalValue, -0.0);
    });

    test('integer mode ignores the dot', () {
      expect(NumericEntry.empty.appendDot().text, '');
    });

    test('parse restores a decimal draft', () {
      final entry = NumericEntry.parse('-1.50', fractionDigits: 2);
      expect(entry.text, '-1.50');
      expect(entry.decimalValue, -1.5);
    });

    test('canonical text drops a trailing dot', () {
      expect(typed('3.').canonicalText, '3');
    });
  });

  test('negative leading zero is replaced', () {
    final e = NumericEntry.empty.toggleSign().appendDigit(0).appendDigit(7);
    expect(e.text, '-7');
    expect(e.value, -7);
  });

  test('maxDigits counts magnitude, not sign', () {
    var e = NumericEntry.empty.toggleSign();
    for (final ch in '123456789'.split('')) {
      e = e.appendDigit(int.parse(ch));
    }
    expect(e.text, '-123456789');
    expect(e.value, -123456789);
    // cannot grow past maxDigits
    expect(e.appendDigit(0), e);
  });
}
