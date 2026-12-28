import 'package:covey_mobile/admin/members.dart';
import 'package:covey_mobile/admin/members_person.dart';
import 'package:covey_mobile/screens/agent_parts.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'admin_members_support.dart';

const _ada = {
  'id': 'u1',
  'email': 'ada@example.org',
  'display_name': 'Ada',
  'role': 'org_admin',
  'job_title': '',
  'identities': <String, String>{},
  'phone': '',
  'responsibilities': '',
  'custom': <String, String>{},
};
const _bo = {
  'id': 'u2',
  'email': 'bo@example.org',
  'display_name': 'Bo',
  'role': 'agent_owner',
  'job_title': 'Tester',
  'manager_id': 'u1',
  'identities': {'gitlab': 'bo'},
  'phone': '1',
  'responsibilities': 'tests',
  'custom': {'site': 'Kiel'},
};

Instance _instance({Map<String, String> failing = const {}}) => Instance({
  '/users': [_ada, _bo],
  '/org/humans/u2': _bo,
  '/org/humans/u1': _ada,
  '/org/chart': {
    'humans': [_ada, _bo],
    'agents': [
      {'id': 'a1', 'display_name': 'Mara', 'status': 'sleeping', 'supervisor_id': 'u2'},
    ],
  },
  '/org/profile-fields': [
    {'id': 'f1', 'key': 'site', 'label': 'Location'},
  ],
  '/targets': [
    {'name': 'gitlab', 'label': 'GitLab', 'enabled': true},
  ],
  '/auth/sessions': [
    {'created_at': '2026-12-01T10:00:00Z', 'expires_at': '2027-01-01T10:00:00Z', 'current': false},
  ],
  '/auth/notifications': {
    'prefs': {'decision': true},
    'disabled': ['cost'],
  },
  '/auth/api-keys': [
    {'id': 'k1', 'name': 'laptop', 'prefix': 'cvk_ab', 'created_at': '2026-12-01T10:00:00Z'},
  ],
}, failing: failing);

void main() {
  testWidgets('lists the members and creates one', (tester) async {
    final i = _instance();
    await show(tester, MembersPage(i.admin()));
    expect(find.textContaining('bo@example.org'), findsOneWidget);
    await tap(tester, button('Add person'));
    await type(tester, field('Email'), 'cy@example.org');
    await type(tester, field('Name'), 'Cy');
    await type(tester, field('Password (min. 8 characters)'), 'made-up-pass');
    await tap(tester, find.byKey(const ValueKey('sheet-save')));
    expect(i.bodyOf('POST /users'), {
      'email': 'cy@example.org',
      'display_name': 'Cy',
      'role': 'agent_owner',
      'password': 'made-up-pass',
    });
    expect(find.text('made-up-pass'), findsNothing);
  });

  testWidgets('a refusal to list is said in the web\'s words', (tester) async {
    final i = _instance(failing: {'GET /users': 'no'});
    await show(tester, MembersPage(i.admin(role: 'auditor')));
    expect(find.textContaining('auditor'), findsOneWidget);
  });

  testWidgets('an admin changes role, password, profile and removes', (tester) async {
    final i = _instance();
    await show(tester, PersonPage(i.admin(), id: 'u2'));
    await tap(tester, button('Change'));
    await tap(tester, find.byKey(const ValueKey('choice:security')));
    await tap(tester, find.byKey(const ValueKey('sheet-save')));
    expect(i.bodyOf('PATCH /users/u2'), {'role': 'security'});

    i.writes.clear();
    await tap(tester, button('Reset password'));
    await type(tester, field('New password (min. 8 characters) — logs the user out everywhere'), 'another-made-up');
    await tap(tester, find.byKey(const ValueKey('sheet-save')));
    expect(i.bodyOf('PATCH /users/u2'), {'password': 'another-made-up'});

    i.writes.clear();
    await type(tester, field('Phone'), '2');
    await tap(tester, button('Save'));
    expect(i.bodyOf('PATCH /users/u2'), {
      'job_title': 'Tester',
      'identities': {'gitlab': 'bo'},
      'phone': '2',
      'responsibilities': 'tests',
      'custom': {'site': 'Kiel'},
    });

    i.writes.clear();
    await tap(tester, button('Remove'));
    await tap(tester, find.byKey(const ValueKey('confirm-yes')));
    expect(i.writes.single.$1, 'DELETE /users/u2');
  });

  testWidgets('another role only reads a profile', (tester) async {
    final i = _instance();
    await show(tester, PersonPage(i.admin(role: 'auditor'), id: 'u2'));
    expect(find.text('Kiel'), findsOneWidget);
    expect(find.text('Reset password'), findsNothing);
    expect(find.text('Save'), findsNothing);
  });

  testWidgets('one\'s own account: name, sessions, notifications, and what needs the browser', (tester) async {
    final i = _instance(failing: {'PUT /auth/notifications': 'not now'});
    await show(tester, PersonPage(i.admin(), id: 'u1'));
    expect(find.textContaining('an API key cannot change the password'), findsOneWidget);
    expect(find.textContaining('a key must not be able to mint'), findsNWidgets(2));
    expect(find.text('laptop'), findsOneWidget);
    await type(tester, field('Display name'), 'Ada L');
    await tap(tester, button('Save'));
    expect(i.bodyOf('PATCH /auth/me'), {'display_name': 'Ada L'});
    await tap(tester, button('End others'));
    await tap(tester, find.byKey(const ValueKey('confirm-yes')));
    expect(i.writes.map((w) => w.$1), contains('DELETE /auth/sessions'));
    await tap(tester, find.byKey(const ValueKey('notify:decision')));
    expect(i.bodyOf('PUT /auth/notifications'), {'decision': false});
    expect(find.text('not now'), findsOneWidget);
  });

  testWidgets('one\'s own details are kept, and what was allowed is withdrawn (#962)', (tester) async {
    final i = _instance();
    i.reads['/me/details'] = {
      'fields': ['first_name', 'city'],
      'details': {'first_name': 'Ada'},
      'consents': [
        {
          'id': 'c1',
          'agent': 'Mira',
          'site': 'shop.example.org',
          'fields': ['city'],
        },
      ],
    };
    await show(tester, PersonPage(i.admin(), id: 'u1'));
    await type(tester, find.byKey(const ValueKey('detail-city')), 'Kiel');
    final card = find.ancestor(of: find.text('Personal details'), matching: find.byType(SheetCard));
    await tap(tester, find.descendant(of: card, matching: button('Save')));
    expect(i.bodyOf('PUT /me/details'), {'first_name': 'Ada', 'city': 'Kiel'});
    expect(find.text('Mira on shop.example.org'), findsOneWidget);
    await tap(tester, find.byTooltip('Withdraw permission'));
    expect(i.writes.last.$1, 'DELETE /me/details/consents/c1');
    await tester.pumpWidget(const SizedBox());

    // Somebody else's page has none of it.
    await show(tester, PersonPage(i.admin(), id: 'u2'));
    expect(find.text('Personal details'), findsNothing);
  });

  for (final size in sizes) {
    testWidgets('fits $size', (tester) async {
      final i = _instance();
      await show(tester, MembersPage(i.admin()), size: size);
      expect(tester.takeException(), isNull);
      for (final id in ['u1', 'u2']) {
        await show(
          tester,
          PersonPage(key: ValueKey(id), i.admin(), id: id),
          size: size,
        );
        for (var n = 0; n < 8; n++) {
          await tester.drag(find.byType(ListView).last, const Offset(0, -500));
          await settle(tester);
        }
        expect(tester.takeException(), isNull);
      }
    });
  }
}
