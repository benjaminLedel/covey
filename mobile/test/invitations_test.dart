import 'package:covey_mobile/admin/members.dart';
import 'package:covey_mobile/invitations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'admin_members_support.dart';

// Inviting into an organisation and answering (#1026).

const _open = {
  'id': 'i1',
  'org_id': 'o2',
  'org_name': 'Globex',
  'email': 'cy@example.org',
  'role': 'member',
  'expires_at': '2099-01-06T10:00:00Z',
};

void main() {
  setUpAll(initializeDateFormatting);

  testWidgets('an administrator invites, sends again and takes back', (tester) async {
    final i = Instance({
      '/users': [],
      '/org/invitations': [_open],
    });
    await show(tester, MembersPage(i.admin()));
    expect(find.text('cy@example.org'), findsOneWidget);
    await tap(tester, find.text('Invite'));
    await type(
      tester,
      find.descendant(of: find.byKey(const ValueKey('invite-email')), matching: find.byType(TextField)),
      'di@example.org',
    );
    await tap(tester, button('Send invitation'));
    expect(i.bodyOf('POST /org/invitations'), {'email': 'di@example.org', 'role': 'member', 'lang': 'en'});
    await tap(tester, find.text('Withdraw'));
    expect(i.writes.last.$1, 'DELETE /org/invitations/i1');
  });

  testWidgets('the invited person joins or declines', (tester) async {
    for (final join in [true, false]) {
      final i = Instance({
        '/me/invitations': [_open],
      });
      var joined = 0;
      await show(
        tester,
        Scaffold(
          body: OwnInvitations(key: UniqueKey(), api: i.admin().api, onJoined: () => joined++),
        ),
      );
      expect(find.textContaining('Globex invites you'), findsOneWidget);
      await tap(tester, find.text(join ? 'Join' : 'Decline'));
      if (join) {
        expect(i.bodyOf('POST /me/invitations/accept'), {'id': 'i1'});
      } else {
        expect(i.writes.last.$1, 'DELETE /me/invitations/i1');
      }
      expect(joined, join ? 1 : 0);
    }
  });

  testWidgets('an instance without invitations shows nothing', (tester) async {
    final i = Instance({});
    await show(
      tester,
      Scaffold(
        body: OwnInvitations(api: i.admin().api, onJoined: () {}),
      ),
    );
    expect(find.byType(FilledButton), findsNothing);
  });
}
