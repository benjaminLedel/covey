/// Voices per occasion (web/src/pages/voices/Slots.tsx): the organisation's
/// defaults, who gets what, and one agent's own slots.
library;

import 'package:flutter/material.dart';

import '../api.dart';
import '../i18n.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'kit.dart';
import 'voices_model.dart';
import 'workflows_inspector.dart' show WfChoice, WfField;

class OccasionSlots extends StatefulWidget {
  const OccasionSlots({super.key, required this.admin, required this.voices, required this.onOpen});

  final Admin admin;
  final List<VoiceJson> voices;
  final ValueChanged<String> onOpen;

  @override
  State<OccasionSlots> createState() => _OccasionSlotsState();
}

class _OccasionSlotsState extends State<OccasionSlots> {
  VoiceJson? _org;
  VoiceJson? _table;
  VoiceJson? _agent;
  VoiceJson? _spoken;
  List<VoiceJson> _agents = const [];
  String _agentId = '';
  String _error = '';
  bool _busy = false;

  CoveyApi get api => widget.admin.api;

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<VoiceJson?> _try(String path) async {
    try {
      return voiceMap(await api.get(path));
    } on ApiException {
      // An instance without this part leaves it out.
      return null;
    }
  }

  Future<void> _read() async {
    final id = _agentId;
    final org = await _try('/org/voices');
    final table = await _try('/voices/assignments${id.isEmpty ? '' : '?agent_id=${Uri.encodeQueryComponent(id)}'}');
    final agent = id.isEmpty ? null : await _try('/agents/$id/voices');
    final spoken = id.isEmpty ? null : await _try('/agents/$id/spoken-voice');
    var agents = _agents;
    try {
      agents = voiceList(await api.get('/agents'));
    } on ApiException {
      // Without the list the table stands without a filter.
    }
    if (!mounted || id != _agentId) return;
    setState(() {
      _org = org;
      _table = table;
      _agent = agent;
      _spoken = spoken;
      _agents = agents;
    });
  }

  Future<void> _write(Future<dynamic> Function() act) async {
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await act();
    } on ApiException catch (e) {
      _error = e.message;
    }
    await _read();
    if (mounted) setState(() => _busy = false);
  }

  String _slot(VoiceJson? data, String o) => voiceStr(voiceMap(voiceMap(data?['slots'])[o])['voice_id']);

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final may = canEditVoices(widget.admin.me.role);
    final strings = Strings.of(context);
    final rows = voiceList(_table?['rows']);
    final shownOccasions = switch (_table?['occasions']) {
      final List<Object?> l when l.isNotEmpty => [for (final o in l) '$o'],
      _ => occasions,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_error.isNotEmpty) SheetError(_error),
        if (_org != null)
          SheetCard(
            title: t('voices.occ.orgTitle'),
            children: [
              SheetHint(t('voices.occ.orgHint')),
              for (final o in occasions)
                WfField(
                  t('voices.occ.occasion.$o'),
                  WfChoice(
                    key: ValueKey('org-slot:$o'),
                    value: _slot(_org, o),
                    options: slotOptions(widget.voices, _slot(_org, o), t('voices.occ.notSet')),
                    // Only its own occasion: two people setting two defaults do
                    // not undo each other.
                    onChanged: may && !_busy ? (v) => _write(() => api.patch('/org/voices', {o: v})) : null,
                  ),
                ),
            ],
          ),
        if (_table != null || _agentId.isNotEmpty)
          SheetCard(
            title: t('voices.occ.matrixTitle'),
            children: [
              SheetHint(t('voices.occ.matrixHint')),
              WfField(
                t('voices.occ.matrixFor'),
                WfChoice(
                  key: const ValueKey('matrix-agent'),
                  value: _agentId,
                  options: [
                    ('', t('voices.occ.matrixForNone')),
                    for (final a in _agents)
                      if (a['killed'] != true) (voiceStr(a['id']), voiceStr(a['display_name'])),
                  ],
                  onChanged: (v) {
                    setState(() {
                      _agentId = v;
                      _agent = null;
                      _spoken = null;
                    });
                    _read();
                  },
                ),
              ),
              for (final row in rows) ...[
                const SizedBox(height: 10),
                Text(
                  voiceStr(voiceMap(row['department'])['name']).isEmpty
                      ? t('voices.occ.matrixNoDept')
                      : voiceStr(voiceMap(row['department'])['name']),
                  style: context.type.labelLarge,
                ),
                if (voiceStr(row['audience_note']).isNotEmpty) SheetHint(voiceStr(row['audience_note'])),
                SheetRows([
                  for (final o in shownOccasions) _cell(context, strings, o, voiceMap(voiceMap(row['cells'])[o])),
                ]),
              ],
            ],
          ),
        if (_agent != null) _agentCard(context, strings, may),
      ],
    );
  }

  SheetLine _cell(BuildContext context, Strings strings, String occasion, VoiceJson cell) {
    final id = voiceStr(cell['voice_id']);
    return SheetLine(
      title: id.isEmpty
          ? context.t('voices.occ.level.none')
          : voiceStr(cell['voice']).isEmpty
          ? id
          : voiceStr(cell['voice']),
      small: [context.t('voices.occ.occasion.$occasion'), if (id.isNotEmpty) levelText(strings, cell)].join(' · '),
      onTap: id.isEmpty ? null : () => widget.onOpen(id),
    );
  }

  Widget _agentCard(BuildContext context, Strings strings, bool may) {
    final t = context.t;
    final effective = voiceMap(_agent!['effective']);
    final spoken = voiceMap(_spoken?['spoken']);
    final source = voiceStr(spoken['source']);
    return SheetCard(
      title: t('voices.occ.agentTitle'),
      children: [
        SheetHint(t('voices.occ.agentHint')),
        for (final o in occasions)
          WfField(
            t('voices.occ.occasion.$o'),
            WfChoice(
              key: ValueKey('agent-slot:$o'),
              value: _slot(_agent, o),
              options: slotOptions(widget.voices, _slot(_agent, o), t('voices.occ.notSet')),
              onChanged: may && !_busy
                  ? (v) => _write(
                      () => api.put(
                        '/agents/$_agentId/voices',
                        slotsBody({for (final x in occasions) x: _slot(_agent, x), o: v}),
                      ),
                    )
                  : null,
            ),
            hint: _slot(_agent, o).isNotEmpty || effective[o] == null
                ? t('voices.occ.occasionHint.$o')
                : voiceStr(voiceMap(effective[o])['voice_id']).isEmpty
                ? t('voices.occ.fallsBackNone')
                : t(
                    'voices.occ.fallsBack',
                    args: {
                      'voice': voiceMap(effective[o])['voice'],
                      'level': levelText(strings, voiceMap(effective[o])),
                    },
                  ),
          ),
        if (_spoken?['provider'] == true)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: SheetHint(
              '${t('voiceSpeech.agentSpoken', args: {'voice': voiceStr(spoken['name']).isEmpty ? t('voiceSpeech.providerDefaultVoice') : (voiceStr(spoken['display_name']).isEmpty ? spoken['name'] : spoken['display_name'])})} '
              '(${source == 'voice'
                  ? t('voiceSpeech.sourceVoice', args: {'name': voiceMap(_spoken?['voice'])['name']})
                  : source == 'assigned'
                  ? t('voiceSpeech.sourceAssigned')
                  : t('voiceSpeech.sourceDefault')})',
            ),
          ),
        if (!may) SheetHint(t('voices.occ.readOnly')),
      ],
    );
  }
}
