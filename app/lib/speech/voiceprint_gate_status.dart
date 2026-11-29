import 'voiceprint_settings.dart';

/// 设置页那一行状态要说的事：门控开没开、为什么没拦。
///
/// 这个函数只做判断、不碰 Flutter——文案由界面按 [VoiceprintGateStatus.state]
/// 取 l10n。判定依据全在原生 `voiceprintDescribe` 的回读里：
/// `judged`（判定过的窗口数，含空白）、`silent`（被判成没人说话的）、
/// `best`（真实人声窗口最高分）、`accept`（当前门槛）。
enum VoiceprintGateState {
  /// 总闸关：通话完全不经过声纹判定（与上游一致）。
  off,

  /// 开了，但还没录过声音：没有比对对象，判定不生效。
  noProfiles,

  /// 模型在后台加载（28MB，第一次开启要几秒）。
  loading,

  /// 这台机器加载不了模型：通话照常，门控不生效。
  blocked,

  /// 问不到原生（桌面/OHOS/通道没接上）。
  unavailable,

  /// 已就绪，还没有判定记录（还没打过电话，或打了但没放音）。
  idle,

  /// 正在通话：下面的数字是实时的。
  inCall,

  /// 上次通话没收到人声窗口：麦克风没给数据，或那通没放音。
  noAudio,

  /// 收到了音频，但都被段内静默检测判成「没人说话」（太小声或太吵）。
  allSilent,

  /// 有效人声窗口的最高分低于门槛——**分数不够**。
  scoreLow,

  /// 最高分过了门槛却没打断——看插话/他人打断开关，或那句话没被判成本人。
  scorePassed,
}

class VoiceprintGateStatus {
  const VoiceprintGateStatus({
    required this.state,
    this.judged = 0,
    this.silent = 0,
    this.best = -1,
    this.accept = 0,
    this.profiles = 0,
  });

  final VoiceprintGateState state;
  final int judged;
  final int silent;
  final double best;
  final double accept;
  final int profiles;
}

/// [native] 是 `VoiceprintChannel.describe()` 的原样结果；null = 没问到。
VoiceprintGateStatus describeVoiceprintGate({
  required VoiceprintSettings settings,
  required int profiles,
  required Map<Object?, Object?>? native,
}) {
  if (!settings.enabled) return VoiceprintGateStatus(state: VoiceprintGateState.off, profiles: profiles);
  if (profiles <= 0) {
    return VoiceprintGateStatus(state: VoiceprintGateState.noProfiles, profiles: profiles);
  }
  if (native == null) return VoiceprintGateStatus(state: VoiceprintGateState.unavailable, profiles: profiles);

  final ready = native['ready'] == true;
  if (!ready) {
    final state = native['blocked'] == true ? VoiceprintGateState.blocked : VoiceprintGateState.loading;
    return VoiceprintGateStatus(state: state, profiles: profiles);
  }

  final judged = (native['judged'] as num?)?.toInt() ?? 0;
  final silent = (native['silent'] as num?)?.toInt() ?? 0;
  final best = (native['best'] as num?)?.toDouble() ?? -1;
  final accept = (native['accept'] as num?)?.toDouble() ?? 0;
  final inCall = native['inCall'] == true;

  VoiceprintGateState state;
  if (inCall) {
    state = VoiceprintGateState.inCall;
  } else if (judged == 0) {
    state = VoiceprintGateState.noAudio;
  } else if (best < 0) {
    state = VoiceprintGateState.allSilent;
  } else if (best >= accept) {
    state = VoiceprintGateState.scorePassed;
  } else {
    state = VoiceprintGateState.scoreLow;
  }
  return VoiceprintGateStatus(
    state: state,
    judged: judged,
    silent: silent,
    best: best,
    accept: accept,
    profiles: profiles,
  );
}
