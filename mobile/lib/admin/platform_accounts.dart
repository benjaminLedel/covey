import 'package:flutter/material.dart';

import '../i18n.dart';
import '../icons.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'kit.dart';
import 'members_parts.dart';

/// Every sign-in of the installation: a list to search, one open at a time.
class Accounts extends StatelessWidget {
  const Accounts(this.admin, {super.key});

  final Admin admin;

  @override
  Widget build(BuildContext context) =>
      Loaded<({List<Map<String, dynamic>> accounts, List<Map<String, dynamic>> orgs})>(
        read: () async => (
          accounts: rows(await admin.api.get('/platform/accounts')),
          orgs: rows(await admin.api.get('/platform/orgs')),
        ),
        builder: (context, d, reload) => _List(admin: admin, accounts: d.accounts, orgs: d.orgs, reload: reload),
      );
}

class _List extends StatefulWidget {
  const _List({required this.admin, required this.accounts, required this.orgs, required this.reload});

  final Admin admin;
  final List<Map<String, dynamic>> accounts;
  final List<Map<String, dynamic>> orgs;
  final Future<void> Function() reload;

  @override
  State<_List> createState() => _ListState();
}

class _ListState extends State<_List> {
  final _search = TextEditingController();
  String? _open;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final q = _search.text.trim().toLowerCase();
    bool match(Map<String, dynamic> a) =>
        q.isEmpty ||
        str(a['email']).toLowerCase().contains(q) ||
        str(a['display_name']).toLowerCase().contains(q) ||
        rows(a['seats']).any((s) => str(s['org_name']).toLowerCase().contains(q));
    final list = widget.accounts.where(match).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(padding: const EdgeInsets.only(top: 10), child: SheetHint(context.t('platform.accountsDesc'))),
        AdminInput(
          label: '',
          controller: _search,
          hint: context.t('platform.accountsSearch'),
          onChanged: (_) => setState(() {}),
        ),
        SheetCard(
          title: context.t('platform.accountsCount', count: list.length),
          children: [
            if (widget.accounts.isEmpty) SheetHint(context.t('platform.noAccounts')),
            SheetRows([
              for (final a in list)
                SheetLine(
                  key: ValueKey('account:${str(a['id'])}'),
                  title: [
                    str(a['display_name']).isEmpty ? str(a['email']) : str(a['display_name']),
                    if (str(a['email']) == widget.admin.me.email) context.t('platform.you'),
                  ].join(' '),
                  small: [
                    str(a['email']),
                    if (a['platform_role'] == 'system_admin') context.t('platform.roleSystemAdmin'),
                    if (str(a['email_verified_at']).isEmpty) context.t('platform.unverified'),
                    if (rows(a['seats']).isEmpty)
                      context.t('platform.noSeat')
                    else
                      for (final s in rows(a['seats']))
                        '${str(s['org_name'])} · ${context.t('role.${str(s['role'])}')}',
                    str(a['last_login_at']).isEmpty
                        ? context.t('platform.neverSignedIn')
                        : context.t('platform.lastLogin', args: {'date': when(context, a['last_login_at'])}),
                  ].join(' · '),
                  trailing: RotatedBox(
                    quarterTurns: _open == a['id'] ? 1 : 0,
                    child: Icon(AppIcons.chevron.of(context), size: 18),
                  ),
                  onTap: () => setState(() => _open = _open == a['id'] ? null : str(a['id'])),
                  below: _open != a['id']
                      ? null
                      : _Detail(
                          key: ValueKey('detail:${str(a['id'])}'),
                          admin: widget.admin,
                          account: a,
                          orgs: widget.orgs,
                          reload: widget.reload,
                        ),
                ),
            ]),
          ],
        ),
      ],
    );
  }
}

class _Detail extends StatefulWidget {
  const _Detail({super.key, required this.admin, required this.account, required this.orgs, required this.reload});

  final Admin admin;
  final Map<String, dynamic> account;
  final List<Map<String, dynamic>> orgs;
  final Future<void> Function() reload;

  @override
  State<_Detail> createState() => _DetailState();
}

class _DetailState extends State<_Detail> with Acting {
  /// The roles a seat can carry here: the web's set.
  static const _roles = ['org_admin', 'agent_owner', 'security', 'auditor', 'controlling'];

  /// Which step is open: `role:<org>`, `level`, `add`, or none.
  String _step = '';
  String _choice = '';
  String _addOrg = '';

  Map<String, dynamic> get _a => widget.account;

  void _open(String step, String choice) => setState(() {
    _step = step;
    _choice = choice;
    _addOrg = '';
    failure = null;
  });

  Future<void> _write(Future<dynamic> Function() change) async {
    final ok = await act(() async => await change());
    if (!ok || !mounted) return;
    setState(() => _step = '');
    await widget.reload();
  }

  Future<void> _removeSeat(Map<String, dynamic> s) async {
    final yes = await confirmDanger(
      context,
      title: context.t('platform.seatRemove'),
      text: context.t('platform.seatRemoveConfirm', args: {'org': str(s['org_name'])}),
      yes: context.t('platform.seatRemove'),
    );
    if (yes && mounted) {
      await _write(() => widget.admin.api.delete('/platform/orgs/${str(s['org_id'])}/members/${str(_a['id'])}'));
    }
  }

  List<(String, String, String)> _roleChoices(String current) => [
    for (final r in {..._roles, if (current.isNotEmpty) current})
      (r, context.t('role.$r'), roleDescription(context, r)),
  ];

  @override
  Widget build(BuildContext context) {
    final seats = rows(_a['seats']);
    final isSelf = str(_a['email']) == widget.admin.me.email;
    final level = str(_a['platform_role']);
    final free = widget.orgs.where((o) => !seats.any((s) => s['org_id'] == o['id'])).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(context.t('platform.detailOrgs'), style: context.type.labelLarge),
        if (seats.isEmpty) SheetHint(context.t('platform.noSeat')),
        for (final s in seats) ...[
          Row(
            children: [
              Expanded(child: SheetHint('${str(s['org_name'])} · ${context.t('role.${str(s['role'])}')}')),
              SheetIcon(
                icon: AppIcons.edit,
                label: '${context.t('person.roleChange')} ${str(s['org_name'])}',
                onTap: () => _open('role:${str(s['org_id'])}', str(s['role'])),
              ),
              SheetIcon(
                icon: AppIcons.delete,
                label: '${context.t('platform.seatRemove')} ${str(s['org_name'])}',
                onTap: busy ? null : () => _removeSeat(s),
              ),
            ],
          ),
          if (_step == 'role:${str(s['org_id'])}') ...[
            AdminChoices(
              choices: _roleChoices(str(s['role'])),
              value: _choice,
              current: str(s['role']),
              onChanged: (v) => setState(() => _choice = v),
            ),
            SheetButtons(
              save: context.t('platform.save'),
              onSave: busy || _choice == s['role']
                  ? null
                  : () => _write(
                      () => widget.admin.api.patch('/platform/orgs/${str(s['org_id'])}/members/${str(_a['id'])}', {
                        'role': _choice,
                      }),
                    ),
              onCancel: () => _open('', ''),
            ),
          ],
        ],
        if (free.isNotEmpty && _step != 'add')
          SheetLink(label: context.t('platform.seatAddButton'), quiet: true, onTap: () => _open('add', 'agent_owner')),
        if (_step == 'add') ...[
          AdminSelect<String>(
            label: context.t('platform.seatOrgLabel'),
            value: _addOrg,
            items: [('', context.t('platform.seatAddPick')), for (final o in free) (str(o['id']), str(o['name']))],
            onChanged: (v) => setState(() => _addOrg = v),
          ),
          AdminChoices(choices: _roleChoices(''), value: _choice, onChanged: (v) => setState(() => _choice = v)),
          SheetButtons(
            save: context.t('platform.seatAdd'),
            onSave: busy || _addOrg.isEmpty
                ? null
                : () => _write(
                    () => widget.admin.api.post('/platform/orgs/$_addOrg/members', {
                      'account_id': _a['id'],
                      'role': _choice,
                    }),
                  ),
            onCancel: () => _open('', ''),
          ),
        ],
        const SizedBox(height: 10),
        Text(context.t('platform.detailInstance'), style: context.type.labelLarge),
        Row(
          children: [
            Expanded(
              child: SheetHint(
                level == 'system_admin'
                    ? '${context.t('platform.roleSystemAdmin')}. ${context.t('platform.levelDescAdmin')}'
                    : '${context.t('platform.roleUser')}. ${context.t('platform.levelDescUser')}',
              ),
            ),
            if (!isSelf)
              SheetIcon(
                icon: AppIcons.edit,
                label: '${context.t('person.roleChange')} ${context.t('platform.detailInstance')}',
                onTap: () => _open('level', level),
              ),
          ],
        ),
        if (_step == 'level') ...[
          AdminChoices(
            choices: [
              ('user', context.t('platform.roleUser'), context.t('platform.levelDescUser')),
              ('system_admin', context.t('platform.roleSystemAdmin'), context.t('platform.levelDescAdmin')),
            ],
            value: _choice,
            current: level,
            onChanged: (v) => setState(() => _choice = v),
          ),
          SheetButtons(
            save: context.t('platform.save'),
            onSave: busy || _choice == level
                ? null
                : () => _write(
                    () => widget.admin.api.patch('/platform/accounts/${str(_a['id'])}', {'platform_role': _choice}),
                  ),
            onCancel: () => _open('', ''),
          ),
        ],
        if (!isSelf) ...[
          const SizedBox(height: 10),
          Text(context.t('platform.deleteAccount'), style: context.type.labelLarge),
          SheetHint(context.t('platform.deleteHint')),
          // Deleting a login is a browser-session step on the server.
          BrowserStep(words: BrowserStep.sessionOnly, address: widget.admin.api.base),
        ],
        failureLine,
      ],
    );
  }
}
