import 'dart:async';

import 'package:dsh_client/dsh_client.dart' show SessionSummary;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FilteringTextInputFormatter, LengthLimitingTextInputFormatter;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../speech/wake_pinyin.dart' show sanitizeWakeWord;
import '../../speech/wake_words.dart';
import '../../state/chat_state.dart' show chatProvider;
import '../../state/sessions_state.dart';
import '../../state/wake_binding.dart';
import '../../state/wake_sensitivity.dart';
import '../../state/wake_state.dart';
import '../theme/app_icons.dart';
import 'settings_widgets.dart';

/// 唤醒词分区（fork 自有文件，MIC-100 从 fix 线整段移植）。
///
/// 挂点只有 `voice_settings_page.dart` 里的一行 `const WakeSection()`
/// （fork(wake) 标）；开关默认关，关闭时 `dsh/wake` 通道无副作用、
/// 前台服务停止、通知撤销——本文件不碰上游页面的任何其他分区。
class WakeSection extends ConsumerWidget {
  const WakeSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final wake = ref.watch(wakeProvider);
    final bound = ref.watch(wakeBindingProvider).value;
    final word = ref.watch(wakeWordProvider).value ?? WakeWords.fallback;
    final sensitivity = ref.watch(wakeSensitivityProvider).value ?? WakeSensitivity.normal;
    return SettingsSection(
      title: l10n.wakeSectionTitle,
      footer: Text(l10n.wakeSectionFooter),
      children: [
        SettingsTile(
          key: const ValueKey('wake-toggle'),
          title: l10n.wakeToggle,
          subtitle: switch (wake.problem) {
            'mic_busy' || 'mic_unavailable' => l10n.wakeProblemMicBusy,
            'model_unavailable' => l10n.wakeProblemModel,
            'service_refused' => l10n.wakeProblemService,
            _ => wake.enabled ? l10n.wakeToggleOn : l10n.wakeToggleHint(word),
          },
          trailing: wake.loading
              ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
              : Switch(
                  value: wake.enabled,
                  onChanged: (on) => unawaited(ref.read(wakeProvider.notifier).setEnabled(on)),
                ),
          onTap: () => unawaited(ref.read(wakeProvider.notifier).setEnabled(!wake.enabled)),
        ),
        SettingsTile(
          key: const ValueKey('wake-word'),
          title: l10n.wakeWordTitle,
          subtitle: word,
          onTap: () => unawaited(_editWakeWord(context, ref, word)),
        ),
        SettingsTile(
          key: const ValueKey('wake-session'),
          title: l10n.wakeSessionTitle,
          subtitle: bound == null ? l10n.wakeSessionNew : _sessionLabel(context, ref, bound),
          onTap: () => unawaited(_chooseWakeSession(context, ref)),
        ),
        SettingsSegmentTile<WakeSensitivity>(
          key: const ValueKey('wake-sensitivity'),
          title: l10n.wakeSensitivityTitle,
          subtitle: l10n.wakeSensitivityHint,
          segments: wakeSensitivitySegments(l10n),
          selected: sensitivity,
          onChanged: (level) => unawaited(_setWakeSensitivity(context, ref, level)),
        ),
      ],
    );
  }
}

/// 灵敏 / 标准 / 严格，唤醒灵敏度（fix 线原在 call_backdrop.dart 尾部，
/// 挪进本模块自有文件，不再碰共享热点）。
List<PillSegment<WakeSensitivity>> wakeSensitivitySegments(L10n l10n) => [
  PillSegment(WakeSensitivity.sensitive, l10n.wakeSensitivitySensitive),
  PillSegment(WakeSensitivity.normal, l10n.wakeSensitivityNormal),
  PillSegment(WakeSensitivity.strict, l10n.wakeSensitivityStrict),
];

String _shortId(String id) => id.length <= 8 ? id : id.substring(0, 8);

/// 会话的真名字（没加载到就用 id 前 8 位兜底）。
String _titleOf(BuildContext context, WidgetRef ref, String sessionId) {
  final title = ref.read(chatProvider(sessionId)).title?.trim();
  return (title == null || title.isEmpty) ? _shortId(sessionId) : title;
}

String _sessionLabel(BuildContext context, WidgetRef ref, String id) => _titleOf(context, ref, id);

/// 叫醒之后去哪一间：列出会话，第一项是「每回新开一间」。
Future<void> _chooseWakeSession(BuildContext context, WidgetRef ref) async {
  final sessions = ref.read(sessionsProvider).value ?? const <SessionSummary>[];
  final current = await WakeBinding.read();
  if (!context.mounted) return;
  final picked = await showModalBottomSheet<Object?>(
    context: context,
    showDragHandle: true,
    builder: (sheet) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          ListTile(
            title: Text(context.l10n.wakeSessionNew),
            trailing: current == null ? const Icon(AppIcons.selected, size: 20) : null,
            onTap: () => Navigator.of(sheet).pop('new'),
          ),
          for (final s in sessions.take(40))
            ListTile(
              title: Text(
                _titleOf(sheet, ref, s.sessionId),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: current == s.sessionId ? const Icon(AppIcons.selected, size: 20) : null,
              onTap: () => Navigator.of(sheet).pop(s.sessionId),
            ),
        ],
      ),
    ),
  );
  if (picked == null) return;
  await WakeBinding.write(picked == 'new' ? null : picked as String);
  ref.invalidate(wakeBindingProvider);
}

/// 改唤醒词：只收汉字，其他输入当场滤掉（模型只认读音）。
Future<void> _editWakeWord(BuildContext context, WidgetRef ref, String current) async {
  final controller = TextEditingController(text: current);
  final picked = await showDialog<String>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text(dialog.l10n.wakeWordTitle),
      content: TextField(
        controller: controller,
        autofocus: true,
        decoration: InputDecoration(hintText: dialog.l10n.wakeWordHint),
        inputFormatters: [
          FilteringTextInputFormatter.allow(RegExp(r'[\u3400-\u4DBF\u4E00-\u9FFF]')),
          LengthLimitingTextInputFormatter(8),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(dialog).pop(), child: Text(dialog.l10n.commonCancel)),
        TextButton(
          onPressed: () => Navigator.of(dialog).pop(controller.text.trim()),
          child: Text(dialog.l10n.commonSave),
        ),
      ],
    ),
  );
  if (picked == null) return;
  final clean = sanitizeWakeWord(picked);
  await WakeWords.write(clean.isEmpty ? WakeWords.fallback : clean);
  ref.invalidate(wakeWordProvider);
  // 正在听的话，换词要重新载入：先停再起，让它读新的词表。
  if (ref.read(wakeProvider).enabled) {
    await ref.read(wakeProvider.notifier).stop();
    await ref.read(wakeProvider.notifier).start();
  }
}

/// 换唤醒灵敏度：存下来，正在听的话重载模型（门槛只在建 spotter 时生效）。
Future<void> _setWakeSensitivity(BuildContext context, WidgetRef ref, WakeSensitivity level) async {
  if (level == ref.read(wakeSensitivityProvider).value) return;
  await WakeSensitivityStore.write(level);
  ref.invalidate(wakeSensitivityProvider);
  if (ref.read(wakeProvider).enabled) {
    final wake = ref.read(wakeProvider.notifier);
    await wake.stop();
    await wake.start();
  }
}
