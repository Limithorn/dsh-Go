import 'package:dsh_app/speech/voice_enhance_settings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('off is upstream: system AEC only, no floor, 1× gain', () {
    const s = VoiceEnhanceSettings(enabled: false, softwareAec: true, aecLevelDb: -30, micGain: 8);
    expect(s.enhanceActive, isFalse);
    expect(s.softwareAecActive, isFalse);
    expect(s.effectiveLevelDb, -100);
    expect(s.effectiveMicGain, 1);
  });

  test('on uses the saved values', () {
    const s = VoiceEnhanceSettings(enabled: true, softwareAec: true, aecLevelDb: -55, micGain: 3.5);
    expect(s.enhanceActive, isTrue);
    expect(s.softwareAecActive, isTrue);
    expect(s.effectiveLevelDb, -55);
    expect(s.effectiveMicGain, 3.5);
  });

  test('AEC can be off while the rest of the enhancement stays on', () {
    const s = VoiceEnhanceSettings(enabled: true, softwareAec: false, aecLevelDb: -42, micGain: 2);
    expect(s.enhanceActive, isTrue);
    expect(s.softwareAecActive, isFalse);
    expect(s.effectiveMicGain, 2);
  });
}
