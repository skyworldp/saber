import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/canvas/_canvas_painter.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/data/stylus/macos_stylus.dart';
import 'package:saber/data/tools/pen.dart';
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
    stows.hardPressThreshold.value = 0.85;
    stows.hardPressHoldMs.value = 500;
    await tester.pumpWidget(MaterialApp(home: Editor(path: '/tablet')));
    await tester.pump();
    final editor = tester.state<EditorState>(find.byType(Editor));
    final canvasCursor = tester
        .widgetList<MouseRegion>(find.byType(MouseRegion))
        .any((r) => r.cursor == SystemMouseCursors.none);
    expect(canvasCursor, isTrue);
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

    send('down', 0.2);
    await tester.pump();
    // 80% becomes >85% for ink only. A stationary sample must neither
    // trigger the 85% eraser nor invalidate the live path.
    final live = Pen.currentStroke!;
    final path = live.highQualityPath;
    final overlay = tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((widget) => widget.foregroundPainter)
        .whereType<LiveInkPainter>()
        .single;
    var paperUpdates = 0;
    var inkUpdates = 0;
    void onPaper() => paperUpdates++;
    void onInk() => inkUpdates++;
    overlay.pagePainter.addListener(onPaper);
    overlay.addListener(onInk);
    send('move', 0.8);
    await tester.pump(const Duration(milliseconds: 510));
    expect(editor.currentPressure, 0.8);
    expect(Pen.currentStroke, same(live));
    expect(live.highQualityPath, same(path));
    send('move', 0.9);
    expect(bridge.decode({'phase': 'resetHold', 'time': time + 0.005}), isNull);
    await tester.pump(const Duration(milliseconds: 510));
    expect(Pen.currentStroke, same(live));
    expect(live.highQualityPath, same(path));
    expect(inkUpdates, 0);
    for (var i = 1; i <= 10; i++) {
      send('move', 0.4, dx: i * 2.0);
    }
    expect(inkUpdates, greaterThan(0));
    expect(paperUpdates, 0);
    overlay.pagePainter.removeListener(onPaper);
    overlay.removeListener(onInk);
    await tester.pump();
    send('up', 0, dx: 20);
    await tester.pump();
    expect(page.strokes, hasLength(1));
    final stroke = page.strokes.first;
    expect(stroke.options.streamline, 0.1);
    expect(stroke.options.simulatePressure, isFalse);
    expect(stroke.points.first.pressure, closeTo(0.3513, 0.001));
    expect(stroke.points.last.pressure, closeTo(0.5512, 0.001));
    expect(stows.editorFingerDrawing.value, isFalse);
    send('down', 0.9);
    await tester.pump(const Duration(milliseconds: 499));
    expect(page.strokes, hasLength(1));
    await tester.pump(const Duration(milliseconds: 1));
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
