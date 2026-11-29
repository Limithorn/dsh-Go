import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The fork's call-capture tweaks, kept out of the upstream CallSettings.
///
/// With [enabled] off every getter falls back to what the upstream app does:
/// system AEC only, no playback level floor, gain 1×.
class VoiceEnhanceSettings {
  const VoiceEnhanceSettings({
    this.enabled = true,
    this.softwareAec = true,
    this.aecLevelDb = -42,
    this.micGain = 1,
  });

  final bool enabled;
  final bool softwareAec;
  final double aecLevelDb;
  final double micGain;

  bool get softwareAecActive => enabled && softwareAec;
  bool get enhanceActive => enabled;

  /// No floor when off: every frame is above −100 dBFS.
  double get effectiveLevelDb => enabled ? aecLevelDb : -100;

  double get effectiveMicGain => enabled ? micGain : 1;

  VoiceEnhanceSettings copyWith({
    bool? enabled,
    bool? softwareAec,
    double? aecLevelDb,
    double? micGain,
  }) => VoiceEnhanceSettings(
    enabled: enabled ?? this.enabled,
    softwareAec: softwareAec ?? this.softwareAec,
    aecLevelDb: aecLevelDb ?? this.aecLevelDb,
    micGain: micGain ?? this.micGain,
  );
}

class VoiceEnhanceController extends Notifier<VoiceEnhanceSettings> {
  static const _key = 'speech_enhance_v1';
  late Future<void> _loaded;

  @override
  VoiceEnhanceSettings build() {
    _loaded = _load();
    return const VoiceEnhanceSettings();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      final json = raw == null ? null : jsonDecode(raw);
      if (json is! Map || !ref.mounted) return;
      state = VoiceEnhanceSettings(
        enabled: json['enabled'] != false,
        softwareAec: json['softwareAec'] != false,
        aecLevelDb: (json['aecLevelDb'] as num?)?.toDouble() ?? -42,
        micGain: (json['micGain'] as num?)?.toDouble() ?? 1,
      );
    } on Object {
      // Defaults for this run.
    }
  }

  /// The settings once the saved ones have been read (a call started right after launch).
  Future<VoiceEnhanceSettings> ready() async {
    await _loaded;
    return state;
  }

  Future<void> edit(VoiceEnhanceSettings Function(VoiceEnhanceSettings saved) change) async {
    await _loaded;
    if (ref.mounted) await _keep(change(state));
  }

  Future<void> _keep(VoiceEnhanceSettings next) async {
    state = next;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _key,
      jsonEncode({
        'enabled': next.enabled,
        'softwareAec': next.softwareAec,
        'aecLevelDb': next.aecLevelDb,
        'micGain': next.micGain,
      }),
    );
  }
}

final voiceEnhanceProvider = NotifierProvider<VoiceEnhanceController, VoiceEnhanceSettings>(
  VoiceEnhanceController.new,
);
