// The voiceprint module's write side, offline: what actually reaches
// `dsh/voiceprint` when the roster is pushed. If this payload drifts from the
// native keys, the gate silently runs with the wrong templates — so the wire
// is pinned here, not on a phone.

import 'dart:typed_data';

import 'package:dsh_app/speech/voiceprint_push.dart';
import 'package:dsh_app/speech/voiceprint_settings.dart';
import 'package:dsh_app/speech/voiceprint_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('dsh/voiceprint'), null);
  });

  VoiceProfile profile(String id, List<double> vector, {VoiceProfileSource source = VoiceProfileSource.call}) =>
      VoiceProfile(id: id, createdAt: DateTime(2026), vector: Float32List.fromList(vector), source: source);

  test('the push carries switches, level and every recorded voice with its source', () async {
    MethodCall? seen;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('dsh/voiceprint'), (call) async {
      seen = call;
      return null;
    });

    await pushVoiceprintConfig(
      settings: const VoiceprintSettings(enabled: true, allowOthers: false, level: 'strict', bias: 0.1),
      profiles: [
        profile('a', [1, 0, 0]),
        profile('b', [0, 1, 0], source: VoiceProfileSource.wake),
      ],
    );

    expect(seen!.method, 'voiceprintConfigure');
    final args = seen!.arguments as Map<Object?, Object?>;
    expect(args['enabled'], isTrue);
    expect(args['allowOthers'], isFalse);
    expect(args['level'], 'strict');
    expect(args['bias'], 0.1);
    final sent = (args['profiles'] as List<Object?>).cast<Map<Object?, Object?>>();
    expect(sent.map((p) => p['id']), ['a', 'b']);
    expect(sent.map((p) => p['source']), ['call', 'wake']);
    expect(sent.first['vector'], Float32List.fromList([1, 0, 0]));
  });

  test('turning the gate off is pushed too — native must stop judging immediately', () async {
    MethodCall? seen;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('dsh/voiceprint'), (call) async {
      seen = call;
      return null;
    });

    await pushVoiceprintConfig(
      settings: const VoiceprintSettings(enabled: false),
      profiles: [profile('a', [1])],
    );
    expect((seen!.arguments as Map)['enabled'], isFalse);
  });

  test('a non-existent level falls back to normal instead of reaching native as garbage', () async {
    MethodCall? seen;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('dsh/voiceprint'), (call) async {
      seen = call;
      return null;
    });

    await pushVoiceprintConfig(
      settings: const VoiceprintSettings(enabled: true, level: 'shouting'),
      profiles: [profile('a', [1])],
    );
    expect((seen!.arguments as Map)['level'], 'normal');
  });
}
