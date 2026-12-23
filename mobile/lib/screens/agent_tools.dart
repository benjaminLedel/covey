import 'package:flutter/material.dart';

import '../agent_work.dart';
import '../api.dart';
import '../i18n.dart';
import '../icons.dart';
import '../models.dart';
import '../theme.dart';
import 'agent_parts.dart';

enum _Kind { systems, mcp, skills }

/// What the agent can do (#873, the web's tools and skills): the systems it
/// reaches with their actions, the tools of the connected MCP servers, and the
/// skills it loads.
class AgentTools extends StatefulWidget {
  const AgentTools({
    super.key,
    required this.api,
    required this.agentId,
    required this.mayManage,
    required this.mayAssign,
  });

  final CoveyApi api;
  final String agentId;

  /// Change the agent: its skills.
  final bool mayManage;

  /// Decide which tools reach it.
  final bool mayAssign;

  @override
  State<AgentTools> createState() => _AgentToolsState();
}

class _AgentToolsState extends State<AgentTools> {
  _Kind _kind = _Kind.systems;

  @override
  Widget build(BuildContext context) => ListView(
    key: ValueKey(_kind),
    padding: sheetPadding(context, top: 4),
    children: [
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: CapsuleTabs(
          name: 'tools',
          small: true,
          selected: _kind,
          onSelect: (k) => setState(() => _kind = k),
          tabs: [
            (_Kind.systems, context.t('agent.tooling.subSystems')),
            (_Kind.mcp, context.t('agent.tooling.subMCP')),
            (_Kind.skills, context.t('agent.tabs.skills')),
          ],
        ),
      ),
      const SizedBox(height: 6),
      switch (_kind) {
        _Kind.systems => _Systems(api: widget.api, agentId: widget.agentId),
        _Kind.mcp => _Mcp(api: widget.api, agentId: widget.agentId, mayAssign: widget.mayAssign),
        _Kind.skills => _Skills(api: widget.api, agentId: widget.agentId, mayManage: widget.mayManage),
      },
    ],
  );
}

/// The names of the actions in a system's part of the prompt, which writes
/// them as `name {"param": …}`. Read from what the agent reads, so the two
/// cannot drift apart; where nothing is found the text itself stays.
List<String> actionNames(String doc) =>
    {for (final m in RegExp(r'(?:^|[\s,(])([a-z][a-z0-9_]{2,})\s*\{').allMatches(doc)) m[1]!}.toList();

/// What the three views share: read once, show the failure in words.
mixin _Reads<T extends StatefulWidget> on State<T> {
  String? error;
  bool busy = false;

  Future<void> read();

  @override
  void initState() {
    super.initState();
    _guard(read);
  }

  Future<void> _guard(Future<void> Function() act) async {
    try {
      await act();
      if (mounted) setState(() {});
    } on ApiException catch (e) {
      if (mounted) setState(() => error = e.message);
    }
  }

  /// Does [act] and reads again. True when it went through.
  Future<bool> run(Future<void> Function() act) async {
    setState(() {
      busy = true;
      error = null;
    });
    await _guard(() async {
      await act();
      await read();
    });
    if (mounted) setState(() => busy = false);
    return error == null;
  }
}

// --- Systems -----------------------------------------------------------------

class _Systems extends StatefulWidget {
  const _Systems({required this.api, required this.agentId});

  final CoveyApi api;
  final String agentId;

  @override
  State<_Systems> createState() => _SystemsState();
}

class _SystemsState extends State<_Systems> with _Reads {
  List<AgentSystem>? _systems;
  final _open = <String>{};

  @override
  Future<void> read() async => _systems = await widget.api.agentSystems(widget.agentId);

  @override
  Widget build(BuildContext context) {
    final all = _systems;
    final others = [
      for (final s in all ?? const <AgentSystem>[])
        if (!s.access) s,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetHint(context.t('agent.tooling.systemsDesc')),
        if (error != null) SheetError(error!),
        if (all == null && error == null) SheetHint(context.t('common.loading')),
        if (all != null && others.length == all.length)
          Padding(padding: const EdgeInsets.only(top: 10), child: SheetHint(context.t('agent.tooling.noAccess'))),
        for (final s in all ?? const <AgentSystem>[])
          if (s.access) _card(context, s),
        if (others.isNotEmpty)
          SheetCard(
            title: context.t('agent.tooling.otherSystems'),
            children: [
              SheetHint(context.t('agent.tooling.otherSystemsDesc')),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final s in others)
                    SheetBadge(
                      [s.label.isEmpty ? s.name : s.label, if (!s.enabled) context.t('agent.tooling.off')].join(' · '),
                      tone: s.enabled ? null : context.colors.textMuted,
                    ),
                ],
              ),
            ],
          ),
      ],
    );
  }

  Widget _card(BuildContext context, AgentSystem s) {
    final open = _open.contains(s.name);
    final actions = actionNames(s.doc);
    return SheetCard(
      title: s.label.isEmpty ? s.name : s.label,
      action: s.enabled
          ? null
          : SheetBadge(context.t('agent.tooling.notEnabledBadge'), tone: context.colors.textDanger),
      children: [
        if (s.description.isNotEmpty) SheetMore(s.description),
        if (s.scopes.isNotEmpty) SheetHint('scope: ${s.scopes.join(', ')}'),
        if (s.tools.isNotEmpty) SheetHint(context.t('agent.tooling.restricted', args: {'tools': s.tools.join(', ')})),
        if (s.doc.isEmpty)
          SheetHint(s.enabled ? context.t('agent.tooling.noActions') : context.t('agent.tooling.noActionsDisabled'))
        else ...[
          if (actions.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(spacing: 6, runSpacing: 6, children: [for (final a in actions) SheetBadge(a, mono: true)]),
            ),
          // The names say what goes, the text how.
          SheetLink(
            key: ValueKey('system-doc:${s.name}'),
            label: context.t('agent.tooling.showDoc'),
            quiet: true,
            onTap: () => setState(() => open ? _open.remove(s.name) : _open.add(s.name)),
          ),
          if (open) SheetCode(s.doc),
        ],
      ],
    );
  }
}

// --- MCP ---------------------------------------------------------------------

class _Mcp extends StatefulWidget {
  const _Mcp({required this.api, required this.agentId, required this.mayAssign});

  final CoveyApi api;
  final String agentId;
  final bool mayAssign;

  @override
  State<_Mcp> createState() => _McpState();
}

class _McpState extends State<_Mcp> with _Reads {
  List<McpServer>? _servers;

  /// What the server holds per MCP server, and what is ticked but not saved.
  /// An empty list means every tool.
  final _held = <String, List<String>>{};
  final _draft = <String, Set<String>>{};

  @override
  Future<void> read() async {
    final servers = await widget.api.mcpServers();
    for (final s in servers) {
      _held[s.name] = await widget.api.mcpTools(widget.agentId, s.name);
    }
    _servers = servers;
  }

  @override
  Widget build(BuildContext context) {
    final servers = _servers;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetHint(context.t('agent.tools.desc')),
        if (error != null) SheetError(error!),
        if (servers == null && error == null) SheetHint(context.t('common.loading')),
        if (servers != null && servers.isEmpty)
          Padding(padding: const EdgeInsets.only(top: 10), child: SheetHint(context.t('agent.tools.noMcp'))),
        for (final s in servers ?? const <McpServer>[]) _card(context, s),
      ],
    );
  }

  Widget _card(BuildContext context, McpServer s) {
    final held = _held[s.name] ?? const [];
    final draft = _draft[s.name];
    final all = {for (final t in s.tools) t.name};
    final chosen = draft ?? (held.isEmpty ? all : held.toSet());
    final every = draft == null ? held.isEmpty : chosen.containsAll(all);
    final small = context.type.bodyMedium?.copyWith(color: context.colors.textPrimary);
    void toggle(String tool, bool on) => setState(() {
      final next = {...chosen};
      on ? next.add(tool) : next.remove(tool);
      _draft[s.name] = next;
    });
    return SheetCard(
      title: s.label.isEmpty ? s.name : s.label,
      action: SheetBadge(
        !s.enabled
            ? context.t('agent.tools.deactivated')
            : every
            ? context.t('agent.tools.allAllowed')
            : context.t('agent.tools.allowedOf', args: {'sel': chosen.length, 'total': s.tools.length}),
      ),
      children: [
        if (s.tools.isEmpty) SheetHint(context.t('agent.tools.noTools')),
        if (s.tools.isNotEmpty)
          SwitchListTile.adaptive(
            key: ValueKey('mcp-all:${s.name}'),
            contentPadding: EdgeInsets.zero,
            title: Text(context.t('agent.tools.allTools'), style: small),
            value: every,
            onChanged: widget.mayAssign && !busy
                ? (on) => setState(
                    () => _draft[s.name] = on ? all : {...chosen}
                      ..removeAll(on ? const {} : {all.last}),
                  )
                : null,
          ),
        for (final t in s.tools)
          CheckboxListTile(
            key: ValueKey('mcp-tool:${s.name}:${t.name}'),
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text(t.name, style: small?.copyWith(fontFamily: 'Menlo', fontSize: 12.5)),
            subtitle: t.description.isEmpty ? null : Text(t.description, style: context.type.bodySmall),
            value: every || chosen.contains(t.name),
            onChanged: widget.mayAssign && !busy ? (on) => toggle(t.name, on ?? false) : null,
          ),
        if (draft != null)
          SheetButtons(
            save: context.t('agent.tools.save'),
            // Nothing ticked is not "none" to the server but "all": there is
            // no way to say none here, and the button must not pretend so.
            onSave: busy || chosen.isEmpty
                ? null
                : () async {
                    final tools = chosen.containsAll(all) ? const <String>[] : (chosen.toList()..sort());
                    if (await run(() => widget.api.setMcpTools(widget.agentId, s.name, tools)) && mounted) {
                      setState(() => _draft.remove(s.name));
                    }
                  },
            onCancel: busy ? null : () => setState(() => _draft.remove(s.name)),
          ),
      ],
    );
  }
}

// --- Skills ------------------------------------------------------------------

const _entry = 'SKILL.md';

class _Skills extends StatefulWidget {
  const _Skills({required this.api, required this.agentId, required this.mayManage});

  final CoveyApi api;
  final String agentId;
  final bool mayManage;

  @override
  State<_Skills> createState() => _SkillsState();
}

class _SkillsState extends State<_Skills> with _Reads {
  List<Skill>? _own;
  List<Skill> _library = const [];

  /// The form that is open: a new skill, or the one being changed.
  bool _writing = false;
  Skill? _changing;
  bool _importing = false;

  @override
  Future<void> read() async {
    _own = await widget.api.agentSkills(widget.agentId);
    try {
      _library = await widget.api.skillLibrary();
    } on ApiException {
      // What the agent has stands without the library.
    }
  }

  Future<void> _remove(Skill s) async {
    final yes = await confirmDanger(
      context,
      title: context.t('skills.deleteConfirm', args: {'name': s.name}),
      yes: context.t('skills.delete'),
    );
    if (yes && mounted) await run(() => widget.api.deleteSkill(s.id));
  }

  /// The skill as it is now, not as the list had it: a save replaces it whole,
  /// and a change somebody made in between would be gone.
  Future<void> _change(Skill s) async {
    setState(() => busy = true);
    try {
      final now = await widget.api.skill(s.id);
      if (mounted) setState(() => _changing = now);
    } on ApiException catch (e) {
      if (mounted) setState(() => error = e.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final own = _own;
    final names = {
      for (final s in own ?? const <Skill>[])
        if (s.own) s.name,
    };
    final linked = _library.where((s) => s.assignedTo.contains(widget.agentId));
    final free = _library.where((s) => !s.assignedTo.contains(widget.agentId)).toList();
    final small = context.type.bodyMedium?.copyWith(color: context.colors.textPrimary);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetHint(context.t('agent.skills.desc')),
        if (error != null) SheetError(error!),
        if (own == null && error == null) SheetHint(context.t('common.loading')),
        if (own != null && widget.mayManage && !_writing && _changing == null && !_importing) ...[
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            // A choice is an act here; the field goes back to its prompt.
            key: ValueKey('skill-link:${free.map((s) => s.id).join()}'),
            isExpanded: true,
            decoration: InputDecoration(labelText: context.t('agent.skills.linkLibrary'), isDense: true),
            hint: Text(
              free.isEmpty ? context.t('agent.skills.noMoreLibrary') : context.t('agent.skills.selectSkill'),
              style: small,
            ),
            items: [
              for (final s in free)
                DropdownMenuItem(
                  value: s.id,
                  child: Text(s.name, style: small),
                ),
            ],
            onChanged: busy || free.isEmpty
                ? null
                : (id) {
                    if (id != null) run(() => widget.api.linkSkill(id, widget.agentId));
                  },
          ),
          Wrap(
            spacing: 16,
            children: [
              SheetLink(
                key: const ValueKey('skill-new'),
                label: context.t('agent.skills.newOwn'),
                quiet: true,
                onTap: () => setState(() => _writing = true),
              ),
              SheetLink(
                key: const ValueKey('skill-import'),
                label: context.t('skills.import'),
                quiet: true,
                onTap: () => setState(() => _importing = true),
              ),
            ],
          ),
        ],
        if (_importing)
          _Import(
            api: widget.api,
            agentId: widget.agentId,
            onImported: () => run(() async {}),
            onClose: () => setState(() => _importing = false),
          ),
        if (_writing || _changing != null)
          _SkillForm(
            key: ValueKey(_changing?.id ?? 'new'),
            skill: _changing,
            busy: busy,
            onCancel: () => setState(() {
              _writing = false;
              _changing = null;
            }),
            onSave: (body) async {
              final at = _changing;
              final done = await run(
                () => at == null ? widget.api.createSkill(widget.agentId, body) : widget.api.saveSkill(at.id, body),
              );
              if (done && mounted) {
                setState(() {
                  _writing = false;
                  _changing = null;
                });
              }
            },
          ),
        if (own != null && own.isEmpty)
          Padding(padding: const EdgeInsets.only(top: 10), child: SheetHint(context.t('agent.skills.none'))),
        for (final s in own ?? const <Skill>[])
          SheetCard(
            title: s.name,
            action: SheetBadge(s.own ? context.t('agent.skills.own') : context.t('agent.skills.fromLibrary')),
            children: [
              SheetHint(s.description),
              SheetHint(context.t('agent.skills.fileCount', args: {'count': s.files.length})),
              if (widget.mayManage)
                Wrap(
                  spacing: 16,
                  children: s.own
                      ? [
                          SheetLink(
                            key: ValueKey('skill-edit:${s.id}'),
                            label: context.t('skills.edit'),
                            quiet: true,
                            onTap: busy ? null : () => _change(s),
                          ),
                          SheetLink(
                            key: ValueKey('skill-delete:${s.id}'),
                            label: context.t('skills.delete'),
                            quiet: true,
                            danger: true,
                            onTap: busy ? null : () => _remove(s),
                          ),
                        ]
                      : [_unlink(context, s)],
                ),
            ],
          ),
        // Linked and without effect: the agent's own skill of that name wins.
        for (final s in linked)
          if (names.contains(s.name))
            SheetCard(
              title: s.name,
              children: [SheetHint(context.t('agent.skills.shadowed')), if (widget.mayManage) _unlink(context, s)],
            ),
      ],
    );
  }

  Widget _unlink(BuildContext context, Skill s) => SheetLink(
    key: ValueKey('skill-unlink:${s.id}'),
    label: context.t('agent.skills.unlink'),
    quiet: true,
    onTap: busy ? null : () => run(() => widget.api.unlinkSkill(s.id, widget.agentId)),
  );
}

/// A skill of the agent's own: name, when to use it, and its instructions.
/// Its other files and fields go back untouched; adding files stays with the
/// web, where they are at hand.
class _SkillForm extends StatefulWidget {
  const _SkillForm({super.key, this.skill, required this.busy, required this.onSave, required this.onCancel});

  final Skill? skill;
  final bool busy;
  final ValueChanged<Map<String, Object?>> onSave;
  final VoidCallback onCancel;

  @override
  State<_SkillForm> createState() => _SkillFormState();
}

class _SkillFormState extends State<_SkillForm> {
  late final _name = TextEditingController(text: widget.skill?.name);
  late final _description = TextEditingController(text: widget.skill?.description);
  late final _text = TextEditingController(
    text: widget.skill?.files.where((f) => f.path == _entry).firstOrNull?.content,
  );

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    _text.dispose();
    super.dispose();
  }

  Map<String, Object?> get _body {
    final raw = widget.skill?.raw ?? const {};
    return {
      'name': _name.text.trim(),
      'description': _description.text.trim(),
      'license': raw['license'] ?? '',
      'compatibility': raw['compatibility'] ?? '',
      'allowed_tools': raw['allowed_tools'] ?? '',
      'metadata': raw['metadata'] ?? const <String, String>{},
      'files': [
        {'path': _entry, 'content': _text.text},
        for (final f in raw['files'] as List? ?? const [])
          if (f is Map && f['path'] != _entry) f,
      ],
    };
  }

  @override
  Widget build(BuildContext context) {
    final style = context.type.bodyMedium?.copyWith(color: context.colors.textPrimary);
    final ready = [_name, _description, _text].every((f) => f.text.trim().isNotEmpty);
    Widget field(TextEditingController at, String hint, String key, {int lines = 1}) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: TextField(
        key: ValueKey(key),
        controller: at,
        minLines: lines,
        maxLines: lines == 1 ? 1 : 16,
        autocorrect: false,
        onChanged: (_) => setState(() {}),
        style: style,
        decoration: sheetField(context, hint),
      ),
    );
    return SheetCard(
      title: widget.skill?.name ?? context.t('agent.skills.newOwn'),
      children: [
        field(_name, context.t('skills.name'), 'skill-name'),
        field(_description, context.t('skills.descriptionPlaceholder'), 'skill-description', lines: 2),
        field(_text, _entry, 'skill-text', lines: 8),
        SheetButtons(
          save: context.t('skills.save'),
          onSave: ready && !widget.busy ? () => widget.onSave(_body) : null,
          onCancel: widget.busy ? null : widget.onCancel,
        ),
      ],
    );
  }
}

/// Skills from a link, in two steps: first what is there and what is wrong
/// with it, storing nothing, then those that are ticked.
class _Import extends StatefulWidget {
  const _Import({required this.api, required this.agentId, required this.onImported, required this.onClose});

  final CoveyApi api;
  final String agentId;
  final VoidCallback onImported;
  final VoidCallback onClose;

  @override
  State<_Import> createState() => _ImportState();
}

class _ImportState extends State<_Import> {
  final _url = TextEditingController();
  bool _replace = false;
  bool _busy = false;
  SkillImport? _check;
  Set<String> _picked = {};
  int? _done;
  String? _error;

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _go({required bool dryRun}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await widget.api.importSkills(
        widget.agentId,
        url: _url.text.trim(),
        dryRun: dryRun,
        replace: _replace,
        names: dryRun ? null : _picked.toList(),
      );
      if (!mounted) return;
      setState(() {
        _check = r;
        if (dryRun) {
          _picked = {
            for (final s in r.skills)
              if (s.problems.isEmpty) s.name,
          };
        } else if (r.imported > 0) {
          _done = r.imported;
        }
      });
      if (!dryRun && r.imported > 0) widget.onImported();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final check = _check;
    final done = _done;
    final style = context.type.bodyMedium?.copyWith(color: context.colors.textPrimary);
    return SheetCard(
      title: context.t('skills.import'),
      action: IconButton(
        tooltip: context.t('skills.importClose'),
        icon: Icon(AppIcons.close.of(context), size: 18),
        onPressed: _busy ? null : widget.onClose,
      ),
      children: [
        if (done != null)
          Text(context.t('skills.importDone', count: done), style: style)
        else ...[
          TextField(
            key: const ValueKey('skill-url'),
            controller: _url,
            autocorrect: false,
            keyboardType: TextInputType.url,
            onChanged: (_) => setState(() => _check = null),
            style: style,
            decoration: sheetField(context, context.t('skills.importFromUrl')),
          ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: Text(context.t('skills.importReplace'), style: style),
            value: _replace,
            onChanged: _busy
                ? null
                : (v) => setState(() {
                    _replace = v;
                    _check = null;
                  }),
          ),
          if (_error != null) SheetError(_error!),
          for (final s
              in check?.skills ?? const <({String name, String description, bool exists, List<String> problems})>[])
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text(s.exists ? '${s.name} · ${context.t('skills.importExists')}' : s.name, style: style),
              subtitle: Text(
                s.problems.isEmpty ? s.description : s.problems.join('\n'),
                style: context.type.bodySmall?.copyWith(color: s.problems.isEmpty ? null : context.colors.textDanger),
              ),
              value: _picked.contains(s.name),
              onChanged: s.problems.isNotEmpty || _busy
                  ? null
                  : (on) => setState(() => on ?? false ? _picked.add(s.name) : _picked.remove(s.name)),
            ),
          SheetButtons(
            save: check == null
                ? context.t('skills.importCheck')
                : context.t('skills.importRun', count: _picked.length),
            onSave: _busy || _url.text.trim().isEmpty || (check != null && _picked.isEmpty)
                ? null
                : () => _go(dryRun: check == null),
            onCancel: _busy ? null : widget.onClose,
          ),
        ],
      ],
    );
  }
}
