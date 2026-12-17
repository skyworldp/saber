import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('replay 240 Hz reports against the native pressure gate', () async {
    // Run the production Swift policy without loading AppKit or a HID device.
    final source = File('macos/Runner/MainFlutterWindow.swift')
        .readAsStringSync();
    final start = source.indexOf('struct HidPressureGate {');
    final end = source.indexOf('\n}', start);
    final process = await Process.start('xcrun', ['swift', '-']);
    process.stdin.writeln(source.substring(start, end + 2));
    process.stdin.writeln(r'''
var gate = HidPressureGate()
gate.down(at: 0)
for i in 1...120 {
  let now = Double(i) / 240
  if i % 2 == 0 { gate.drag(at: now) }
  precondition(!gate.shouldSend(at: now, pressure: 1))
}
gate.down(at: 1)
precondition(!gate.shouldSend(at: 1.024, pressure: 1))
precondition(!gate.shouldSend(at: 1.025, pressure: 0.44))
precondition(gate.shouldSend(at: 1.025, pressure: 0.45))
precondition(!gate.shouldSend(at: 1.049, pressure: 1))
precondition(gate.shouldSend(at: 1.051, pressure: 1))
precondition(gate.shouldReset(at: 1.055, pressure: 0.2))
precondition(!gate.shouldReset(at: 1.059, pressure: 0.2))
gate.drag(at: 1.10)
precondition(!gate.shouldSend(at: 1.124, pressure: 1))
precondition(gate.shouldSend(at: 2.35, pressure: 1))
precondition(gate.shouldReset(at: 2.38, pressure: 0.2))
precondition(gate.shouldSend(at: 2.40, pressure: 1))
precondition(!gate.shouldSend(at: 2.43, pressure: 1))
''');
    await process.stdin.close();
    final errors = process.stderr.transform(systemEncoding.decoder).join();
    await process.stdout.drain<void>();
    expect(await process.exitCode, 0, reason: await errors);
  }, skip: !Platform.isMacOS);
}
