import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../speech/voiceprint_log.dart'
    show JudgedSample, VoiceprintKind, voiceprintLogProvider;

/// 声纹门控的 Dart 面：MethodChannel `dsh/voiceprint`（fork 自有通道，规范 R3——
/// 声纹方法不进上游的 `dsh/speech`，那边只留上游原方法）。
///
/// 这一层只做「下发白名单与门槛、读回判定事件」；录入的采集/存储/页面
/// （voiceprint_store、录入页、诊断页）复用这条通道，方法名不变。
///
/// 插拔语义：没有原生侧（桌面、OHOS、测试）时所有调用静默失败回默认值——
/// 功能等于关，判定完全直通（规范 R4）。别把这里的「静默」当错误吞掉：
/// 声纹本来就是可选增强，缺了它通话照常。
///
/// 原生侧见 `app/android/.../speech/VoiceprintPlugin.kt`；协议形状与 fix 线
/// 一致（同方法名、同键），只换了通道名。

/// 判定门槛档位（wire 与原生 Thresholds.Level 对齐）。
enum VoiceprintLevel {
  loose('loose'),
  normal('normal'),
  strict('strict'),
  veryStrict('veryStrict');

  const VoiceprintLevel(this.wire);
  final String wire;
}

/// 段内静默检测参数（原生 KaldiFbank.Silence）。null 字段 = 沿用原生当前值。
class VoiceprintSilence {
  const VoiceprintSilence({
    this.percentile,
    this.multiple,
    this.absoluteFloor,
    this.voicedFraction,
  });

  /// 取第几分位当这段的底；实测 p20–p60 都能用。
  final double? percentile;

  /// 比底高多少倍才算有人声；4.0 ≈ +6dB。
  final double? multiple;

  /// 底本身趋近 0 时的兜底；正常不该起作用。
  final double? absoluteFloor;

  /// 多少比例的帧有声才算这段真的有人在说。
  final double? voicedFraction;

  Map<String, double> get wireArgs => {
        'percentile': ?percentile,
        'multiple': ?multiple,
        'absoluteFloor': ?absoluteFloor,
        'voicedFraction': ?voicedFraction,
      };
}

/// 一份下发给原生的比对模板：向量必须已 L2 归一化（和原生判定同分布）。
/// [source] 只是记这份怎么录的（call / wake / raw），比对不参与。
class GateProfile {
  const GateProfile({required this.id, required this.vector, this.source = 'call'});

  final String id;
  final Float32List vector;
  final String source;

  Map<String, Object> get wireArgs => {
        'id': id,
        'vector': vector,
        'source': source,
      };
}

/// 原生判定的一次结论（`speechJudge` 事件）。[VoiceprintKind] 复用录入域
/// `voiceprint_log.dart` 的那份（MIC-98 落地时的约定：三值一条 parse，
/// 谁先落听谁的，等价）。
class VoiceprintVerdict {
  const VoiceprintVerdict({
    required this.kind,
    required this.score,
    required this.overPlayback,
    this.matched,
  });

  final VoiceprintKind kind;

  /// 与全部模板余弦的最大值。
  final double score;

  /// 是否发生在播放期间（只有这时才算插话候选）。
  final bool overPlayback;

  /// 命中的模板 id；没命中为 null。
  final String? matched;

  /// 离线解析（规范 R6：不依赖真机就能钉住协议形状）。
  /// 协议外的 verdict 一律按 unknown 处理（与原生 fail-open 的立场一致）。
  static VoiceprintVerdict? parse(Object? args) {
    if (args is! Map) return null;
    if (args['type'] != 'speechJudge') return null;
    final rawScore = args['score'];
    return VoiceprintVerdict(
      kind: VoiceprintKind.parse(args['verdict']),
      score: rawScore is num ? rawScore.toDouble() : -1,
      overPlayback: args['over'] == true,
      matched: args['matched'] as String?,
    );
  }
}

/// `dsh/voiceprint` 的 Dart 面。
class VoiceprintChannel {
  VoiceprintChannel([MethodChannel? channel])
      : _channel = channel ?? const MethodChannel('dsh/voiceprint');

  final MethodChannel _channel;

  /// 把白名单和门槛交给原生。功能关掉时传 enabled=false，原生立刻回到直通。
  ///
  /// 原生按模板数自己重算门槛，所以 bias 必须随行——只改 Dart 侧算出的
  /// accept/reject 不生效（fix 线曾把这两个数一起送过去，原生并不读它们，
  /// 这里不再送）。
  Future<void> configure({
    required bool enabled,
    required bool allowOthers,
    required VoiceprintLevel level,
    required List<GateProfile> profiles,
    bool wake = false,
    double bias = 0,
    VoiceprintSilence? silence,
  }) async {
    await _ignoreMissingNative(() async {
      await _channel.invokeMethod<void>('voiceprintConfigure', {
        'enabled': enabled && profiles.isNotEmpty,
        'allowOthers': allowOthers,
        // 唤醒是否也认声音：与通话分开，因为唤醒判定频繁、误判代价不同。
        'wake': wake,
        'level': level.wire,
        // 这台机器上的微调（手动拖的，或「测一下」算出的建议值）。
        'bias': bias,
        if (silence != null) 'silence': silence.wireArgs,
        'profiles': [for (final p in profiles) p.wireArgs],
      });
    });
  }

  /// 只更新开关，不动白名单（通话中改设置时用）。
  Future<void> setEnabled(bool enabled) async => _ignoreMissingNative(
      () => _channel.invokeMethod<void>('voiceprintEnabled', {'enabled': enabled}));

  /// 直接设判定门槛的绝对值；null 表示恢复按档位算（设置页滑条）。
  Future<void> setAccept(double? accept) async =>
      _ignoreMissingNative(() => _channel.invokeMethod<void>('voiceprintAccept', {'accept': accept}));

  /// 模型在这台机器上可用吗。等它就绪再答（最多几秒），不在主线程等。
  Future<bool> available() async =>
      await _ignoreMissingNative(() => _channel.invokeMethod<bool>('voiceprintAvailable')) ?? false;

  /// 此刻原生真正在用的门槛/静默参数/模型状态（诊断页与设置页对照用）。
  Future<Map<Object?, Object?>?> describe() async =>
      await _ignoreMissingNative(() => _channel.invokeMethod<Map<Object?, Object?>>('voiceprintDescribe'));

  /// 一段音频（16k mono，-1..1）→ 归一化声纹向量。录入流程的兜底路径
  /// （首选在录入模块自己的 embedder 里）。
  Future<Float32List?> embed(Float32List samples) async => await _ignoreMissingNative(
      () => _channel.invokeMethod<Float32List>('voiceprintEmbed', {'samples': samples}));

  /// 这一段是不是录过的人（唤醒闸用）。算不出来、没开功能、音频太短，
  /// 一律 true——宁可答应也不让唤醒变成叫不应。
  Future<bool> isKnownVoice(Float32List samples) async =>
      await _ignoreMissingNative(
          () => _channel.invokeMethod<bool>('voiceprintIsKnown', {'samples': samples})) ??
      true;

  /// 判定事件（`speechJudge`）。订阅 [verdicts] 前调一次；重复调用安全。
  /// 没有原生侧就没有事件，流空着（判定走直通，见文件头）。
  static final Stream<VoiceprintVerdict> verdicts = _verdictsController.stream;
  static final StreamController<VoiceprintVerdict> _verdictsController =
      StreamController<VoiceprintVerdict>.broadcast();

  static bool _eventsHooked = false;

  static void hookEvents() {
    if (_eventsHooked) return;
    _eventsHooked = true;
    const MethodChannel('dsh/voiceprint').setMethodCallHandler((call) async {
      if (call.method == 'event') {
        final verdict = VoiceprintVerdict.parse(call.arguments);
        if (verdict != null) _verdictsController.add(verdict);
      }
      return null;
    });
  }

  /// 没有原生（桌面 / OHOS / 测试）时按「功能不存在」处理，不抛不重试。
  static Future<T?> _ignoreMissingNative<T>(Future<T?> Function() call) async {
    try {
      return await call();
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}

// fork(voiceprint): MIC-97 判定事件链落地后的进水口——MIC-98 的交接里说
// 「判定链接上事件后才有人往里写」，就是这里把 speechJudge 事件记进
// 录入域的判定日志（校准阈值看真实分布用）。谁要看日志谁 watch：诊断页
// 已接；想要通话全程都采到，在 MIC-102 的通话前推送处再 watch 一次即可。
final voiceprintVerdictTapProvider = Provider<StreamSubscription<VoiceprintVerdict>>((ref) {
  VoiceprintChannel.hookEvents();
  final sub = VoiceprintChannel.verdicts.listen((v) {
    ref.read(voiceprintLogProvider.notifier).add(
          JudgedSample(
            kind: v.kind,
            score: v.score,
            at: DateTime.now(),
            over: v.overPlayback,
            matched: v.matched,
          ),
        );
  });
  ref.onDispose(sub.cancel);
  return sub;
});
