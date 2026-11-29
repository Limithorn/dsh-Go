import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../speech/speech_audio.dart';
import '../../speech/voice_enhance_settings.dart';
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';
import 'settings_widgets.dart';

/// The fork's call-capture controls, on their own page so the upstream voice settings stay
/// untouched. The master switch returns every value to what upstream does when it is off.
class VoiceEnhancePage extends ConsumerWidget {
  const VoiceEnhancePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final settings = ref.watch(voiceEnhanceProvider);
    final controller = ref.read(voiceEnhanceProvider.notifier);
    return AppPage.list(
      title: l10n.voiceEnhanceTitle,
      children: [
        SettingsSection(
          footer: Text(l10n.voiceEnhanceFooter),
          children: [
            SettingsSwitchTile(
              key: const ValueKey('voice-enhance-enabled'),
              title: l10n.voiceEnhanceEnabled,
              subtitle: l10n.voiceEnhanceEnabledHint,
              value: settings.enabled,
              onChanged: (on) => unawaited(controller.edit((saved) => saved.copyWith(enabled: on))),
            ),
            if (settings.enabled) ...[
              SettingsSwitchTile(
                key: const ValueKey('voice-enhance-aec'),
                title: l10n.speechCallAec,
                subtitle: l10n.speechCallAecHint,
                value: settings.softwareAec,
                onChanged: (on) => unawaited(controller.edit((saved) => saved.copyWith(softwareAec: on))),
              ),
              SettingsSliderTile(
                key: const ValueKey('voice-enhance-level'),
                title: l10n.speechCallAecLevel,
                value: ((settings.aecLevelDb + 80) / 60).clamp(0.0, 1.0),
                steps: 60,
                label: (v) => l10n.speechCallAecLevelValue((v * 60 - 80).round().toString()),
                onChanged: (v) => unawaited(
                  controller.edit((saved) => saved.copyWith(aecLevelDb: (v * 60 - 80).roundToDouble())),
                ),
                onChangeEnd: (v) => unawaited(
                  controller.edit((saved) => saved.copyWith(aecLevelDb: (v * 60 - 80).roundToDouble())),
                ),
              ),
              SettingsSliderTile(
                key: const ValueKey('voice-enhance-gain'),
                title: l10n.speechCallMicGain,
                value: ((settings.micGain - 1) / 7).clamp(0.0, 1.0),
                steps: 14,
                label: (v) => l10n.speechCallMicGainValue((1 + v * 7).toStringAsFixed(1)),
                onChanged: (v) => unawaited(
                  controller.edit((saved) => saved.copyWith(micGain: 1 + v * 7)),
                ),
                onChangeEnd: (v) => unawaited(
                  controller.edit((saved) => saved.copyWith(micGain: 1 + v * 7)),
                ),
              ),
            ],
            const _VoiceRangeTile(),
          ],
        ),
      ],
    );
  }
}

/// Listens to the call microphone and reports the person's voice range; it changes nothing.
class _VoiceRangeTile extends ConsumerStatefulWidget {
  const _VoiceRangeTile();

  @override
  ConsumerState<_VoiceRangeTile> createState() => _VoiceRangeTileState();
}

class _VoiceRangeTileState extends ConsumerState<_VoiceRangeTile> {
  bool _measuring = false;
  String? _note;

  Future<void> _measure() async {
    if (_measuring) return;
    final l10n = context.l10n;
    setState(() {
      _measuring = true;
      _note = null;
    });
    try {
      final reading = await ref.read(speechAudioProvider).probeMic();
      if (!mounted) return;
      setState(
        () => _note = l10n.voiceEnhanceRange(
          reading.lowDb.round().toString(),
          reading.highDb.round().toString(),
          reading.midDb.round().toString(),
        ),
      );
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _note = switch (error.code) {
          'busy' => l10n.voiceEnhanceBusy,
          'permission' => l10n.voiceEnhanceDenied,
          _ => l10n.voiceEnhanceUnavailable,
        };
      });
    } finally {
      if (mounted) setState(() => _measuring = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SettingsTile(
      key: const ValueKey('voice-enhance-measure'),
      icon: AppIcons.voice,
      title: l10n.voiceEnhanceMeasure,
      subtitle: _measuring ? l10n.voiceEnhanceMeasuring : (_note ?? l10n.voiceEnhanceMeasureHint),
      trailing: _measuring
          ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
          : null,
      onTap: _measuring ? null : () => unawaited(_measure()),
    );
  }
}
