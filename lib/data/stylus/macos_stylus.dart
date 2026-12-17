import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';

bool get usesMacStylus => MacosStylus._started;

PointerDeviceKind classifyTabletTool(String? tool) => switch (tool) {
  'eraser' => .invertedStylus,
  'pen' => .stylus,
  _ => .mouse,
};

/// A single ordered stream replaces the corresponding AppKit mouse events.
/// Negative IDs keep these contacts separate from engine-assigned pointers.
class MacosStylus {
  static const _channel = EventChannel('saber/macos_stylus');
  static final _holdResets = StreamController<Duration>.broadcast(sync: true);
  static Stream<Duration> get holdResets => _holdResets.stream;

  /// Last routed contact sample, including lift or cancellation.
  static PointerEvent? get latest => _latest;
  static PointerEvent? _latest;
  static final ValueNotifier<String> diag = ValueNotifier<String>('idle');

  static bool _started = false;
  static StreamSubscription<dynamic>? _sub;

  @visibleForTesting
  static set debugEnabled(bool enabled) => _started = enabled;

  static void start() {
    if (kIsWeb || !Platform.isMacOS || _started) return;
    _started = true;
    final bridge = MacosStylus();
    _attach(bridge, 0);
  }

  static void _attach(MacosStylus bridge, int attempt) {
    _sub?.cancel();
    _sub = _channel.receiveBroadcastStream().listen(
      (dynamic data) {
        final map = data as Map<dynamic, dynamic>;
        if (map['phase'] == 'diag') {
          diag.value = map['info'] as String? ?? 'connected';
          return;
        }
        final event = bridge.decode(map);
        if (event == null) return;
        _latest = event;
        GestureBinding.instance.handlePointerEvent(event);
      },
      onError: (Object error) {
        diag.value = 'retry ${attempt + 1}: $error';
        if (attempt < 10) {
          Timer(
            const Duration(milliseconds: 250),
            () => _attach(bridge, attempt + 1),
          );
        }
      },
    );
  }

  int _pointer = -100;
  PointerDownEvent? _down;
  Offset _last = Offset.zero;

  PointerEvent? decode(Map<dynamic, dynamic> sample) {
    final phase = sample['phase'];
    final down = _down;
    if (phase == 'resetHold' && down != null) {
      _holdResets.add(
        Duration(microseconds: ((sample['time'] as num) * 1e6).round()),
      );
      return null;
    }
    if (phase == 'cancel') {
      if (down == null) return null;
      _down = null;
      return PointerCancelEvent(
        pointer: down.pointer,
        device: down.device,
        kind: down.kind,
        position: _last,
      );
    }
    if (phase != 'down' && phase != 'move' && phase != 'up') return null;
    final kind = down?.kind ?? classifyTabletTool(sample['tool'] as String?);
    if (kind == .mouse) return null;
    double read(String key) => (sample[key] as num).toDouble();
    final time = Duration(microseconds: (read('time') * 1e6).round());
    final position = Offset(read('x'), read('y'));
    final pressure = clampDouble(read('pressure'), 0.0, 1.0);
    final tilt = Offset(read('tiltX'), read('tiltY'));
    final angle = math.asin(tilt.distance.clamp(0.0, 1.0));
    if (phase == 'down') {
      if (down != null) return null;
      _last = position;
      return _down = PointerDownEvent(
        pointer: --_pointer,
        device: -100,
        kind: kind,
        timeStamp: time,
        position: position,
        pressure: pressure,
        tilt: angle,
      );
    }
    if (down == null) return null;
    if (phase == 'up') {
      _down = null;
      return PointerUpEvent(
        pointer: down.pointer,
        device: down.device,
        kind: kind,
        timeStamp: time,
        position: position,
        pressure: pressure,
      );
    }
    final delta = position - _last;
    _last = position;
    return PointerMoveEvent(
      pointer: down.pointer,
      device: down.device,
      kind: kind,
      timeStamp: time,
      position: position,
      delta: delta,
      buttons: kPrimaryButton,
      pressure: pressure,
      tilt: angle,
    );
  }
}
