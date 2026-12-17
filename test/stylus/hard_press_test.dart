import 'package:flutter_test/flutter_test.dart';
import 'package:saber/data/stylus/hard_press.dart';

void main() {
  late HardPress press;
  final results = <bool>[];
  setUp(() {
    results.clear();
    press = HardPress(
      threshold: 0.85,
      started: Duration.zero,
      onErase: results.add,
    );
  });
  tearDown(() => press.end());

  test('spikes reset the hold and a trigger latches through relaxation', () {
    press.sample(Duration.zero, 1);
    press.sample(const Duration(milliseconds: 39), 0.84);
    press.sample(const Duration(milliseconds: 50), 0.85);
    press.sample(const Duration(milliseconds: 89), 0.9);
    expect(results, isEmpty);
    press.sample(const Duration(milliseconds: 90), 0.9);
    press.sample(const Duration(milliseconds: 100), 0);
    press.sample(const Duration(milliseconds: 120), 1);
    press.sample(const Duration(milliseconds: 170), 1);
    expect(results, [true]);
  });

  test('preserves a long lead-in', () {
    press.sample(const Duration(milliseconds: 300), 1, distance: 50);
    press.sample(const Duration(milliseconds: 340), 1);
    expect(results, [false]);
  });

  testWidgets('stationary hard press within 500ms discards dot', (tester) async {
    press.sample(const Duration(milliseconds: 200), 0.85);
    await tester.pump(const Duration(milliseconds: 40));
    expect(results, [true]);
  });

  testWidgets('ignores hard press after 500ms trigger window', (tester) async {
    press.sample(const Duration(milliseconds: 200), 0.4, distance: 30);
    press.sample(const Duration(milliseconds: 501), 1.0, distance: 20);
    press.sample(const Duration(milliseconds: 560), 1.0, distance: 5);
    await tester.pump(const Duration(milliseconds: 60));
    expect(results, isEmpty);
  });

  testWidgets('lift or cancel disarms a pending hold', (tester) async {
    press.sample(Duration.zero, 1);
    press.end();
    await tester.pump(const Duration(milliseconds: 50));
    expect(results, isEmpty);
  });
}
