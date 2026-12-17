import 'package:flutter_test/flutter_test.dart';
import 'package:perfect_freehand/perfect_freehand.dart';
import 'package:saber/data/stylus/ink.dart';
import 'package:saber/data/tools/pen.dart';

void main() {
  test(
    'fountain ink boosts light contact without clipping the 14-bit range',
    () {
      expect(fountainInkPressure(0), 0);
      expect(fountainInkPressure(0.15), closeTo(0.2914, 0.001));
      expect(fountainInkPressure(1), 1);
      var previous = 0.0;
      for (var i = 1; i <= 16384; i++) {
        final ink = fountainInkPressure(i / 16384);
        expect(ink, greaterThan(previous));
        previous = ink;
      }
    },
  );

  test('both pens track closely without increasing existing filtering', () {
    final samples = [
      for (var i = 0; i <= 10; i++) PointVector(i * 10.0, 0, 0.2),
    ];
    for (final options in [Pen.fountainPenOptions, Pen.ballpointPenOptions]) {
      final live = options.copyWith(
        isComplete: false,
        streamline: penStreamline(options.streamline),
      );
      final tip = getStrokePoints(samples, options: live).last.point;
      expect(100 - tip.x, inInclusiveRange(0, 1));
      expect(options.streamline, 0.5);
    }
    expect(penStreamline(0), 0);
    expect(penStreamline(0.05), 0.05);
  });
}
