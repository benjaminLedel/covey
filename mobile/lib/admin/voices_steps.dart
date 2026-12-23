/// The body of each of the six steps to a voice (voices/VoiceFlow.tsx).
library;

import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../api.dart';
import '../chat_text.dart';
import '../i18n.dart';
import '../icons.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'kit.dart';
import 'voices_model.dart';
import 'voices_speech.dart';
import 'workflows_inspector.dart' show WfChoice, WfField;

/// Below this a text counts, but shapes no band of its own.
const _usableWords = 150;

/// The texts chosen for the corpus, as name and prose. Swapped in tests.
Future<List<(String, String)>> Function() pickVoiceTexts = () async {
  final files = await FilePicker.pickFiles(
    type: FileType.custom,
    allowedExtensions: const ['md', 'txt', 'markdown', 'html'],
  );
  return [for (final f in files) (f.name, utf8.decode(await f.readAsBytes(), allowMalformed: true))];
};

typedef VoiceWrite = Future<String?> Function(Future<dynamic> Function());

class StepBody extends StatelessWidget {
  const StepBody({
    super.key,
    required this.admin,
    required this.at,
    required this.voice,
    required this.isNew,
    required this.editable,
    required this.model,
    required this.blocked,
    required this.name,
    required this.language,
    required this.purpose,
    required this.source,
    required this.busy,
    required this.onPurpose,
    required this.onSource,
    required this.onNameChanged,
    required this.onHeard,
    required this.write,
  });

  final Admin admin;
  final String at, purpose, source;
  final VoiceJson? voice;
  final bool isNew, editable, model, blocked, busy;
  final TextEditingController name, language;
  final ValueChanged<String> onPurpose, onSource;
  final VoidCallback onNameChanged, onHeard;
  final VoiceWrite write;

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final v = voice;
    if (at == 'purpose') {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (isNew) ...[
            WfField(
              t('voices.name'),
              TextField(
                key: const ValueKey('voice-name'),
                controller: name,
                enabled: v == null,
                decoration: sheetField(context, t('voices.namePlaceholder')),
                onChanged: (_) => onNameChanged(),
              ),
            ),
            WfField(
              t('voices.language'),
              TextField(
                key: const ValueKey('voice-language'),
                controller: language,
                enabled: v == null,
                decoration: sheetField(context, ''),
              ),
            ),
          ],
          for (final p in voicePurposes)
            _Choice(
              key: ValueKey('purpose:$p'),
              selected: purpose == p,
              title: t('voices.flow.purpose.$p'),
              small: t('voices.flow.purposeHint.$p'),
              onTap: editable && !busy && !(isNew && v != null) ? () => onPurpose(p) : null,
            ),
        ],
      );
    }
    final chat = _chatSource(context);
    if (at == 'source') {
      if (!isNew && v != null) {
        final drafter = voiceStr(voiceMap(v['drafted_by'])['display_name']);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              v['source'] == 'described'
                  ? t('voices.flow.isDescribed')
                  : t('voices.flow.isMeasured', args: {'documents': v['documents'], 'words': v['words']}),
            ),
            if (drafter.isNotEmpty) SheetHint('${t('voices.flow.draftedBy')} $drafter'),
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final s in const ['texts', 'described', 'chat'])
            _Choice(
              key: ValueKey('source:$s'),
              selected: source == s,
              title: t('voices.flow.source.$s'),
              small: t('voices.flow.sourceHint.$s'),
              onTap: () => onSource(s),
            ),
          if (source == 'chat') chat,
        ],
      );
    }
    if (isNew && source == 'chat') return chat;
    if (v == null) return SheetHint(t('common.loading'));
    final id = voiceStr(v['id']);
    final described = isNew && source.isNotEmpty ? source == 'described' : v['source'] == 'described';
    switch (at) {
      case 'material':
        if (!described) return TextsMaterial(admin: admin, voice: v, editable: editable, write: write);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DescriptionMaterial(voice: v, editable: editable, model: model, write: write, admin: admin),
            if (!isNew)
              Material(
                color: Colors.transparent,
                child: ExpansionTile(
                  title: Text(t('voices.flow.measureIt'), style: context.type.labelLarge),
                  tilePadding: EdgeInsets.zero,
                  shape: const Border(),
                  collapsedShape: const Border(),
                  children: [
                    SheetHint(t('voices.flow.measureItHint')),
                    TextsMaterial(admin: admin, voice: v, editable: editable, write: write),
                  ],
                ),
              ),
          ],
        );
      case 'tone':
        final own = voiceMap(v['chat_tone']);
        final suggested = voiceMap(v['suggested_chat_tone']);
        final hasOwn = own.values.any((x) => voiceStr(x).isNotEmpty);
        final hasSuggested = suggested.values.any((x) => voiceStr(x).isNotEmpty);
        final value = hasOwn
            ? own
            : hasSuggested
            ? suggested
            : <String, Object?>{};
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!hasOwn && hasSuggested) SheetHint(t('voices.flow.toneSuggested')),
            ChatToneForm(
              key: ValueKey('tone:${jsonEncode(value)}'),
              value: value,
              editable: editable,
              onSave: (body) => write(() => admin.api.put('/voices/$id/chat-tone', body)),
            ),
            const SizedBox(height: 16),
            Text(t('voiceSpeech.title'), style: context.type.titleSmall),
            SheetHint(t('voiceSpeech.hint')),
            SpeechForm(
              key: ValueKey('speech:${jsonEncode(v['speech'])}'),
              api: admin.api,
              value: voiceMap(v['speech']),
              name: voiceStr(v['name']),
              editable: editable,
              onSave: (body) => write(() => admin.api.put('/voices/$id/speech', body)),
            ),
          ],
        );
      case 'preview':
        return blocked
            ? SheetHint(t('voices.flow.block.nothingToHear'))
            : PreviewStep(admin: admin, voice: v, editable: editable, model: model, onHeard: onHeard);
      default:
        return ReleaseStep(admin: admin, voice: v, editable: editable, model: model, onHeard: onHeard, write: write);
    }
  }

  Widget _chatSource(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const SizedBox(height: 8),
      Text(context.t('voices.flow.chat.how')),
      SheetCode(context.t('voices.flow.chat.example')),
      SheetHint(context.t('voices.flow.chat.after')),
    ],
  );
}

class _Choice extends StatelessWidget {
  const _Choice({super.key, required this.selected, required this.title, required this.small, required this.onTap});

  final bool selected;
  final String title, small;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    selected: selected,
    button: true,
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            Icon(
              (selected ? AppIcons.picked : AppIcons.unpicked).of(context),
              size: 20,
              color: selected ? context.colors.textPrimary : context.colors.textMuted,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: context.type.bodyMedium),
                  SheetHint(small),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class TextsMaterial extends StatefulWidget {
  const TextsMaterial({
    super.key,
    required this.admin,
    required this.voice,
    required this.editable,
    required this.write,
  });

  final Admin admin;
  final VoiceJson voice;
  final bool editable;
  final VoiceWrite write;

  @override
  State<TextsMaterial> createState() => _TextsMaterialState();
}

class _TextsMaterialState extends State<TextsMaterial> {
  final _name = TextEditingController();
  final _body = TextEditingController();
  String _kind = 'author';
  String _error = '';
  bool _busy = false;
  bool _building = false;

  String get _path => '/voices/${widget.voice['id']}';

  @override
  void dispose() {
    _name.dispose();
    _body.dispose();
    super.dispose();
  }

  Future<bool> _do(Future<dynamic> Function() act) async {
    setState(() {
      _busy = true;
      _error = '';
    });
    final failed = await widget.write(act);
    if (mounted) {
      setState(() {
        _busy = false;
        _error = failed ?? '';
      });
    }
    return failed == null;
  }

  Future<void> _add(String name, String body) =>
      _do(() => widget.admin.api.post('$_path/documents', {'name': name, 'body': body, 'kind': _kind}));

  Future<void> _files() async {
    // Read here and sent as text: the server measures what it gets.
    for (final (name, body) in await pickVoiceTexts()) {
      if (!mounted) return;
      await _add(name, body);
      if (_error.isNotEmpty) return;
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final v = widget.voice;
    final docs = voiceList(v['corpus']);
    final checks = [
      for (final c in voiceList(v['checks']))
        if (c['code'] != 'no_texts') c,
    ];
    final name = _name.text.trim(), body = _body.text.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final c in checks)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              t(
                'voices.flow.check.${c['code']}',
                args: {
                  'n': c['n'] ?? 0,
                  'words': _usableWords,
                  'docs': (c['docs'] as List? ?? const []).join(', '),
                  'detail': voiceStr(c['detail']).isEmpty
                      ? ''
                      : c['code'] == 'register'
                      ? t('voices.flow.register.${c['detail']}')
                      : c['detail'],
                  'lang': voiceStr(c['detail']),
                },
              ),
              style: context.type.bodySmall?.copyWith(
                color: c['level'] == 'block'
                    ? context.colors.textDanger
                    : c['level'] == 'warn'
                    ? context.colors.textWait
                    : context.colors.textSecondary,
              ),
            ),
          ),
        SheetRows([
          for (final d in docs)
            SheetLine(
              key: ValueKey('doc:${d['id']}'),
              title: voiceStr(d['name']),
              small: [
                t('voices.documentWords', args: {'words': d['words']}),
                if (d['kind'] == 'reference') t('voices.reference'),
                if (d['kind'] == 'author' && (d['words'] as num? ?? 0) < _usableWords) t('voices.flow.noBand'),
              ].join(' · '),
              trailing: widget.editable
                  ? SheetIcon(
                      icon: AppIcons.delete,
                      label: t('voices.delete'),
                      onTap: () async {
                        final yes = await confirmDanger(
                          context,
                          title: t('voices.delete'),
                          text: voiceStr(d['name']),
                          yes: t('voices.delete'),
                        );
                        if (yes) await _do(() => widget.admin.api.delete('$_path/documents/${d['id']}'));
                      },
                    )
                  : null,
            ),
        ]),
        if (widget.editable) ...[
          WfField(
            t('voices.flow.kind'),
            WfChoice(
              key: const ValueKey('doc-kind'),
              value: _kind,
              options: [('author', t('voices.kindAuthor')), ('reference', t('voices.kindReference'))],
              onChanged: (k) => setState(() => _kind = k),
            ),
          ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: SheetLink(
              key: const ValueKey('doc-files'),
              label: t('voices.flow.chooseFiles'),
              quiet: true,
              onTap: _busy ? null : _files,
            ),
          ),
          SheetHint(t('voices.flow.orPaste')),
          const SizedBox(height: 6),
          TextField(
            key: const ValueKey('doc-name'),
            controller: _name,
            decoration: sheetField(context, t('voices.documentName')),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 6),
          TextField(
            key: const ValueKey('doc-body'),
            controller: _body,
            minLines: 4,
            maxLines: 10,
            decoration: sheetField(context, t('voices.documentBody')),
            onChanged: (_) => setState(() {}),
          ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: SheetLink(
              key: const ValueKey('doc-add'),
              label: t('voices.addDocument'),
              quiet: true,
              onTap: _busy || name.isEmpty || body.isEmpty
                  ? null
                  : () async {
                      await _add(_name.text, _body.text);
                      if (mounted && _error.isEmpty) {
                        setState(() {
                          _name.clear();
                          _body.clear();
                        });
                      }
                    },
            ),
          ),
          SheetHint(t('voices.flow.corpusRule')),
          const SizedBox(height: 8),
          FilledButton(
            key: const ValueKey('voice-build'),
            onPressed: _busy || !docs.any((d) => d['kind'] == 'author')
                ? null
                : () async {
                    setState(() => _building = true);
                    await _do(() => widget.admin.api.post('$_path/build', const {}));
                    if (mounted) setState(() => _building = false);
                  },
            child: Text(
              _building
                  ? t('voices.building')
                  : voiceVersion(v) > 0
                  ? t('voices.flow.rebuild')
                  : t('voices.build'),
            ),
          ),
          SheetHint(t('voices.flow.buildCost')),
        ],
        if (_error.isNotEmpty) SheetError(_error),
        for (final n in (v['notes'] as List? ?? const [])) SheetHint('$n'),
      ],
    );
  }
}

class DescriptionMaterial extends StatefulWidget {
  const DescriptionMaterial({
    super.key,
    required this.admin,
    required this.voice,
    required this.editable,
    required this.model,
    required this.write,
  });

  final Admin admin;
  final VoiceJson voice;
  final bool editable, model;
  final VoiceWrite write;

  @override
  State<DescriptionMaterial> createState() => _DescriptionMaterialState();
}

class _DescriptionMaterialState extends State<DescriptionMaterial> {
  late final _text = TextEditingController(text: voiceStr(widget.voice['description']));
  bool _busy = false;
  String _error = '';

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _write() async {
    setState(() {
      _busy = true;
      _error = '';
    });
    final v = widget.voice;
    final failed = await widget.write(
      () =>
          widget.admin.api.post('/voices/${v['id']}/describe', {'description': _text.text, 'language': v['language']}),
    );
    if (mounted) {
      setState(() {
        _busy = false;
        _error = failed ?? '';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final v = widget.voice;
    final written =
        voiceStr(v['card']).trim().isNotEmpty ||
        (v['draft_exemplars'] as List? ?? const []).isNotEmpty ||
        (v['exemplars'] as List? ?? const []).isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(t('voices.flow.describe.lead')),
        for (final k in const ['open', 'facts', 'sentences', 'never', 'address'])
          SheetHint('· ${t('voices.flow.describe.ask.$k')}'),
        WfField(
          t('voices.flow.describe.label'),
          TextField(
            key: const ValueKey('voice-description'),
            controller: _text,
            readOnly: !widget.editable,
            minLines: 5,
            maxLines: 12,
            maxLength: 4000,
            decoration: sheetField(context, t('voices.flow.describe.placeholder')),
            onChanged: (_) => setState(() {}),
          ),
        ),
        if (widget.editable) ...[
          FilledButton(
            key: const ValueKey('voice-describe'),
            onPressed: !widget.model || _text.text.trim().length < 20 || _busy ? null : _write,
            child: Text(
              _busy
                  ? t('voices.flow.describe.writing')
                  : written
                  ? t('voices.flow.describe.again')
                  : t('voices.flow.describe.write'),
            ),
          ),
          if (_text.text.trim().isEmpty)
            SheetLink(
              label: t('voices.flow.describe.useExample'),
              quiet: true,
              onTap: () => setState(() => _text.text = t('voices.flow.describe.example')),
            ),
          SheetHint(widget.model ? t('voices.flow.describe.cost') : t('voices.flow.noModel')),
        ],
        if (_error.isNotEmpty) SheetError(_error),
      ],
    );
  }
}

class PreviewStep extends StatefulWidget {
  const PreviewStep({
    super.key,
    required this.admin,
    required this.voice,
    required this.editable,
    required this.model,
    required this.onHeard,
  });

  final Admin admin;
  final VoiceJson voice;
  final bool editable, model;
  final VoidCallback onHeard;

  @override
  State<PreviewStep> createState() => _PreviewStepState();
}

class _PreviewStepState extends State<PreviewStep> {
  final _topic = TextEditingController();
  String _kind = '';
  String _version = 'draft';
  String _audience = '';
  List<VoiceJson> _departments = const [];
  final _samples = <VoiceJson>[];
  bool _busy = false;
  String _error = '';

  @override
  void initState() {
    super.initState();
    if (widget.editable) _read();
  }

  Future<void> _read() async {
    try {
      final d = voiceList(await widget.admin.api.get('/departments'));
      if (mounted) setState(() => _departments = d);
    } on ApiException {
      // A sample without an audience works as well.
    }
  }

  @override
  void dispose() {
    _topic.dispose();
    super.dispose();
  }

  Future<void> _write(bool both) async {
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final s = voiceMap(
        await widget.admin.api.post('/voices/${widget.voice['id']}/preview', {
          'topic': _topic.text,
          'kind': _kind,
          'version': both ? _version : 'draft',
          if (_audience.isNotEmpty) 'audience': _audience,
        }),
      );
      final dept = _departments.where((d) => d['id'] == _audience).firstOrNull;
      // Two at most: enough to hear it twice, or before beside after.
      _samples.insert(0, {...s, 'audience': dept?['name'] ?? ''});
      if (_samples.length > 2) _samples.removeLast();
      widget.onHeard();
    } on ApiException catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    if (!widget.editable) return SheetHint(t('voices.flow.previewReadOnly'));
    final v = widget.voice;
    final both = voiceStr(v['released_card']).isNotEmpty && pendingDraft(v);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        WfField(
          t('voices.flow.topic'),
          TextField(
            key: const ValueKey('preview-topic'),
            controller: _topic,
            maxLength: 300,
            decoration: sheetField(context, t('voices.flow.topicPlaceholder')),
            onChanged: (_) => setState(() {}),
          ),
        ),
        WfField(
          t('voices.flow.kind'),
          WfChoice(
            key: const ValueKey('preview-kind'),
            value: _kind,
            options: [
              ('', t('voices.flow.kindDefault')),
              for (final k in const ['paragraph', 'mail', 'chat']) (k, t('voices.flow.kinds.$k')),
            ],
            onChanged: (k) => setState(() => _kind = k),
          ),
        ),
        if (_departments.isNotEmpty)
          WfField(
            t('voices.occ.previewFor'),
            WfChoice(
              key: const ValueKey('preview-audience'),
              value: _audience,
              options: [
                ('', t('voices.occ.previewForNone')),
                for (final d in _departments) (voiceStr(d['id']), voiceStr(d['name'])),
              ],
              onChanged: (a) => setState(() => _audience = a),
            ),
          ),
        if (both)
          WfField(
            t('voices.flow.hear'),
            WfChoice(
              key: const ValueKey('preview-version'),
              value: _version,
              options: [('draft', t('voices.flow.versionDraft')), ('released', t('voices.flow.versionReleased'))],
              onChanged: (x) => setState(() => _version = x),
            ),
          ),
        const SizedBox(height: 8),
        FilledButton(
          key: const ValueKey('preview-write'),
          onPressed: !widget.model || _topic.text.trim().isEmpty || _busy ? null : () => _write(both),
          child: Text(
            _busy
                ? t('voices.flow.writingSample')
                : _samples.isEmpty
                ? t('voices.flow.writeSample')
                : t('voices.flow.again'),
          ),
        ),
        SheetHint(widget.model ? t('voices.flow.previewCost') : t('voices.flow.noModel')),
        if (_error.isNotEmpty) SheetError(_error),
        for (final s in _samples) ...[
          const SizedBox(height: 8),
          SheetHint(
            [
              if (voiceStr(s['kind']).isNotEmpty) t('voices.flow.kinds.${s['kind']}'),
              s['version'] == 'released' ? t('voices.flow.versionReleased') : t('voices.flow.versionDraft'),
              if (voiceStr(s['audience']).isNotEmpty) t('voices.occ.previewForDept', args: {'name': s['audience']}),
            ].join(' · '),
          ),
          SelectableText(voiceStr(s['text']), style: context.type.bodyMedium),
        ],
      ],
    );
  }
}

class ReleaseStep extends StatefulWidget {
  const ReleaseStep({
    super.key,
    required this.admin,
    required this.voice,
    required this.editable,
    required this.model,
    required this.onHeard,
    required this.write,
  });

  final Admin admin;
  final VoiceJson voice;
  final bool editable, model;
  final VoidCallback onHeard;
  final VoiceWrite write;

  @override
  State<ReleaseStep> createState() => _ReleaseStepState();
}

class _ReleaseStepState extends State<ReleaseStep> {
  final _edit = TextEditingController();
  final _instruction = TextEditingController();

  /// The card as changed here; null while it is the server's.
  String? _card;
  String? _before;
  bool _editing = false;
  bool _all = false;
  final _open = <int>{};
  bool _busy = false;
  bool _refining = false;
  String _error = '';

  @override
  void dispose() {
    _edit.dispose();
    _instruction.dispose();
    super.dispose();
  }

  Future<bool> _do(Future<dynamic> Function() act) async {
    setState(() {
      _busy = true;
      _error = '';
    });
    final failed = await widget.write(act);
    if (mounted) {
      setState(() {
        _busy = false;
        _error = failed ?? '';
      });
    }
    return failed == null;
  }

  Future<void> _refine(String id) async {
    setState(() => _refining = true);
    String? before;
    final ok = await _do(() async {
      final r = voiceMap(await widget.admin.api.post('/voices/$id/refine', {'instruction': _instruction.text}));
      before = voiceStr(voiceMap(r['before'])['card']);
    });
    if (mounted) {
      setState(() {
        _refining = false;
        if (ok) {
          _before = before;
          _card = null;
          _instruction.clear();
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final v = widget.voice;
    final id = voiceStr(v['id']);
    final server = voiceStr(v['card']).isNotEmpty ? voiceStr(v['card']) : voiceStr(v['released_card']);
    final draft = _card ?? server;
    if (draft.isEmpty) return SheetHint(t('voices.cardMissing'));
    final pending = pendingDraft(v) || _card != null;
    final described = v['source'] == 'described';
    final drafts = voiceList(v['draft_exemplars']);
    final passages = drafts.isNotEmpty ? drafts : voiceList(v['exemplars']);
    final shown = _all ? passages : passages.take(3).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetHint(described ? t('voices.flow.releaseDescribed') : t('voices.cardHint')),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: Text(
                pending ? t('voices.flow.cardDraft') : t('voices.flow.cardReleased'),
                style: context.type.labelLarge,
              ),
            ),
            if (widget.editable)
              SheetIcon(
                key: const ValueKey('card-edit'),
                icon: _editing ? AppIcons.done : AppIcons.edit,
                label: _editing ? t('voices.flow.showCard') : t('voices.flow.editCard'),
                onTap: () => setState(() {
                  _edit.text = draft;
                  _editing = !_editing;
                }),
              ),
          ],
        ),
        if (_before != null) ...[
          SheetHint(t('voices.flow.before')),
          ChatText(_before!, color: context.colors.textSecondary, style: context.type.bodySmall),
          const SizedBox(height: 8),
          SheetHint(t('voices.flow.after')),
        ],
        if (_editing)
          TextField(
            key: const ValueKey('card-text'),
            controller: _edit,
            minLines: 8,
            maxLines: 20,
            decoration: sheetField(context, ''),
            onChanged: (x) => setState(() => _card = x),
          )
        else
          ChatText(flowed(draft), color: context.colors.textPrimary, style: context.type.bodyMedium),
        const SizedBox(height: 12),
        PreviewStep(
          admin: widget.admin,
          voice: v,
          editable: widget.editable,
          model: widget.model,
          onHeard: widget.onHeard,
        ),
        if (passages.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            drafts.isNotEmpty ? t('voices.flow.draftExemplars', args: {'n': passages.length}) : t('voices.exemplars'),
            style: context.type.labelLarge,
          ),
          SheetHint(drafts.isNotEmpty || described ? t('voices.flow.exemplarsDescribed') : t('voices.exemplarsHint')),
          SheetRows([
            for (final (i, ex) in shown.indexed)
              SheetLine(
                title: [
                  t('voices.role.${ex['role']}'),
                  if (voiceStr(ex['from']).isNotEmpty) voiceStr(ex['from']),
                ].join(' · '),
                onTap: () => setState(() => _open.contains(i) ? _open.remove(i) : _open.add(i)),
                below: Text(
                  voiceStr(ex['text']),
                  maxLines: _open.contains(i) ? null : 3,
                  overflow: _open.contains(i) ? null : TextOverflow.ellipsis,
                  style: context.type.bodySmall,
                ),
              ),
          ]),
          if (passages.length > 3)
            SheetLink(
              label: _all ? t('voices.flow.showFewer') : t('voices.flow.showAll', args: {'n': passages.length}),
              quiet: true,
              onTap: () => setState(() => _all = !_all),
            ),
        ],
        if (widget.editable) ...[
          WfField(
            t('voices.flow.refineLabel'),
            TextField(
              key: const ValueKey('card-instruction'),
              controller: _instruction,
              maxLength: 1000,
              decoration: sheetField(context, t('voices.flow.refinePlaceholder')),
              onChanged: (_) => setState(() {}),
            ),
          ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: SheetLink(
              key: const ValueKey('card-refine'),
              label: _refining ? t('voices.flow.refining') : t('voices.flow.refine'),
              quiet: true,
              onTap: !widget.model || _instruction.text.trim().isEmpty || _busy ? null : () => _refine(id),
            ),
          ),
          if (!widget.model) SheetHint(t('voices.flow.noModel')),
          SheetHint(
            pending
                ? t('voices.flow.releaseEffect')
                : voiceStr(v['released_at']).isEmpty
                ? ''
                : t('voices.releasedAt', args: {'at': voiceStr(v['released_at']).split('T').first}),
          ),
          FilledButton(
            key: const ValueKey('card-release'),
            onPressed: !pending || _busy
                ? null
                : () async {
                    final ok = await _do(() => widget.admin.api.post('/voices/$id/release', {'card': draft}));
                    if (ok && mounted) {
                      setState(() {
                        _card = null;
                        _before = null;
                        _editing = false;
                      });
                    }
                  },
            child: Text(t('voices.release')),
          ),
        ],
        if (_error.isNotEmpty) SheetError(_error),
      ],
    );
  }
}
