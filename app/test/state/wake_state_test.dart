import 'package:dsh_app/speech/wake_word.dart' show wakeModelFiles;
import 'package:dsh_app/state/wake_state.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    WakeController.openCall = null;
  });

  test('off by default: nothing is enabled, nothing is listening, no problem', () {
    // 规范 R4：开关默认关。刚 build 的控制器对宿主零依赖。
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final state = container.read(wakeProvider);
    expect(state.enabled, isFalse);
    expect(state.listening, isFalse);
    expect(state.loading, isFalse);
    expect(state.problem, isNull);
  });

  test('turning it off works without any host (desktop, tests) and stays off', () async {
    // 不给 dsh/wake 挂任何替身：关掉这一步不需要宿主，失败也无所谓。
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final ok = await container.read(wakeProvider.notifier).setEnabled(false);
    expect(ok, isTrue);
    final state = container.read(wakeProvider);
    expect(state.enabled, isFalse);
    expect(state.listening, isFalse);
  });

  test('a refused start rolls the switch back and says so in the problem field', () async {
    // 宿主如实回绝（start: false）→ 开关弹回关、listening 不变、原因可见；
    // 不静默假装在听。
    final container = ProviderContainer();
    addTearDown(container.dispose);
    const channel = MethodChannel('dsh/wake');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'start' ? false : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    // 模型资产在测试宿主里读不到：start() 会在载入一步失败并如实上报。
    final ok = await container.read(wakeProvider.notifier).setEnabled(true);
    expect(ok, isFalse, reason: 'no model in the test host: enabling must fail honestly');
    final state = container.read(wakeProvider);
    expect(state.enabled, isFalse, reason: 'a failed enable must roll the switch back');
    expect(state.listening, isFalse);
    expect(state.problem, anyOf('model_unavailable', 'service_refused'));
    expect(calls.where((c) => c.method == 'start'), isEmpty,
        reason: 'the microphone must not be asked for before the model is in place');
  });

  test('state copies keep the problem unless it is cleared on purpose', () {
    const state = WakeState(enabled: true, problem: 'mic_busy');
    expect(state.copyWith(listening: true).problem, 'mic_busy');
    expect(state.copyWith(clearProblem: true).problem, isNull);
  });

  test('the pinned model table covers the five assets with well-formed sha256', () {
    // 规范 R9：资产=代码。表里五个文件、每个都是 64 位小写十六进制、字节数为正。
    expect(wakeModelFiles.keys, containsAll(<String>[
      'encoder.int8.onnx',
      'decoder.int8.onnx',
      'joiner.int8.onnx',
      'tokens.txt',
      'keywords.txt',
    ]));
    for (final name in wakeModelFiles.keys) {
      final (sha256, length) = wakeModelFiles[name]!;
      expect(sha256, matches(RegExp(r'^[0-9a-f]{64}$')), reason: '$name sha256 malformed');
      expect(length, greaterThan(0), reason: '$name size must be pinned');
    }
  });
}
