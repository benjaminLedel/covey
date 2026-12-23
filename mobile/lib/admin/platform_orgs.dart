import 'package:flutter/material.dart';

import '../i18n.dart';
import '../icons.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'kit.dart';
import 'members_parts.dart';

/// The tenants of this installation.
class Organizations extends StatelessWidget {
  const Organizations(this.admin, {super.key});

  final Admin admin;

  @override
  Widget build(BuildContext context) => Loaded<List<Map<String, dynamic>>>(
    read: () async => rows(await admin.api.get('/platform/orgs')),
    denied: (context) => context.t('orgs.noAccess', args: {'role': admin.me.role}),
    builder: (context, orgs, reload) => _Orgs(admin: admin, orgs: orgs, reload: reload),
  );
}

class _Orgs extends StatefulWidget {
  const _Orgs({required this.admin, required this.orgs, required this.reload});

  final Admin admin;
  final List<Map<String, dynamic>> orgs;
  final Future<void> Function() reload;

  @override
  State<_Orgs> createState() => _OrgsState();
}

class _OrgsState extends State<_Orgs> with Acting {
  String? _renaming;
  final _rename = TextEditingController();

  @override
  void dispose() {
    _rename.dispose();
    super.dispose();
  }

  Future<void> _delete(Map<String, dynamic> o) async {
    final yes = await confirmDanger(
      context,
      title: context.t('orgs.delete'),
      text: context.t('orgs.deleteConfirm', args: {'name': str(o['name'])}),
      yes: context.t('orgs.delete'),
    );
    if (!yes || !mounted) return;
    final ok = await act(() => widget.admin.api.delete('/platform/orgs/${str(o['id'])}'));
    if (ok) await widget.reload();
  }

  Future<void> _save(Map<String, dynamic> o) async {
    final ok = await act(() => widget.admin.api.patch('/platform/orgs/${str(o['id'])}', {'name': _rename.text.trim()}));
    if (!ok || !mounted) return;
    setState(() => _renaming = null);
    await widget.reload();
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(padding: const EdgeInsets.only(top: 10), child: SheetHint(context.t('orgs.desc'))),
      SheetCard(
        title: context.t('orgs.title'),
        children: [
          SheetRows([
            for (final o in widget.orgs)
              SheetLine(
                title: str(o['id']) == widget.admin.me.orgId
                    ? '${str(o['name'])} ${context.t('orgs.ownOrg')}'
                    : str(o['name']),
                small: [
                  context.t('orgs.users', count: numOf(o['human_count']).toInt()),
                  context.t('orgs.agents', count: numOf(o['agent_count']).toInt()),
                  if (o['fleet_killed'] == true) context.t('orgs.fleetStopped'),
                ].join(' · '),
                leading: o['fleet_killed'] == true ? Dot(context.colors.textDanger) : null,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SheetIcon(
                      icon: AppIcons.edit,
                      label: context.t('orgs.rename'),
                      onTap: () => setState(() {
                        _renaming = str(o['id']);
                        _rename.text = str(o['name']);
                      }),
                    ),
                    // One's own organisation cannot be deleted.
                    if (str(o['id']) != widget.admin.me.orgId)
                      SheetIcon(
                        icon: AppIcons.delete,
                        label: context.t('orgs.delete'),
                        onTap: busy ? null : () => _delete(o),
                      ),
                  ],
                ),
                below: _renaming != str(o['id'])
                    ? null
                    : Column(
                        children: [
                          AdminInput(label: '', controller: _rename, onChanged: (_) => setState(() {})),
                          SheetButtons(
                            save: context.t('orgs.save'),
                            onSave: busy || _rename.text.trim().isEmpty ? null : () => _save(o),
                            onCancel: () => setState(() => _renaming = null),
                          ),
                        ],
                      ),
              ),
          ]),
          failureLine,
        ],
      ),
      _CreateOrg(admin: widget.admin, reload: widget.reload),
    ],
  );
}

class _CreateOrg extends StatefulWidget {
  const _CreateOrg({required this.admin, required this.reload});

  final Admin admin;
  final Future<void> Function() reload;

  @override
  State<_CreateOrg> createState() => _CreateOrgState();
}

class _CreateOrgState extends State<_CreateOrg> with Acting {
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _admin = TextEditingController();
  final _password = TextEditingController();

  @override
  void dispose() {
    for (final c in [_name, _email, _admin, _password]) {
      c.dispose();
    }
    super.dispose();
  }

  // The first admin is optional but whole: once one field is filled, all are.
  bool get _ready {
    if (_name.text.trim().isEmpty) return false;
    final any = _email.text.isNotEmpty || _admin.text.isNotEmpty || _password.text.isNotEmpty;
    return !any || (_email.text.contains('@') && _admin.text.trim().isNotEmpty && _password.text.length >= 8);
  }

  Future<void> _create() async {
    final ok = await act(
      () => widget.admin.api.post('/platform/orgs', {
        'name': _name.text.trim(),
        'admin_email': _email.text.trim(),
        'admin_name': _admin.text.trim(),
        'admin_password': _password.text,
      }),
    );
    if (!ok || !mounted) return;
    for (final c in [_name, _email, _admin, _password]) {
      c.clear();
    }
    setState(() {});
    await widget.reload();
  }

  @override
  Widget build(BuildContext context) {
    void typed(String _) => setState(() {});
    return SheetCard(
      title: context.t('orgs.createOrg'),
      children: [
        AdminInput(label: context.t('orgs.orgName'), controller: _name, onChanged: typed),
        AdminInput(label: context.t('orgs.adminEmail'), controller: _email, onChanged: typed),
        AdminInput(label: context.t('orgs.adminName'), controller: _admin, onChanged: typed),
        AdminInput(label: context.t('orgs.adminPassword'), controller: _password, obscure: true, onChanged: typed),
        SheetHint(context.t('orgs.adminOptional')),
        failureLine,
        MainButton(label: context.t('orgs.createOrg'), onPressed: busy || !_ready ? null : _create),
      ],
    );
  }
}
