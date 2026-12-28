import 'package:flutter/material.dart';

import '../api.dart';
import '../api_details.dart';
import '../i18n.dart';
import '../screens/agent_parts.dart';
import 'kit.dart';
import 'members_connections.dart';
import 'members_messengers.dart';
import 'members_details.dart';
import 'members_parts.dart';

/// What only the signed-in person sees on their own page. Password, API keys
/// and pairing need the browser's session; the app says so.
class AccountCards extends StatelessWidget {
  const AccountCards({super.key, required this.admin, required this.human, required this.reload});

  final Admin admin;
  final Map<String, dynamic> human;
  final Future<void> Function() reload;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _Name(admin: admin, name: str(human['display_name']), reload: reload),
      ConnectionsCard(admin: admin),
      MessengersCard(admin: admin),
      Loaded<MyDetails>(
        read: () async {
          try {
            return await admin.api.myDetails();
          } on ApiException catch (e) {
            if (e.status != 404) rethrow;
            // An instance from before them (#962).
            return (fields: const <String>[], details: const <String, String>{}, consents: const <DetailConsent>[]);
          }
        },
        builder: (context, mine, again) =>
            mine.fields.isEmpty ? const SizedBox.shrink() : DetailsCard(admin: admin, mine: mine, reload: again),
      ),
      SheetCard(
        title: context.t('person.passwordTitle'),
        children: [BrowserStep(words: BrowserStep.password, address: admin.api.base)],
      ),
      Loaded<List<Map<String, dynamic>>>(
        read: () async => rows(await admin.api.get('/auth/sessions')),
        builder: (context, sessions, again) => _Sessions(admin: admin, sessions: sessions, reload: again),
      ),
      Loaded<Map<String, dynamic>>(
        read: () async => object(await admin.api.get('/auth/notifications')),
        builder: (context, data, again) => _Notify(admin: admin, data: data, reload: again),
      ),
      SheetCard(
        title: context.t('account.pairing.title'),
        children: [
          SheetHint(context.t('account.pairing.intro')),
          BrowserStep(words: BrowserStep.sessionOnly, address: admin.api.base),
        ],
      ),
      SheetCard(title: context.t('account.developer'), children: [SheetHint(context.t('account.developerDesc'))]),
      Loaded<List<Map<String, dynamic>>>(
        read: () async => rows(await admin.api.get('/auth/api-keys')),
        builder: (context, keys, _) => _Keys(admin: admin, keys: keys),
      ),
      SheetCard(
        title: context.t('account.skill.title'),
        children: [
          SheetHint(context.t('account.skill.intro')),
          CopyLine('${admin.api.base}/api/v1/skills/covey-agent.zip'),
          SheetHint(context.t('account.skill.downloadHint')),
          const CopyLine('unzip covey-agent-skill.zip -d ~/.claude/skills/'),
          SheetHint(context.t('account.skill.repoNote')),
          SheetHint('1. ${context.t('account.skill.step1')}'),
          SheetHint('2. ${context.t('account.skill.step3')} /covey-agent'),
          SheetHint(context.t('account.skill.hint')),
        ],
      ),
    ],
  );
}

class _Name extends StatefulWidget {
  const _Name({required this.admin, required this.name, required this.reload});

  final Admin admin;
  final String name;
  final Future<void> Function() reload;

  @override
  State<_Name> createState() => _NameState();
}

class _NameState extends State<_Name> with Acting {
  late final _name = TextEditingController(text: widget.name);
  late String _stored = widget.name;
  bool _saved = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final ok = await act(() => widget.admin.api.patch('/auth/me', {'display_name': name}));
    if (!ok || !mounted) return;
    setState(() {
      _stored = name;
      _saved = true;
    });
    await widget.reload();
  }

  @override
  Widget build(BuildContext context) => SheetCard(
    title: context.t('account.title'),
    children: [
      AdminInput(
        label: context.t('account.displayName'),
        controller: _name,
        onChanged: (_) => setState(() => _saved = false),
      ),
      if (_saved) Padding(padding: const EdgeInsets.only(top: 8), child: SheetHint(context.t('account.nameSaved'))),
      failureLine,
      MainButton(
        label: context.t('account.save'),
        onPressed: busy || _name.text.trim().isEmpty || _name.text.trim() == _stored ? null : _save,
      ),
    ],
  );
}

class _Sessions extends StatefulWidget {
  const _Sessions({required this.admin, required this.sessions, required this.reload});

  final Admin admin;
  final List<Map<String, dynamic>> sessions;
  final Future<void> Function() reload;

  @override
  State<_Sessions> createState() => _SessionsState();
}

class _SessionsState extends State<_Sessions> with Acting {
  int? _revoked;

  Future<void> _revoke() async {
    final yes = await confirmDanger(
      context,
      title: context.t('account.revokeOthers'),
      yes: context.t('account.revokeOthers'),
    );
    if (!yes || !mounted) return;
    final ok = await act(() async {
      _revoked = numOf(object(await widget.admin.api.delete('/auth/sessions'))['revoked']).toInt();
    });
    if (ok) await widget.reload();
  }

  @override
  Widget build(BuildContext context) => SheetCard(
    title: context.t('account.sessions'),
    action: widget.sessions.any((s) => s['current'] != true)
        ? SheetLink(label: context.t('account.revokeOthers'), onTap: busy ? null : _revoke)
        : null,
    children: [
      if (widget.sessions.isEmpty) SheetHint(context.t('account.noSessions')),
      SheetRows([
        for (final s in widget.sessions)
          SheetLine(
            title: context.t('account.loggedIn', args: {'date': when(context, s['created_at'], time: true)}),
            small: [
              context.t('account.expiresAt', args: {'date': when(context, s['expires_at'], time: true)}),
              if (s['current'] == true) context.t('account.currentSession'),
            ].join(' · '),
          ),
      ]),
      if (_revoked != null)
        SheetHint(
          _revoked == 1 ? context.t('account.revokedOne') : context.t('account.revokedMany', args: {'count': _revoked}),
        ),
      failureLine,
    ],
  );
}

class _Notify extends StatefulWidget {
  const _Notify({required this.admin, required this.data, required this.reload});

  final Admin admin;
  final Map<String, dynamic> data;
  final Future<void> Function() reload;

  @override
  State<_Notify> createState() => _NotifyState();
}

class _NotifyState extends State<_Notify> with Acting {
  Future<void> _set(String kind, bool on) async {
    // Only the switch that changed goes over, as on the web.
    final ok = await act(() => widget.admin.api.put('/auth/notifications', {kind: on}));
    if (ok) await widget.reload();
  }

  @override
  Widget build(BuildContext context) {
    final prefs = object(widget.data['prefs']);
    final off = strings(widget.data['disabled']);
    return SheetCard(
      title: context.t('account.notify.title'),
      children: [
        SheetHint(context.t('account.notify.desc')),
        for (final (kind, title, hint) in [
          ('decision', context.t('account.notify.decision'), context.t('account.notify.decisionHint')),
          ('task', context.t('account.notify.task'), context.t('account.notify.taskHint')),
          ('cost', context.t('account.notify.cost'), context.t('account.notify.costHint')),
          ('ops', context.t('account.notify.ops'), context.t('account.notify.opsHint')),
        ])
          AdminSwitch(
            key: ValueKey('notify:$kind'),
            title: title,
            text: off.contains(kind) ? context.t('account.notify.instanceOff') : hint,
            value: !off.contains(kind) && prefs[kind] == true,
            onChanged: busy || off.contains(kind) ? null : (on) => _set(kind, on),
          ),
        failureLine,
      ],
    );
  }
}

class _Keys extends StatelessWidget {
  const _Keys({required this.admin, required this.keys});

  final Admin admin;
  final List<Map<String, dynamic>> keys;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SheetCard(
        title: context.t('account.apiKeys.title'),
        children: [
          SheetHint(context.t('account.apiKeys.intro')),
          if (keys.isEmpty) SheetHint(context.t('account.apiKeys.none')),
          SheetRows([
            for (final k in keys)
              SheetLine(
                title: str(k['name']),
                mono: '${str(k['prefix'])}…',
                small: [
                  str(k['org_name']),
                  context.t('account.apiKeys.createdAt', args: {'date': when(context, k['created_at'])}),
                  k['last_used_at'] == null
                      ? context.t('account.apiKeys.neverUsed')
                      : context.t('account.apiKeys.lastUsed', args: {'date': when(context, k['last_used_at'])}),
                  if (DateTime.tryParse(str(k['expires_at'])) case final until?)
                    until.isBefore(DateTime.now())
                        ? context.t('account.apiKeys.expired')
                        : context.t('account.apiKeys.expiresOn', args: {'date': when(context, k['expires_at'])}),
                ].where((s) => s.isNotEmpty).join(' · '),
              ),
          ]),
          SheetHint(context.t('account.apiKeys.limits')),
          BrowserStep(words: BrowserStep.sessionOnly, address: admin.api.base),
        ],
      ),
    ],
  );
}
