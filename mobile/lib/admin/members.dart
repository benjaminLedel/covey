import 'package:flutter/material.dart';

import '../i18n.dart';
import '../icons.dart';
import '../photo.dart';
import '../screens/agent_parts.dart';
import 'kit.dart';
import 'members_invite.dart';
import 'members_parts.dart';
import 'members_person.dart';

class MembersPage extends StatefulWidget {
  const MembersPage(this.admin, {super.key});

  final Admin admin;

  @override
  State<MembersPage> createState() => _MembersPageState();
}

class _MembersPageState extends State<MembersPage> {
  int _generation = 0;

  @override
  Widget build(BuildContext context) => AdminPage(
    title: context.t('nav.members'),
    intro: context.t('users.desc'),
    onRefresh: () async => setState(() => _generation++),
    children: [MembersList(widget.admin, key: ValueKey(_generation))],
  );
}

/// Who is here and what they may do; also the administration's members tab.
class MembersList extends StatelessWidget {
  const MembersList(this.admin, {super.key});

  final Admin admin;

  @override
  Widget build(BuildContext context) => Loaded<List<Map<String, dynamic>>>(
    read: () async => rows(await admin.api.get('/users')),
    denied: (context) => context.t('users.noAccess', args: {'role': admin.me.role}),
    builder: (context, users, reload) => _Members(admin: admin, users: users, reload: reload),
  );
}

class _Members extends StatefulWidget {
  const _Members({required this.admin, required this.users, required this.reload});

  final Admin admin;
  final List<Map<String, dynamic>> users;
  final Future<void> Function() reload;

  @override
  State<_Members> createState() => _MembersState();
}

class _MembersState extends State<_Members> {
  bool _adding = false;
  bool _inviting = false;

  /// The invitations are read again after one more.
  int _invited = 0;

  Future<void> _open(Map<String, dynamic> u) async {
    await openAdminPage<void>(context, PersonPage(widget.admin, id: str(u['id'])));
    await widget.reload();
  }

  @override
  Widget build(BuildContext context) {
    final users = widget.users;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_inviting)
          InviteForm(
            admin: widget.admin,
            onDone: () => setState(() {
              _inviting = false;
              _invited++;
            }),
            onCancel: () => setState(() => _inviting = false),
          ),
        if (_adding)
          _CreateMember(
            admin: widget.admin,
            onDone: () async {
              setState(() => _adding = false);
              await widget.reload();
            },
            onCancel: () => setState(() => _adding = false),
          ),
        SheetCard(
          title: context.t('users.count', count: users.length),
          action: _adding || _inviting
              ? null
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SheetLink(label: context.t('invite.button'), onTap: () => setState(() => _inviting = true)),
                    SheetLink(label: context.t('users.add'), onTap: () => setState(() => _adding = true)),
                  ],
                ),
          children: [
            SheetRows([
              for (final u in users)
                SheetLine(
                  key: ValueKey('member:${str(u['id'])}'),
                  leading: PersonPhoto(
                    api: widget.admin.api,
                    humanId: str(u['id']),
                    photoId: u['photo_id'] as String?,
                    name: str(u['display_name']),
                  ),
                  title: str(u['id']) == widget.admin.me.id
                      ? '${str(u['display_name'])} ${context.t('users.self')}'
                      : str(u['display_name']),
                  small: [
                    context.t('role.${str(u['role'])}'),
                    str(u['job_title']),
                    str(u['email']),
                  ].where((s) => s.isNotEmpty).join(' · '),
                  trailing: Icon(AppIcons.chevron.of(context), size: 18),
                  onTap: () => _open(u),
                ),
            ]),
          ],
        ),
        OpenInvitations(widget.admin, key: ValueKey('invitations:$_invited')),
        SheetCard(
          title: context.t('users.rolesHelp'),
          children: [
            for (final r in allRoles)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: SheetHint('${context.t('role.$r')}: ${roleDescription(context, r)}'),
              ),
          ],
        ),
      ],
    );
  }
}

class _CreateMember extends StatefulWidget {
  const _CreateMember({required this.admin, required this.onDone, required this.onCancel});

  final Admin admin;
  final Future<void> Function() onDone;
  final VoidCallback onCancel;

  @override
  State<_CreateMember> createState() => _CreateMemberState();
}

class _CreateMemberState extends State<_CreateMember> with Acting {
  final _email = TextEditingController();
  final _name = TextEditingController();
  final _password = TextEditingController();
  String _role = 'agent_owner';

  @override
  void dispose() {
    _email.dispose();
    _name.dispose();
    _password.dispose();
    super.dispose();
  }

  bool get _ready => _email.text.contains('@') && _name.text.trim().isNotEmpty && _password.text.length >= 8;

  Future<void> _create() async {
    final ok = await act(
      () => widget.admin.api.post('/users', {
        'email': _email.text.trim(),
        'display_name': _name.text.trim(),
        'role': _role,
        'password': _password.text,
      }),
    );
    if (!ok || !mounted) return;
    _password.clear();
    await widget.onDone();
  }

  @override
  Widget build(BuildContext context) => SheetCard(
    title: context.t('users.add'),
    children: [
      AdminInput(label: context.t('users.email'), controller: _email, onChanged: (_) => setState(() {})),
      AdminInput(label: context.t('users.name'), controller: _name, onChanged: (_) => setState(() {})),
      AdminSelect<String>(
        label: context.t('users.role'),
        value: _role,
        items: [for (final r in allRoles) (r, context.t('role.$r'))],
        onChanged: (r) => setState(() => _role = r),
        help: roleDescription(context, _role),
      ),
      AdminInput(
        label: context.t('users.password'),
        controller: _password,
        obscure: true,
        onChanged: (_) => setState(() {}),
      ),
      Padding(padding: const EdgeInsets.only(top: 8), child: SheetHint(context.t('users.profileHint'))),
      failureLine,
      SheetButtons(
        save: context.t('users.create'),
        onSave: busy || !_ready ? null : _create,
        onCancel: () {
          _password.clear();
          widget.onCancel();
        },
      ),
    ],
  );
}
