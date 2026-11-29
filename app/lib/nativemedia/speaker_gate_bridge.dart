import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../speech/sherpa_speaker_embedder.dart';
import '../speech/voiceprint_store.dart' show VoiceProfileSource;

/// 白名单条目，送到原生做比对用：id 这里是 VoiceProfile.id，向量已归一化。
///
/// 门控域（configure 下发白名单）消费它；模板到向量的转换在
/// [VoiceprintStore.toGate]。
class GateProfile {
  const GateProfile({required this.id, required this.vector});

  final String id;
  final Float32List vector;
}

/// 录入时录到的一段音频，连同它的几个质量指标。
class RecordedAudio {
  const RecordedAudio({
    required this.samples,
    required this.milliseconds,
    required this.loudness,
    required this.noisiness,
    required this.floor,
    this.clipPath,
  });

  /// 16k mono，-1..1。
  final Float32List samples;

  /// 原生存下来的 wav 路径，可回放。没存成时为 null。
  final String? clipPath;
  final int milliseconds;

  /// RMS 的 dBFS；低于 -38 算太小声。
  final double loudness;

  /// 能量抖动比；高于 1.2 算有点吵。
  final double noisiness;

  /// 这段录音的环境底噪（dBFS），开头几百毫秒学到的。
  final double floor;

  /// 说话时比环境高多少分贝。安静房间说正常音量，这个值通常 15–25。
  double get snr => loudness - floor;
}

/// 声纹的原生侧：本文件先落**录入域**（录音、电平、向量、可用性）。
///
/// 通道是 `dsh/voiceprint`（R3：fork 的 voiceprint* 方法从 `dsh/speech` 拆出
/// 自成一条，上游通道只留原有方法）。门控域的 configure / enabled / accept /
/// isKnown / describe / gainMeasure 由声纹门控任务（MIC-97）并入**同一条通道**
/// 与本文件——先落地者建、后者复用（任务协调 2026-11-29）。增益测量的设置侧
/// 入口已由通话增强模块（micGain「量一下」）先行落地，不在这里重复。
///
/// 判定结果不走这里，而是和别的语音事件一样从 `event` 通道来（门控域落地后）。
class VoiceprintChannel {
  VoiceprintChannel([MethodChannel? channel])
      : _channel = channel ?? const MethodChannel('dsh/voiceprint');

  final MethodChannel _channel;

  /// 开始录一段（与通话同一套采集配置）。返回 false 表示麦克风打不开。
  Future<bool> startRecording({VoiceProfileSource source = VoiceProfileSource.call}) async {
    try {
      return await _channel.invokeMethod<bool>('voiceprintRecordStart', {'source': source.wire}) ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 结束录音并取回这一段。
  Future<RecordedAudio?> stopRecording() async {
    try {
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>('voiceprintRecordStop');
      if (raw == null) return null;
      final samples = raw['samples'];
      if (samples is! Float32List || samples.isEmpty) return null;
      return RecordedAudio(
        samples: samples,
        milliseconds: (raw['ms'] as num?)?.toInt() ?? 0,
        loudness: (raw['loudness'] as num?)?.toDouble() ?? -120,
        noisiness: (raw['noisiness'] as num?)?.toDouble() ?? 0,
        floor: (raw['floor'] as num?)?.toDouble() ?? -120,
        clipPath: raw['clip'] as String?,
      );
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// 录音进行中的实时电平与底噪（都是 dBFS）。录音没在跑时读到的是旧值。
  Future<({double db, double floor})> level() async {
    const silent = (db: -120.0, floor: -120.0);
    try {
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>('voiceprintLevel');
      if (raw == null) return silent;
      return (
        db: (raw['db'] as num?)?.toDouble() ?? -120,
        floor: (raw['floor'] as num?)?.toDouble() ?? -120,
      );
    } on PlatformException {
      return silent;
    } on MissingPluginException {
      return silent;
    }
  }

  /// 这台机器能不能跑声纹（CAM++ 模型随没随包带上）。
  ///
  /// 不能跑时录入界面要说明，**不能让人白录**：录完三段才发现算不出向量，
  /// 用户会以为"这功能没用"。
  Future<bool> available() async {
    try {
      return await _channel.invokeMethod<bool>('voiceprintAvailable') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 引擎：sherpa-onnx 的 SpeakerEmbeddingExtractor。加载一次常驻。
  static SherpaSpeakerEmbedder? _embedder;
  static Future<SherpaSpeakerEmbedder?>? _loading;

  /// 预热（幂等）。用之前调一次，或让 [embed] 自己懒加载。
  static Future<SherpaSpeakerEmbedder?> prepare() {
    return _loading ??= () async {
      final base = await getApplicationSupportDirectory();
      final loaded = await SherpaSpeakerEmbedder.load('${base.path}/speaker');
      _embedder = loaded;
      return loaded;
    }();
  }

  /// 一段音频（16k mono，-1..1）→ 归一化声纹向量。
  ///
  /// **走 sherpa 而不是自己算 fbank**：上游的 fbank 和模型训练时完全一致，
  /// 自己写一份只要有一处偏差，输出就退化成噪声（实测：两个人得分几乎相同）。
  /// 模型资产没随包带上时 sherpa 加载不出来，这里返回 null——录入界面据此
  /// 提示，而不是让人重录。真拿不到才退回原生那份（门控域的原生 embedder
  /// 落地后由它在同一通道上实现 `voiceprintEmbed`）。
  Future<Float32List?> embed(Float32List samples) async {
    final sherpa = _embedder ?? await prepare();
    if (sherpa != null) {
      final v = sherpa.embed(samples);
      if (v != null) return v;
    }
    try {
      return await _channel.invokeMethod<Float32List>('voiceprintEmbed', {'samples': samples});
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// accept 与 reject 之间的带宽（不确定带）。
  static const band = 0.08;

  /// 与 Kotlin 侧 `Thresholds.accept` 同一条曲线，两边必须一致。
  ///
  /// 原生其实会自己按人数再算一遍；这里算一份是为了诊断页能当场显示
  /// 「判自己人的线 / 判旁人的线」。档位名目前只有 `normal` 一档可用——
  /// 语音设置页的档位参数（MIC-102）落地后，调用方把档位接上。
  static double acceptFor(String level, int count) {
    final base = switch (level) {
      'loose' => 0.40,
      'strict' => 0.60,
      'veryStrict' => 0.70,
      _ => 0.50,
    };
    final n = count < 1 ? 1 : count;
    final raised = base + 0.045 * math.log(n);
    return raised > 0.97 ? 0.97 : raised;
  }
}
