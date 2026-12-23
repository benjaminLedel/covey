import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../i18n.dart';
import '../models.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'kit.dart';
import 'targets_bits.dart';
import 'targets_forms.dart' show pickJson;

/// The web's slugify, which must match the server's.
String slugify(String name) => name
    .toLowerCase()
    .replaceAll('ä', 'ae')
    .replaceAll('ö', 'oe')
    .replaceAll('ü', 'ue')
    .replaceAll('ß', 'ss')
    .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
    .replaceAll(RegExp(r'^-+|-+$'), '');

/// The reading order of the config files; the rest follows by name.
const _fileOrder = [
  'SOUL.md',
  'CAPABILITIES.md',
  'PLAYBOOKS.md',
  'ORG.md',
  'ACCESS.md',
  'TOOLS.md',
  'EGRESS.md',
  'HEARTBEAT.md',
];

/// What a template brings along, read only.
class TemplatePreviewPage extends StatefulWidget {
  const TemplatePreviewPage(this.admin, this.template, {super.key, required this.mayUse});

  final Admin admin;
  final Map<String, dynamic> template;
  final bool mayUse;

  @override
  State<TemplatePreviewPage> createState() => _TemplatePreviewPageState();
}

class _TemplatePreviewPageState extends State<TemplatePreviewPage> {
  String? _open;

  @override
  Widget build(BuildContext context) {
    final t = widget.template;
    final bundle = obj(t['bundle']);
    final agent = obj(bundle['agent']);
    final files = obj(bundle['files']);
    int order(String name) => _fileOrder.contains(name) ? _fileOrder.indexOf(name) : 99;
    final names = files.keys.toList()..sort((a, b) => order(a) != order(b) ? order(a) - order(b) : a.compareTo(b));
    final current = names.contains(_open) ? _open! : names.firstOrNull;
    final secrets = obj(bundle['secrets']);
    final keys = [...strs(secrets['org_keys']), ...strs(secrets['agent_keys'])];
    int count(String field) => (bundle[field] as List?)?.length ?? 0;
    final extras = [
      if (count('stages') > 0) context.t('templates.previewStages', args: {'n': count('stages')}),
      if (count('guardrails') > 0) context.t('templates.previewGuardrails', args: {'n': count('guardrails')}),
      if (count('egress_templates') > 0) context.t('templates.previewEgress', args: {'n': count('egress_templates')}),
      if (keys.isNotEmpty) '${context.t('templates.previewSecrets')} ${keys.join(', ')}',
    ];
    final meta = [str(agent['slug']), str(agent['runtime']), str(agent['model'])].where((s) => s.isNotEmpty);
    return AdminPage(
      title: context.t('templates.previewTitle', args: {'name': str(t['name'])}),
      intro: str(t['description']).isEmpty ? null : str(t['description']),
      children: [
        SheetHint(meta.isEmpty ? '—' : meta.join(' · ')),
        if (extras.isNotEmpty) SheetHint(extras.join(' · ')),
        if (widget.mayUse)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: FilledButton(
                key: const ValueKey('preview-use'),
                onPressed: () => Navigator.of(
                  context,
                ).pushReplacement(MaterialPageRoute<void>(builder: (_) => UseTemplatePage(widget.admin, t))),
                child: Text(context.t('templates.use')),
              ),
            ),
          ),
        const SizedBox(height: 10),
        if (current == null)
          SheetHint(context.t('templates.previewNoFiles'))
        else ...[
          Semantics(
            label: context.t('templates.previewFilesLabel'),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final name in names)
                  ChoiceChip(
                    key: ValueKey('file:$name'),
                    label: Text(name),
                    selected: name == current,
                    onSelected: (_) => setState(() => _open = name),
                  ),
              ],
            ),
          ),
          SheetCode(str(files[current])),
        ],
      ],
    );
  }
}

/// What the three forms share: send once, show a refusal.
mixin _Sends<T extends StatefulWidget> on State<T> {
  String? error;
  int? status;
  bool busy = false;

  Future<void> send(Future<void> Function() act) async {
    setState(() {
      busy = true;
      error = null;
      status = null;
    });
    try {
      await act();
    } on ApiException catch (e) {
      error = e.message;
      status = e.status;
    }
    if (mounted) setState(() => busy = false);
  }
}

/// What creating an agent came to: its name, and what the server wants read.
class _Made extends StatelessWidget {
  const _Made(this.answer);

  final Map<String, dynamic> answer;

  @override
  Widget build(BuildContext context) {
    final agent = obj(answer['agent']);
    final name = str(agent['display_name']).isEmpty ? str(agent['slug']) : str(agent['display_name']);
    final warnings = strs(answer['warnings']);
    return SheetCard(
      title: warnings.isEmpty
          ? context.t('mobile.templatesCreated', args: {'name': name})
          : context.t('dashboard.importedWith', args: {'name': name}),
      children: [
        for (final w in warnings) Padding(padding: const EdgeInsets.only(bottom: 4), child: SheetHint(w)),
        SheetLink(
          key: const ValueKey('made-close'),
          label: context.t('templates.close'),
          quiet: true,
          onTap: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }
}

/// A new agent from a template: its name and slug.
class UseTemplatePage extends StatefulWidget {
  const UseTemplatePage(this.admin, this.template, {super.key});

  final Admin admin;
  final Map<String, dynamic> template;

  @override
  State<UseTemplatePage> createState() => _UseTemplatePageState();
}

class _UseTemplatePageState extends State<UseTemplatePage> with _Sends {
  late final _name = TextEditingController(text: str(widget.template['name']));
  late final _slug = TextEditingController(text: slugify(str(widget.template['name'])));
  Map<String, dynamic>? _made;

  @override
  void dispose() {
    _name.dispose();
    _slug.dispose();
    super.dispose();
  }

  Future<void> _create() => send(() async {
    _made = obj(
      await widget.admin.api.post('/templates/${Uri.encodeComponent(str(widget.template['id']))}/instantiate', {
        'slug': _slug.text.trim(),
        'display_name': _name.text.trim(),
      }),
    );
  });

  @override
  Widget build(BuildContext context) {
    void changed(String _) => setState(() {});
    final made = _made;
    return AdminPage(
      title: context.t('templates.useTemplate', args: {'name': str(widget.template['name'])}),
      error: error,
      children: [
        if (made != null)
          _Made(made)
        else ...[
          AdminField(_name, name: 'use-name', label: context.t('templates.displayName'), onChanged: changed),
          AdminField(
            _slug,
            name: 'use-slug',
            label: context.t('templates.slug'),
            help: context.t('templates.slugHint'),
            mono: true,
            onChanged: changed,
          ),
          SheetButtons(
            save: context.t(busy ? 'templates.creating' : 'templates.create'),
            onSave: busy || _name.text.trim().isEmpty || _slug.text.trim().isEmpty ? null : _create,
            onCancel: busy ? null : () => Navigator.of(context).pop(),
          ),
        ],
      ],
    );
  }
}

/// An agent from a bundle file. A slug that is taken is asked anew.
class BundleImportPage extends StatefulWidget {
  const BundleImportPage(this.admin, {super.key});

  final Admin admin;

  @override
  State<BundleImportPage> createState() => _BundleImportPageState();
}

class _BundleImportPageState extends State<BundleImportPage> with _Sends {
  Map<String, dynamic>? _bundle;
  final _slug = TextEditingController();
  bool _taken = false;
  Map<String, dynamic>? _made;

  @override
  void dispose() {
    _slug.dispose();
    super.dispose();
  }

  Future<void> _choose() async {
    final t = Strings.of(context).t;
    try {
      final text = await pickJson();
      if (text == null || !mounted) return;
      Object? parsed;
      try {
        parsed = jsonDecode(text);
      } on FormatException {
        parsed = null;
      }
      setState(() {
        _bundle = parsed is Map<String, dynamic> ? parsed : null;
        _taken = false;
        _slug.clear();
        error = _bundle == null ? t('dashboard.invalidJson') : null;
      });
      if (_bundle != null) await _import();
    } on PlatformException catch (e) {
      if (mounted) setState(() => error = t('mobile.fehler', args: {'error': e.message ?? e.code}));
    }
  }

  Future<void> _import() async {
    final slug = _slug.text.trim();
    await send(() async {
      _made = obj(
        await widget.admin.api.post(
          Uri(path: '/agents/import', queryParameters: slug.isEmpty ? null : {'slug': slug}).toString(),
          _bundle!,
        ),
      );
    });
    if (mounted && status == 409) setState(() => _taken = true);
  }

  @override
  Widget build(BuildContext context) {
    final made = _made;
    return AdminPage(
      title: context.t('dashboard.importBundle'),
      intro: context.t('dashboard.pathImportDesc'),
      error: error,
      children: [
        if (made != null)
          _Made(made)
        else ...[
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton(
              key: const ValueKey('bundle-file'),
              onPressed: busy ? null : _choose,
              child: Text(context.t(_bundle == null ? 'dashboard.selectJson' : 'dashboard.changeFile')),
            ),
          ),
          if (busy) SheetHint(context.t('dashboard.importing')),
          if (_taken) ...[
            AdminField(
              _slug,
              name: 'bundle-slug',
              label: context.t('dashboard.newSlug'),
              mono: true,
              onChanged: (_) => setState(() {}),
            ),
            SheetButtons(
              save: context.t('dashboard.reimport'),
              onSave: busy || _slug.text.trim().isEmpty ? null : _import,
              onCancel: busy ? null : () => Navigator.of(context).pop(),
            ),
          ],
        ],
      ],
    );
  }
}

/// Keeps an agent's configuration as a template of the organisation.
class SaveTemplatePage extends StatefulWidget {
  const SaveTemplatePage(this.admin, {super.key});

  final Admin admin;

  @override
  State<SaveTemplatePage> createState() => _SaveTemplatePageState();
}

class _SaveTemplatePageState extends State<SaveTemplatePage> with _Sends {
  List<Agent> _agents = const [];
  String _agent = '';
  final _name = TextEditingController();
  final _description = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final agents = await widget.admin.api.agents();
      if (mounted) setState(() => _agents = agents);
    } on ApiException catch (e) {
      if (mounted) setState(() => error = e.message);
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    super.dispose();
  }

  Future<void> _save() => send(() async {
    await widget.admin.api.post('/templates', {
      'name': _name.text.trim(),
      'description': _description.text.trim(),
      'from_agent_id': _agent,
    });
    if (mounted) Navigator.of(context).pop();
  });

  @override
  Widget build(BuildContext context) {
    final style = context.type.bodyMedium?.copyWith(color: context.colors.textPrimary);
    return AdminPage(
      title: context.t('agent.config.saveTemplate'),
      error: error,
      children: [
        DropdownButtonFormField<String>(
          key: const ValueKey('save-agent'),
          isExpanded: true,
          decoration: InputDecoration(labelText: context.t('teamsUser.agent'), isDense: true),
          items: [
            for (final a in _agents)
              DropdownMenuItem(
                value: a.id,
                child: Text(a.displayName.isEmpty ? a.slug : a.displayName, style: style),
              ),
          ],
          onChanged: (id) => setState(() {
            _agent = id ?? '';
            if (_name.text.isEmpty) {
              _name.text = _agents.where((a) => a.id == id).firstOrNull?.displayName ?? '';
            }
          }),
        ),
        AdminField(
          _name,
          name: 'save-name',
          label: context.t('agent.config.templateName'),
          onChanged: (_) => setState(() {}),
        ),
        AdminField(_description, name: 'save-description', label: context.t('agent.config.templateDesc')),
        SheetButtons(
          save: context.t('secrets.save'),
          onSave: busy || _agent.isEmpty || _name.text.trim().isEmpty ? null : _save,
          onCancel: busy ? null : () => Navigator.of(context).pop(),
        ),
      ],
    );
  }
}
