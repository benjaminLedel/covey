import 'package:covey_mobile/admin/platform.dart';
import 'package:covey_mobile/admin/platform_push.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'admin_members_support.dart';

Instance _instance({Map<String, String> failing = const {}}) => Instance(
  {
    '/platform/orgs': [
      {'id': 'o1', 'name': 'Example', 'human_count': 2, 'agent_count': 1},
      {'id': 'o2', 'name': 'Other', 'human_count': 1, 'agent_count': 0},
    ],
    '/platform/accounts': [
      {
        'id': 'c2',
        'email': 'bo@example.org',
        'display_name': 'Bo',
        'platform_role': 'user',
        'seats': [
          {'org_id': 'o1', 'org_name': 'Example', 'role': 'auditor'},
        ],
      },
    ],
    '/platform/settings': [
      {'key': 'signup.mode', 'value': 'off', 'default': 'off'},
      {'key': 'site.name', 'value': '', 'default': ''},
      {'key': 'mail.smtp_host', 'value': 'mail.example.org', 'default': ''},
      {'key': 'mail.security', 'value': 'starttls', 'default': 'starttls'},
      {'key': 'mail.smtp_password', 'value': '', 'default': '', 'secret': true, 'set': true},
    ],
    '/platform/push': {
      'mode': 'direct',
      'mode_chosen': true,
      'relay_url': '',
      'relay_accept': false,
      'credentials': {'set': true, 'source': 'settings', 'project_id': 'demo', 'client_email': 'x@example.org'},
      'last_test_at': '',
      'last_test_error': '',
    },
    '/platform/waitlist-codes': [
      {'hash': '0123456789abcdef0123', 'label': 'Pilot', 'max_uses': 2, 'used_count': 0},
    ],
  },
  answers: {
    'POST /platform/waitlist-codes': {'code': 'made-up-code'},
    'POST /platform/mail/test': {'ok': true, 'to': 'ada@example.org'},
    'POST /platform/push/test': {'ok': true, 'project_id': 'demo'},
  },
  failing: failing,
);

void main() {
  testWidgets('organisations: create, rename, delete another, never one\'s own', (tester) async {
    final i = _instance();
    await show(tester, PlatformPage(i.admin(system: true)));
    expect(find.byTooltip('Delete'), findsOneWidget);
    await type(tester, field('Organization name'), 'New');
    await tap(tester, button('Create'));
    expect(i.bodyOf('POST /platform/orgs'), {'name': 'New', 'admin_email': '', 'admin_name': '', 'admin_password': ''});
    await tap(tester, find.byTooltip('Rename').last);
    await type(tester, find.byType(TextField).first, 'Renamed');
    await tap(tester, find.byKey(const ValueKey('sheet-save')));
    expect(i.bodyOf('PATCH /platform/orgs/o2'), {'name': 'Renamed'});
    await tap(tester, find.byTooltip('Delete'));
    await tap(tester, find.byKey(const ValueKey('confirm-yes')));
    expect(i.writes.last.$1, 'DELETE /platform/orgs/o2');
  });

  testWidgets('accounts: seats, level, and deleting needs the browser', (tester) async {
    final i = _instance();
    await show(tester, PlatformPage(i.admin(system: true)));
    await tap(tester, find.byKey(const ValueKey('platform:accounts')));
    await tap(tester, find.byKey(const ValueKey('account:c2')));
    expect(find.textContaining('a key must not be able to mint'), findsOneWidget);
    await tap(tester, find.byTooltip('Change Example'));
    await tap(tester, find.byKey(const ValueKey('choice:security')));
    await tap(tester, find.byKey(const ValueKey('sheet-save')));
    expect(i.bodyOf('PATCH /platform/orgs/o1/members/c2'), {'role': 'security'});
    await tap(tester, button('Add to an organization'));
    await choose(tester, find.text('Add to an organization…'), 'Other');
    await tap(tester, find.byKey(const ValueKey('sheet-save')));
    expect(i.bodyOf('POST /platform/orgs/o2/members'), {'account_id': 'c2', 'role': 'agent_owner'});
    await tap(tester, find.byTooltip('Change This installation'));
    await tap(tester, find.byKey(const ValueKey('choice:system_admin')));
    await tap(tester, find.byKey(const ValueKey('sheet-save')));
    expect(i.bodyOf('PATCH /platform/accounts/c2'), {'platform_role': 'system_admin'});
    await tap(tester, find.byTooltip('Remove Example'));
    await tap(tester, find.byKey(const ValueKey('confirm-yes')));
    expect(i.writes.last.$1, 'DELETE /platform/orgs/o1/members/c2');
  });

  testWidgets('settings, mail and waitlist', (tester) async {
    final i = _instance();
    await show(tester, PlatformPage(i.admin(system: true)));
    await tap(tester, find.byKey(const ValueKey('platform:settings')));
    await choose(tester, find.text('closed'), 'open');
    expect(i.bodyOf('PUT /platform/settings/signup.mode'), {'value': 'open'});

    await tap(tester, find.byKey(const ValueKey('platform:mail')));
    await tap(tester, button('Send test mail'));
    expect(find.textContaining('ada@example.org'), findsOneWidget);
    await type(tester, field('mail.smtp_password'), 'made-up');
    await tap(tester, button('Save'));
    expect(i.bodyOf('PUT /platform/settings/mail.smtp_password'), {'value': 'made-up'});
    expect(find.text('made-up'), findsNothing);

    await tap(tester, find.byKey(const ValueKey('platform:waitlist')));
    await type(tester, field('Occasion'), 'Fair');
    await tap(tester, button('Create code'));
    expect(i.bodyOf('POST /platform/waitlist-codes'), {
      'label': 'Fair',
      'max_uses': 1,
      'org_id': '',
      'email_pattern': '',
      'expires_at': '',
    });
    expect(find.textContaining('made-up-code'), findsOneWidget);
    await tap(tester, find.byTooltip('Revoke'));
    await tap(tester, find.byKey(const ValueKey('confirm-yes')));
    expect(i.writes.last.$1, 'DELETE /platform/waitlist-codes/0123456789abcdef');
  });

  testWidgets('push: mode, account, test', (tester) async {
    final before = PushSettingsPanel.pick;
    addTearDown(() => PushSettingsPanel.pick = before);
    PushSettingsPanel.pick = () async => '{"project_id":"demo"}';
    final i = _instance();
    await show(tester, PlatformPage(i.admin(system: true)));
    await tap(tester, find.byKey(const ValueKey('platform:push')));
    await tap(tester, button('Replace'));
    expect(i.bodyOf('PUT /platform/push/credentials'), {'credentials': '{"project_id":"demo"}'});
    await tap(tester, button('Test'));
    expect(i.writes.last.$1, 'POST /platform/push/test');
    await tap(tester, button('Remove'));
    await tap(tester, find.byKey(const ValueKey('confirm-yes')));
    expect(i.writes.last.$1, 'DELETE /platform/push/credentials');
    await tap(tester, find.byKey(const ValueKey('choice:off')));
    await tap(tester, button('Save'));
    expect(i.bodyOf('PATCH /platform/push'), {'mode': 'off', 'relay_url': '', 'relay_accept': false});
  });

  testWidgets('a server error is shown', (tester) async {
    final i = _instance(failing: {'GET /platform/orgs': 'no'});
    await show(tester, PlatformPage(i.admin()));
    expect(find.textContaining('does not have access'), findsOneWidget);
  });

  for (final size in sizes) {
    testWidgets('fits $size', (tester) async {
      final i = _instance();
      await show(tester, PlatformPage(i.admin(system: true)), size: size);
      for (final tab in ['orgs', 'accounts', 'settings', 'mail', 'push', 'waitlist']) {
        await tap(tester, find.byKey(ValueKey('platform:$tab')));
        if (tab == 'accounts') await tap(tester, find.byKey(const ValueKey('account:c2')));
        for (var n = 0; n < 8; n++) {
          await tester.drag(find.byType(ListView).first, const Offset(0, -500));
          await tester.pump();
        }
        expect(tester.takeException(), isNull, reason: tab);
        await tester.drag(find.byType(ListView).first, const Offset(0, 20000));
        await settle(tester);
      }
    });
  }
}
