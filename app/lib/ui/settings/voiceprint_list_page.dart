import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../companion/companion_voice.dart';
import '../../speech/voiceprint_store.dart';
import '../shell/page_frame.dart';
import '../settings/settings_widgets.dart';
import 'voiceprint_diagnostics_page.dart';
import 'voiceprint_enroll_page.dart';

/// 已录入的声音：最多 5 条，能改备注、能删、能再加一个。
///
/// 为什么不是设置页里的一小块：录一个人要三步、每步 6 秒，而且删掉是不可逆的
/// （声纹删了就得重录）。这些值得一整页，而不是塞在开关下面。
///
/// fix 线这一页的底部还有「语音诊断（三档）」与「实景测试」两行——那是
/// 诊断取证域（MIC-103）的页面，本线还没迁；等它落地时在这里补回两行。
class VoiceprintListPage extends ConsumerWidget {
  const VoiceprintListPage({super.key});

  /// 回放录入时存下的那段音频。
  ///
  /// 复用 CompanionVoice 的播放通道：它已经处理了音频焦点、被打断、
  /// 回调时序这些事，没必要再养一个播放器。
  static Future<void> _play(String path) async {
    await CompanionVoice().play('voiceprint-clip', path);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final async = ref.watch(voiceprintProfilesProvider);
    final profiles = async.value ?? const <VoiceProfile>[];
    // await 而不是 .value：模板在加密存储里，解密没完时 .value 是 null，
    // 会把"正在加载"当成"没录过"。加载中先画个转圈，别急着报空。
    final loading = async.isLoading && profiles.isEmpty;

    return AppPage.list(
      title: l10n.speechVoiceprintListTitle,
      children: [
        if (loading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 32),
            child: Center(child: CircularProgressIndicator()),
          )
        else ...[
          SettingsSection(
            children: [
              for (var i = 0; i < profiles.length; i++)
                SettingsTile(
                  key: ValueKey('voiceprint-${profiles[i].id}'),
                  title: _name(profiles[i], i),
                  // 音源要显出来：同一个人可能有两份（通话一份、唤醒一份），
                  // 只看「#1 #2」分不清哪份是哪种场景录的。
                  subtitle:
                      '${_sourceLabel(l10n, profiles[i].source)} · '
                      '${l10n.speechVoiceprintRecordedAt(_shortDate(profiles[i].createdAt))}'
                      '${profiles[i].clipPath.isEmpty ? '' : ' · ${l10n.speechVoiceprintPlayable}'}',
                  // 有录音就给个独立的回放入口：点整行是进详情，容易点错。
                  // 旧版本录的没有音频，这时候不给按钮。
                  trailing: profiles[i].clipPath.isEmpty
                      ? null
                      : IconButton(
                          key: ValueKey('voiceprint-play-${profiles[i].id}'),
                          icon: const Icon(Icons.play_circle_outline, size: 20),
                          tooltip: l10n.speechVoiceprintPlayClip,
                          onPressed: () => unawaited(_play(profiles[i].clipPath)),
                          visualDensity: VisualDensity.compact,
                        ),
                  onTap: () => unawaited(_open(context, ref, profiles[i])),
                ),
            ],
          ),
          SettingsSection(
            children: [
              SettingsTile(
                key: const ValueKey('voiceprint-add'),
                title: l10n.speechVoiceprintAdd,
                subtitle: profiles.length >= VoiceprintStore.maxProfiles
                    ? l10n.speechVoiceprintFullHint
                    : null,
                value: profiles.length >= VoiceprintStore.maxProfiles
                    ? Text(l10n.speechVoiceprintFull)
                    : null,
                // 到 5 位就置灰：任务要求"添加第 6 位"必须失败，界面上先不给入口。
                onTap: profiles.length >= VoiceprintStore.maxProfiles
                    ? null
                    : () => unawaited(Navigator.of(context).push(
                          MaterialPageRoute<void>(builder: (_) => const VoiceprintEnrollPage()),
                        )),
              ),
            ],
          ),
          // 诊断入口放在最下面：它是给调阈值用的，不是日常操作。
          SettingsSection(
            children: [
              SettingsTile(
                key: const ValueKey('voiceprint-diagnostics'),
                title: l10n.speechVoiceprintDiagnostics,
                subtitle: l10n.speechVoiceprintDiagRowHint,
                onTap: () => unawaited(Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const VoiceprintDiagnosticsPage()),
                )),
              ),
            ],
          ),
        ],
      ],
    );
  }

  static String _name(VoiceProfile p, int index) => p.label.isNotEmpty ? p.label : '#${index + 1}';

  static String _sourceLabel(L10n l10n, VoiceProfileSource source) => switch (source) {
    VoiceProfileSource.call => l10n.speechVoiceprintSourceCall,
    VoiceProfileSource.wake => l10n.speechVoiceprintSourceWake,
    VoiceProfileSource.raw => l10n.speechVoiceprintSourceCall,
    VoiceProfileSource.unprocessed => l10n.speechVoiceprintSourceUnprocessed,
  };

  static String _shortDate(DateTime at) {
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return at.year == now.year
        ? '${two(at.month)}-${two(at.day)}'
        : '${at.year}-${two(at.month)}-${two(at.day)}';
  }

  Future<void> _open(BuildContext context, WidgetRef ref, VoiceProfile profile) async {
    final l10n = context.l10n;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SettingsTile(
              title: l10n.speechVoiceprintRename,
              onTap: () {
                Navigator.of(sheet).pop();
                unawaited(_rename(context, ref, profile));
              },
            ),
            SettingsTile(
              title: l10n.speechVoiceprintDelete,
              danger: true,
              onTap: () {
                Navigator.of(sheet).pop();
                unawaited(_delete(context, ref, profile));
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _rename(BuildContext context, WidgetRef ref, VoiceProfile profile) async {
    final l10n = context.l10n;
    final controller = TextEditingController(text: profile.label);
    final next = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(l10n.speechVoiceprintRename),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(hintText: l10n.speechVoiceprintProfiles),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialog).pop(), child: Text(l10n.speechVoiceprintCancel)),
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(controller.text.trim()),
            child: Text(l10n.speechVoiceprintAdd),
          ),
        ],
      ),
    );
    controller.dispose();
    if (next == null) return;
    await ref.read(voiceprintProfilesProvider.notifier).rename(profile.id, next);
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, VoiceProfile profile) async {
    final l10n = context.l10n;
    final yes = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(l10n.speechVoiceprintDelete),
        content: Text(l10n.speechVoiceprintDeleteConfirm),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialog).pop(false), child: Text(l10n.speechVoiceprintCancel)),
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: Text(l10n.speechVoiceprintDelete),
          ),
        ],
      ),
    );
    if (yes != true) return;
    // 删除后白名单立即变短；判定侧的 configure 下发（门控域 MIC-97）读同一份
    // provider，模板清空后按 R4 回落直通。
    await ref.read(voiceprintProfilesProvider.notifier).remove(profile.id);
  }
}
