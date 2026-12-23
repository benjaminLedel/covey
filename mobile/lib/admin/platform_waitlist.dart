import 'package:flutter/material.dart';

import '../i18n.dart';
import '../icons.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'kit.dart';
import 'members_parts.dart';

/// Codes that let somebody create an account while sign-up asks for one.
class Waitlist extends StatelessWidget {
  const Waitlist(this.admin, {super.key});

  final Admin admin;

  @override
  Widget build(BuildContext context) => Loaded<({List<Map<String, dynamic>> codes, List<Map<String, dynamic>> orgs})>(
    read: () async => (
      codes: rows(await admin.api.get('/platform/waitlist-codes')),
      orgs: rows(await optional(() => admin.api.get('/platform/orgs'))),
    ),
    builder: (context, d, reload) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(padding: const EdgeInsets.only(top: 10), child: SheetHint(context.t('platform.waitlistDesc'))),
        _Create(admin: admin, orgs: d.orgs, reload: reload),
        _Codes(admin: admin, codes: d.codes, orgs: d.orgs, reload: reload),
      ],
    ),
  );
}

class _Create extends StatefulWidget {
  const _Create({required this.admin, required this.orgs, required this.reload});

  final Admin admin;
  final List<Map<String, dynamic>> orgs;
  final Future<void> Function() reload;

  @override
  State<_Create> createState() => _CreateState();
}

class _CreateState extends State<_Create> with Acting {
  final _label = TextEditingController();
  final _uses = TextEditingController(text: '1');
  final _pattern = TextEditingController();
  String _org = '';
  DateTime? _expires;

  /// The new code stands here until it is dismissed: the server keeps a hash.
  String _plaintext = '';

  @override
  void dispose() {
    _label.dispose();
    _uses.dispose();
    _pattern.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final day = await showDatePicker(
      context: context,
      initialDate: _expires ?? now,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: DateTime(now.year + 10),
    );
    if (day != null && mounted) setState(() => _expires = day);
  }

  Future<void> _create() async {
    final d = _expires;
    final ok = await act(() async {
      final r = object(
        await widget.admin.api.post('/platform/waitlist-codes', {
          'label': _label.text.trim(),
          'max_uses': int.parse(_uses.text.trim()),
          'org_id': _org,
          'email_pattern': _pattern.text.trim(),
          // A date without a time is valid until the end of the day.
          'expires_at': d == null ? '' : DateTime(d.year, d.month, d.day, 23, 59, 59).toUtc().toIso8601String(),
        }),
      );
      _plaintext = str(r['code']);
    });
    if (!ok || !mounted) return;
    _label.clear();
    _pattern.clear();
    setState(() => _expires = null);
    await widget.reload();
  }

  @override
  Widget build(BuildContext context) {
    final uses = int.tryParse(_uses.text.trim()) ?? 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_plaintext.isNotEmpty)
          SheetCard(
            title: context.t('platform.codeCreated'),
            action: SheetLink(label: context.t('platform.dismiss'), onTap: () => setState(() => _plaintext = '')),
            children: [CopyLine(_plaintext), SheetHint(context.t('platform.codeOnce'))],
          ),
        SheetCard(
          title: context.t('platform.createCode'),
          children: [
            AdminInput(
              label: context.t('platform.codeLabel'),
              controller: _label,
              hint: context.t('platform.codeLabelPlaceholder'),
              onChanged: (_) => setState(() {}),
            ),
            AdminInput(
              label: context.t('platform.codeMaxUses'),
              controller: _uses,
              number: true,
              onChanged: (_) => setState(() {}),
            ),
            Labelled(
              context.t('platform.codeExpires'),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      key: const ValueKey('code-expires'),
                      style: OutlinedButton.styleFrom(minimumSize: const Size(44, 44)),
                      onPressed: _pickDate,
                      child: Text(_expires == null ? '—' : when(context, _expires!.toIso8601String())),
                    ),
                  ),
                  if (_expires != null)
                    SheetIcon(
                      icon: AppIcons.clear,
                      label: context.t('platform.dismiss'),
                      onTap: () => setState(() => _expires = null),
                    ),
                ],
              ),
            ),
            AdminSelect<String>(
              label: context.t('platform.codeOrg'),
              value: _org,
              items: [
                ('', context.t('platform.codeOrgNone')),
                for (final o in widget.orgs) (str(o['id']), str(o['name'])),
              ],
              onChanged: (v) => setState(() => _org = v),
            ),
            AdminInput(label: context.t('platform.codePattern'), controller: _pattern, hint: '@example.org'),
            failureLine,
            MainButton(
              label: context.t('platform.createCode'),
              onPressed: busy || _label.text.trim().isEmpty || uses < 1 ? null : _create,
            ),
          ],
        ),
      ],
    );
  }
}

class _Codes extends StatefulWidget {
  const _Codes({required this.admin, required this.codes, required this.orgs, required this.reload});

  final Admin admin;
  final List<Map<String, dynamic>> codes;
  final List<Map<String, dynamic>> orgs;
  final Future<void> Function() reload;

  @override
  State<_Codes> createState() => _CodesState();
}

class _CodesState extends State<_Codes> with Acting {
  Future<void> _revoke(Map<String, dynamic> c) async {
    final yes = await confirmDanger(
      context,
      title: context.t('platform.revoke'),
      text: str(c['label']),
      yes: context.t('platform.revoke'),
    );
    if (!yes || !mounted) return;
    final hash = str(c['hash']);
    final ok = await act(
      () => widget.admin.api.delete('/platform/waitlist-codes/${hash.length > 16 ? hash.substring(0, 16) : hash}'),
    );
    if (ok) await widget.reload();
  }

  @override
  Widget build(BuildContext context) => SheetCard(
    title: context.t('platform.tabWaitlist'),
    children: [
      if (widget.codes.isEmpty) SheetHint(context.t('platform.noCodes')),
      SheetRows([for (final c in widget.codes) _line(context, c)]),
      failureLine,
    ],
  );

  SheetLine _line(BuildContext context, Map<String, dynamic> c) {
    final expires = DateTime.tryParse(str(c['expires_at']));
    final revoked = str(c['revoked_at']).isNotEmpty;
    final expired = expires != null && expires.isBefore(DateTime.now());
    final usedUp = numOf(c['used_count']) >= numOf(c['max_uses']);
    final open = !revoked && !expired && !usedUp;
    final org = widget.orgs.where((o) => o['id'] == c['org_id']).firstOrNull;
    return SheetLine(
      leading: Dot(open ? context.colors.textSuccess : context.colors.textMuted),
      title: str(c['label']).isEmpty ? context.t('platform.codeNoLabel') : str(c['label']),
      small: [
        revoked
            ? context.t('platform.codeRevoked')
            : expired
            ? context.t('platform.codeExpired')
            : usedUp
            ? context.t('platform.codeUsedUp')
            : context.t('platform.codeOpen'),
        context.t('platform.codeUses', args: {'used': numOf(c['used_count']), 'max': numOf(c['max_uses'])}),
        if (expires != null) context.t('platform.codeUntil', args: {'date': when(context, c['expires_at'])}),
        if (org != null) context.t('platform.codeJoins', args: {'org': str(org['name'])}),
        str(c['email_pattern']),
      ].where((s) => s.isNotEmpty).join(' · '),
      trailing: !open
          ? null
          : SheetIcon(
              icon: AppIcons.delete,
              label: context.t('platform.revoke'),
              onTap: busy ? null : () => _revoke(c),
            ),
    );
  }
}
