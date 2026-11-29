import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/services.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

/// [bytes] 的十六进制 SHA-256（模型校验用，见 [wakeModelFiles]）。
String sha256Of(Uint8List bytes) => sha256.convert(bytes).toString();

/// 唤醒词：一段 16 kHz 的流式关键词检测。
///
/// 走 sherpa-onnx 的 KeywordSpotter，模型是 zipformer 中文 KWS（3.3M，
/// int8 量化后约 4.7 MB）。它每吃进一小段音频就推进一次前向，
/// 命中我们自定的词就回一句话给上层。
///
/// 采集不在 Dart 这边：后台要麦克风，Android 必须挂一个 microphone 类型的
/// 前台服务，所以 AudioRecord 在 Kotlin（WakeCapture.kt），PCM 分批推过来。
class WakeWordEngine {
  sherpa.KeywordSpotter? _spotter;
  sherpa.OnlineStream? _stream;
  bool _loading = false;

  bool get ready => _spotter != null;

  /// 上一次载入用的门槛；换档位时靠它判断要不要重建 spotter。
  double? _threshold;

  /// 载入模型。模型文件由 [prepareWakeModel] 放到本地后传进来；
  /// [threshold] 是判定命中的分数门槛，越高越难被叫醒。
  Future<bool> load(String dir, {double threshold = 0.25}) async {
    if (_loading) return _spotter != null;
    // 门槛只在建 spotter 时读得进去，换了档位就得重来一遍。
    if (_spotter != null && _threshold == threshold) return true;
    if (_spotter != null) dispose();
    _loading = true;
    try {
      sherpa.initBindings();
      _spotter = sherpa.KeywordSpotter(
        sherpa.KeywordSpotterConfig(
          model: sherpa.OnlineModelConfig(
            transducer: sherpa.OnlineTransducerModelConfig(
              encoder: '$dir/encoder.int8.onnx',
              decoder: '$dir/decoder.int8.onnx',
              joiner: '$dir/joiner.int8.onnx',
            ),
            tokens: '$dir/tokens.txt',
            numThreads: 2,
            provider: 'cpu',
            debug: false,
          ),
          keywordsFile: '$dir/keywords.txt',
          // 0.25 是官方示例的默认值：低一点更灵，但也更容易被相似音叫醒。
          // 现在由设置里的「唤醒灵敏度」决定（见 [WakeSensitivity]）。
          keywordsThreshold: threshold,
          keywordsScore: 1.0,
        ),
      );
      _stream = _spotter!.createStream();
      _threshold = threshold;
      return true;
    } on Object {
      _spotter?.free();
      _spotter = null;
      _threshold = null;
      return false;
    } finally {
      _loading = false;
    }
  }

  /// 吃一段 PCM16（16 kHz 单声道），命中返回关键词，否则 null。
  String? accept(Int16List pcm) {
    final spotter = _spotter;
    final stream = _stream;
    if (spotter == null || stream == null || pcm.isEmpty) return null;
    final samples = Float32List(pcm.length);
    for (var i = 0; i < pcm.length; i++) {
      samples[i] = pcm[i] / 32768.0;
    }
    stream.acceptWaveform(samples: samples, sampleRate: 16000);
    while (spotter.isReady(stream)) {
      spotter.decode(stream);
      final result = spotter.getResult(stream);
      if (result.keyword.isNotEmpty) return result.keyword;
    }
    return null;
  }

  /// 一段说完之后把流清干净，免得上一句的尾巴影响下一次判定。
  void resetStream() {
    _stream?.free();
    _stream = _spotter?.createStream();
  }

  void dispose() {
    _stream?.free();
    _stream = null;
    _spotter?.free();
    _spotter = null;
    _threshold = null;
  }
}

/// 模型四件套 + 词表：SHA-256 与字节数钉死（规范 R9，首次开启时校验）。
/// 来源：sherpa-onnx 的 zipformer 中文关键词检测（WenetSpeech 3.3M，int8），
/// https://github.com/k2-fsa/sherpa-onnx/releases/download/kws-models/sherpa-onnx-kws-zipformer-wenetspeech-3.3M-2024-01-01.tar.bz2
/// （Apache-2.0，全文见 assets/licenses/wake-model-APACHE-2.0.txt）。
const wakeModelFiles = {
  'encoder.int8.onnx': ('dd784973fc9d2fabb3b800d6dcd20fc3b0ca84f8e2415afe54b032878e447f4d', 4777666),
  'decoder.int8.onnx': ('ed83454004d5bd16d831eaf00adcd181ed7734886aab6ef440f3ffa5aa3cfe3b', 181069),
  'joiner.int8.onnx': ('f79760052b87239e325f0567c752ad3130b30d92effb847d4307743c20c59a24', 65242),
  'tokens.txt': ('72316508d9119696145abc6f1f8cdc46287535c34e5ce7e595f845cb1499cf2e', 1627),
  'keywords.txt': ('c105f9a0a5a20320417dbb70ad010b59292d83fe9e5a9dd10482ace5427bfb67', 83),
};

/// 把打包进 assets 的唤醒模型复制到应用目录，返回目录路径；校验不过返回
/// `null`（上层如实报 model_unavailable，不静默）。
///
/// sherpa 要的是文件路径而不是 asset 句柄，所以第一次用要落盘；之后直接复用。
/// 首次落盘时逐文件核对 SHA-256 与字节数（规范 R9：资产=代码，打包了什么
/// 就是什么，APK 被篡改或 asset 损坏在这里当场暴露）。
Future<String?> prepareWakeModel(String targetDir) async {
  final dir = Directory(targetDir);
  final tokens = File('${dir.path}/tokens.txt');
  if (await tokens.exists()) return dir.path;
  await dir.create(recursive: true);
  for (final name in wakeModelFiles.keys) {
    final data = await rootBundle.load('assets/wake/$name');
    final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    final (sha256, length) = wakeModelFiles[name]!;
    if (bytes.length != length || sha256Of(bytes) != sha256) {
      return null;
    }
    await File('${dir.path}/$name').writeAsBytes(bytes, flush: true);
  }
  return dir.path;
}
