import 'dart:async';

/// One instance per pen contact. Use event time for queued samples and a
/// timer for stationary presses where AppKit may send no further movement.
class HardPress {
  HardPress({
    required this.threshold,
    required this.started,
    required this.onErase,
    this.hold = defaultHold,
    Stream<Duration>? holdResets,
  }) {
    _resets = holdResets?.listen((time) => sample(time, null));
  }

  StreamSubscription<Duration>? _resets;
  static const defaultHold = Duration(milliseconds: 500);
  static const startWindow = Duration(milliseconds: 500);
  static const maxStartDistance = 24.0;
  final double threshold;
  final Duration started;
  final Duration hold;
  final void Function(bool discardStub) onErase;
  Duration? _aboveSince;
  Timer? _timer;
  bool _finished = false;
  double _distance = 0;

  void sample(Duration time, double? pressure, {double distance = 0}) {
    if (_finished) return;
    _distance += distance;
    if (_distance > maxStartDistance) {
      end();
      return;
    }
    if (pressure == null || pressure < threshold) {
      _aboveSince = null;
      _timer?.cancel();
      if (time - started > startWindow) end();
      return;
    }
    final since = _aboveSince;
    if (since == null) {
      if (time - started > startWindow) {
        end();
        return;
      }
      _aboveSince = time;
      _timer = Timer(hold, () => _trigger(time + hold));
    } else if (time - since >= hold) {
      _trigger(time);
    }
  }

  void _trigger(Duration time) {
    if (_finished) return;
    end();
    onErase(_distance <= maxStartDistance);
  }

  void end() {
    _finished = true;
    _resets?.cancel();
    _resets = null;
    _timer?.cancel();
  }
}
