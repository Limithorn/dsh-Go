import 'package:dsh_app/speech/voiceprint_gate_status.dart';
import 'package:dsh_app/speech/voiceprint_settings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const on = VoiceprintSettings(enabled: true);
  const off = VoiceprintSettings(enabled: false);

  VoiceprintGateStatus run({
    VoiceprintSettings settings = on,
    int profiles = 1,
    Map<Object?, Object?>? native = const {},
  }) => describeVoiceprintGate(settings: settings, profiles: profiles, native: native);

  test('off wins over everything else', () {
    expect(run(settings: off, native: {'ready': true, 'judged': 3}).state, VoiceprintGateState.off);
  });

  test('on without a recorded voice does nothing', () {
    expect(run(profiles: 0).state, VoiceprintGateState.noProfiles);
  });

  test('no native answer is called out, not guessed', () {
    expect(run(native: null).state, VoiceprintGateState.unavailable);
  });

  test('model still loading vs. cannot load', () {
    expect(run(native: {'ready': false, 'blocked': false}).state, VoiceprintGateState.loading);
    expect(run(native: {'ready': false, 'blocked': true}).state, VoiceprintGateState.blocked);
  });

  test('ready without any judgement: nothing was received or nothing played', () {
    final s = run(native: {'ready': true, 'inCall': false, 'judged': 0});
    expect(s.state, VoiceprintGateState.noAudio);
  });

  test('received windows but all judged as no speech', () {
    final s = run(native: {'ready': true, 'inCall': false, 'judged': 4, 'silent': 4, 'best': -1.0});
    expect(s.state, VoiceprintGateState.allSilent);
    expect(s.judged, 4);
  });

  test('real windows below the threshold: score too low, numbers surfaced', () {
    final s = run(native: {'ready': true, 'inCall': false, 'judged': 9, 'silent': 2, 'best': 0.41, 'accept': 0.53});
    expect(s.state, VoiceprintGateState.scoreLow);
    expect(s.best, 0.41);
    expect(s.accept, 0.53);
    expect(s.judged, 9);
    expect(s.silent, 2);
  });

  test('a window over the threshold: the score passed, look at the switches', () {
    expect(
      run(native: {'ready': true, 'inCall': false, 'judged': 3, 'best': 0.71, 'accept': 0.5}).state,
      VoiceprintGateState.scorePassed,
    );
  });

  test('during the call the counters are live', () {
    final s = run(native: {'ready': true, 'inCall': true, 'judged': 2, 'best': 0.6, 'accept': 0.5});
    expect(s.state, VoiceprintGateState.inCall);
    expect(s.judged, 2);
  });

  test('native numbers may arrive as int or double', () {
    final s = run(native: {'ready': true, 'inCall': false, 'judged': 1, 'best': 1, 'accept': 1});
    expect(s.state, VoiceprintGateState.scorePassed);
    expect(s.best, 1);
  });
}
