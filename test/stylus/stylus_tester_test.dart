import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/settings/macos_stylus_settings.dart';

void main() {
  const testerBox = StylusTester(threshold: 0.85, enabled: true);

  testWidgets('pen pressure triggers only after a hold and resets on lift', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: testerBox)));
    final point = tester.getCenter(find.byType(StylusTester));
    tester.binding.handlePointerEvent(
      PointerDownEvent(
        pointer: 10,
        kind: PointerDeviceKind.stylus,
        position: point,
        pressure: 0.87,
      ),
    );
    await tester.pump(const Duration(milliseconds: 499));
    expect(find.text('Stylus (笔) · 87%'), findsOneWidget);
    expect(find.text('已触发重压擦除!'), findsNothing);
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.text('已触发重压擦除!'), findsOneWidget);
    tester.binding.handlePointerEvent(
      PointerUpEvent(
        pointer: 10,
        kind: PointerDeviceKind.stylus,
        position: point,
      ),
    );
    await tester.pump();
    expect(find.text('Stylus (笔) · 0%'), findsOneWidget);
    expect(find.text('已触发重压擦除!'), findsNothing);
  });

  testWidgets('touch through the tester scrolls without synthetic pressure', (
    tester,
  ) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            controller: scroll,
            children: const [
              SizedBox(height: 180),
              testerBox,
              SizedBox(height: 1000),
            ],
          ),
        ),
      ),
    );
    final hand = await tester.startGesture(
      tester.getCenter(find.byType(StylusTester)),
    );
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Finger/Mouse (手) · 0%'), findsOneWidget);
    expect(find.text('已触发重压擦除!'), findsNothing);
    await hand.moveBy(const Offset(0, -50));
    await hand.moveBy(const Offset(0, -50));
    await hand.up();
    await tester.pump();
    expect(scroll.offset, greaterThan(0));
  });
}
