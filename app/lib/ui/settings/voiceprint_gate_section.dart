import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../nativemedia/voiceprint_channel.dart';
import '../../speech/voiceprint_gate_status.dart';
import '../../speech/voiceprint_push.dart';
import '../../speech/voiceprint_settings.dart';
import '../../speech/voiceprint_store.dart';
import 'settings_widgets.dart';
import 'voiceprint_list_page.dart';

/// 声纹门控的设置分区（MIC-97 的最小可用切片：开关 + 状态）。
///
/// 为什么单独一块：判定链早就落在原生了，但没有入口时它默认关、没人把
/// 白名单推下去——用户「看不出到底生效没」。这一块回答三个问题：开没开、
/// 为什么没生效、为什么没打断（分不够，还是根本没收到）。
///
/// 完整的四卡结构、档位滑条与偏置微调仍归 MIC-102；这里只放总闸、他人打断、
/// 档位三件套 + 一行状态。
class VoiceprintGateSection extends ConsumerWidget {
  const VoiceprintGateSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final settings = ref.watch(voiceprintSettingsProvider);
    final profiles = ref.watch(voiceprintProfilesProvider);
    final native = ref.watch(voiceprintDescribeProvider);
    final status = describeVoiceprintGate(
      settings: settings,
      profiles: profiles.value?.length ?? 0,
      native: native.value,
    );

    // 加载中的加密存储不当成「没有模板」：.value 会给出空表，那正是
    // fix 线踩过的「没模板」误报。
    final count = profiles.value?.length;

    return SettingsSection(
      title: l10n.speechVoiceprintGateTitle,
      footer: Text(l10n.speechVoiceprintGateFooter),
      children: [
        SettingsSwitchTile(
          key: const ValueKey('voiceprint-gate-enabled'),
          title: l10n.speechVoiceprintGateEnabled,
          subtitle: l10n.speechVoiceprintGateEnabledHint,
          value: settings.enabled,
          onChanged: (on) => unawaited(_change(ref, (s) => s.copyWith(enabled: on))),
        ),
        if (settings.enabled) ...[
          SettingsSwitchTile(
            key: const ValueKey('voiceprint-gate-others'),
            title: l10n.speechVoiceprintGateOthers,
            subtitle: l10n.speechVoiceprintGateOthersHint,
            value: settings.allowOthers,
            onChanged: (on) => unawaited(_change(ref, (s) => s.copyWith(allowOthers: on))),
          ),
          SettingsSegmentTile<String>(
            key: const ValueKey('voiceprint-gate-level'),
            title: l10n.speechVoiceprintGateLevel,
            subtitle: l10n.speechVoiceprintGateLevelHint,
            segments: [
              PillSegment('loose', l10n.speechVoiceprintGateLevelLoose),
              PillSegment('normal', l10n.speechVoiceprintGateLevelNormal),
              PillSegment('strict', l10n.speechVoiceprintGateLevelStrict),
              PillSegment('veryStrict', l10n.speechVoiceprintGateLevelVeryStrict),
            ],
            selected: settings.level,
            onChanged: (level) => unawaited(_change(ref, (s) => s.copyWith(level: level))),
          ),
        ],
        SettingsTile(
          key: const ValueKey('voiceprint-gate-status'),
          title: _statusTitle(l10n, status, count),
          subtitle: _statusDetail(l10n, status, count),
          onTap: () => ref.invalidate(voiceprintDescribeProvider),
        ),
        SettingsTile(
          key: const ValueKey('speech-voiceprint-enroll'),
          title: l10n.speechVoiceprintEntry,
          subtitle: l10n.speechVoiceprintEntryHint,
          onTap: () => unawaited(
            Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const VoiceprintListPage())),
          ),
        ),
      ],
    );
  }

  Future<void> _change(WidgetRef ref, VoiceprintSettings Function(VoiceprintSettings) change) async {
    await ref.read(voiceprintSettingsProvider.notifier).edit(change);
    await _push(ref);
  }

  /// 改完立刻推给原生：正在通话时门槛也马上换，状态随之刷新。
  Future<void> _push(WidgetRef ref) async {
    try {
      final settings = ref.read(voiceprintSettingsProvider);
      final profiles = await ref.read(voiceprintProfilesProvider.future);
      await pushVoiceprintConfig(settings: settings, profiles: profiles);
    } catch (_) {
      // 可选增强：推不下去就维持原状（多半是关），下次通话前还会再推一次。
    }
    ref.invalidate(voiceprintDescribeProvider);
  }

  String _statusTitle(L10n l10n, VoiceprintGateStatus s, int? count) => switch (s.state) {
        VoiceprintGateState.off => l10n.speechVoiceprintGateOff,
        VoiceprintGateState.noProfiles => l10n.speechVoiceprintGateNoProfiles,
        VoiceprintGateState.loading => l10n.speechVoiceprintGateLoading,
        VoiceprintGateState.blocked => l10n.speechVoiceprintGateBlocked,
        VoiceprintGateState.unavailable => l10n.speechVoiceprintGateUnavailable,
        VoiceprintGateState.idle => l10n.speechVoiceprintGateIdle(
            '${count ?? s.profiles}',
            s.accept.toStringAsFixed(2),
          ),
        VoiceprintGateState.inCall => l10n.speechVoiceprintGateInCall(
            '${s.judged}',
            s.best < 0 ? '—' : s.best.toStringAsFixed(2),
          ),
        VoiceprintGateState.noAudio => l10n.speechVoiceprintGateNoAudio,
        VoiceprintGateState.allSilent => l10n.speechVoiceprintGateAllSilent('${s.judged}'),
        VoiceprintGateState.scoreLow => l10n.speechVoiceprintGateLow(
            '${s.judged}',
            s.best.toStringAsFixed(2),
            s.accept.toStringAsFixed(2),
          ),
        VoiceprintGateState.scorePassed => l10n.speechVoiceprintGatePass(
            '${s.judged}',
            s.best.toStringAsFixed(2),
            s.accept.toStringAsFixed(2),
          ),
      };

  String _statusDetail(L10n l10n, VoiceprintGateStatus s, int? count) => switch (s.state) {
        VoiceprintGateState.off => l10n.speechVoiceprintGateOffHint,
        VoiceprintGateState.noProfiles => l10n.speechVoiceprintGateNoProfilesHint,
        VoiceprintGateState.loading => l10n.speechVoiceprintGateLoadingHint,
        VoiceprintGateState.blocked => l10n.speechVoiceprintGateUnavailableHint,
        VoiceprintGateState.unavailable => l10n.speechVoiceprintGateUnavailableHint,
        VoiceprintGateState.idle => l10n.speechVoiceprintGateIdleHint,
        VoiceprintGateState.inCall => l10n.speechVoiceprintGateInCallHint,
        VoiceprintGateState.noAudio => l10n.speechVoiceprintGateNoAudioHint,
        VoiceprintGateState.allSilent => l10n.speechVoiceprintGateAllSilentHint,
        VoiceprintGateState.scoreLow => l10n.speechVoiceprintGateLowHint,
        VoiceprintGateState.scorePassed => l10n.speechVoiceprintGatePassHint,
      };
}

/// 原生此刻的声纹状态（`voiceprintDescribe`）。点状态行刷新一次。
final voiceprintDescribeProvider = FutureProvider.autoDispose<Map<Object?, Object?>?>(
  (ref) => VoiceprintChannel().describe(),
);
