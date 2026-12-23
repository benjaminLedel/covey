import 'dart:convert';

import 'package:flutter/material.dart';

import '../i18n.dart';
import '../level.dart';
import '../icons.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'kit.dart';
import 'members_parts.dart';
import 'organisation_voice.dart';
import 'secrets.dart';
import 'targets.dart';

/// The organisation's master data and how it works with its agents. A card
/// whose route the instance refuses or does not know is left out.
typedef Profile = ({
  Map<String, dynamic> org,
  Object? fields,
  Map<String, dynamic>? team,
  Map<String, dynamic>? triage,
  Map<String, dynamic>? proposals,
  Map<String, dynamic>? reach,
  Map<String, dynamic>? push,
  Map<String, dynamic>? provisioning,
  Map<String, dynamic>? access,
  Map<String, dynamic>? recording,
});

class OrganisationProfile extends StatelessWidget {
  const OrganisationProfile(this.admin, {super.key});

  final Admin admin;

  Future<Profile> _read() async {
    final api = admin.api;
    Future<Map<String, dynamic>?> map(String path) async {
      final v = await optional(() => api.get(path));
      return v is Map ? object(v) : null;
    }

    final answers = await Future.wait([
      map('/org/team-surface'),
      map('/org/chat-triage'),
      map('/org/chat-config-proposals'),
      map('/org/chat-reach'),
      map('/org/push'),
      map('/org/access-provisioning'),
      map('/org/access'),
      map('/org/recording-level'),
    ]);
    return (
      org: object(await api.get('/org')),
      fields: await optional(() => api.get('/org/profile-fields')),
      team: answers[0],
      triage: answers[1],
      proposals: answers[2],
      reach: answers[3],
      push: answers[4],
      provisioning: answers[5],
      access: answers[6],
      recording: answers[7],
    );
  }

  @override
  Widget build(BuildContext context) => Loaded<Profile>(
    read: _read,
    builder: (context, p, reload) {
      final teamOn = p.team?['enabled'] == true;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(padding: const EdgeInsets.only(top: 10), child: SheetHint(context.t('administration.profileDesc'))),
          _Group(context.t('administration.groupCompany')),
          _Description(
            key: ValueKey('description:${str(p.org['description'])}'),
            admin: admin,
            org: p.org,
            reload: reload,
          ),
          if (p.fields != null) _ProfileFields(admin: admin, fields: rows(p.fields), reload: reload),
          _Group(context.t('administration.groupWork')),
          if (p.team != null)
            _Choice(
              key: const ValueKey('team'),
              admin: admin,
              title: '${context.t('org.teamSurface.title')} · ${context.t('org.teamSurface.beta')}',
              hint: context.t('org.teamSurface.hint'),
              value: teamOn ? 'on' : 'off',
              items: [('off', context.t('org.teamSurface.off')), ('on', context.t('org.teamSurface.on'))],
              path: '/org/team-surface',
              body: (v) => {'enabled': v == 'on'},
              reload: reload,
            ),
          if (teamOn && p.triage != null)
            _Triage(admin: admin, triage: p.triage!, proposals: p.proposals, reload: reload),
          if (teamOn && p.reach != null)
            _Choice(
              key: const ValueKey('reach'),
              admin: admin,
              title: context.t('org.reach.title'),
              hint: context.t('org.reach.hint'),
              value: str(p.reach!['reach']),
              items: [('org', context.t('org.reach.org')), ('department', context.t('org.reach.department'))],
              path: '/org/chat-reach',
              body: (v) => {'reach': v},
              reload: reload,
              editable: admin.me.isOrgAdmin,
              note: admin.me.isOrgAdmin ? null : context.t('org.reach.adminOnly'),
            ),
          if (teamOn && p.push != null)
            _Choice(
              key: const ValueKey('push'),
              admin: admin,
              title: context.t('org.push.title'),
              hint: context.t('org.push.hint'),
              value: p.push!['preview'] == true ? 'on' : 'off',
              items: [('off', context.t('org.push.off')), ('on', context.t('org.push.on'))],
              path: '/org/push',
              body: (v) => {'preview': v == 'on'},
              reload: reload,
            ),
          if (p.provisioning != null) _Provisioning(admin: admin, data: p.provisioning!, reload: reload),
          if (p.access != null)
            _Access(key: ValueKey(jsonEncode(p.access)), admin: admin, access: p.access!, reload: reload),
          _Group(context.t('administration.groupVoice')),
          OrganisationVoice(admin, teamOn: teamOn),
          if (LevelPref.level.value.atLeast(Level.tech)) ...[
            _Group(context.t('administration.advanced')),
            SheetHint(context.t('administration.advancedDesc')),
            if (p.recording != null)
              _Recording(key: ValueKey(jsonEncode(p.recording)), admin: admin, data: p.recording!, reload: reload),
            _Repo(admin: admin, org: p.org, reload: reload),
          ],
        ],
      );
    },
  );
}

class _Group extends StatelessWidget {
  const _Group(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(2, 20, 2, 0),
    child: Semantics(header: true, child: Text(text, style: context.type.titleMedium)),
  );
}

class _Description extends StatefulWidget {
  const _Description({super.key, required this.admin, required this.org, required this.reload});

  final Admin admin;
  final Map<String, dynamic> org;
  final Future<void> Function() reload;

  @override
  State<_Description> createState() => _DescriptionState();
}

class _DescriptionState extends State<_Description> with Acting {
  late final _text = TextEditingController(text: str(widget.org['description']));
  bool _editing = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final ok = await act(() => widget.admin.api.patch('/org/description', {'description': _text.text}));
    if (!ok || !mounted) return;
    setState(() => _editing = false);
    await widget.reload();
  }

  @override
  Widget build(BuildContext context) {
    final text = str(widget.org['description']);
    return SheetCard(
      title: '${str(widget.org['name'])} ${context.t('org.company.label')}',
      action: _editing
          ? null
          : SheetLink(
              label: text.isEmpty ? context.t('org.company.add') : context.t('org.company.edit'),
              onTap: () => setState(() => _editing = true),
            ),
      children: [
        if (!_editing) SheetHint(text.isEmpty ? context.t('org.company.empty') : text),
        if (_editing) ...[
          AdminInput(
            label: '',
            controller: _text,
            hint: context.t('org.company.placeholder'),
            help: context.t('org.company.hint'),
            lines: 4,
          ),
          SheetButtons(
            save: context.t('org.company.save'),
            onSave: busy ? null : _save,
            onCancel: () => setState(() {
              _text.text = text;
              _editing = false;
              failure = null;
            }),
          ),
        ],
        failureLine,
      ],
    );
  }
}

class _ProfileFields extends StatefulWidget {
  const _ProfileFields({required this.admin, required this.fields, required this.reload});

  final Admin admin;
  final List<Map<String, dynamic>> fields;
  final Future<void> Function() reload;

  @override
  State<_ProfileFields> createState() => _ProfileFieldsState();
}

class _ProfileFieldsState extends State<_ProfileFields> with Acting {
  final _new = TextEditingController();
  final _rename = TextEditingController();
  String? _editing;

  @override
  void dispose() {
    _new.dispose();
    _rename.dispose();
    super.dispose();
  }

  Future<void> _write(Future<dynamic> Function() change, VoidCallback done) async {
    final ok = await act(() async => await change());
    if (!ok || !mounted) return;
    setState(done);
    await widget.reload();
  }

  Future<void> _delete(Map<String, dynamic> f) async {
    final yes = await confirmDanger(
      context,
      title: context.t('orgs.delete'),
      text: context.t('orgs.deleteFieldConfirm', args: {'label': str(f['label'])}),
      yes: context.t('orgs.delete'),
    );
    if (yes && mounted) await _write(() => widget.admin.api.delete('/org/profile-fields/${str(f['id'])}'), () {});
  }

  @override
  Widget build(BuildContext context) => SheetCard(
    title: context.t('orgs.profileFields'),
    children: [
      SheetHint(context.t('orgs.profileFieldsDesc')),
      if (widget.fields.isEmpty) SheetHint(context.t('orgs.noFields')),
      SheetRows([
        for (final f in widget.fields)
          SheetLine(
            title: str(f['label']),
            mono: str(f['key']),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SheetIcon(
                  icon: AppIcons.edit,
                  label: context.t('orgs.rename'),
                  onTap: () => setState(() {
                    _editing = str(f['id']);
                    _rename.text = str(f['label']);
                  }),
                ),
                SheetIcon(icon: AppIcons.delete, label: context.t('orgs.delete'), onTap: () => _delete(f)),
              ],
            ),
            below: _editing != str(f['id'])
                ? null
                : Column(
                    children: [
                      AdminInput(label: '', controller: _rename, onChanged: (_) => setState(() {})),
                      SheetButtons(
                        save: context.t('orgs.save'),
                        onSave: busy || _rename.text.trim().isEmpty
                            ? null
                            : () => _write(
                                () => widget.admin.api.patch('/org/profile-fields/${str(f['id'])}', {
                                  'label': _rename.text.trim(),
                                }),
                                () => _editing = null,
                              ),
                        onCancel: () => setState(() => _editing = null),
                      ),
                    ],
                  ),
          ),
      ]),
      AdminInput(
        label: context.t('orgs.newField'),
        controller: _new,
        hint: context.t('orgs.newFieldPlaceholder'),
        onChanged: (_) => setState(() {}),
      ),
      failureLine,
      MainButton(
        label: context.t('orgs.addField'),
        onPressed: busy || _new.text.trim().isEmpty
            ? null
            : () => _write(() => widget.admin.api.post('/org/profile-fields', {'label': _new.text.trim()}), _new.clear),
      ),
    ],
  );
}

/// A setting with one answer, saved as it is chosen.
class _Choice extends StatefulWidget {
  const _Choice({
    super.key,
    required this.admin,
    required this.title,
    required this.hint,
    required this.value,
    required this.items,
    required this.path,
    required this.body,
    required this.reload,
    this.editable = true,
    this.note,
  });

  final Admin admin;
  final String title;
  final String hint;
  final String value;
  final List<(String, String)> items;
  final String path;
  final Map<String, Object?> Function(String) body;
  final Future<void> Function() reload;
  final bool editable;
  final String? note;

  @override
  State<_Choice> createState() => _ChoiceState();
}

class _ChoiceState extends State<_Choice> with Acting {
  Future<void> _set(String v) async {
    final ok = await act(() => widget.admin.api.patch(widget.path, widget.body(v)));
    if (ok) await widget.reload();
  }

  @override
  Widget build(BuildContext context) => SheetCard(
    title: widget.title,
    children: [
      SheetHint(widget.hint),
      AdminSelect<String>(
        label: '',
        value: widget.value,
        items: widget.items,
        onChanged: widget.editable && !busy ? _set : null,
        help: widget.note,
      ),
      failureLine,
    ],
  );
}

class _Triage extends StatefulWidget {
  const _Triage({required this.admin, required this.triage, required this.proposals, required this.reload});

  final Admin admin;
  final Map<String, dynamic> triage;
  final Map<String, dynamic>? proposals;
  final Future<void> Function() reload;

  @override
  State<_Triage> createState() => _TriageState();
}

class _TriageState extends State<_Triage> with Acting {
  Future<void> _write(String path, Map<String, Object?> body) async {
    final ok = await act(() => widget.admin.api.patch(path, body));
    if (ok) await widget.reload();
  }

  @override
  Widget build(BuildContext context) {
    final on = widget.triage['mode'] == 'on';
    final available = widget.triage['available'] == true;
    return SheetCard(
      title: context.t('org.triage.title'),
      children: [
        SheetHint(context.t('org.triage.hint')),
        AdminSelect<String>(
          label: '',
          value: str(widget.triage['mode']),
          items: [('off', context.t('org.triage.off')), ('on', context.t('org.triage.on'))],
          onChanged: available && !busy ? (v) => _write('/org/chat-triage', {'mode': v}) : null,
          help: available && on ? context.t('org.triage.cost') : null,
        ),
        if (on && widget.proposals != null)
          AdminSwitch(
            title: context.t('org.triage.configProposals'),
            text: context.t('org.triage.configProposalsHint'),
            value: widget.proposals!['enabled'] == true,
            onChanged: busy ? null : (v) => _write('/org/chat-config-proposals', {'enabled': v}),
          ),
        if (!available) ...[
          SheetHint(context.t('org.triage.noCredential')),
          SheetLink(
            label: context.t('nav.secrets'),
            quiet: true,
            onTap: () => openAdminPage<void>(context, SecretsPage(widget.admin)),
          ),
        ],
        failureLine,
      ],
    );
  }
}

class _Provisioning extends StatefulWidget {
  const _Provisioning({required this.admin, required this.data, required this.reload});

  final Admin admin;
  final Map<String, dynamic> data;
  final Future<void> Function() reload;

  @override
  State<_Provisioning> createState() => _ProvisioningState();
}

class _ProvisioningState extends State<_Provisioning> with Acting {
  Future<void> _set(String v) async {
    final ok = await act(() => widget.admin.api.patch('/org/access-provisioning', {'enabled': v == 'on'}));
    if (ok) await widget.reload();
  }

  @override
  Widget build(BuildContext context) {
    final systems = rows(widget.data['systems']);
    return SheetCard(
      title: context.t('org.accessProvisioning.title'),
      children: [
        SheetHint(context.t('org.accessProvisioning.hint')),
        AdminSelect<String>(
          label: '',
          value: widget.data['enabled'] == true ? 'on' : 'off',
          items: [('off', context.t('org.accessProvisioning.off')), ('on', context.t('org.accessProvisioning.on'))],
          onChanged: busy ? null : _set,
        ),
        failureLine,
        if (systems.isEmpty) SheetHint(context.t('org.accessProvisioning.noSystems')),
        SheetRows([
          for (final s in systems)
            SheetLine(
              leading: Dot(strings(s['missing']).isEmpty ? context.colors.textSuccess : context.colors.textDanger),
              title: str(s['label']).isEmpty ? str(s['name']) : str(s['label']),
              small: [
                '${context.t('org.accessProvisioning.needs')} ${strings(s['secrets']).join(', ')}',
                strings(s['missing']).isEmpty
                    ? context.t('org.accessProvisioning.ready')
                    : context.t('org.accessProvisioning.missing', args: {'keys': strings(s['missing']).join(', ')}),
              ].join(' · '),
            ),
        ]),
      ],
    );
  }
}

/// The access model and the rules for private agents.
class _Access extends StatefulWidget {
  const _Access({super.key, required this.admin, required this.access, required this.reload});

  final Admin admin;
  final Map<String, dynamic> access;
  final Future<void> Function() reload;

  @override
  State<_Access> createState() => _AccessState();
}

class _AccessState extends State<_Access> with Acting {
  List<Map<String, dynamic>>? _losses;
  late final _max = TextEditingController(text: '${numOf(widget.access['private_agent_max'])}');
  late final _budget = TextEditingController(text: '${numOf(widget.access['private_agent_budget_usd'])}');

  @override
  void dispose() {
    _max.dispose();
    _budget.dispose();
    super.dispose();
  }

  Future<void> _save(Map<String, Object?> body) async {
    final ok = await act(() => widget.admin.api.put('/org/access', body));
    if (!ok || !mounted) return;
    setState(() => _losses = null);
    await widget.reload();
  }

  Future<void> _preview() => act(() async {
    final p = object(await widget.admin.api.get('/org/access/preview'));
    if (mounted) setState(() => _losses = rows(p['changes']));
  });

  String _level(String v) => switch (v) {
    'none' => context.t('access.level.none'),
    'meta' => context.t('access.level.meta'),
    'view' => context.t('access.level.view'),
    'work' => context.t('access.level.work'),
    'own' => context.t('access.level.own'),
    _ => v,
  };

  @override
  Widget build(BuildContext context) {
    final isAdmin = widget.admin.me.isOrgAdmin;
    final model = str(widget.access['model']);
    final losses = _losses;
    final max = int.tryParse(_max.text.trim());
    final budget = double.tryParse(_budget.text.trim().replaceAll(',', '.'));
    final dirty =
        (max != null && max >= 0 && max != numOf(widget.access['private_agent_max'])) ||
        (budget != null && budget >= 0 && budget != numOf(widget.access['private_agent_budget_usd']));
    return SheetCard(
      title: context.t('access.org.title'),
      children: [
        SheetHint(context.t('access.org.hint')),
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            model == 'scoped' ? context.t('access.org.model.scoped') : context.t('access.org.model.open'),
            style: context.type.bodyMedium,
          ),
        ),
        if (isAdmin && model == 'open' && losses == null)
          MainButton(quiet: true, label: context.t('access.org.preview'), onPressed: busy ? null : _preview),
        if (isAdmin && model == 'scoped')
          MainButton(
            quiet: true,
            label: context.t('access.org.backToOpen'),
            onPressed: busy ? null : () => _save({'model': 'open'}),
          ),
        if (losses != null) ...[
          SheetHint(
            losses.isEmpty ? context.t('access.org.noLosses') : context.t('access.org.losses', count: losses.length),
          ),
          for (final l in losses)
            SheetHint(
              '${str(l['email'])} · ${str(l['agent_name'])}: ${_level(str(l['from']))} → ${_level(str(l['to']))}',
            ),
          SheetButtons(
            save: context.t('access.org.switch'),
            onSave: busy ? null : () => _save({'model': 'scoped'}),
            onCancel: () => setState(() => _losses = null),
          ),
        ],
        AdminSelect<String>(
          label: context.t('access.org.private'),
          value: str(widget.access['private_agents']),
          items: [
            ('nobody', context.t('access.org.privateWho.nobody')),
            ('agent_owner', context.t('access.org.privateWho.agent_owner')),
            ('member', context.t('access.org.privateWho.member')),
          ],
          onChanged: isAdmin && !busy ? (v) => _save({'private_agents': v}) : null,
        ),
        AdminSelect<String>(
          label: context.t('access.org.sharing'),
          value: str(widget.access['private_sharing']),
          items: [
            ('org_admin', context.t('access.org.sharingWho.org_admin')),
            ('owner', context.t('access.org.sharingWho.owner')),
          ],
          onChanged: isAdmin && !busy ? (v) => _save({'private_sharing': v}) : null,
        ),
        AdminSelect<bool>(
          label: context.t('computer.allowTitle'),
          value: widget.access['personal_computers'] == true,
          items: [(false, context.t('computer.allowOff')), (true, context.t('computer.allowOn'))],
          help: context.t('computer.allowText'),
          onChanged: isAdmin && !busy ? (v) => _save({'personal_computers': v}) : null,
        ),
        AdminInput(
          label: context.t('access.org.privateMax'),
          controller: _max,
          number: true,
          readOnly: !isAdmin,
          onChanged: (_) => setState(() {}),
        ),
        AdminInput(
          label: context.t('access.org.privateBudget'),
          controller: _budget,
          number: true,
          readOnly: !isAdmin,
          help: context.t('access.org.privateBudgetHint'),
          onChanged: (_) => setState(() {}),
        ),
        failureLine,
        if (isAdmin)
          MainButton(
            label: context.t('orgs.save'),
            onPressed: busy || !dirty
                ? null
                : () => _save({
                    if (max != null && max != numOf(widget.access['private_agent_max'])) 'private_agent_max': max,
                    if (budget != null && budget != numOf(widget.access['private_agent_budget_usd']))
                      'private_agent_budget_usd': budget,
                  }),
          ),
      ],
    );
  }
}

class _Recording extends StatefulWidget {
  const _Recording({super.key, required this.admin, required this.data, required this.reload});

  final Admin admin;
  final Map<String, dynamic> data;
  final Future<void> Function() reload;

  @override
  State<_Recording> createState() => _RecordingState();
}

class _RecordingState extends State<_Recording> with Acting {
  late final _days = TextEditingController(text: '${numOf(widget.data['retention_days'])}');

  @override
  void dispose() {
    _days.dispose();
    super.dispose();
  }

  Future<void> _write(String path, Map<String, Object?> body) async {
    final ok = await act(() => widget.admin.api.patch(path, body));
    if (ok) await widget.reload();
  }

  @override
  Widget build(BuildContext context) {
    final days = int.tryParse(_days.text.trim());
    return SheetCard(
      title: context.t('org.recording.title'),
      children: [
        SheetHint(context.t('org.recording.hint')),
        AdminSelect<String>(
          label: context.t('org.recording.level'),
          value: str(widget.data['level']),
          items: [
            ('minimal', context.t('agent.settings.recordingMinimal')),
            ('standard', context.t('agent.settings.recordingStandard')),
            ('full', context.t('agent.settings.recordingFull')),
          ],
          onChanged: busy ? null : (v) => _write('/org/recording-level', {'level': v}),
        ),
        AdminInput(
          label: context.t('org.recording.retention'),
          controller: _days,
          number: true,
          help: context.t('org.recording.retentionHint'),
          onChanged: (_) => setState(() {}),
        ),
        SheetHint(context.t('org.recording.keeps')),
        failureLine,
        MainButton(
          label: context.t('orgs.save'),
          onPressed: busy || days == null || days < 0 || days == numOf(widget.data['retention_days'])
              ? null
              : () => _write('/org/recording-retention', {'retention_days': days}),
        ),
      ],
    );
  }
}

/// Where this platform's source lies, and whether covey Doctor can use it.
class _Repo extends StatefulWidget {
  const _Repo({required this.admin, required this.org, required this.reload});

  final Admin admin;
  final Map<String, dynamic> org;
  final Future<void> Function() reload;

  @override
  State<_Repo> createState() => _RepoState();
}

class _RepoState extends State<_Repo> with Acting {
  /// "Not at all", as agents.RepoOff says it in the backend.
  static const _off = '-';

  Map<String, dynamic> _build = const {};
  List<Map<String, dynamic>> _targets = const [];
  Map<String, dynamic>? _doctor;
  List<Map<String, dynamic>>? _systems;
  bool _editing = false;
  String _system = '';
  final _project = TextEditingController();

  @override
  void initState() {
    super.initState();
    _read();
  }

  @override
  void dispose() {
    _project.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    final api = widget.admin.api;
    final build = object(await optional(() => api.get('/build')));
    final targets = rows(await optional(() => api.get('/targets')));
    final chart = object(await optional(() => api.get('/org/chart')));
    final doctor = rows(chart['agents']).where((a) => a['slug'] == 'covey-doctor').firstOrNull;
    final systems = doctor == null ? null : await optional(() => api.get('/agents/${str(doctor['id'])}/systems'));
    if (!mounted) return;
    setState(() {
      _build = build;
      _targets = targets;
      _doctor = doctor;
      _systems = systems == null ? null : rows(systems);
    });
  }

  Future<void> _save() async {
    final ok = await act(
      () => widget.admin.api.patch('/org/platform-repo', {
        'system': _system,
        'project': _system.isEmpty || _system == _off ? '' : _project.text.trim(),
      }),
    );
    if (!ok || !mounted) return;
    setState(() => _editing = false);
    await widget.reload();
  }

  Widget? _state(BuildContext context, String system) {
    final doctor = _doctor;
    if (doctor == null) return null;
    // Without an account nothing is filed, whatever else is set.
    if (widget.org['platform_repo_can_file'] != true) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SheetError(context.t('org.repo.stateNoAccount', args: {'system': system, 'key': '${system}_token'})),
          SheetLink(
            label: context.t('nav.secrets'),
            quiet: true,
            onTap: () => openAdminPage<void>(context, SecretsPage(widget.admin)),
          ),
        ],
      );
    }
    final systems = _systems;
    if (systems == null) return null;
    final entry = systems.where((s) => s['name'] == system).firstOrNull;
    if (entry == null) return SheetError(context.t('org.repo.stateUnknownSystem', args: {'system': system}));
    final label = str(entry['label']).isEmpty ? str(entry['name']) : str(entry['label']);
    if (entry['enabled'] != true) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SheetError(context.t('org.repo.stateDisabled', args: {'system': label})),
          SheetLink(
            label: context.t('place.connections'),
            quiet: true,
            onTap: () => openAdminPage<void>(context, TargetsPage(widget.admin)),
          ),
        ],
      );
    }
    final name = str(doctor['display_name']);
    // The line in ACCESS.md is what `access` says.
    if (entry['access'] == null || entry['access'] == false || entry['access'] == '') {
      return SheetError('${context.t('org.repo.stateNoAccess', args: {'system': label})} $name');
    }
    return SheetHint('${context.t('org.repo.stateOk')} $name');
  }

  @override
  Widget build(BuildContext context) {
    final system = str(widget.org['platform_repo_system']);
    final project = str(widget.org['platform_repo_project']);
    final own = system.isNotEmpty && project.isNotEmpty;
    final off = system == _off;
    final (String, String)? applies = off
        ? null
        : own
        ? (system, project)
        : str(_build['source_system']).isNotEmpty && str(_build['source_project']).isNotEmpty
        ? (str(_build['source_system']), str(_build['source_project']))
        : null;
    return SheetCard(
      title: context.t('org.repo.title'),
      action: _editing
          ? null
          : SheetLink(
              label: context.t('org.company.edit'),
              onTap: () => setState(() {
                _system = system;
                _project.text = project;
                _editing = true;
              }),
            ),
      children: [
        if (!_editing) ...[
          SheetHint(
            applies == null
                ? (off ? context.t('org.repo.stateOff') : context.t('org.repo.empty'))
                : [applies.$1, applies.$2, if (!own) context.t('org.repo.isDefault')].join(' · '),
          ),
          if (applies != null) ?_state(context, applies.$1),
        ] else ...[
          AdminSelect<String>(
            label: context.t('org.repo.system'),
            value: _system,
            items: [
              (
                '',
                str(_build['source_project']).isEmpty
                    ? context.t('org.repo.none')
                    : context.t('org.repo.defaultOption', args: {'project': str(_build['source_project'])}),
              ),
              for (final t in _targets)
                if (t['enabled'] == true) (str(t['name']), str(t['label']).isEmpty ? str(t['name']) : str(t['label'])),
              (_off, context.t('org.repo.offOption')),
            ],
            onChanged: (v) => setState(() => _system = v),
          ),
          if (_system.isNotEmpty && _system != _off)
            AdminInput(
              label: context.t('org.repo.project'),
              controller: _project,
              hint: context.t('org.repo.projectPlaceholder'),
              mono: true,
            ),
          SheetHint(context.t('org.repo.hint')),
          SheetButtons(
            save: context.t('org.company.save'),
            onSave: busy ? null : _save,
            onCancel: () => setState(() {
              _editing = false;
              failure = null;
            }),
          ),
        ],
        failureLine,
      ],
    );
  }
}
