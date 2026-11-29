import 'package:dsh_app/speech/mic_gain.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('brings a quiet voice up to the target', () {
    expect(suggestedMicGain(-32), 4); // +12 dB
    expect(suggestedMicGain(-26), 2); // +6 dB
  });

  test('never attenuates and never exceeds the slider', () {
    expect(suggestedMicGain(-20), 1);
    expect(suggestedMicGain(-6), 1);
    expect(suggestedMicGain(-60), 8);
    expect(suggestedMicGain(-80), 8);
  });

  test('rounds to half steps', () {
    expect(suggestedMicGain(-23), 1.5);
  });
}
