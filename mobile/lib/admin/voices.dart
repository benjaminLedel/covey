/// The voices (web/src/pages/Voices.tsx): one row per voice with where it
/// stands and what it waits for, then which voice applies to whom.
library;

import 'package:flutter/material.dart';

import '../i18n.dart';
import '../icons.dart';
import '../screens/agent_parts.dart';
import 'kit.dart';
import 'voices_model.dart';
import 'voices_page.dart';
import 'voices_slots.dart';

/// Purpose, source, state and who carries it, in one line.
String voiceMeta(BuildContext context, VoiceJson v) {
  final t = context.t;
  final purpose = voiceStr(v['purpose']);
  final pending = pendingDraft(v);
  final agents = voiceList(v['agents']);
  final drafter = voiceStr(voiceMap(v['drafted_by'])['display_name']);
  return [
    purpose.isEmpty ? t('voices.flow.noPurpose') : t('voices.flow.purpose.$purpose'),
    v['source'] == 'described'
        ? t('voices.flow.describedPill')
        : voiceVersion(v) > 0
        ? t('voices.flow.measured', args: {'version': voiceVersion(v)})
        : t('voices.unbuilt'),
    voiceStr(v['released_at']).isNotEmpty && !pending
        ? t('voices.cardReleased')
        : pending
        ? t('voices.flow.draftWaiting')
        : t('voices.flow.nothingYet'),
    '${t('voices.carriedBy')} '
        '${agents.isEmpty ? t('voices.nobody') : agents.map((a) => a['display_name']).join(', ')}',
    if (drafter.isNotEmpty) t('voices.flow.draftedByShort', args: {'name': drafter}),
  ].join(' · ');
}

class VoicesPage extends StatefulWidget {
  const VoicesPage(this.admin, {super.key});

  final Admin admin;

  @override
  State<VoicesPage> createState() => _VoicesPageState();
}

class _VoicesPageState extends State<VoicesPage> with AdminReads {
  List<VoiceJson> _voices = const [];

  /// Counts the reads, so that the slots read again with the list.
  int _reads = 0;

  @override
  Future<void> read() async {
    final list = voiceList(await widget.admin.api.get('/voices'));
    if (mounted) {
      setState(() {
        _voices = list;
        _reads++;
      });
    }
  }

  Future<void> _open(String? id, {String? step}) async {
    await openAdminPage(context, VoicePage(widget.admin, id: id, step: step));
    if (mounted) await reload();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final may = canEditVoices(widget.admin.me.role);
    return AdminPage(
      title: t('voices.title'),
      intro: t('voices.flow.descShort'),
      error: error,
      loading: loading,
      onRefresh: reload,
      actions: [
        if (may)
          IconButton(
            key: const ValueKey('voice-new'),
            tooltip: t('voices.flow.newVoice'),
            icon: Icon(AppIcons.add.of(context)),
            onPressed: () => _open(null),
          ),
      ],
      children: [
        if (!loading && error == null && _voices.isEmpty)
          SheetCard(
            title: t('voices.empty'),
            children: [
              SheetHint(t('voices.flow.emptyHint')),
              if (may) SheetLink(label: t('voices.flow.newVoice'), quiet: true, onTap: () => _open(null)),
            ],
          ),
        if (_voices.isNotEmpty) ...[
          SheetCard(
            title: t('voices.title'),
            children: [
              SheetRows([for (final v in _voices) _line(context, v, may)]),
            ],
          ),
          OccasionSlots(key: ValueKey(_reads), admin: widget.admin, voices: _voices, onOpen: _open),
        ],
      ],
    );
  }

  SheetLine _line(BuildContext context, VoiceJson v, bool may) {
    final steps = flowSteps(
      name: voiceStr(v['name']),
      purpose: voiceStr(v['purpose']),
      source: voiceStr(v['source']),
      voice: v,
    );
    final action = may ? nextAction(steps) : null;
    final id = voiceStr(v['id']);
    return SheetLine(
      key: ValueKey('voice:$id'),
      title: '${v['name']}${voiceStr(v['language']).isEmpty ? '' : ' (${v['language']})'}',
      small: voiceMeta(context, v),
      below: action == null
          ? null
          : Align(
              alignment: AlignmentDirectional.centerStart,
              child: SheetLink(
                key: ValueKey('voice-next:$id'),
                label: context.t('voices.flow.action.${action.label}'),
                quiet: true,
                onTap: () => _open(id, step: action.step),
              ),
            ),
      onTap: () => _open(id),
    );
  }
}
