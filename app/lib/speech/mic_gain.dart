import 'dart:math' as math;

/// The gain that brings [levelDb] (the 75th-percentile speech frame) to [targetDb].
///
/// Rounded to half steps and kept inside the settings slider's 1×–8×: below the
/// target it amplifies, above it stays at 1× rather than attenuating a signal the
/// recognizer already hears.
double suggestedMicGain(double levelDb, {double targetDb = -20}) {
  if (!levelDb.isFinite) return 1;
  final gain = math.pow(10, (targetDb - levelDb) / 20).toDouble();
  final clamped = gain.clamp(1.0, 8.0);
  return (clamped * 2).round() / 2;
}
