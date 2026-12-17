import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/data/stylus/macos_stylus.dart';
import 'package:saber/pages/editor/editor.dart';

import '../utils/test_mock_channel_handlers.dart';

void main() {
  testWidgets('tablet ink, finger pan and temporary erasing', (tester) async {
    FlavorConfig.setup();
    FileManager.documentsDirectory =
        '$tmpDir/mac-stylus/${FileManager.appRootDirectoryPrefix}';
    MacosStylus.debugEnabled = true;
    addTearDown(() => MacosStylus.debugEnabled = false);
    stows.lastTool.value = .fountainPen;
    stows.autoStraightenLines.value = false;
    stows.editorFingerDrawing.value = true;
    stows.hideFingerDrawingToggle.value = true;
    stows.autoDisableFingerDrawingWhenStylusDetected.value = true;
    stows.hardPressErase.value = true;
    await tester.pumpWidget(MaterialApp(home: Editor(path: '/tablet')));
    await tester.pump();
    final editor = tester.state<EditorState>(find.byType(Editor));
    final page = editor.coreInfo.pages.first;
    final center = tester.getCenter(find.byType(Editor));
    final tool = editor.currentTool;
    final bridge = MacosStylus();
    var time = 0.0;
    void send(
      String phase,
      double pressure, {
      double dx = 0,
      String tip = 'pen',
    }) {
      time += 0.01;
      final event = bridge.decode({
        'phase': phase,
        'tool': tip,
        'pressure': pressure,
        'time': time,
        'x': center.dx + dx,
        'y': center.dy,
        'tiltX': 0,
        'tiltY': 0,
      });
      tester.binding.handlePointerEvent(event!);
    }

    void draw() {
      send('down', 0.2);
      for (var i = 1; i <= 10; i++) {
        send('move', 0.4, dx: i * 2.0);
      }
      send('up', 0, dx: 20);
    }

    draw();
    expect(page.strokes, hasLength(1));
    expect(page.strokes.first.points.first.pressure, closeTo(0.2, 0.001));
    expect(stows.editorFingerDrawing.value, isFalse);
    send('down', 0.9);
    await tester.pump(const Duration(milliseconds: 45));
    send('move', 0.1, dx: 4);
    send('cancel', 0);
    expect(page.strokes, isEmpty);
    expect(editor.currentTool, same(tool));
    draw();
    expect(page.strokes, hasLength(1));
    send('down', 0.1, tip: 'eraser');
    send('up', 0, tip: 'eraser');
    expect(page.strokes, isEmpty);
    expect(editor.currentTool, same(tool));

    final hand = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await hand.down(center);
    await hand.moveBy(const Offset(0, -30));
    await hand.moveBy(const Offset(0, -30));
    await hand.up();
    await tester.pump(const Duration(milliseconds: 20));
    expect(page.strokes, isEmpty);
  });
}
