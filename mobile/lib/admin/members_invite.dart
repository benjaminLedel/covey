import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../i18n.dart';
import '../invitations.dart';
import '../screens/agent_parts.dart';
import 'kit.dart';
import 'members_parts.dart';

/// Invites somebody into the organisation (#1026).
class InviteForm extends StatefulWidget {
  const InviteForm({super.key, required this.admin, required this.onDone, required this.onCancel});

  final Admin admin;
  final VoidCallback onDone;
  final VoidCallback onCancel;

  @override
  State<InviteForm> createState() => _InviteFormState();
}

class _InviteFormState extends State<InviteForm> with Acting {
  final _email = TextEditingController();
  String _role = 'member';

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final lang = Strings.of(context).language;
    final sent = await act(
      () => widget.admin.api.post('/org/invitations', {'email': _email.text.trim(), 'role': _role, 'lang': lang}),
    );
    if (sent && mounted) widget.onDone();
  }

  @override
  Widget build(BuildContext context) => SheetCard(
    title: context.t('invite.title'),
    children: [
      SheetHint(context.t('invite.desc')),
      AdminInput(
        key: const ValueKey('invite-email'),
        label: context.t('users.email'),
        controller: _email,
        onChanged: (_) => setState(() {}),
      ),
      AdminSelect<String>(
        label: context.t('users.role'),
        value: _role,
        items: [for (final r in allRoles) (r, context.t('role.$r'))],
        onChanged: (r) => setState(() => _role = r),
        help: roleDescription(context, _role),
      ),
      failureLine,
      SheetButtons(
        save: context.t('invite.send'),
        onSave: busy || !_email.text.contains('@') ? null : _send,
        onCancel: widget.onCancel,
      ),
    ],
  );
}

/// The invitations nobody has answered yet, to send again or to take back.
class OpenInvitations extends StatefulWidget {
  const OpenInvitations(this.admin, {super.key});

  final Admin admin;

  @override
  State<OpenInvitations> createState() => _OpenInvitationsState();
}

class _OpenInvitationsState extends State<OpenInvitations> with Acting {
  List<Invitation> _open = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final open = await widget.admin.api.orgInvitations();
      if (mounted) setState(() => _open = open);
    } on Exception {
      // An older instance has none.
    }
  }

  Future<void> _do(Future<void> Function() change) async {
    if (await act(change)) await _load();
  }

  @override
  Widget build(BuildContext context) {
    if (_open.isEmpty) return const SizedBox.shrink();
    final lang = Strings.of(context).language;
    return SheetCard(
      title: context.t('invite.pending'),
      children: [
        SheetRows([
          for (final i in _open)
            SheetLine(
              key: ValueKey('open-invitation:${i.id}'),
              title: i.email,
              small: [
                context.t('role.${i.role}'),
                if (i.expiresAt case final at?)
                  at.isBefore(DateTime.now())
                      ? context.t('invite.expired')
                      : context.t('invite.expires', args: {'date': DateFormat.MMMMd(lang).format(at)}),
              ].join(' · '),
              below: Wrap(
                spacing: 12,
                children: [
                  SheetLink(
                    label: context.t('invite.again'),
                    quiet: true,
                    onTap: busy
                        ? null
                        : () => _do(
                            () => widget.admin.api.post('/org/invitations', {
                              'email': i.email,
                              'role': i.role,
                              'lang': lang,
                            }),
                          ),
                  ),
                  SheetLink(
                    label: context.t('invite.withdraw'),
                    quiet: true,
                    onTap: busy ? null : () => _do(() => widget.admin.api.delete('/org/invitations/${i.id}')),
                  ),
                ],
              ),
            ),
        ]),
        failureLine,
      ],
    );
  }
}
