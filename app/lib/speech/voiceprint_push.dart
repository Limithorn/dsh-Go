import '../nativemedia/voiceprint_channel.dart';
import 'voiceprint_settings.dart';
import 'voiceprint_store.dart';

/// 把设置与白名单推给原生（`dsh/voiceprint` 的 configure）。
///
/// 时机（缺一处就会出现「改了没生效」）：
///  1. **通话开始前**——模型预热看 enabled，gate 建好时读的就是这份状态；
///  2. 设置变更——开关/他人打断改完立刻推，正在打的电话也换门槛；
///  3. 白名单变更——录入/删除后推，人数变了门槛跟着重算。
///
/// 模板在加密存储里，读取要时间；调用方必须 `await voiceprintProfilesProvider.future`
/// 再进来（读 `.value` 会把加载中当成「没有模板」，原生从此认为没模板）。
Future<void> pushVoiceprintConfig({
  required VoiceprintSettings settings,
  required List<VoiceProfile> profiles,
  VoiceprintChannel? channel,
}) =>
    (channel ?? VoiceprintChannel()).configure(
      enabled: settings.enabled,
      allowOthers: settings.allowOthers,
      level: VoiceprintLevel.values.firstWhere(
        (l) => l.wire == settings.level,
        orElse: () => VoiceprintLevel.normal,
      ),
      profiles: [
        for (final p in profiles)
          GateProfile(id: p.id, vector: p.vector, source: p.source.wire),
      ],
      bias: settings.bias,
    );
