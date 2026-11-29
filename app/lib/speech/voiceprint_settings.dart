import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The voiceprint gate's own switches, kept out of the upstream `CallSettings`
/// (R5: a fork provider with its own storage key, not new fields on the
/// upstream class).
///
/// [enabled] off is upstream behaviour: the call is never judged, every voice
/// interrupts (R4). On still needs a recorded voice and the model; without
/// either the gate stays out of the way and the status tile says why.
class VoiceprintSettings {
  const VoiceprintSettings({
    this.enabled = false,
    this.allowOthers = true,
    this.level = 'normal',
    this.bias = 0,
  });

  /// 总闸。默认关：跟上游一致，不判任何人。
  final bool enabled;

  /// 旁人开口也能打断（只是慢一拍：先拦下，上层看到「旁人」再放）。
  final bool allowOthers;

  /// 门槛档位（wire 值与原生 Thresholds.Level 对齐）：loose/normal/strict/veryStrict。
  final String level;

  /// 本机微调（±0.20），给「测一下」和高级滑条用；默认 0。
  final double bias;

  VoiceprintSettings copyWith({bool? enabled, bool? allowOthers, String? level, double? bias}) =>
      VoiceprintSettings(
        enabled: enabled ?? this.enabled,
        allowOthers: allowOthers ?? this.allowOthers,
        level: level ?? this.level,
        bias: bias ?? this.bias,
      );
}

class VoiceprintSettingsController extends Notifier<VoiceprintSettings> {
  static const _key = 'speech_voiceprint_v1';
  late Future<void> _loaded;

  @override
  VoiceprintSettings build() {
    _loaded = _load();
    return const VoiceprintSettings();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      final json = raw == null ? null : jsonDecode(raw);
      if (json is! Map || !ref.mounted) return;
      state = VoiceprintSettings(
        enabled: json['enabled'] == true,
        allowOthers: json['allowOthers'] != false,
        level: switch (json['level']) {
          'loose' || 'strict' || 'veryStrict' => json['level'] as String,
          _ => 'normal',
        },
        bias: ((json['bias'] as num?)?.toDouble() ?? 0).clamp(-0.2, 0.2),
      );
    } catch (_) {
      // 读不出来就用默认（关）：不因为一个可选功能让设置页打不开。
    }
  }

  /// 改一项并落盘；返回落盘后的完整设置（推送方拿它去配原生）。
  Future<VoiceprintSettings> edit(VoiceprintSettings Function(VoiceprintSettings saved) change) async {
    final next = change(state);
    state = next;
    try {
      await _loaded;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _key,
        jsonEncode({
          'enabled': next.enabled,
          'allowOthers': next.allowOthers,
          'level': next.level,
          'bias': next.bias,
        }),
      );
    } catch (_) {
      // 存不下去只影响下次启动：这一通里设置已经生效。
    }
    return next;
  }
}

final voiceprintSettingsProvider =
    NotifierProvider<VoiceprintSettingsController, VoiceprintSettings>(VoiceprintSettingsController.new);
