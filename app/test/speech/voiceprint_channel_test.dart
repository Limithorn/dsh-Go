// The voiceprint gate's Dart face, offline: the payloads it puts on the wire
// (dsh/voiceprint), the defaults it falls back to when there is no native
// side (R4 — without the module a call behaves exactly like upstream), and
// the speechJudge event it parses back. Nothing here needs a device.

import 'dart:async';
import 'dart:typed_data';

import 'package:dsh_app/nativemedia/voiceprint_channel.dart';
import 'package:dsh_app/speech/voiceprint_log.dart' show VoiceprintKind;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('dsh/voiceprint'), null);
  });

  test('configure sends the whitelist and the gate settings, and nothing vestigial', () async {
    MethodCall? seen;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('dsh/voiceprint'), (call) async {
      seen = call;
      return null;
    });

    final channel = VoiceprintChannel();
    await channel.configure(
      enabled: true,
      allowOthers: false,
      level: VoiceprintLevel.strict,
      profiles: [
        GateProfile(id: 'p1', vector: Float32List.fromList([1, 0, 0]), source: 'wake'),
        GateProfile(id: 'p2', vector: Float32List.fromList([0, 1, 0])),
      ],
      wake: true,
      bias: -0.1,
      silence: const VoiceprintSilence(percentile: 0.3, voicedFraction: 0.25),
    );

    expect(seen!.method, 'voiceprintConfigure');
    final args = seen!.arguments as Map<Object?, Object?>;
    expect(args['enabled'], isTrue);
    expect(args['allowOthers'], isFalse);
    expect(args['wake'], isTrue);
    expect(args['level'], 'strict');
    expect(args['bias'], -0.1);
    expect(args['silence'], {'percentile': 0.3, 'voicedFraction': 0.25});
    final profiles = args['profiles'] as List<Object?>;
    expect(profiles.first, {'id': 'p1', 'vector': Float32List.fromList([1, 0, 0]), 'source': 'wake'});
    expect((profiles.last as Map)['source'], 'call');
    // fix 线曾把 Dart 侧算好的 accept/reject 一起送过去，原生并不读它们。
    expect(args.containsKey('accept'), isFalse);
    expect(args.containsKey('reject'), isFalse);
  });

  test('configure never claims enabled without templates', () async {
    MethodCall? seen;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('dsh/voiceprint'), (call) async {
      seen = call;
      return null;
    });

    await VoiceprintChannel().configure(
      enabled: true,
      allowOthers: true,
      level: VoiceprintLevel.normal,
      profiles: const [],
    );
    expect((seen!.arguments as Map)['enabled'], isFalse);
  });

  test('setAccept passes null through — back to level-based thresholds', () async {
    MethodCall? seen;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('dsh/voiceprint'), (call) async {
      seen = call;
      return null;
    });

    await VoiceprintChannel().setAccept(null);
    expect(seen!.method, 'voiceprintAccept');
    expect(seen!.arguments, {'accept': null});

    await VoiceprintChannel().setAccept(0.62);
    expect((seen!.arguments as Map)['accept'], 0.62);
  });

  test('describe returns the native map untouched', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('dsh/voiceprint'), (call) async {
      expect(call.method, 'voiceprintDescribe');
      return {'profiles': 3, 'accept': 0.55, 'ready': true};
    });

    final described = await VoiceprintChannel().describe();
    expect(described, {'profiles': 3, 'accept': 0.55, 'ready': true});
  });

  test('without the native side every call degrades to voiceprint-off (R4)', () async {
    // No mock handler: the binding answers MissingPluginException, exactly the
    // "no native" case (desktop, OHOS, plain Dart tests).
    final channel = VoiceprintChannel();
    expect(await channel.available(), isFalse);
    expect(await channel.embed(Float32List.fromList([0.1])), isNull);
    expect(await channel.isKnownVoice(Float32List.fromList([0.1])), isTrue);
    // 配置静默失败，不抛不重试。
    await channel.configure(
      enabled: true,
      allowOthers: true,
      level: VoiceprintLevel.normal,
      profiles: [GateProfile(id: 'p', vector: Float32List.fromList([1]))],
    );
  });

  test('speechJudge events parse and reach the stream', () async {
    VoiceprintChannel.hookEvents();
    final heard = <VoiceprintVerdict>[];
    final sub = VoiceprintChannel.verdicts.listen(heard.add);
    addTearDown(sub.cancel);

    Future<void> deliver(Map<Object?, Object?> args) {
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final completer = Completer<void>();
      messenger.handlePlatformMessage(
        'dsh/voiceprint',
        const StandardMethodCodec().encodeMethodCall(MethodCall('event', args)),
        (_) => completer.complete(),
      );
      return completer.future;
    }

    await deliver({
      'type': 'speechJudge',
      'verdict': 'you',
      'score': 0.81,
      'over': true,
      'matched': 'p1',
    });
    await deliver({
      'type': 'speechJudge',
      'verdict': 'other',
      'score': 0.09,
      'over': true,
    });
    await deliver({'type': 'somethingElse'});
    await pumpEventQueue();

    expect(heard, hasLength(2));
    expect(heard.first.kind, VoiceprintKind.you);
    expect(heard.first.score, 0.81);
    expect(heard.first.overPlayback, isTrue);
    expect(heard.first.matched, 'p1');
    expect(heard.last.kind, VoiceprintKind.other);
    expect(heard.last.matched, isNull);
  });

  test('VoiceprintVerdict.parse: wrong envelopes rejected, odd verdicts fail open', () {
    expect(VoiceprintVerdict.parse(null), isNull);
    expect(VoiceprintVerdict.parse('event'), isNull);
    expect(VoiceprintVerdict.parse({'type': 'micLevel', 'verdict': 'you'}), isNull);
    // 协议没见过的 verdict 一律按 unknown：与原生「认不准就放行」同立场。
    final odd = VoiceprintVerdict.parse({'type': 'speechJudge', 'verdict': 'nonsense'});
    expect(odd, isNotNull);
    expect(odd!.kind, VoiceprintKind.unknown);
    expect(odd.score, -1); // 缺 score 也给得出结论
  });
}
