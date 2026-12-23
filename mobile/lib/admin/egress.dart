import 'package:flutter/material.dart';

import '../api.dart';
import '../i18n.dart';
import '../icons.dart';
import '../models.dart';
import '../prefs.dart';
import '../screens/agent_panel.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'costs_common.dart';
import 'kit.dart';

/// Internet access (web/src/pages/Egress.tsx): the overview with its log, the
/// templates and their catalogue, and one template on a page of its own.
class EgressPage extends StatefulWidget {
  const EgressPage(this.admin, {super.key});

  final Admin admin;

  @override
  State<EgressPage> createState() => _EgressPageState();
}

enum EgressView { overview, templates }

const _howtoPref = 'covey.egress.howto';

String _assigned(BuildContext context, int n) => n == 0
    ? context.t('egress.notAssigned')
    : n == 1
    ? context.t('egress.assignedToAgent', args: {'count': 1})
    : context.t('egress.assignedToAgents', args: {'count': n});

/// Whether a base entry covers the model's endpoint. On the host boundary,
/// not the suffix: `boese-anthropic.com` is a foreign host.
bool _isAnthropic(String pattern) {
  final host = pattern.trim().toLowerCase().replaceFirst(RegExp(r'^\*\.'), '').split(':').first;
  return host == 'anthropic.com' || host.endsWith('.anthropic.com');
}

class _EgressPageState extends State<EgressPage> with AdminReads, AdminPolls {
  EgressView _view = EgressView.overview;
  bool _onlyBlocked = false;
  String _agent = '';
  bool _howto = false;
  int _asked = 0;

  Map<String, dynamic> _status = const {};
  Map<String, dynamic> _stats = const {};
  List<Map<String, dynamic>> _templates = const [];
  List<Map<String, dynamic>> _builtin = const [];
  List<Map<String, dynamic>> _log = const [];
  List<Agent> _agents = const [];

  CoveyApi get _api => widget.admin.api;

  @override
  Duration get every => const Duration(seconds: 10);

  @override
  void initState() {
    super.initState();
    Prefs.instance.read(_howtoPref).then((v) {
      if (mounted) setState(() => _howto = v != '1');
    });
  }

  @override
  Future<void> read() async {
    final asked = ++_asked;
    final status = jsonMap(await _api.get('/egress'));
    final stats = jsonMap(await _api.get('/egress/stats'));
    final templates = jsonList(await _api.get('/egress/templates'));
    final builtin = jsonList(await _api.get('/egress/builtin'));
    final agents = await _api.agents();
    final log = jsonList(
      await _api.get(
        '/egress/log?limit=100${_agent.isEmpty ? '' : '&agent=$_agent'}${_onlyBlocked ? '&blocked=true' : ''}',
      ),
    );
    if (asked != _asked || !mounted) return;
    setState(() {
      _status = status;
      _stats = stats;
      _templates = templates;
      _builtin = builtin;
      _agents = agents;
      _log = log;
    });
  }

  Future<void> _open(String id) async {
    await openAdminPage<void>(context, _TemplatePage(admin: widget.admin, id: id));
    if (mounted) await reload();
  }

  @override
  Widget build(BuildContext context) => AdminPage(
    title: context.t('egress.title'),
    intro: context.t('egress.subtitle'),
    error: error,
    loading: loading,
    onRefresh: reload,
    children: [
      CapsuleTabs<EgressView>(
        name: 'egress-view',
        selected: _view,
        onSelect: (v) => setState(() => _view = v),
        tabs: [
          (EgressView.overview, context.t('egress.overview')),
          (EgressView.templates, context.t('egress.templates')),
        ],
      ),
      if (!loading)
        if (_view == EgressView.overview) ..._overview(context) else ..._list(context),
    ],
  );

  List<Widget> _overview(BuildContext context) {
    final edit = widget.admin.me.isSecurity;
    final c = context.colors;
    final lang = Strings.of(context).language;
    final enforced = _status['enforced'] == true;
    final open = _status['open'] == true;
    // "Enforced" is the control plane's own sandboxes; a runner says its own.
    final loose = jsonList(_status['runners']).where((r) => r['enforced'] != true).toList();
    final defaults = jsonList(_status['defaults']);
    final env = [
      if (_status['env'] case final List e)
        for (final p in e) '$p',
    ];
    final hasModel = defaults.any((h) => _isAnthropic(h['pattern'] as String? ?? ''));
    final top = jsonList(_stats['top_blocked']);
    final blocked = _log.where((e) => e['allowed'] != true).length;
    return [
      if (_howto)
        SheetCard(
          title: context.t('egress.title'),
          children: [
            SheetRows([
              SheetLine(title: '1. ${context.t('egress.step1title')}', small: context.t('egress.step1body')),
              SheetLine(title: '2. ${context.t('egress.step2title')}', small: context.t('egress.step2body')),
              SheetLine(title: '3. ${context.t('egress.step3title')}', small: context.t('egress.step3body')),
            ]),
            SheetLink(
              quiet: true,
              label: context.t('egress.howToHide'),
              onTap: () {
                setState(() => _howto = false);
                Prefs.instance.write(_howtoPref, '1');
              },
            ),
          ],
        ),
      SheetBox(
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.all(14),
        child: Column(
          key: const ValueKey('egress-status'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            StatusDot(
              context.t(enforced ? 'egress.enforced' : 'egress.notEnforced'),
              color: enforced && loose.isEmpty ? c.textSuccess : c.textWait,
            ),
            for (final r in loose)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: SheetHint(
                  context.t(
                    r['egress'] == 'off' ? 'egress.runnerOff' : 'egress.runnerSilent',
                    args: {'name': r['name']},
                  ),
                ),
              ),
          ],
        ),
      ),
      SheetCard(
        title: context.t('egress.openTitle'),
        children: [
          SheetHint(context.t('egress.openDesc')),
          const SizedBox(height: 8),
          StatusDot(
            context.t(open ? 'egress.openIsOpen' : 'egress.openIsClosed'),
            color: open ? c.textWait : c.textSuccess,
          ),
          if (open && !enforced) SheetHint(context.t('egress.openIneffective')),
          if (edit)
            SheetLink(
              key: const ValueKey('egress-open'),
              quiet: true,
              label: context.t(open ? 'egress.openDoClose' : 'egress.openDoOpen'),
              onTap: busy ? null : () => run(() => _api.patch('/egress/open', {'open': !open})),
            ),
        ],
      ),
      SheetCard(
        title: context.t('egress.baseAllowlist'),
        children: [
          SheetHint(context.t('egress.baseAllowlistDesc')),
          if (defaults.isEmpty && env.isEmpty) Quiet(context.t('egress.baseEmpty')),
          SheetRows([
            for (final h in defaults)
              _host(
                context,
                h,
                edit: edit && !busy,
                onRemove: () => run(() => _api.delete('/egress/defaults/${h['id']}')),
              ),
            for (final p in env)
              SheetLine(title: p, small: context.t('egress.envChipTitle'), trailing: const SheetBadge('ENV')),
          ]),
          if (edit)
            _AddHost(
              onAdd: (pattern, note) async {
                await _api.post('/egress/defaults', {'pattern': pattern, 'note': note});
                await reload();
              },
            ),
          if (!hasModel)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(context.t('egress.llmHint'), style: context.type.bodySmall?.copyWith(color: c.textWait)),
            ),
        ],
      ),
      SheetCard(
        title: context.t('egress.monitoring'),
        children: [
          SheetRows([
            SheetLine(
              title: context.t('egress.allowed24h'),
              trailing: Text('${_stats['allowed_24h'] ?? '–'}', style: context.type.titleMedium),
            ),
            SheetLine(
              title: context.t('egress.blocked24h'),
              trailing: Text(
                '${_stats['blocked_24h'] ?? '–'}',
                style: context.type.titleMedium?.copyWith(
                  color: jsonInt(_stats['blocked_24h']) > 0 ? c.textDanger : null,
                ),
              ),
            ),
            SheetLine(
              title: context.t('egress.templates'),
              trailing: Text('${_templates.length}', style: context.type.titleMedium),
              onTap: () => setState(() => _view = EgressView.templates),
            ),
          ]),
          if (top.isNotEmpty) ...[
            const SizedBox(height: 8),
            SheetHint(context.t('egress.topBlocked')),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final e in top)
                  Tooltip(
                    message: context.t('egress.blockedCount', args: {'count': e['count']}),
                    child: SheetBadge('${e['host']} ${e['count']}×', mono: true),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 10),
          SheetHint(context.t('egress.monitoringDesc')),
          Wrap(
            spacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SwitchLine(
                key: const ValueKey('log-blocked'),
                label: context.t('egress.log.onlyBlocked'),
                value: _onlyBlocked,
                onChanged: (v) {
                  setState(() => _onlyBlocked = v);
                  reload();
                },
              ),
              PickButton(
                menuKey: 'log-agent',
                label: context.t('egress.log.filterByAgent'),
                value: _agent,
                options: [('', context.t('egress.log.allAgents')), for (final a in _agents) (a.id, agentName(a))],
                onPick: (v) {
                  setState(() => _agent = v);
                  reload();
                },
              ),
            ],
          ),
          SheetHint(
            '${context.t('egress.log.entries', count: _log.length)}'
            '${!_onlyBlocked && blocked > 0 ? context.t('egress.log.withBlocked', args: {'blocked': blocked}) : ''}'
            ' · ${context.t('egress.log.refresh')}',
          ),
          if (_log.isEmpty) Quiet(context.t(_onlyBlocked ? 'egress.log.noBlockedEvents' : 'egress.log.noEvents')),
          SheetRows([
            for (final e in _log)
              SheetLine(
                title: e['host'] as String? ?? '',
                small:
                    '${fmtWhen(e['created_at'], lang, seconds: true)} · '
                    '${(e['agent_slug'] as String? ?? '').isEmpty ? '—' : e['agent_slug']} · ${e['method'] ?? ''}',
                trailing: StatusDot(
                  context.t(e['allowed'] == true ? 'egress.log.allowed' : 'egress.log.blocked'),
                  color: e['allowed'] == true ? c.textSuccess : c.textDanger,
                ),
              ),
          ]),
        ],
      ),
    ];
  }

  List<Widget> _list(BuildContext context) {
    final edit = widget.admin.me.isSecurity;
    return [
      SheetCard(
        title: context.t('egress.templates'),
        action: edit
            ? SheetLink(key: const ValueKey('template-new'), label: context.t('egress.newTemplate'), onTap: _create)
            : null,
        children: [
          SheetHint(context.t('egress.catalogDesc')),
          if (_templates.isEmpty) Quiet(context.t(edit ? 'egress.noTemplatesHint' : 'egress.noTemplatesAdmin')),
          SheetRows([
            for (final t in _templates)
              SheetLine(
                key: ValueKey('template:${t['id']}'),
                title: t['name'] as String? ?? '',
                small: [
                  _assigned(context, jsonList(t['agents']).length),
                  if ((t['description'] as String? ?? '').isNotEmpty) t['description'] as String,
                ].join(' · '),
                mono: () {
                  final hosts = jsonList(t['hosts']);
                  if (hosts.isEmpty) return context.t('egress.noHosts');
                  return [
                    hosts.take(4).map((h) => '${h['pattern']}').join(', '),
                    if (hosts.length > 4) context.t('egress.moreHosts', args: {'count': hosts.length - 4}),
                  ].join(' ');
                }(),
                trailing: Icon(AppIcons.chevron.of(context), size: 18, color: context.colors.textMuted),
                onTap: () => _open(t['id'] as String? ?? ''),
              ),
          ]),
        ],
      ),
      if (_builtin.isNotEmpty)
        SheetCard(
          title: context.t('egress.catalog'),
          children: [
            SheetRows([
              for (final b in _builtin)
                SheetLine(
                  title: b['name'] as String? ?? '',
                  small: b['description'] as String? ?? '',
                  mono: jsonList(b['hosts']).map((h) => '${h['pattern']}').join(', '),
                  onTap: b['imported'] == true && (b['template_id'] as String? ?? '').isNotEmpty
                      ? () => _open(b['template_id'] as String)
                      : null,
                  trailing: b['imported'] == true
                      ? SheetBadge(context.t('egress.adopted'))
                      : edit
                      ? SheetLink(
                          key: ValueKey('adopt:${b['slug']}'),
                          label: context.t('egress.adopt'),
                          onTap: busy ? null : () => run(() => _api.post('/egress/builtin/${b['slug']}', const {})),
                        )
                      : null,
                ),
            ]),
          ],
        ),
    ];
  }

  Future<void> _create() async {
    final id = await openAdminPage<String>(context, _NewTemplatePage(_api));
    if (!mounted || id == null) return;
    await reload();
    if (mounted) await _open(id);
  }
}

SheetLine _host(
  BuildContext context,
  Map<String, dynamic> h, {
  required bool edit,
  required Future<void> Function() onRemove,
}) {
  final note = h['note'] as String? ?? '';
  final pattern = h['pattern'] as String? ?? '';
  return SheetLine(
    title: pattern,
    small: note.isEmpty ? null : note,
    trailing: !edit
        ? null
        : SheetIcon(
            key: ValueKey('host-remove:${h['id']}'),
            icon: AppIcons.delete,
            label: '$pattern: ${context.t('egress.log.removeHost')}',
            onTap: () async {
              final ok = await confirmDanger(context, title: pattern, yes: context.t('egress.log.removeHost'));
              if (ok) await onRemove();
            },
          ),
  );
}

/// Two fields and one button; what the server refuses stays under them.
class _AddHost extends StatefulWidget {
  const _AddHost({required this.onAdd});

  final Future<void> Function(String pattern, String note) onAdd;

  @override
  State<_AddHost> createState() => _AddHostState();
}

class _AddHostState extends State<_AddHost> {
  final _pattern = TextEditingController();
  final _note = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _pattern.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    final pattern = _pattern.text.trim();
    if (pattern.isEmpty || _busy) return;
    setState(() => _busy = true);
    try {
      await widget.onAdd(pattern, _note.text.trim());
      _pattern.clear();
      _note.clear();
      _error = null;
    } on ApiException catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          key: const ValueKey('host-pattern'),
          controller: _pattern,
          autocorrect: false,
          keyboardType: TextInputType.url,
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _add(),
          decoration: sheetField(context, context.t('egress.log.hostPlaceholder')),
        ),
        const SizedBox(height: 6),
        TextField(
          key: const ValueKey('host-note'),
          controller: _note,
          onSubmitted: (_) => _add(),
          decoration: sheetField(context, context.t('egress.log.notePlaceholder')),
        ),
        if (_error != null) SheetError(_error!),
        SheetLink(
          key: const ValueKey('host-add'),
          quiet: true,
          label: context.t('egress.log.addHost'),
          onTap: _busy || _pattern.text.trim().isEmpty ? null : _add,
        ),
      ],
    ),
  );
}

/// Answers with the new template's id.
class _NewTemplatePage extends StatefulWidget {
  const _NewTemplatePage(this.api);

  final CoveyApi api;

  @override
  State<_NewTemplatePage> createState() => _NewTemplatePageState();
}

class _NewTemplatePageState extends State<_NewTemplatePage> {
  final _name = TextEditingController();
  final _description = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    if (_busy || _name.text.trim().isEmpty) return;
    setState(() => _busy = true);
    try {
      final made = jsonMap(
        await widget.api.post('/egress/templates', {
          'name': _name.text.trim(),
          'description': _description.text.trim(),
        }),
      );
      if (mounted) Navigator.of(context).pop(made['id'] as String? ?? '');
      return;
    } on ApiException catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => AdminPage(
    title: context.t('egress.newTemplate'),
    intro: context.t('egress.createTemplateDesc'),
    error: _error,
    children: [
      const SizedBox(height: 12),
      TextField(
        key: const ValueKey('template-name'),
        controller: _name,
        autofocus: true,
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) => _create(),
        decoration: sheetField(context, context.t('egress.createTemplateName')),
      ),
      const SizedBox(height: 8),
      TextField(
        key: const ValueKey('template-description'),
        controller: _description,
        onSubmitted: (_) => _create(),
        decoration: sheetField(context, context.t('egress.createTemplateOptDesc')),
      ),
      SheetButtons(
        save: context.t('egress.createTemplateCreate'),
        onSave: _busy || _name.text.trim().isEmpty ? null : _create,
        onCancel: () => Navigator.of(context).pop(),
      ),
    ],
  );
}

class _TemplatePage extends StatefulWidget {
  const _TemplatePage({required this.admin, required this.id});

  final Admin admin;
  final String id;

  @override
  State<_TemplatePage> createState() => _TemplatePageState();
}

class _TemplatePageState extends State<_TemplatePage> with AdminReads {
  Map<String, dynamic>? _template;

  CoveyApi get _api => widget.admin.api;

  @override
  Future<void> read() async {
    final all = jsonList(await _api.get('/egress/templates'));
    final found = all.where((t) => t['id'] == widget.id);
    if (mounted) setState(() => _template = found.isEmpty ? null : found.first);
  }

  Future<void> _delete(Map<String, dynamic> t) async {
    final used = jsonList(t['agents']).length;
    final ok = await confirmDanger(
      context,
      title: context.t('egress.deleteTemplateTitle', args: {'name': t['name']}),
      text: used == 0
          ? context.t('egress.deleteNoAgents')
          : used == 1
          ? context.t('egress.deleteWithAgentsOne', args: {'count': 1})
          : context.t('egress.deleteWithAgentsOther', args: {'count': used}),
      yes: context.t('modal.delete'),
    );
    if (!ok || !mounted) return;
    try {
      await _api.delete('/egress/templates/${widget.id}');
      if (mounted) Navigator.of(context).pop();
    } on ApiException catch (e) {
      if (mounted) setState(() => error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = _template;
    final edit = widget.admin.me.isSecurity;
    final description = t?['description'] as String? ?? '';
    return AdminPage(
      title: t?['name'] as String? ?? context.t('egress.templates'),
      intro: description.isEmpty ? null : description,
      error: error,
      loading: loading,
      onRefresh: reload,
      actions: [
        if (edit && t != null)
          SheetIcon(
            key: const ValueKey('template-delete'),
            icon: AppIcons.delete,
            label: context.t('egress.deleteTemplate'),
            onTap: () => _delete(t),
          ),
      ],
      children: [
        if (!loading && t == null && error == null) Quiet(context.t('egress.notFound')),
        if (t != null) ...[
          SheetCard(
            title: context.t('egress.allowedHosts'),
            children: [
              if (jsonList(t['hosts']).isEmpty) Quiet(context.t('egress.emptyHosts')),
              SheetRows([
                for (final h in jsonList(t['hosts']))
                  _host(
                    context,
                    h,
                    edit: edit && !busy,
                    onRemove: () => run(() => _api.delete('/egress/template-hosts/${h['id']}')),
                  ),
              ]),
              if (edit)
                _AddHost(
                  onAdd: (pattern, note) async {
                    await _api.post('/egress/templates/${widget.id}/hosts', {'pattern': pattern, 'note': note});
                    await reload();
                  },
                ),
            ],
          ),
          SheetCard(
            title: context.t('egress.usedBy'),
            children: [
              if (jsonList(t['agents']).isEmpty) Quiet(context.t('egress.notUsed')),
              SheetRows([
                for (final a in jsonList(t['agents']))
                  SheetLine(
                    title: (a['display_name'] as String? ?? '').isEmpty
                        ? a['slug'] as String? ?? ''
                        : a['display_name'] as String,
                    small: a['slug'] as String? ?? '',
                    trailing: Icon(AppIcons.chevron.of(context), size: 18, color: context.colors.textMuted),
                    onTap: () => openAgent(
                      context,
                      widget.admin,
                      id: a['id'] as String? ?? '',
                      name: a['display_name'] as String? ?? '',
                      slug: a['slug'] as String? ?? '',
                      tab: AgentPanelTab.tools,
                    ),
                  ),
              ]),
            ],
          ),
        ],
      ],
    );
  }
}
