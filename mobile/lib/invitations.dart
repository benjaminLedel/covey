import 'dart:async';

import 'package:flutter/material.dart';

import 'admin/members_parts.dart';
import 'api.dart';
import 'i18n.dart';
import 'ui.dart';

/// An open invitation into an organisation (#1026).
class Invitation {
  Invitation.fromJson(Map<String, dynamic> j)
    : id = j['id'] as String? ?? '',
      orgName = j['org_name'] as String? ?? '',
      email = j['email'] as String? ?? '',
      role = j['role'] as String? ?? '',
      expiresAt = DateTime.tryParse(j['expires_at'] as String? ?? '')?.toLocal();

  final String id;
  final String orgName;
  final String email;
  final String role;
  final DateTime? expiresAt;
}

extension InvitationApi on CoveyApi {
  Future<List<Invitation>> _invitations(String path) async => [
    if (await get(path) case final List<dynamic> all)
      for (final i in all.cast<Map<String, dynamic>>()) Invitation.fromJson(i),
  ];

  /// The ones to one's own address.
  Future<List<Invitation>> myInvitations() => _invitations('/me/invitations');

  /// What the organisation has open.
  Future<List<Invitation>> orgInvitations() => _invitations('/org/invitations');
}

/// The invitations to one's own address, to join or to decline. Nothing where
/// there is none, or where the instance does not know them yet.
class OwnInvitations extends StatefulWidget {
  const OwnInvitations({super.key, required this.api, required this.onJoined});

  final CoveyApi api;

  /// The new seat has no connection on this device yet.
  final VoidCallback onJoined;

  @override
  State<OwnInvitations> createState() => _OwnInvitationsState();
}

class _OwnInvitationsState extends State<OwnInvitations> with Acting {
  List<Invitation> _open = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final open = await widget.api.myInvitations();
      if (mounted) setState(() => _open = open);
    } on ApiException {
      if (mounted) setState(() => _open = const []);
    }
  }

  Future<void> _answer(Invitation i, {required bool join}) async {
    final done = await act(
      () =>
          join ? widget.api.post('/me/invitations/accept', {'id': i.id}) : widget.api.delete('/me/invitations/${i.id}'),
    );
    if (!mounted || !done) return;
    await _load();
    if (join) widget.onJoined();
  }

  @override
  Widget build(BuildContext context) => _open.isEmpty
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(bottom: 26),
          child: InsetGroup(
            dividerIndent: 14,
            children: [
              for (final i in _open)
                Column(
                  key: ValueKey('invitation:${i.id}'),
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    GroupRow(
                      title: context.t(
                        'invite.noticeText',
                        args: {'org': i.orgName, 'role': context.t('role.${i.role}')},
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                      child: Wrap(
                        spacing: 8,
                        children: [
                          FilledButton(
                            onPressed: busy ? null : () => _answer(i, join: true),
                            child: Text(context.t('invite.join')),
                          ),
                          TextButton(
                            onPressed: busy ? null : () => _answer(i, join: false),
                            child: Text(context.t('invite.decline')),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              if (failure != null) Padding(padding: const EdgeInsets.all(14), child: failureLine),
            ],
          ),
        );
}
