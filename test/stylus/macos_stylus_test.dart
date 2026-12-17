import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:saber/data/stylus/macos_stylus.dart';

void main() {
  final bridge = MacosStylus();
  Map<String, Object> sample(String phase, String tool, double pressure) => {
    'phase': phase,
    'tool': tool,
    'pressure': pressure,
    'time': 1.25,
    'x': 10,
    'y': 20,
    'tiltX': 0.5,
    'tiltY': 0,
  };

  test('proximity and cursor do not start ink', () {
    expect(classifyTabletTool(null), PointerDeviceKind.mouse);
    expect(bridge.decode(sample('proximity', 'pen', 0)), isNull);
    expect(bridge.decode(sample('down', 'cursor', 1)), isNull);
    expect(bridge.decode(sample('move', 'pen', 1)), isNull);
  });

  test('pressure and position travel together, kind is latched until up', () {
    final down = bridge.decode(sample('down', 'pen', 0.15))!;
    expect(down.kind, PointerDeviceKind.stylus);
    expect(down.pressure, 0.15);
    expect(down.timeStamp.inMilliseconds, 1250);
    expect(down.tilt, greaterThan(0));
    final move = bridge.decode(sample('move', 'eraser', 1.2)..['x'] = 13)!;
    expect(move.delta, const Offset(3, 0));
    expect(move.pressure, 1);
    expect(move.kind, down.kind);
    expect(move.pointer, down.pointer);
    expect(bridge.decode(sample('up', 'pen', 0)), isA<PointerUpEvent>());
    final inverted = bridge.decode(sample('down', 'eraser', 0.1))!;
    expect(inverted.kind, PointerDeviceKind.invertedStylus);
    expect(inverted.pointer, isNot(down.pointer));
    expect(bridge.decode({'phase': 'cancel'}), isA<PointerCancelEvent>());
    expect(bridge.decode({'phase': 'cancel'}), isNull);
  });
}
