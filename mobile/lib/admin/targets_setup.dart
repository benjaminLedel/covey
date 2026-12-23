import 'package:flutter/material.dart';

import '../api.dart';
import '../i18n.dart';
import '../icons.dart';
import '../screens/agent_parts.dart';
import '../screens/agent_tools.dart' show withAccess;
import '../theme.dart';
import 'kit.dart';
import 'targets_bits.dart';
import 'targets_github.dart';

enum _Step { activate, credentials, access, webhook, probe }

/// The setup assistant of one target system. Every step knows its state from
/// the server, so what somebody set up by hand is found ticked off.
class TargetSetupPage extends StatefulWidget {
  const TargetSetupPage(this.admin, this.name, {super.key});

  final Admin admin;
  final String name;

  @override
  State<TargetSetupPage> createState() => _TargetSetupPageState();
}

class _TargetSetupPageState extends State<TargetSetupPage> with AdminReads {
  Map<String, dynamic>? _setup;
  int _at = 0;

  String _agent = '';
  final _scopes = <String>{};

  /// The chosen agent's ACCESS.md as last read; null until it was.
  String? _access;
  bool _given = false;

  final _values = <String, TextEditingController>{};
  final _checks = <String, String>{};
  Map<String, dynamic>? _probe;

  String get _path => '/targets/${Uri.encodeComponent(widget.name)}';

  @override
  Future<void> read() async => _setup = obj(await widget.admin.api.get('$_path/setup'));

  @override
  void dispose() {
    for (final c in _values.values) {
      c.dispose();
    }
    super.dispose();
  }

  List<Map<String, dynamic>> get _credentials => objs(_setup?['credentials']);
  List<Map<String, dynamic>> get _agents => objs(_setup?['agents']);
  Map<String, dynamic> get _webhook => obj(_setup?['webhook']);

  List<_Step> get _steps => [
    if (!flag(_setup?['enabled'])) _Step.activate,
    if (_credentials.isNotEmpty) _Step.credentials,
    _Step.access,
    if (flag(_webhook['supported'])) _Step.webhook,
    if (flag(_setup?['probe'])) _Step.probe,
  ];

  bool _done(_Step s) => switch (s) {
    _Step.activate => flag(_setup?['enabled']),
    _Step.credentials => _credentials.every((c) => flag(c['stored']) || flag(c['optional'])),
    _Step.access => _agents.any((a) => flag(a['access'])),
    _Step.webhook => flag(_webhook['secret_set']),
    _Step.probe => flag(_probe?['ok']),
  };

  String _stepLabel(_Step s) => context.t(switch (s) {
    _Step.activate => 'targets.wizard.step.activate',
    _Step.credentials => 'targets.wizard.step.credentials',
    _Step.access => 'targets.wizard.step.access',
    _Step.webhook => 'targets.wizard.step.webhook',
    _Step.probe => 'targets.wizard.step.probe',
  });

  /// Reads the agent's files before anything may be saved: saving replaces the
  /// whole set.
  Future<void> _choose(String id) async {
    setState(() {
      _agent = id;
      _access = null;
      _given = false;
      _probe = null;
      error = null;
      final agent = _agents.where((a) => a['id'] == id).firstOrNull;
      final held = strs(agent?['scopes']);
      _scopes
        ..clear()
        ..addAll(held.isNotEmpty ? held : strs(_setup?['scopes']).take(2));
    });
    if (id.isEmpty) return;
    try {
      final config = await widget.admin.api.agentConfig(id);
      if (mounted && _agent == id) setState(() => _access = config.file('ACCESS.md'));
    } on ApiException catch (e) {
      if (mounted && _agent == id) setState(() => error = e.message);
    }
  }

  List<String> get _picked => [
    for (final s in strs(_setup?['scopes']))
      if (_scopes.contains(s)) s,
  ];

  /// The line in ACCESS.md, over the files as they are now, and the stored
  /// organisation keys: without them the agent is set up and still refused.
  Future<void> _giveAccess() async {
    final id = _agent;
    final ok = await run(() async {
      final api = widget.admin.api;
      final config = await api.agentConfig(id);
      final saved = await api.saveAgentConfig(id, {
        ...config.files,
        'ACCESS.md': withAccess(config.file('ACCESS.md'), widget.name, _picked),
      });
      if (widget.admin.me.isSecurity) {
        for (final c in _credentials) {
          if (flag(c['stored'])) await api.assignSecret(str(c['key']), id);
        }
      }
      _access = saved.file('ACCESS.md');
    });
    if (ok && mounted) setState(() => _given = true);
  }

  Future<void> _store(String key) async {
    final field = _values[key]!;
    await run(() async {
      final out = obj(
        await widget.admin.api.put('/secrets/${Uri.encodeComponent(key)}', {
          'value': field.text,
          'sensitive': key.endsWith('_token'),
        }),
      );
      field.clear();
      _checks[key] = str(obj(out['check'])['hint']);
    });
  }

  Future<void> _test() async {
    setState(() {
      busy = true;
      error = null;
      _probe = null;
    });
    try {
      final out = obj(await widget.admin.api.post('$_path/probe', {if (_agent.isNotEmpty) 'agent_id': _agent}));
      if (mounted) setState(() => _probe = out);
    } on ApiException catch (e) {
      if (mounted) setState(() => error = e.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final setup = _setup;
    final label = str(setup?['label']);
    final title = setup == null
        ? context.t('targets.wizard.title')
        : context.t('targets.wizard.titleFor', args: {'system': label.isEmpty ? widget.name : label});
    final steps = setup == null ? const <_Step>[] : _steps;
    final at = steps.isEmpty ? 0 : _at.clamp(0, steps.length - 1);
    final current = steps.isEmpty ? null : steps[at];
    final doc = str(setup?['setup_doc']);
    return AdminPage(
      title: title,
      error: error,
      loading: loading,
      children: [
        if (current != null) ...[
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [for (var i = 0; i < steps.length; i++) _chip(context, steps[i], i, i == at)],
          ),
          ...switch (current) {
            _Step.activate => [_activate(context)],
            _Step.credentials => [
              if (widget.name == 'github') GitHubAppPanel(widget.admin, onChanged: reload),
              _credentialCard(context),
            ],
            _Step.access => [_accessCard(context)],
            _Step.webhook => [_webhookCard(context, doc)],
            _Step.probe => [_probeCard(context)],
          },
          if (doc.isNotEmpty && current != _Step.webhook)
            _Doc(title: context.t('targets.wizard.docSummary'), text: doc),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton(
                key: const ValueKey('setup-back'),
                onPressed: at == 0 ? null : () => setState(() => _at = at - 1),
                child: Text(context.t('dashboard.back')),
              ),
              OutlinedButton(
                key: const ValueKey('setup-next'),
                onPressed: at >= steps.length - 1 ? null : () => setState(() => _at = at + 1),
                child: Text(context.t('common.next')),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _chip(BuildContext context, _Step step, int i, bool open) {
    final c = context.colors;
    final done = _done(step);
    return Semantics(
      button: true,
      selected: open,
      child: InkWell(
        key: ValueKey('setup-step:${step.name}'),
        onTap: () => setState(() => _at = i),
        customBorder: const StadiumBorder(),
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: ShapeDecoration(color: open ? c.fill2 : Colors.transparent, shape: const StadiumBorder()),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (done)
                Icon(AppIcons.done.of(context), size: 15, color: c.textSuccess)
              else
                Text('${i + 1}', style: context.type.labelMedium?.copyWith(color: c.textMuted)),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  _stepLabel(step),
                  style: context.type.labelMedium?.copyWith(color: open ? c.textPrimary : c.textSecondary),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _activate(BuildContext context) => SheetCard(
    title: _stepLabel(_Step.activate),
    children: [
      SheetHint(context.t('targets.wizard.activateHint')),
      const SizedBox(height: 10),
      FilledButton(
        key: const ValueKey('setup-activate'),
        onPressed: busy ? null : () => run(() => widget.admin.api.patch(_path, {'enabled': true})),
        child: Text(context.t('targets.activate')),
      ),
    ],
  );

  Widget _credentialCard(BuildContext context) => SheetCard(
    title: _stepLabel(_Step.credentials),
    children: [
      SheetHint(context.t('targets.wizard.credHint')),
      for (final c in _credentials) ..._credential(context, c),
    ],
  );

  List<Widget> _credential(BuildContext context, Map<String, dynamic> c) {
    final key = str(c['key']);
    final url = c['kind'] == 'url';
    final field = _values.putIfAbsent(key, TextEditingController.new);
    return [
      AdminField(
        field,
        name: 'cred:$key',
        label: [
          context.t(url ? 'targets.wizard.credUrl' : 'targets.wizard.credToken'),
          key,
          if (flag(c['optional'])) context.t('targets.wizard.optional'),
          if (flag(c['stored'])) context.t('targets.wizard.stored'),
        ].join(' · '),
        hint: url ? 'https://…' : '••••••',
        secret: c['kind'] == 'token',
        mono: true,
        onChanged: (_) => setState(() {}),
      ),
      if ((_checks[key] ?? '').isNotEmpty) SheetError(_checks[key]!),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: SheetLink(
          key: ValueKey('cred-save:$key'),
          label: context.t('secrets.save'),
          quiet: true,
          onTap: busy || field.text.isEmpty ? null : () => _store(key),
        ),
      ),
    ];
  }

  Widget _accessCard(BuildContext context) {
    final style = context.type.bodyMedium?.copyWith(color: context.colors.textPrimary);
    final available = strs(_setup?['scopes']);
    final before = _access;
    final noKey = !widget.admin.me.isSecurity && _credentials.any((c) => flag(c['stored']));
    return SheetCard(
      title: _stepLabel(_Step.access),
      children: [
        SheetHint(context.t('targets.wizard.accessHint')),
        const SizedBox(height: 10),
        DropdownButtonFormField<String>(
          key: const ValueKey('setup-agent'),
          initialValue: _agent.isEmpty ? null : _agent,
          isExpanded: true,
          decoration: InputDecoration(labelText: context.t('targets.wizard.pickAgent'), isDense: true),
          items: [
            for (final a in _agents)
              DropdownMenuItem(
                value: str(a['id']),
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        '${str(a['display_name'])} (${str(a['slug'])})',
                        overflow: TextOverflow.ellipsis,
                        style: style,
                      ),
                    ),
                    if (flag(a['access'])) ...[
                      const SizedBox(width: 6),
                      Icon(AppIcons.done.of(context), size: 15, color: context.colors.textSuccess),
                    ],
                  ],
                ),
              ),
          ],
          onChanged: busy ? null : (id) => _choose(id ?? ''),
        ),
        for (final scope in available)
          CheckboxListTile(
            key: ValueKey('setup-scope:$scope'),
            contentPadding: EdgeInsets.zero,
            dense: true,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(scope, style: style),
            value: _scopes.contains(scope),
            onChanged: busy
                ? null
                : (on) => setState(() {
                    on ?? false ? _scopes.add(scope) : _scopes.remove(scope);
                    _given = false;
                  }),
          ),
        if (_agent.isNotEmpty) ...[
          const SizedBox(height: 8),
          FilledButton(
            key: const ValueKey('setup-access'),
            // A line without a scope is an access without a limit in writing.
            onPressed: busy || before == null || (available.isNotEmpty && _scopes.isEmpty) ? null : _giveAccess,
            child: Text(context.t(busy ? 'targets.wizard.saving' : 'targets.wizard.writeAccess')),
          ),
          if (_given)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: SheetHint(context.t(noKey ? 'targets.wizard.accessNoKey' : 'targets.wizard.accessGiven')),
            ),
          if (before != null)
            _Doc(
              title: context.t('targets.wizard.showFile'),
              text: withAccess(before, widget.name, _picked),
              plain: true,
            ),
        ],
      ],
    );
  }

  Widget _webhookCard(BuildContext context, String doc) {
    final slug = str(_agents.where((a) => a['id'] == _agent).firstOrNull?['slug']);
    var url = str(_webhook['url']);
    if (slug.isNotEmpty) url = url.replaceAll('<agent-slug>', slug);
    final env = str(_webhook['secret_env']);
    return SheetCard(
      title: _stepLabel(_Step.webhook),
      children: [
        SheetHint(context.t('targets.wizard.webhookHint')),
        SheetCode(url),
        SheetLink(
          key: const ValueKey('setup-copy'),
          label: context.t('targets.wizard.copy'),
          quiet: true,
          onTap: () => copyText(context, url),
        ),
        if (slug.isEmpty) SheetHint(context.t('targets.wizard.webhookNoAgent')),
        const SizedBox(height: 6),
        SheetHint(
          context.t(
            flag(_webhook['secret_set']) ? 'targets.wizard.secretSet' : 'targets.wizard.secretMissing',
            args: {'env': env},
          ),
        ),
        if (doc.isNotEmpty) SheetCode(doc),
      ],
    );
  }

  Widget _probeCard(BuildContext context) {
    final agent = _agents.where((a) => a['id'] == _agent).firstOrNull;
    final probe = _probe;
    final expires = dayOf(context, str(probe?['expires_at']));
    final identity = str(probe?['identity']);
    return SheetCard(
      title: _stepLabel(_Step.probe),
      children: [
        SheetHint(context.t('targets.wizard.probeHint')),
        if (agent != null)
          SheetHint(
            context.t(
              'targets.wizard.probeAsAgent',
              args: {'agent': str(agent['display_name']).isEmpty ? str(agent['slug']) : str(agent['display_name'])},
            ),
          ),
        const SizedBox(height: 10),
        FilledButton(
          key: const ValueKey('setup-probe'),
          onPressed: busy ? null : _test,
          child: Text(context.t(busy ? 'targets.wizard.probing' : 'targets.wizard.probeBtn')),
        ),
        if (probe != null && flag(probe['ok'])) ...[
          const SizedBox(height: 8),
          StateWord(
            [
              context.t('targets.wizard.probeOk', args: {'identity': identity.isEmpty ? '—' : identity}),
              if (expires.isNotEmpty)
                context.t(
                  flag(probe['rotatable']) ? 'targets.wizard.probeExpiresRenewed' : 'targets.wizard.probeExpires',
                  args: {'date': expires},
                ),
            ].join(' · '),
            tone: context.colors.textSuccess,
          ),
        ],
        if (probe != null && !flag(probe['ok'])) SheetCode(str(probe['error'])),
      ],
    );
  }
}

/// A text folded away until it is wanted.
class _Doc extends StatefulWidget {
  const _Doc({required this.title, required this.text, this.plain = false});

  final String title;
  final String text;
  final bool plain;

  @override
  State<_Doc> createState() => _DocState();
}

class _DocState extends State<_Doc> {
  bool _open = false;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: SheetLink(
          key: ValueKey(widget.plain ? 'setup-file' : 'setup-doc'),
          label: widget.title,
          quiet: true,
          onTap: () => setState(() => _open = !_open),
        ),
      ),
      if (_open) SheetCode(widget.text),
    ],
  );
}
