import 'dart:convert';

import 'package:flutter/material.dart';

import '../i18n.dart';
import '../photo.dart';
import '../screens/agent_parts.dart';
import 'kit.dart';
import 'members_account.dart';
import 'members_parts.dart';
import 'org.dart';

/// One person: their profile, their place in the chart, their access — and on
/// one's own page the account.
class PersonPage extends StatefulWidget {
  const PersonPage(this.admin, {super.key, required this.id});

  final Admin admin;
  final String id;

  @override
  State<PersonPage> createState() => _PersonPageState();
}

typedef _Person = ({
  Map<String, dynamic> human,
  Map<String, dynamic> chart,
  List<Map<String, dynamic>> fields,
  List<Map<String, dynamic>> targets,
});

class _PersonPageState extends State<PersonPage> {
  int _generation = 0;
  String _name = '';

  Future<_Person> _read() async {
    final api = widget.admin.api;
    final human = object(await api.get('/org/humans/${widget.id}'));
    final chart = object(await optional(() => api.get('/org/chart')));
    final fields = rows(await optional(() => api.get('/org/profile-fields')));
    final targets = rows(await optional(() => api.get('/targets')));
    if (mounted && _name != str(human['display_name'])) {
      setState(() => _name = str(human['display_name']));
    }
    return (human: human, chart: chart, fields: fields, targets: targets);
  }

  @override
  Widget build(BuildContext context) => AdminPage(
    title: _name,
    onRefresh: () async => setState(() => _generation++),
    children: [
      Loaded<_Person>(
        key: ValueKey(_generation),
        read: _read,
        builder: (context, p, reload) => _body(context, p, reload),
      ),
    ],
  );

  Widget _body(BuildContext context, _Person p, Future<void> Function() reload) {
    final me = widget.admin.me;
    final h = p.human;
    final isAdmin = me.isOrgAdmin;
    final isSelf = str(h['id']) == me.id;
    final humans = rows(p.chart['humans']);
    final manager = humans.where((m) => str(m['id']) == str(h['manager_id'])).firstOrNull;
    final reports = [
      for (final r in humans)
        if (str(r['manager_id']) == str(h['id'])) str(r['display_name']),
    ];
    final agents = [
      for (final a in rows(p.chart['agents']))
        if (str(a['supervisor_id']) == str(h['id'])) a,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(
            children: [
              PersonPhoto(
                api: widget.admin.api,
                humanId: str(h['id']),
                photoId: h['photo_id'] as String?,
                name: str(h['display_name']),
                size: 56,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: SheetHint(
                  [
                    if (isSelf) context.t('person.self'),
                    str(h['job_title']),
                    context.t('role.${str(h['role'])}'),
                    str(h['email']),
                  ].where((s) => s.isNotEmpty).join(' · '),
                ),
              ),
              if (isSelf)
                SheetLink(
                  label: context.t('person.photoChange'),
                  onTap: () async {
                    final changed = await changePhoto(context, widget.admin.api, me);
                    if (changed != null) await reload();
                  },
                ),
            ],
          ),
        ),
        if (isAdmin && !isSelf) _Access(admin: widget.admin, human: h, reload: reload),
        SheetCard(
          title: context.t('person.profile'),
          children: [
            SheetHint(context.t('person.profileDesc')),
            if (isAdmin || isSelf)
              _ProfileForm(
                key: ValueKey(jsonEncode(h)),
                admin: widget.admin,
                person: p,
                path: isAdmin ? '/users/${str(h['id'])}' : '/auth/me',
                reload: reload,
              )
            else
              _ProfileRead(person: p),
          ],
        ),
        SheetCard(
          title: context.t('person.orgChart'),
          action: SheetLink(
            label: context.t('person.openOrgChart'),
            onTap: () => openAdminPage<void>(context, OrgPage(widget.admin)),
          ),
          children: [
            SheetRows([
              SheetLine(
                title: context.t('person.reportsTo'),
                small: manager == null ? context.t('person.nobody') : str(manager['display_name']),
                onTap: manager == null
                    ? null
                    : () => openAdminPage<void>(context, PersonPage(widget.admin, id: str(manager['id']))),
              ),
              SheetLine(
                title: context.t('person.directReports'),
                small: reports.isEmpty ? context.t('person.noDirect') : reports.join(', '),
              ),
              SheetLine(
                title: context.t('person.supervisedAgents'),
                small: agents.isEmpty
                    ? context.t('person.noAgents')
                    : agents
                          .map(
                            (a) =>
                                '${str(a['display_name'])} (${context.t('status.${a['killed'] == true ? 'killed' : str(a['status'])}')})',
                          )
                          .join(', '),
              ),
            ]),
          ],
        ),
        if (isSelf) AccountCards(admin: widget.admin, human: h, reload: reload),
      ],
    );
  }
}

class _ProfileRead extends StatelessWidget {
  const _ProfileRead({required this.person});

  final _Person person;

  @override
  Widget build(BuildContext context) {
    final h = person.human;
    final custom = object(h['custom']);
    final lines = [
      (context.t('profile.jobTitle'), str(h['job_title'])),
      (context.t('profile.phone'), str(h['phone'])),
      (context.t('profile.responsibilities'), str(h['responsibilities'])),
      for (final e in object(h['identities']).entries)
        (context.t('profile.identityLabel', args: {'system': e.key}), str(e.value)),
      for (final f in person.fields) (str(f['label']), str(custom[str(f['key'])])),
    ].where((l) => l.$2.isNotEmpty).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (lines.isEmpty)
          SheetHint(context.t('profile.noProfile'))
        else
          SheetRows([for (final (label, value) in lines) SheetLine(title: label, small: value)]),
        SheetHint(context.t('person.readOnlyHint')),
      ],
    );
  }
}

class _ProfileForm extends StatefulWidget {
  const _ProfileForm({super.key, required this.admin, required this.person, required this.path, required this.reload});

  final Admin admin;
  final _Person person;
  final String path;
  final Future<void> Function() reload;

  @override
  State<_ProfileForm> createState() => _ProfileFormState();
}

class _ProfileFormState extends State<_ProfileForm> with Acting {
  late final Map<String, dynamic> _h = widget.person.human;
  late final _job = TextEditingController(text: str(_h['job_title']));
  late final _phone = TextEditingController(text: str(_h['phone']));
  late final _resp = TextEditingController(text: str(_h['responsibilities']));
  late final Map<String, TextEditingController> _custom = {
    for (final f in widget.person.fields)
      str(f['key']): TextEditingController(text: str(object(_h['custom'])[str(f['key'])])),
  };

  /// The enabled systems, and any system the person already has a login for.
  late final Map<String, String> _systems = {
    for (final t in widget.person.targets)
      if (t['enabled'] == true && t['personal'] != true)
        str(t['name']): str(t['label']).isEmpty ? str(t['name']) : str(t['label']),
    for (final k in object(_h['identities']).keys)
      if (!widget.person.targets.any((t) => t['enabled'] == true && t['name'] == k)) k: k,
  };
  late final Map<String, TextEditingController> _ids = {
    for (final k in _systems.keys) k: TextEditingController(text: str(object(_h['identities'])[k])),
  };
  bool _saved = false;
  bool _dirty = false;

  @override
  void dispose() {
    for (final c in [_job, _phone, _resp, ..._custom.values, ..._ids.values]) {
      c.dispose();
    }
    super.dispose();
  }

  void _typed(String _) => setState(() {
    _dirty = true;
    _saved = false;
  });

  Future<void> _save() async {
    final ok = await act(
      () => widget.admin.api.patch(widget.path, {
        'job_title': _job.text,
        'identities': {
          // What is stored under a key stays unless the field changes it.
          ...object(_h['identities']),
          for (final e in _ids.entries)
            if (e.value.text.isNotEmpty || object(_h['identities']).containsKey(e.key)) e.key: e.value.text,
        },
        'phone': _phone.text,
        'responsibilities': _resp.text,
        'custom': {...object(_h['custom']), for (final e in _custom.entries) e.key: e.value.text},
      }),
    );
    if (!ok || !mounted) return;
    setState(() {
      _saved = true;
      _dirty = false;
    });
    await widget.reload();
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      AdminInput(
        label: context.t('profile.jobTitle'),
        controller: _job,
        hint: context.t('profile.jobTitlePlaceholder'),
        onChanged: _typed,
      ),
      AdminInput(label: context.t('profile.phone'), controller: _phone, onChanged: _typed),
      for (final f in widget.person.fields)
        AdminInput(label: str(f['label']), controller: _custom[str(f['key'])]!, onChanged: _typed),
      AdminInput(
        label: context.t('profile.responsibilities'),
        controller: _resp,
        hint: context.t('profile.responsibilitiesPlaceholder'),
        help: context.t('profile.responsibilitiesHint'),
        lines: 2,
        onChanged: _typed,
      ),
      Padding(
        padding: const EdgeInsets.only(top: 14),
        child: SheetHint(
          _systems.isEmpty
              ? context.t('profile.noTargets')
              : '${context.t('profile.identities')} — ${context.t('profile.identitiesHint')}',
        ),
      ),
      for (final e in _systems.entries)
        AdminInput(
          label: e.value,
          controller: _ids[e.key]!,
          hint: context.t('profile.identityPlaceholder'),
          onChanged: _typed,
        ),
      failureLine,
      if (_saved) Padding(padding: const EdgeInsets.only(top: 8), child: SheetHint(context.t('profile.saved'))),
      MainButton(label: context.t('profile.save'), onPressed: busy || !_dirty ? null : _save),
    ],
  );
}

/// Role, password, removal — each behind its own step.
class _Access extends StatefulWidget {
  const _Access({required this.admin, required this.human, required this.reload});

  final Admin admin;
  final Map<String, dynamic> human;
  final Future<void> Function() reload;

  @override
  State<_Access> createState() => _AccessState();
}

enum _Step { none, role, password }

class _AccessState extends State<_Access> with Acting {
  _Step _step = _Step.none;
  late String _role = str(widget.human['role']);
  final _password = TextEditingController();

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  String get _path => '/users/${str(widget.human['id'])}';

  void _close() {
    _password.clear();
    setState(() {
      _step = _Step.none;
      _role = str(widget.human['role']);
      failure = null;
    });
  }

  Future<void> _save(Map<String, Object?> body) async {
    final ok = await act(() => widget.admin.api.patch(_path, body));
    if (!ok || !mounted) return;
    _password.clear();
    setState(() => _step = _Step.none);
    await widget.reload();
  }

  Future<void> _remove() async {
    final yes = await confirmDanger(
      context,
      title: context.t('person.removeTitle'),
      text: context.t('users.confirmDelete', args: {'name': str(widget.human['display_name'])}),
      yes: context.t('users.delete'),
    );
    if (!yes || !mounted) return;
    final ok = await act(() => widget.admin.api.delete(_path));
    if (ok && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final role = str(widget.human['role']);
    return SheetCard(
      title: context.t('person.access'),
      children: [
        SheetHint(context.t('person.accessDesc')),
        SheetRows([
          SheetLine(
            title: '${context.t('users.role')}: ${context.t('role.$role')}',
            small: roleDescription(context, role),
            trailing: _step == _Step.role
                ? null
                : SheetLink(label: context.t('person.roleChange'), onTap: () => setState(() => _step = _Step.role)),
            below: _step != _Step.role
                ? null
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AdminChoices(
                        choices: [for (final r in allRoles) (r, context.t('role.$r'), roleDescription(context, r))],
                        value: _role,
                        current: role,
                        onChanged: (r) => setState(() => _role = r),
                      ),
                      SheetHint(context.t('person.roleHint')),
                      SheetButtons(
                        save: context.t('person.roleSave'),
                        onSave: busy || _role == role ? null : () => _save({'role': _role}),
                        onCancel: _close,
                      ),
                    ],
                  ),
          ),
          SheetLine(
            title: context.t('person.passwordTitle'),
            small: context.t('person.passwordHint'),
            trailing: _step == _Step.password
                ? null
                : SheetLink(
                    label: context.t('users.passwordReset'),
                    onTap: () => setState(() => _step = _Step.password),
                  ),
            below: _step != _Step.password
                ? null
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AdminInput(
                        label: context.t('users.newPasswordLabel'),
                        controller: _password,
                        obscure: true,
                        onChanged: (_) => setState(() {}),
                      ),
                      SheetButtons(
                        save: context.t('users.setPassword'),
                        onSave: busy || _password.text.length < 8 ? null : () => _save({'password': _password.text}),
                        onCancel: _close,
                      ),
                    ],
                  ),
          ),
          SheetLine(
            title: context.t('person.removeTitle'),
            small: context.t('person.removeHint'),
            trailing: SheetLink(label: context.t('users.delete'), danger: true, onTap: busy ? null : _remove),
          ),
        ]),
        failureLine,
      ],
    );
  }
}
