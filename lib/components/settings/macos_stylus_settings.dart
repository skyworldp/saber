import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/settings/settings_switch.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/data/stylus/hard_press.dart';
import 'package:saber/data/stylus/macos_stylus.dart';

class MacosStylusSettings extends StatelessWidget {
  const MacosStylusSettings({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = ColorScheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Text(
            '手写笔与触控 (macOS Stylus)',
            style: Theme.of(context).textTheme.titleLarge
                ?.copyWith(color: colors.primary, fontWeight: FontWeight.bold),
          ),
        ),
        SettingsSwitch(
          title: '用力按压变橡皮擦 / Hard-press to erase',
          subtitle: '落笔 0.5s 内原地持续重压达到设定时长后切橡皮，快写不误触',
          icon: Icons.edit,
          pref: stows.hardPressErase,
        ),
        ValueListenableBuilder(
          valueListenable: stows.hardPressThreshold,
          builder: (context, value, _) {
            final threshold = clampDouble(value, 0.55, 0.98);
            final label = '${(threshold * 100).round()}%';
            return ValueListenableBuilder(
              valueListenable: stows.hardPressHoldMs,
              builder: (context, rawHoldMs, _) {
                final holdMs = rawHoldMs.clamp(100, 800);
                final holdLabel = '$holdMs ms';
                return Column(
                  children: [
                    Text('重压擦除阈值 / Pressure threshold · $label'),
                    Slider(
                      min: 0.55,
                      max: 0.98,
                      divisions: 43,
                      value: threshold,
                      label: label,
                      onChanged: (v) => stows.hardPressThreshold.value = v,
                    ),
                    Text('重压持续时长 / Hold duration · $holdLabel'),
                    Slider(
                      min: 100,
                      max: 800,
                      divisions: 14,
                      value: holdMs.toDouble(),
                      label: holdLabel,
                      onChanged: (v) =>
                          stows.hardPressHoldMs.value = v.round(),
                    ),
                    ValueListenableBuilder(
                      valueListenable: stows.hardPressErase,
                      builder: (context, enabled, _) => StylusTester(
                        threshold: threshold,
                        hold: Duration(milliseconds: holdMs),
                        enabled: enabled,
                      ),
                    ),
                  ],
                );
              },
            );
          },
        ),
        SettingsSwitch(
          title: '允许手指绘图 / Finger drawing',
          subtitle: '关闭后单指/双指仅拖动缩放页面，仅手写笔书写',
          icon: Icons.touch_app,
          pref: stows.editorFingerDrawing,
        ),
        SettingsSwitch(
          title: '检测到手写笔时自动关闭手指绘图 / Auto-disable finger drawing',
          subtitle: '在画布上落笔时生效',
          icon: Icons.gesture,
          pref: stows.autoDisableFingerDrawingWhenStylusDetected,
        ),
      ],
    );
  }
}

class StylusTester extends StatefulWidget {
  const StylusTester({
    super.key,
    required this.threshold,
    required this.enabled,
    this.hold = HardPress.defaultHold,
  });

  final double threshold;
  final bool enabled;
  final Duration hold;

  @override
  State<StylusTester> createState() => _StylusTesterState();
}

class _StylusTesterState extends State<StylusTester> {
  int? pointer;
  HardPress? press;
  String source = '请在此处落笔或触摸';
  double pressure = 0;
  bool erased = false;

  void start(PointerDownEvent event) {
    if (pointer != null) return;
    pointer = event.pointer;
    source = switch (event.kind) {
      PointerDeviceKind.stylus => 'Stylus (笔)',
      PointerDeviceKind.invertedStylus => 'Eraser (橡皮)',
      _ => 'Finger/Mouse (手)',
    };
    if (event.kind == PointerDeviceKind.stylus && widget.enabled) {
      press = HardPress(
        holdResets: MacosStylus.holdResets,
        threshold: widget.threshold,
        hold: widget.hold,
        started: event.timeStamp,
        onErase: (_) => setState(() => erased = true),
      );
    }
    sample(event);
  }

  void sample(PointerEvent event) {
    if (pointer != event.pointer) return;
    // Mouse packets carry a synthetic pressure of 1 even on light taps.
    final pen =
        event.kind == PointerDeviceKind.stylus ||
        event.kind == PointerDeviceKind.invertedStylus;
    setState(() => pressure = pen ? clampDouble(event.pressure, 0, 1) : 0);
    press?.sample(event.timeStamp, pressure);
  }

  void finish(PointerEvent event) {
    if (pointer != event.pointer) return;
    press?.end();
    press = null;
    setState(() {
      pointer = null;
      pressure = 0;
      erased = false;
    });
  }

  @override
  void dispose() {
    press?.end();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = ColorScheme.of(context);
    final above = pressure >= widget.threshold;
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: start,
      onPointerMove: sample,
      onPointerUp: finish,
      onPointerCancel: finish,
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: above ? colors.error : colors.primary),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('实时手写笔/压感自检条 (Live Stylus & Pressure Tester)'),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              children: [
                Text('$source · ${(pressure * 100).round()}%'),
                if (erased)
                  Text('已触发重压擦除!', style: TextStyle(color: colors.error))
                else if (above)
                  const Text('已达到重压阈值'),
              ],
            ),
            Directionality(
              textDirection: TextDirection.ltr,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  LinearProgressIndicator(value: pressure, minHeight: 8),
                  Align(
                    alignment: Alignment(widget.threshold * 2 - 1, 0),
                    child: Container(width: 3, height: 18, color: colors.error),
                  ),
                ],
              ),
            ),
            ValueListenableBuilder<String>(
              valueListenable: MacosStylus.diag,
              builder: (context, info, _) => Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  'Bridge: $info',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
