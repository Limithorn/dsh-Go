// Voice input: the platform bridge (a seam for tests).

import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../voice/voice_bridge.dart';
import 'connection_state.dart';
import 'hosts_state.dart';
import 'notify_state.dart' show appForegroundProvider;

final voiceBridgeProvider = Provider<VoiceBridge>((ref) => MethodChannelVoiceBridge());

// fork(call): 通话宿主（state/voice_call_host.dart）判「权限拿到了」用这个，
// 不用直接 import ui/chat/voice/voice_bridge.dart 枚举——那条 state→ui 的
// 边不许新增（test/arch/import_direction_test.dart 只减不增）。
extension VoicePermissionGranted on VoicePermission {
  bool get granted => this == VoicePermission.granted;
}

/// Asked once per page that shows them.
final voiceCapabilitiesProvider = FutureProvider.autoDispose<VoiceCapabilities>(
  (ref) => ref.watch(voiceBridgeProvider).capabilities(),
);

/// Preparation belongs to the Host. Only follow progress while settings are open.
final remoteSpeechCatalogProvider = FutureProvider.autoDispose<SpeechCatalog?>((ref) async {
  final host = ref.watch(activeConnectionProvider).asData?.value;
  if (host == null || host.kind != HostKind.relay || !ref.watch(appForegroundProvider)) return null;
  final catalog = await host.client.speechCatalog();
  if (ref.mounted && (catalog?.providers.any((p) => p.preparing) ?? false)) {
    final timer = Timer(const Duration(seconds: 2), () => ref.invalidateSelf());
    ref.onDispose(timer.cancel);
  }
  return catalog;
}, retry: (_, _) => null);

/// Dictation into the composer is on (starting, listening or transcribing).
/// The chat page reports it; what waits for a quiet moment reads it.
class VoiceInputActiveController extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool active) {
    if (ref.mounted && active != state) state = active;
  }
}

final voiceInputActiveProvider = NotifierProvider<VoiceInputActiveController, bool>(VoiceInputActiveController.new);
