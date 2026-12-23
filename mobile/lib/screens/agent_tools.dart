import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../admin/kit.dart';
import '../admin/targets_setup.dart';
import '../agent_work.dart';
import '../api.dart';
import '../format.dart';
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
    required this.maySetUp,
    this.onSetUp,
  });

  /// To the setup of a system the organisation has not turned on yet; null
  /// where this person may not.
  final Future<void> Function(String system)? onSetUp;

  /// Turn systems on for the organisation and hand out its keys.
  final bool maySetUp;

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
        _Kind.systems => _Systems(
          api: widget.api,
          agentId: widget.agentId,
          mayManage: widget.mayManage,
          maySetUp: widget.maySetUp,
          onSetUp: widget.onSetUp,
        ),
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

/// ACCESS.md with the line for [system]: an existing one is replaced, since two
/// would leave it to the parser which of them counts.
String withAccess(String text, String system, List<String> scopes) {
  final own = RegExp('^\\s*-?\\s*system:\\s*${RegExp.escape(system)}(?=[\\s,]|\$)');
  final kept = text.split('\n').where((l) => !own.hasMatch(l)).join('\n').trimRight();
  final line = '- system: $system${scopes.isEmpty ? '' : ' scope: ${scopes.join(',')}'}';
  return '${kept.isEmpty ? '' : '$kept\n'}$line\n';
}

// --- Systems -----------------------------------------------------------------

/// The systems of an agent that is only just being made (#917): those its role
/// brings, those its brief suggests, the others behind a tap.
class SystemsPicker extends StatelessWidget {
  const SystemsPicker({super.key, required this.api, required this.me, required this.agentId});

  final CoveyApi api;
  final Me me;
  final String agentId;

  @override
  Widget build(BuildContext context) => _Systems(
    api: api,
    agentId: agentId,
    mayManage: true,
    maySetUp: me.isSecurity,
    onSetUp: me.isSecurity
        ? (system) => openAdminPage<void>(context, TargetSetupPage((api: api, me: me), system))
        : null,
    picking: true,
  );
}

class _Systems extends StatefulWidget {
  const _Systems({
    required this.api,
    required this.agentId,
    required this.mayManage,
    required this.maySetUp,
    this.onSetUp,
    this.picking = false,
  });

  final Future<void> Function(String system)? onSetUp;

  final CoveyApi api;
  final String agentId;
  final bool mayManage;
  final bool maySetUp;

  /// One short list instead of what each system can do ([SystemsPicker]).
  final bool picking;

  @override
  State<_Systems> createState() => _SystemsState();
}

class _SystemsState extends State<_Systems> with _Reads {
  List<AgentSystem>? _systems;
  final _open = <String>{};

  /// The system being connected, what it offers, and what is ticked.
  String? _connecting;
  ({List<String> scopes, List<String> storedKeys})? _offer;
  final _scopes = <String>{};

  /// While [_Systems.picking]: also what nothing suggests.
  bool _all = false;

  /// Said after connecting where the organisation's key is still missing.
  bool _keyMissing = false;

  @override
  Future<void> read() async => _systems = await widget.api.agentSystems(widget.agentId);

  Future<void> _connect(AgentSystem s) async {
    setState(() {
      _connecting = s.name;
      _offer = null;
      _keyMissing = false;
      error = null;
    });
    await _guard(() async {
      final offer = await widget.api.targetSetup(s.name);
      if (_connecting != s.name) return;
      _offer = offer;
      // The first two, as the web's assistant proposes them: reading and writing.
      _scopes
        ..clear()
        ..addAll(offer.scopes.take(2));
    });
  }

  /// Writes the agent's line in ACCESS.md, over the files as they are now, and
  /// hands it the organisation's stored keys where the person may do that:
  /// without them the agent has the access and is still refused (#654).
  Future<void> _save(String system) async {
    final offer = _offer!;
    final ok = await run(() async {
      final config = await widget.api.agentConfig(widget.agentId);
      await widget.api.saveAgentConfig(widget.agentId, {
        ...config.files,
        'ACCESS.md': withAccess(config.file('ACCESS.md'), system, [
          for (final s in offer.scopes)
            if (_scopes.contains(s)) s,
        ]),
      });
      if (widget.maySetUp) {
        for (final key in offer.storedKeys) {
          await widget.api.assignSecret(key, widget.agentId);
        }
      }
    });
    if (ok && mounted) {
      setState(() {
        _connecting = null;
        _keyMissing = !widget.maySetUp && offer.storedKeys.isNotEmpty;
      });
    }
  }

  Widget _connectForm(BuildContext context, AgentSystem s) {
    final offer = _offer;
    if (offer == null) return error == null ? SheetHint(context.t('common.loading')) : const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final scope in offer.scopes)
          CheckboxListTile(
            key: ValueKey('scope:$scope'),
            contentPadding: EdgeInsets.zero,
            dense: true,
            controlAffinity: ListTileControlAffinity.leading,
            value: _scopes.contains(scope),
            title: Text(scope, style: context.type.bodyMedium?.copyWith(color: context.colors.textPrimary)),
            onChanged: busy ? null : (on) => setState(() => on! ? _scopes.add(scope) : _scopes.remove(scope)),
          ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton(
              key: const ValueKey('connect-save'),
              // A line without a scope is an access without a limit in writing.
              onPressed: busy || (offer.scopes.isNotEmpty && _scopes.isEmpty) ? null : () => _save(s.name),
              child: Text(context.t('targets.wizard.writeAccess')),
            ),
            OutlinedButton(
              onPressed: busy ? null : () => setState(() => _connecting = null),
              child: Text(context.t('team.abbrechen')),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.picking) return _picker(context);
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
        if (_keyMissing) SheetHint(context.t('targets.wizard.accessNoKey')),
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
              SheetRows([for (final s in others) _line(context, s)]),
            ],
          ),
      ],
    );
  }

  Widget _picker(BuildContext context) {
    final all = _systems;
    final first = [
      for (final s in all ?? const <AgentSystem>[])
        if (s.access || s.suggested) s,
    ];
    final short = !_all && first.isNotEmpty;
    final shown = short ? first : all ?? const <AgentSystem>[];
    final more = (all?.length ?? 0) - first.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (error != null) SheetError(error!),
        if (_keyMissing) SheetHint(context.t('targets.wizard.accessNoKey')),
        if (all == null && error == null) SheetHint(context.t('common.loading')),
        if (shown.isNotEmpty)
          SheetCard(
            title: context.t('agent.tooling.subSystems'),
            children: [
              SheetRows([for (final s in shown) _line(context, s)]),
            ],
          ),
        if (short && more > 0)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              key: const ValueKey('systems-all'),
              onPressed: () => setState(() => _all = true),
              child: Text(context.t('newAgent.accessAll', args: {'n': more})),
            ),
          ),
      ],
    );
  }

  SheetLine _line(BuildContext context, AgentSystem s) => SheetLine(
    title: s.label.isEmpty ? s.name : s.label,
    small: s.enabled || widget.onSetUp != null ? null : context.t('agent.tooling.askToEnable'),
    trailing: s.access && s.enabled
        ? SheetHint(context.t('newAgent.accessGiven'))
        : widget.mayManage && s.enabled && _connecting != s.name
        ? SheetLink(
            key: ValueKey('connect:${s.name}'),
            label: context.t('team.profil.verbinden'),
            onTap: busy ? null : () => _connect(s),
          )
        : !s.enabled && widget.onSetUp != null
        ? SheetLink(
            key: ValueKey('set-up:${s.name}'),
            label: context.t('targets.wizard.open'),
            quiet: true,
            onTap: () async {
              await widget.onSetUp!(s.name);
              if (mounted) await _guard(read);
            },
          )
        : null,
    below: _connecting == s.name ? _connectForm(context, s) : null,
  );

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
                          SheetIcon(
                            key: ValueKey('skill-edit:${s.id}'),
                            icon: AppIcons.edit,
                            label: context.t('skills.edit'),
                            onTap: busy ? null : () => _change(s),
                          ),
                          SheetIcon(
                            key: ValueKey('skill-delete:${s.id}'),
                            icon: AppIcons.delete,
                            label: context.t('skills.delete'),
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

/// A skill of the agent's own, as the web's editor has it: name, when to use
/// it, its files, and the optional fields of the format behind "Advanced".
/// The name is the skill's directory and its slash command, so it stands once
/// the skill exists; a file that is no text is kept or removed, not edited.
class _SkillForm extends StatefulWidget {
  const _SkillForm({super.key, this.skill, required this.busy, required this.onSave, required this.onCancel});

  final Skill? skill;
  final bool busy;
  final ValueChanged<Map<String, Object?>> onSave;
  final VoidCallback onCancel;

  @override
  State<_SkillForm> createState() => _SkillFormState();
}

/// A file in the form: its text to edit, or, for what is no text, itself.
class _DraftFile {
  _DraftFile(this.path, String content) : text = TextEditingController(text: content), raw = null;
  _DraftFile.from(Map<String, dynamic> f)
    : path = f['path'] as String? ?? '',
      raw = f['encoding'] == 'base64' ? f : null,
      text = TextEditingController(text: f['encoding'] == 'base64' ? '' : f['content'] as String? ?? '');

  final String path;
  final TextEditingController text;
  final Map<String, dynamic>? raw;

  Map<String, Object?> get body => raw ?? {'path': path, 'content': text.text};
}

class _SkillFormState extends State<_SkillForm> {
  late final Map<String, dynamic> _raw = widget.skill?.raw ?? const {};
  late final _name = TextEditingController(text: widget.skill?.name);
  late final _description = TextEditingController(text: widget.skill?.description);
  late final _license = TextEditingController(text: _raw['license'] as String?);
  late final _tools = TextEditingController(text: _raw['allowed_tools'] as String?);
  late final _needs = TextEditingController(text: _raw['compatibility'] as String?);

  /// Edited as "key: value" lines, the way it reads in SKILL.md.
  late final _metadata = TextEditingController(
    text: [for (final e in (_raw['metadata'] as Map? ?? const {}).entries) '${e.key}: ${e.value}'].join('\n'),
  );
  late final _files = [
    for (final f in _raw['files'] as List? ?? const [])
      if (f is Map<String, dynamic>) _DraftFile.from(f),
  ];
  late bool _advanced = [_license, _tools, _needs, _metadata].any((f) => f.text.isNotEmpty);

  @override
  void initState() {
    super.initState();
    // Without it the runtime does not know the directory as a skill.
    final at = _files.indexWhere((f) => f.path == _entry);
    _files.insert(0, at < 0 ? _DraftFile(_entry, '') : _files.removeAt(at));
  }

  @override
  void dispose() {
    for (final c in [_name, _description, _license, _tools, _needs, _metadata, for (final f in _files) f.text]) {
      c.dispose();
    }
    super.dispose();
  }

  Map<String, String> get _details => {
    for (final line in _metadata.text.split('\n'))
      if (line.indexOf(':') case final at when at > 0 && line.substring(0, at).trim().isNotEmpty)
        line.substring(0, at).trim(): line.substring(at + 1).trim(),
  };

  Map<String, Object?> get _body => {
    'name': _name.text.trim(),
    'description': _description.text.trim(),
    'license': _license.text.trim(),
    'compatibility': _needs.text.trim(),
    'allowed_tools': _tools.text.trim(),
    'metadata': _details,
    'files': [for (final f in _files) f.body],
  };

  Future<void> _add() async {
    final path = await askText(
      context,
      title: context.t('skills.addFile'),
      label: context.t('skills.name'),
      check: (p) => _files.any((f) => f.path == p) ? '„$p“: ${context.t('skills.importExists')}' : null,
    );
    if (path != null && mounted) setState(() => _files.add(_DraftFile(path, '')));
  }

  void _drop(_DraftFile f) {
    setState(() => _files.remove(f));
    // Its field is still on the screen until the next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) => f.text.dispose());
  }

  @override
  Widget build(BuildContext context) {
    final style = context.type.bodyMedium?.copyWith(color: context.colors.textPrimary);
    final code = style?.copyWith(fontFamily: 'Menlo', fontSize: 12.5, height: 1.45);
    final small = context.type.labelLarge?.copyWith(color: context.colors.textPrimary);
    final fresh = widget.skill == null;
    final ready = [_name, _description, _files.first.text].every((f) => f.text.trim().isNotEmpty);
    Widget field(
      TextEditingController at,
      String key, {
      String? label,
      String hint = '',
      String? help,
      int lines = 1,
      bool mono = false,
      bool enabled = true,
    }) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (label != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(label, style: small),
            ),
          Semantics(
            label: label,
            child: TextField(
              key: ValueKey(key),
              controller: at,
              enabled: enabled,
              minLines: lines,
              maxLines: lines == 1 ? 1 : 16,
              autocorrect: false,
              enableSuggestions: !mono,
              smartQuotesType: mono ? SmartQuotesType.disabled : null,
              smartDashesType: mono ? SmartDashesType.disabled : null,
              onChanged: (_) => setState(() {}),
              style: mono ? code : style,
              decoration: sheetField(context, hint),
            ),
          ),
          if (help != null) Padding(padding: const EdgeInsets.only(top: 4), child: SheetHint(help)),
        ],
      ),
    );
    return SheetCard(
      title: widget.skill?.name ?? context.t('agent.skills.newOwn'),
      children: [
        field(
          _name,
          'skill-name',
          label: context.t('skills.name'),
          mono: true,
          enabled: fresh,
          help: fresh ? null : context.t('skills.nameLocked'),
        ),
        field(
          _description,
          'skill-description',
          label: context.t('skills.description'),
          hint: context.t('skills.descriptionPlaceholder'),
          help: context.t('skills.descriptionHint'),
          lines: 2,
        ),
        for (final f in _files) ...[
          Row(
            children: [
              Expanded(
                child: Text(f.path, style: small?.copyWith(fontFamily: 'Menlo', fontSize: 12.5)),
              ),
              if (f.path != _entry)
                SheetLink(
                  key: ValueKey('skill-file-remove:${f.path}'),
                  label: context.t('skills.removeFile'),
                  quiet: true,
                  onTap: widget.busy ? null : () => _drop(f),
                ),
            ],
          ),
          if (f.path == _entry) const SizedBox(height: 4),
          if (f.raw case final raw?)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: SheetHint(
                context.t(
                  'skills.binaryFile',
                  args: {'size': fmtBytes((raw['content'] as String? ?? '').length * 3 ~/ 4)},
                ),
              ),
            )
          else
            field(
              f.text,
              f.path == _entry ? 'skill-text' : 'skill-file:${f.path}',
              lines: f.path == _entry ? 8 : 5,
              mono: true,
            ),
        ],
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: SheetLink(
            key: const ValueKey('skill-file-add'),
            label: context.t('skills.addFile'),
            quiet: true,
            onTap: widget.busy ? null : _add,
          ),
        ),
        SheetHint(context.t('skills.filesHint')),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: SheetLink(
            key: const ValueKey('skill-advanced'),
            label: context.t('skills.advanced'),
            quiet: true,
            onTap: () => setState(() => _advanced = !_advanced),
          ),
        ),
        if (_advanced) ...[
          field(_license, 'skill-license', label: context.t('skills.license'), hint: 'Apache-2.0'),
          field(
            _tools,
            'skill-tools',
            label: context.t('skills.allowedTools'),
            hint: 'Bash(git:*) Read',
            help: context.t('skills.allowedToolsHint'),
            mono: true,
          ),
          field(
            _needs,
            'skill-needs',
            label: context.t('skills.compatibility'),
            help: context.t('skills.compatibilityHint'),
          ),
          field(
            _metadata,
            'skill-metadata',
            label: context.t('skills.metadata'),
            hint: 'version: 1.0',
            help: context.t('skills.metadataHint'),
            lines: 3,
            mono: true,
          ),
        ],
        SheetButtons(
          save: context.t('skills.save'),
          onSave: ready && !widget.busy ? () => widget.onSave(_body) : null,
          onCancel: widget.busy ? null : widget.onCancel,
        ),
      ],
    );
  }
}

enum _From { url, file }

/// Asks for the archive a skill import reads; null when nothing was chosen.
/// Swapped in tests.
typedef ArchivePicker = Future<({String name, Uint8List bytes})?> Function();

Future<({String name, Uint8List bytes})?> _systemArchive() async {
  final files = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: const ['zip']);
  final f = files.firstOrNull;
  if (f == null) return null;
  final bytes = BytesBuilder(copy: false);
  await f.readAsByteStream().forEach(bytes.add);
  return (name: f.name, bytes: bytes.takeBytes());
}

ArchivePicker pickArchive = _systemArchive;

/// Skills from a link or a ZIP file, in two steps: first what is there and
/// what is wrong with it, storing nothing, then those that are ticked.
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
  _From _from = _From.url;
  ({String name, Uint8List bytes})? _zip;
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

  bool get _ready => _from == _From.url ? _url.text.trim().isNotEmpty : _zip != null;

  Future<void> _pick() async {
    final t = Strings.of(context).t;
    try {
      final zip = await pickArchive();
      if (zip == null || !mounted) return;
      setState(() {
        _zip = zip;
        _check = null;
        _error = null;
      });
    } on PlatformException catch (e) {
      if (mounted) setState(() => _error = t('mobile.fehler', args: {'error': e.message ?? e.code}));
    }
  }

  Future<void> _go({required bool dryRun}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await widget.api.importSkills(
        widget.agentId,
        url: _from == _From.url ? _url.text.trim() : '',
        zip: _from == _From.file ? _zip?.bytes : null,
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
          SheetHint(context.t('skills.importIntro')),
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: CapsuleTabs(
              name: 'skill-from',
              small: true,
              selected: _from,
              onSelect: (f) => setState(() {
                if (_busy || f == _from) return;
                _from = f;
                _check = null;
                _error = null;
              }),
              tabs: [(_From.url, context.t('skills.importFromUrl')), (_From.file, context.t('skills.importFromFile'))],
            ),
          ),
          const SizedBox(height: 8),
          if (_from == _From.url) ...[
            TextField(
              key: const ValueKey('skill-url'),
              controller: _url,
              enabled: !_busy,
              autocorrect: false,
              keyboardType: TextInputType.url,
              onChanged: (_) => setState(() => _check = null),
              style: style,
              decoration: sheetField(context, 'https://'),
            ),
            const SizedBox(height: 4),
            SheetHint(context.t('skills.importUrlHint')),
          ] else
            OutlinedButton.icon(
              key: const ValueKey('skill-zip'),
              onPressed: _busy ? null : _pick,
              icon: Icon(AppIcons.file.of(context), size: 18),
              label: Text(
                _zip == null ? context.t('targets.chooseFile') : '${_zip!.name} · ${fmtBytes(_zip!.bytes.length)}',
                overflow: TextOverflow.ellipsis,
              ),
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
          for (final s in check?.skills ?? const <FoundSkill>[])
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text(s.exists ? '${s.name} · ${context.t('skills.importExists')}' : s.name, style: style),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Enough to tell skills apart; published descriptions run
                  // to a paragraph.
                  if (s.description.isNotEmpty)
                    Text(s.description, maxLines: 2, overflow: TextOverflow.ellipsis, style: context.type.bodySmall),
                  SheetHint(context.t('skills.importFiles', count: s.files)),
                  for (final p in s.problems)
                    Text(p, style: context.type.bodySmall?.copyWith(color: context.colors.textDanger)),
                  for (final p in s.skipped) SheetHint(context.t('skills.importSkipped', args: {'what': p})),
                ],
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
            onSave: _busy || !_ready || (check != null && _picked.isEmpty) ? null : () => _go(dryRun: check == null),
            onCancel: _busy ? null : widget.onClose,
          ),
        ],
      ],
    );
  }
}
