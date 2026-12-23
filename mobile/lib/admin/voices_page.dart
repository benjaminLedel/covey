/// One voice (web/src/pages/VoicePage.tsx and voices/VoiceFlow.tsx): the head
/// that says where it stands, the six steps, what people changed and what an
/// agent gets. Without an id it is the way to a new voice.
library;

import 'package:flutter/material.dart';

import '../api.dart';
import '../i18n.dart';
import '../icons.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'kit.dart';
import 'voices.dart';
import 'voices_model.dart';
import 'voices_steps.dart';

enum VoiceTab { flow, corrections, tone }

enum VoiceStepTab { purpose, source, material, tone, preview, release }

class VoicePage extends StatefulWidget {
  const VoicePage(this.admin, {super.key, this.id, this.step});

  final Admin admin;
  final String? id;
  final String? step;

  @override
  State<VoicePage> createState() => _VoicePageState();
}

class _VoicePageState extends State<VoicePage> {
  late String? _id = widget.id;
  late final bool _isNew = widget.id == null;
  late String? _step = widget.step;
  VoiceTab _tab = VoiceTab.flow;
  VoiceJson? _voice;
  List<VoiceJson> _pairs = const [];
  bool _model = false;
  bool _previewed = false;
  String _error = '';
  bool _busy = false;

  // What a new voice will be created with.
  final _name = TextEditingController();
  final _language = TextEditingController(text: 'de');
  String _purpose = '';
  String _source = '';

  Admin get admin => widget.admin;
  CoveyApi get api => admin.api;
  bool get may => canEditVoices(admin.me.role);

  @override
  void initState() {
    super.initState();
    _load();
    _assist();
  }

  @override
  void dispose() {
    _name.dispose();
    _language.dispose();
    super.dispose();
  }

  Future<void> _assist() async {
    try {
      final a = voiceMap(await api.get('/assist/status'));
      if (mounted) setState(() => _model = a['available'] == true);
    } on ApiException {
      // No model: the steps say so.
    }
  }

  Future<void> _load() async {
    final id = _id;
    if (id == null) return;
    try {
      final v = voiceMap(await api.get('/voices/$id'));
      var pairs = _pairs;
      try {
        pairs = voiceList(await api.get('/voices/$id/corrections'));
      } on ApiException {
        // The voice stands without them.
      }
      if (mounted) {
        setState(() {
          _voice = v;
          _pairs = pairs;
          _error = '';
        });
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  /// Writes, reads again, and hands back what went wrong.
  Future<String?> _write(Future<dynamic> Function() act) async {
    setState(() => _busy = true);
    String? failed;
    try {
      await act();
    } on ApiException catch (e) {
      failed = e.message;
    }
    await _load();
    if (mounted) setState(() => _busy = false);
    return failed;
  }

  Future<void> _act(Future<dynamic> Function() act) async {
    final failed = await _write(act);
    if (mounted && failed != null) setState(() => _error = failed);
  }

  Future<void> _create() async {
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final v = voiceMap(
        await api.post('/voices', {'name': _name.text, 'language': _language.text, 'purpose': _purpose}),
      );
      _id = voiceStr(v['id']);
      _step = 'material';
      await _load();
    } on ApiException catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _delete() async {
    final yes = await confirmDanger(
      context,
      title: context.t('voices.delete'),
      text: voiceStr(_voice?['name']),
      yes: context.t('voices.delete'),
    );
    if (!yes) return;
    try {
      await api.delete('/voices/$_id');
      if (mounted) Navigator.of(context).pop();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final v = _voice;
    return AdminPage(
      title: v == null ? t('voices.flow.newTitle') : voiceStr(v['name']),
      error: _error.isEmpty ? null : _error,
      loading: _id != null && v == null,
      onRefresh: _load,
      actions: [
        if (v != null && may)
          IconButton(
            key: const ValueKey('voice-delete'),
            tooltip: t('voices.delete'),
            icon: Icon(AppIcons.delete.of(context)),
            onPressed: _delete,
          ),
      ],
      children: [
        if (v != null) ...[
          SheetHint('${voiceStr(v['language']).isEmpty ? '' : '${v['language']} · '}${voiceMeta(context, v)}'),
          if (!_isNew) ...[
            _usedBy(context, v),
            CapsuleTabs<VoiceTab>(
              name: 'voice-tab',
              selected: _tab,
              onSelect: (x) => setState(() => _tab = x),
              tabs: [for (final x in VoiceTab.values) (x, t('voices.tab.${x.name}'))],
            ),
          ],
        ],
        if (v != null || _id == null)
          if (_tab == VoiceTab.flow)
            ..._flow(context)
          else if (_tab == VoiceTab.corrections)
            _corrections(context)
          else
            ..._gets(context, v!),
      ],
    );
  }

  Widget _usedBy(BuildContext context, VoiceJson v) {
    final t = context.t;
    final uses = voiceList(v['used_by']);
    return SheetCard(
      title: t('voices.occ.usedByTitle'),
      children: [
        if (uses.isEmpty) SheetHint(t('voices.occ.usedByNone')),
        SheetRows([
          for (final u in uses)
            SheetLine(
              title: u['holder'] == 'org' ? t('voices.occ.holder.org') : voiceStr(u['name']),
              small: [
                t('voices.occ.occasion.${u['occasion']}'),
                if (u['holder'] != 'org') t('voices.occ.holder.${u['holder']}'),
              ].join(' · '),
            ),
        ]),
      ],
    );
  }

  List<Widget> _flow(BuildContext context) {
    final t = context.t;
    final v = _voice;
    final steps = flowSteps(
      name: v == null ? _name.text : voiceStr(v['name']),
      purpose: v == null ? _purpose : voiceStr(v['purpose']),
      source: v == null ? _source : (_isNew && _source.isNotEmpty ? _source : voiceStr(v['source'])),
      voice: v,
      previewed: _previewed,
    );
    final at = _isNew
        ? (_id != null && v == null ? 'material' : stepperStep(steps, _step, created: _id != null))
        : (_step ?? currentStep(steps));
    final i = voiceStepKeys.indexOf(at);
    final step = steps[i];
    final blocker = blockerFor(steps, at);
    final creates = _isNew && at == 'source' && blocker == 'create';
    final last = at == 'release';
    bool canPick(String k) {
      if (!_isNew) return true;
      if (_id != null && (k == 'purpose' || k == 'source')) return false;
      return voiceStepKeys.indexOf(k) <= i || reachable(steps, k, created: _id != null);
    }

    final done = steps.where((s) => shownStatus(steps, s.key) == 'done').length;
    final hint = switch (at) {
      'purpose' => t('voices.flow.purposeLead'),
      'tone' => t('chatTone.hintVoice'),
      'preview' => t('voices.flow.previewLead'),
      _ => null,
    };
    final body = StepBody(
      admin: admin,
      at: at,
      voice: v,
      isNew: _isNew,
      editable: may,
      model: _model,
      blocked: step.status == 'blocked',
      name: _name,
      language: _language,
      purpose: v == null ? _purpose : voiceStr(v['purpose']),
      source: _source,
      busy: _busy,
      onPurpose: (p) {
        if (v == null) {
          setState(() => _purpose = p);
        } else {
          _act(() => api.patch('/voices/$_id', {'purpose': p}));
        }
      },
      onSource: (s) => setState(() => _source = s),
      onNameChanged: () => setState(() {}),
      onHeard: () => setState(() => _previewed = true),
      write: _write,
    );
    return [
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: SheetHint(t('voices.flow.progress', args: {'done': done, 'total': steps.length})),
      ),
      CapsuleTabs<VoiceStepTab>(
        name: 'voice-step',
        small: true,
        selected: VoiceStepTab.values.byName(at),
        onSelect: (x) {
          if (canPick(x.name)) setState(() => _step = x.name);
        },
        tabs: [for (final x in VoiceStepTab.values) (x, '${x.index + 1} ${t('voices.flow.step.${x.name}')}')],
      ),
      SheetCard(
        title: t('voices.flow.step.$at'),
        action: SheetBadge(
          t('voices.flow.status.${shownStatus(steps, at)}'),
          tone: shownStatus(steps, at) == 'blocked' ? context.colors.textWait : null,
        ),
        children: [
          if (!step.required) SheetHint(t('voices.flow.optional')),
          if (hint != null) SheetHint(hint),
          KeyedSubtree(key: ValueKey('body:$at'), child: body),
        ],
      ),
      if (blocker != null && !last && !creates && step.status != 'done') SheetHint(t('voices.flow.block.$blocker')),
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton(
              key: const ValueKey('voice-back'),
              onPressed: i == 0 || (_isNew && _id != null && i <= 2)
                  ? null
                  : () => setState(() => _step = voiceStepKeys[i - 1]),
              child: Text(t('voices.flow.back')),
            ),
            if (!last)
              FilledButton(
                key: const ValueKey('voice-forward'),
                onPressed: _isNew && !(creates ? !_busy : blocker == null)
                    ? null
                    : () {
                        if (creates) {
                          _create();
                        } else {
                          setState(() => _step = voiceStepKeys[i + 1]);
                        }
                      },
                child: Text(creates ? t('voices.flow.createAndContinue') : t('voices.flow.next')),
              ),
            if (_isNew && (last || _id != null))
              OutlinedButton(onPressed: () => Navigator.of(context).pop(), child: Text(t('voices.flow.done'))),
          ],
        ),
      ),
    ];
  }

  Widget _corrections(BuildContext context) {
    final t = context.t;
    return SheetCard(
      title: t('voices.corrections'),
      children: [
        SheetHint(t('voices.correctionsHint')),
        if (_pairs.isEmpty) SheetHint(t('voices.correctionsEmpty')),
        SheetRows([
          for (final c in _pairs)
            SheetLine(
              key: ValueKey('pair:${c['id']}'),
              title: '${t('voices.after')}: ${c['after']}',
              small: [
                '${t('voices.before')}: ${c['before']}',
                t(
                  'voices.correctionFrom',
                  args: {
                    'source': voiceStr(c['action']).isEmpty ? c['source'] : c['action'],
                    'when': voiceStr(c['created_at']).split('T').first,
                  },
                ),
                if (voiceStr(c['agent_slug']).isNotEmpty) voiceStr(c['agent_slug']),
              ].join('\n'),
              trailing: may
                  ? SheetIcon(
                      icon: AppIcons.delete,
                      label: t('voices.delete'),
                      onTap: () async {
                        final yes = await confirmDanger(context, title: t('voices.delete'), yes: t('voices.delete'));
                        if (yes) await _act(() => api.delete('/voices/$_id/corrections/${c['id']}'));
                      },
                    )
                  : null,
            ),
        ]),
      ],
    );
  }

  /// What lands in the prompt, and the measured contrast beside it.
  List<Widget> _gets(BuildContext context, VoiceJson v) {
    final t = context.t;
    final contrast = voiceList(v['contrast']);
    final tone = voiceStr(v['tone']);
    return [
      if (contrast.isNotEmpty)
        SheetCard(
          title: t('voices.contrast'),
          children: [
            SheetHint(t('voices.contrastHint')),
            SheetRows([
              for (final c in contrast)
                SheetLine(
                  title: voiceStr(c['label']).isEmpty ? voiceStr(c['metric']) : voiceStr(c['label']),
                  small: t('voices.contrastValues', args: {'author': c['author'], 'other': c['other']}),
                ),
            ]),
          ],
        ),
      SheetCard(
        title: t('voices.tone'),
        children: [
          if (v['assignable'] == true && tone.trim().isNotEmpty) SheetCode(tone) else SheetHint(t('voices.toneEmpty')),
        ],
      ),
    ];
  }
}
