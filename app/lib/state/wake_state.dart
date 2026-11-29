import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart' show BuildContext;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../speech/wake_word.dart';
import '../speech/wake_words.dart';
import 'app_navigation.dart';
import 'sessions_state.dart';
import 'wake_binding.dart';
import 'wake_sensitivity.dart';

/// 唤醒词的状态：开着没有、模型好没好、刚才被叫了几次。
class WakeState {
  const WakeState({
    this.enabled = false,
    this.loading = false,
    this.listening = false,
    this.hits = 0,
    this.problem,
  });

  /// 人把这个开关打开了吗（会持久化，见 [WakeController]）。
  final bool enabled;

  /// 模型正在载入。
  final bool loading;

  /// 麦克风真的在采集。
  final bool listening;

  /// 醒来过几次；界面用它来显示"刚刚被叫醒"。
  final int hits;

  /// 没起来的原因：mic_busy / mic_unavailable / model_unavailable / service_refused。
  final String? problem;

  WakeState copyWith({
    bool? enabled,
    bool? loading,
    bool? listening,
    int? hits,
    String? problem,
    bool clearProblem = false,
  }) {
    return WakeState(
      enabled: enabled ?? this.enabled,
      loading: loading ?? this.loading,
      listening: listening ?? this.listening,
      hits: hits ?? this.hits,
      problem: clearProblem ? null : (problem ?? this.problem),
    );
  }
}

/// ui 组合根（app.dart）注入的开通话入口。
///
/// state 不 import ui（`test/arch/import_direction_test.dart` 守；fix 线曾让
/// wake_state 直接 import voice_call_page.dart，那条边进不了 allowlist——
/// 「只减不增」）。唤醒命中又必须把通话页推上来，所以这一步由组合根在启动时
/// 登记；没登记（widget 测试、桌面宿主）时命中只停在状态里，不弹页面。
typedef WakeCallOpener =
    Future<void> Function(
      BuildContext context, {
      required String title,
      required Future<String?> Function() session,
    });

/// 唤醒词的服务端：模型、麦克风、以及被叫醒之后把通话推上来。
///
/// 采集在 Kotlin（wake/WakeCapture.kt），因为后台要用麦克风就得挂一条
/// microphone 类型的前台服务；这里拿到 PCM 之后喂给 sherpa 的关键词检测，
/// 命中了就停一下、把 App 拉回前台、推开通话页，再继续听。
class WakeController extends Notifier<WakeState> {
  static const _channel = MethodChannel('dsh/wake');

  /// 组合根登记的开通话入口（见 [WakeCallOpener]）。app.dart 启动时赋值。
  static WakeCallOpener? openCall;

  final _engine = WakeWordEngine();
  var _subscribed = false;

  @override
  WakeState build() {
    ref.onDispose(() {
      _channel.setMethodCallHandler(null);
      _engine.dispose();
    });
    return const WakeState();
  }

  /// 打开或关掉。打开时会载入模型（约 5 MB，第一次要从 assets 落到磁盘）。
  Future<bool> setEnabled(bool on) async {
    if (!on) {
      await stop();
      state = state.copyWith(enabled: false, clearProblem: true);
      return true;
    }
    state = state.copyWith(enabled: true, loading: true, clearProblem: true);
    final ok = await start();
    state = state.copyWith(loading: false);
    if (!ok) state = state.copyWith(enabled: false);
    return ok;
  }

  Future<bool> start() async {
    if (_subscribed == false) {
      _channel.setMethodCallHandler(_onCall);
      _subscribed = true;
    }
    // 模型就位（asset 读不出、磁盘写不进、校验不过都算没就位），失败如实上报。
    final String? dir;
    try {
      dir = await prepareWakeModel(await _modelDir());
      if (dir != null) {
        // 先把人写的那个词写成模型能读的词表（设置里改过就是新的）。
        await WakeWords.syncTo(dir);
      }
    } on Object {
      state = state.copyWith(problem: 'model_unavailable');
      return false;
    }
    if (dir == null) {
      state = state.copyWith(problem: 'model_unavailable');
      return false;
    }
    final level = await WakeSensitivityStore.read();
    final loaded = await _engine.load(dir, threshold: level.threshold);
    if (!loaded) {
      state = state.copyWith(problem: 'model_unavailable');
      return false;
    }
    final bool started;
    try {
      started = await _channel.invokeMethod<bool>('start') ?? false;
    } on PlatformException {
      state = state.copyWith(problem: 'service_refused');
      return false;
    } on MissingPluginException {
      state = state.copyWith(problem: 'service_refused');
      return false;
    }
    state = state.copyWith(listening: started, problem: started ? null : 'mic_busy', clearProblem: started);
    return started;
  }

  Future<void> stop() async {
    try {
      await _channel.invokeMethod<void>('stop');
    } on Object {
      // 已经停了，或者宿主不在（桌面端）。
    }
    state = state.copyWith(listening: false);
  }

  Future<String> _modelDir() async {
    final base = await getApplicationSupportDirectory();
    return '${base.path}/wake';
  }

  Future<void> _onCall(MethodCall call) async {
    switch (call.method) {
      case 'chunk':
        final bytes = call.arguments;
        if (bytes is! Uint8List) return;
        final data = ByteData.sublistView(bytes);
        final samples = Int16List(bytes.length ~/ 2);
        for (var i = 0; i < samples.length; i++) {
          samples[i] = data.getInt16(i * 2, Endian.little);
        }
        final hit = _engine.accept(samples);
        if (hit != null && hit.isNotEmpty) {
          unawaited(_wake(hit));
        }
      case 'error':
        state = state.copyWith(listening: false, problem: call.arguments as String?);
    }
  }

  /// 被叫醒了：停一下麦克风（别把通话自己的声音再喂回来），把 App 请到前面，
  /// 推开通话页，然后接着听。
  ///
  /// fix 线在词命中后还有一道「唤醒声纹」闸（`_isKnownVoice`：命中的 1.5 秒
  /// 缓冲送 CAM++ 判是不是录过的人，`voiceprintWake` 控制）。self-dev 线上
  /// 声纹模块（MIC-97/98）与参数（MIC-102）尚未落地，先不接；回接时参照
  /// fix 线 `wake_state.dart` 的 `_isKnownVoice`/`_recent`，见
  /// `docs/design/wake-handoff.md` 决策点 D-WAKE-2。
  Future<void> _wake(String word) async {
    state = state.copyWith(hits: state.hits + 1);
    await _channel.invokeMethod<void>('stop');
    state = state.copyWith(listening: false);
    _engine.resetStream();
    try {
      await const MethodChannel('dsh/app').invokeMethod<void>('bringToFront');
    } on Object {
      // 没有宿主通道（桌面端）就只推页面。
    }
    final opener = openCall;
    final context = rootNavigatorKey.currentContext;
    if (opener != null && context != null && context.mounted) {
      await opener(
        context,
        title: word.replaceFirst('@', ''),
        // 被叫醒的通话必须有一个真的会话，不然话没地方去：设置里指定了就用那一个，
        // 没指定就现开一间。之前这里返回 null，结果就是叫醒之后说的话发不出去。
        session: () async {
          final bound = await WakeBinding.read();
          if (bound != null) return bound;
          return ref.read(sessionsProvider.notifier).create();
        },
      );
    }
    if (state.enabled) {
      await start();
    }
  }
}

final wakeProvider = NotifierProvider<WakeController, WakeState>(WakeController.new);

/// 设置页读它显示当前那个词；改完 [WakeWords.write] 之后 invalidate。
final wakeWordProvider = FutureProvider<String>((ref) => WakeWords.read());
