import 'dart:convert';

import 'package:flutter/material.dart';

import '../i18n.dart';
import '../screens/agent_parts.dart';
import 'kit.dart';
import 'members_parts.dart';

/// Language and voice: the tone in the team chat, the speech provider calls
/// speak through, and the voices agents write in by default.
class OrganisationVoice extends StatelessWidget {
  const OrganisationVoice(this.admin, {super.key, required this.teamOn});

  final Admin admin;
  final bool teamOn;

  @override
  Widget build(BuildContext context) {
    final api = admin.api;
    final writes = admin.me.isOrgAdmin || admin.me.role == 'agent_owner';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (teamOn)
          Loaded<Object?>(
            read: () => optional(() => api.get('/org/chat-tone')),
            builder: (context, tone, reload) => tone == null
                ? const SizedBox.shrink()
                : _Tone(
                    key: ValueKey(jsonEncode(tone)),
                    admin: admin,
                    tone: object(tone),
                    editable: writes,
                    reload: reload,
                  ),
          ),
        if (writes)
          Loaded<({Object? provider, Object? voices})>(
            read: () async => (
              provider: await optional(() => api.get('/org/voice-provider')),
              voices: await optional(() => api.get('/org/voice-provider/voices')),
            ),
            builder: (context, d, reload) => d.provider == null
                ? const SizedBox.shrink()
                : _Provider(
                    key: ValueKey(jsonEncode(d.provider)),
                    admin: admin,
                    value: object(d.provider),
                    list: object(d.voices),
                    reload: reload,
                  ),
          ),
        Loaded<({Object? org, Object? voices})>(
          read: () async =>
              (org: await optional(() => api.get('/org/voices')), voices: await optional(() => api.get('/voices'))),
          builder: (context, d, reload) => d.org == null || d.voices == null
              ? const SizedBox.shrink()
              : _Defaults(
                  admin: admin,
                  slots: object(object(d.org)['slots']),
                  voices: rows(d.voices),
                  editable: writes,
                  reload: reload,
                ),
        ),
      ],
    );
  }
}

class _Tone extends StatefulWidget {
  const _Tone({super.key, required this.admin, required this.tone, required this.editable, required this.reload});

  final Admin admin;
  final Map<String, dynamic> tone;
  final bool editable;
  final Future<void> Function() reload;

  @override
  State<_Tone> createState() => _ToneState();
}

class _ToneState extends State<_Tone> with Acting {
  late final Map<String, String> _draft = {
    for (final k in ['address', 'tone', 'emoji']) k: str(widget.tone[k]),
  };
  late final _note = TextEditingController(text: str(widget.tone['note']));
  bool _saved = false;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Widget _select(String key, String label, List<(String, String)> items) => AdminSelect<String>(
    label: label,
    value: _draft[key]!,
    items: [('', context.t('chatTone.unset')), ...items],
    onChanged: widget.editable
        ? (v) => setState(() {
            _draft[key] = v;
            _saved = false;
          })
        : null,
  );

  Future<void> _save() async {
    final ok = await act(() => widget.admin.api.patch('/org/chat-tone', {..._draft, 'note': _note.text}));
    if (!ok || !mounted) return;
    setState(() => _saved = true);
    await widget.reload();
  }

  @override
  Widget build(BuildContext context) => SheetCard(
    title: context.t('chatTone.orgTitle'),
    children: [
      SheetHint(context.t('chatTone.hintOrg')),
      _select('address', context.t('chatTone.address'), [
        ('du', context.t('chatTone.address_du')),
        ('sie', context.t('chatTone.address_sie')),
        ('auto', context.t('chatTone.address_auto')),
      ]),
      _select('tone', context.t('chatTone.tone'), [
        ('casual', context.t('chatTone.tone_casual')),
        ('matter_of_fact', context.t('chatTone.tone_matter_of_fact')),
        ('formal', context.t('chatTone.tone_formal')),
      ]),
      _select('emoji', context.t('chatTone.emoji'), [
        ('never', context.t('chatTone.emoji_never')),
        ('sparingly', context.t('chatTone.emoji_sparingly')),
        ('freely', context.t('chatTone.emoji_freely')),
      ]),
      AdminInput(
        label: context.t('chatTone.note'),
        controller: _note,
        hint: context.t('chatTone.notePlaceholder'),
        readOnly: !widget.editable,
        maxLength: 300,
        onChanged: (_) => setState(() => _saved = false),
      ),
      if (_saved) SheetHint(context.t('chatTone.saved')),
      failureLine,
      if (widget.editable) MainButton(label: context.t('chatTone.save'), onPressed: busy ? null : _save),
    ],
  );
}

/// The speech server calls speak through. Its key goes to the organisation's
/// secrets and never comes back.
class _Provider extends StatefulWidget {
  const _Provider({super.key, required this.admin, required this.value, required this.list, required this.reload});

  final Admin admin;
  final Map<String, dynamic> value;
  final Map<String, dynamic> list;
  final Future<void> Function() reload;

  @override
  State<_Provider> createState() => _ProviderState();
}

class _ProviderState extends State<_Provider> with Acting {
  late final _base = TextEditingController(text: str(widget.value['base_url']));
  late final _model = TextEditingController(text: str(widget.value['model']));
  late final _voice = TextEditingController(text: str(widget.value['voice']));
  late final _recognition = TextEditingController(text: str(widget.value['transcribe_model']));
  final _key = TextEditingController();
  late bool _transcribe = widget.value['transcribe'] == true;
  bool _saved = false;
  Map<String, dynamic>? _test;

  @override
  void dispose() {
    for (final c in [_base, _model, _voice, _recognition, _key]) {
      c.dispose();
    }
    super.dispose();
  }

  /// [key]: null keeps the stored one, '' removes it.
  Future<void> _save({String? key}) async {
    final ok = await act(
      () => widget.admin.api.patch('/org/voice-provider', {
        'base_url': _base.text.trim(),
        'model': _model.text.trim(),
        'voice': _voice.text.trim(),
        'transcribe': _transcribe,
        'transcribe_model': _recognition.text.trim(),
        'key': ?key,
      }),
    );
    if (!ok || !mounted) return;
    _key.clear();
    setState(() => _saved = true);
    await widget.reload();
  }

  Future<void> _removeKey() async {
    final yes = await confirmDanger(
      context,
      title: context.t('voiceProvider.removeKey'),
      yes: context.t('voiceProvider.removeKey'),
    );
    if (yes && mounted) await _save(key: '');
  }

  Future<void> _runTest() async {
    setState(() => _test = null);
    await act(() async {
      final r = object(await widget.admin.api.post('/org/voice-provider/test', {}));
      if (mounted) setState(() => _test = r);
    });
  }

  @override
  Widget build(BuildContext context) {
    final effective = object(widget.value['effective']);
    final url = str(effective['base_url']);
    final voices = rows(widget.list['voices'])
      ..sort((a, b) => '${a['language']} ${a['display_name']}'.compareTo('${b['language']} ${b['display_name']}'));
    final listed = widget.list['listed'] == true && voices.isNotEmpty;
    final test = _test;
    return SheetCard(
      title: context.t('voiceProvider.title'),
      children: [
        SheetHint(context.t('voiceProvider.hint')),
        const SizedBox(height: 8),
        SheetHint(switch (str(effective['source'])) {
          'own' => context.t('voiceProvider.inUseOwn', args: {'url': url}),
          'educa' => context.t('voiceProvider.inUseEduca', args: {'url': url}),
          _ => context.t('voiceProvider.inUseNone'),
        }),
        AdminInput(label: context.t('voiceProvider.baseUrl'), controller: _base, hint: 'https://speech.example.org'),
        AdminInput(label: context.t('voiceProvider.model'), controller: _model, maxLength: 100),
        if (listed)
          AdminSelect<String>(
            label: context.t('voiceProvider.voice'),
            value: _voice.text,
            items: [
              ('', context.t('voiceProvider.voiceDefault')),
              for (final v in voices)
                (str(v['name']), [str(v['display_name']), str(v['language'])].where((s) => s.isNotEmpty).join(' · ')),
            ],
            onChanged: (v) => setState(() => _voice.text = v),
          )
        else
          AdminInput(
            label: context.t('voiceProvider.voice'),
            controller: _voice,
            hint: context.t('voiceProvider.voiceDefault'),
            maxLength: 100,
          ),
        AdminInput(
          label: context.t('voiceProvider.key'),
          controller: _key,
          obscure: true,
          hint: widget.value['key_set'] == true
              ? context.t('voiceProvider.keySet')
              : context.t('voiceProvider.keyNone'),
        ),
        AdminSwitch(
          title: context.t('voiceProvider.transcribe'),
          text: context.t('voiceProvider.transcribeHint'),
          value: _transcribe,
          onChanged: (v) => setState(() => _transcribe = v),
        ),
        if (_transcribe)
          AdminInput(
            label: context.t('voiceProvider.transcribeModel'),
            controller: _recognition,
            hint: 'whisper-1',
            maxLength: 100,
          ),
        if (_saved) SheetHint(context.t('voiceProvider.saved')),
        failureLine,
        if (test != null)
          test['ok'] == true
              ? SheetHint(context.t('voiceProvider.testOk', args: {'ms': numOf(test['ms'])}))
              : SheetError(context.t('voiceProvider.testFailed', args: {'error': str(test['error'])})),
        MainButton(
          label: context.t('voiceProvider.save'),
          onPressed: busy ? null : () => _save(key: _key.text.isEmpty ? null : _key.text),
        ),
        if (str(effective['source']) != 'none')
          SheetLink(label: context.t('voiceProvider.test'), quiet: true, onTap: busy ? null : _runTest),
        if (widget.value['key_set'] == true && str(widget.value['base_url']).isNotEmpty)
          SheetLink(
            label: context.t('voiceProvider.removeKey'),
            quiet: true,
            danger: true,
            onTap: busy ? null : _removeKey,
          ),
      ],
    );
  }
}

class _Defaults extends StatefulWidget {
  const _Defaults({
    required this.admin,
    required this.slots,
    required this.voices,
    required this.editable,
    required this.reload,
  });

  final Admin admin;
  final Map<String, dynamic> slots;
  final List<Map<String, dynamic>> voices;
  final bool editable;
  final Future<void> Function() reload;

  @override
  State<_Defaults> createState() => _DefaultsState();
}

class _DefaultsState extends State<_Defaults> with Acting {
  /// As the server's Voice.Assignable: released or built.
  static bool _assignable(Map<String, dynamic> v) => v['source'] == 'described'
      ? str(v['released_card']).isNotEmpty && (v['exemplars'] as List? ?? const []).isNotEmpty
      : numOf(v['version']) > 0 && object(object(v['profile'])['bands']).isNotEmpty;

  Future<void> _set(String occasion, String id) async {
    final ok = await act(() => widget.admin.api.patch('/org/voices', {occasion: id}));
    if (ok) await widget.reload();
  }

  @override
  Widget build(BuildContext context) => SheetCard(
    title: context.t('voices.occ.orgTitle'),
    children: [
      SheetHint(context.t('voices.occ.orgHint')),
      for (final (occasion, label) in [
        ('chat', context.t('voices.occ.occasion.chat')),
        ('customers', context.t('voices.occ.occasion.customers')),
        ('publications', context.t('voices.occ.occasion.publications')),
      ])
        AdminSelect<String>(
          key: ValueKey('slot:$occasion'),
          label: label,
          value: str(object(widget.slots[occasion])['voice_id']),
          items: [
            ('', context.t('voices.occ.notSet')),
            for (final v in widget.voices)
              if (_assignable(v) || v['id'] == object(widget.slots[occasion])['voice_id'])
                (
                  str(v['id']),
                  str(v['language']).isEmpty ? str(v['name']) : '${str(v['name'])} (${str(v['language'])})',
                ),
          ],
          onChanged: widget.editable && !busy ? (id) => _set(occasion, id) : null,
        ),
      failureLine,
    ],
  );
}
