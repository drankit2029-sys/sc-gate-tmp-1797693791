import 'package:flutter_test/flutter_test.dart';
import 'package:study_companion/feature/common/due_label.dart';

void main() {
  test('shortIntervalLabel stays compact and never reads 0m', () {
    final now = DateTime.utc(2026, 1, 1, 12);
    expect(
      shortIntervalLabel(now.add(const Duration(minutes: 10)), now),
      '10m',
    );
    expect(shortIntervalLabel(now.add(const Duration(hours: 4)), now), '4h');
    expect(shortIntervalLabel(now.add(const Duration(days: 12)), now), '12d');
    expect(shortIntervalLabel(now.add(const Duration(seconds: 20)), now), '1m');
  });

  test('dueInLabel counts calendar days, not elapsed hours', () {
    // 23:30 + 25 h is the day after tomorrow, not "tomorrow" (r97 panel).
    final now = DateTime(2026, 1, 1, 23, 30);
    expect(dueInLabel(now.add(const Duration(hours: 25)), now), 'in 2 days');
    // 6.5 days is 7 calendar days away: it must not read "in 6 days".
    expect(
      dueInLabel(now.add(const Duration(days: 6, hours: 12)), now),
      'on 2026-01-08',
    );
    final noon = DateTime(2026, 1, 1, 12);
    expect(dueInLabel(noon.add(const Duration(hours: 25)), noon), 'tomorrow');
  });
}
