import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 唤醒词灵敏度存在哪。
///
/// 和 [WakeBinding] 一样是「读一次、写一次」的短设置：模型载入时读一次门槛，
/// 设置页改了就重载。改完要 [wakeProvider] 先 stop 再 start，sherpa 的
/// keywordsThreshold 只在建 KeywordSpotter 时读得进去。
///
/// fix 线把 [WakeSensitivity] 枚举放在 `speech/speech_audio.dart`（上游文件，
/// C 区热点）；这里按规范 R1/R5 挪进 fork 自己的文件，`speech_audio.dart` 保持
/// 上游原样。唤醒灵敏度与插话灵敏度（`CallBargeSensitivity`，上游域）是两套
/// 参数——历史上出过「参数名对不上」的 bug（fix 线 7861df20b），分家后不再相邻。
class WakeSensitivityStore {
  static const _key = 'wake.sensitivity';

  /// 存着的档位；没存过就是默认的 [WakeSensitivity.normal]（0.25）。
  static Future<WakeSensitivity> read() async {
    final prefs = await SharedPreferences.getInstance();
    final name = prefs.getString(_key);
    return WakeSensitivity.values.asNameMap()[name] ?? WakeSensitivity.normal;
  }

  static Future<void> write(WakeSensitivity level) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, level.name);
  }
}

/// 唤醒判定的门槛档位。
///
/// 与插话灵敏度（`CallBargeSensitivity`，管通话里抢话）互不相干：一个管
/// 「多像才算叫了名字」，一个管「多响才算要插话」。阈值含义见各枚举注释。
enum WakeSensitivity {
  sensitive(0.15),
  normal(0.25),
  strict(0.40);

  const WakeSensitivity(this.threshold);

  /// 判定命中的分数门槛（sherpa 的 keywordsThreshold，越高越难叫醒）。
  final double threshold;
}

/// 设置页读它显示当前档位；改完 [WakeSensitivityStore.write] 之后 invalidate。
final wakeSensitivityProvider = FutureProvider<WakeSensitivity>((ref) => WakeSensitivityStore.read());
