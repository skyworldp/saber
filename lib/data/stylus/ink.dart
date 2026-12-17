import 'dart:math' as math;

/// Apply once, when recording a new fountain pen point. Gesture recognition
/// and the pressure tester must continue to see the original sample.
double fountainInkPressure(double raw) =>
    math.pow(raw.clamp(0.0, 1.0), 0.65).toDouble();

/// Preserve lower custom values, including unfiltered input.
double penStreamline(double configured) => math.min(configured, 0.1);
