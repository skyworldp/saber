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
    press.sample(const Duration(milliseconds: 450), 0.84);
    press.sample(const Duration(milliseconds: 480), 0.85);
    press.sample(const Duration(milliseconds: 979), 0.9);
    expect(results, isEmpty);
    press.sample(const Duration(milliseconds: 980), 0.9);
    press.sample(const Duration(milliseconds: 1000), 0);
    press.sample(const Duration(milliseconds: 1100), 1);
    press.sample(const Duration(milliseconds: 1700), 1);
    expect(results, [true]);
  });

  test('fast stroke movement locks out hard-press erasing', () {
    press.sample(const Duration(milliseconds: 50), 1, distance: 30);
    press.sample(const Duration(milliseconds: 600), 1);
    expect(results, isEmpty);
  });

  testWidgets('stationary hard press within 500ms discards dot after hold', (
    tester,
  ) async {
    press.sample(const Duration(milliseconds: 200), 0.85);
    await tester.pump(const Duration(milliseconds: 499));
    expect(results, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    expect(results, [true]);
  });

  testWidgets('supports custom hold duration', (tester) async {
    press.end();
    press = HardPress(
      threshold: 0.85,
      hold: const Duration(milliseconds: 200),
      started: Duration.zero,
      onErase: results.add,
    );
    press.sample(const Duration(milliseconds: 100), 0.9);
    await tester.pump(const Duration(milliseconds: 199));
    expect(results, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    expect(results, [true]);
  });

  testWidgets('ignores hard press starting after 500ms start window', (
    tester,
  ) async {
    press.sample(const Duration(milliseconds: 200), 0.4, distance: 5);
    press.sample(const Duration(milliseconds: 501), 1.0, distance: 5);
    press.sample(const Duration(milliseconds: 1100), 1.0, distance: 2);
    await tester.pump(const Duration(milliseconds: 600));
    expect(results, isEmpty);
  });

  testWidgets('lift or cancel disarms a pending hold', (tester) async {
    press.sample(Duration.zero, 1);
    press.end();
    await tester.pump(const Duration(milliseconds: 600));
    expect(results, isEmpty);
  });
}
