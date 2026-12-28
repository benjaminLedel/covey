import 'package:covey_mobile/admin/organisation.dart';
import 'package:covey_mobile/admin/organisation_diagnostics.dart';
import 'package:covey_mobile/admin/organisation_sso.dart';
import 'package:covey_mobile/level.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'admin_members_support.dart';

Instance _instance({Map<String, String> failing = const {}}) => Instance({
  '/org': {'name': 'Example', 'description': 'We make things', 'platform_repo_system': '', 'platform_repo_project': ''},
  '/org/profile-fields': [
    {'id': 'f1', 'key': 'site', 'label': 'Location'},
  ],
  '/org/chat-triage': {'mode': 'on', 'available': true},
  '/org/chat-config-proposals': {'enabled': false},
  '/org/chat-reach': {'reach': 'org'},
  '/org/push': {'preview': false},
  '/org/access-provisioning': {
    'enabled': false,
    'systems': [
      {
        'name': 'gitlab',
        'label': 'GitLab',
        'secrets': ['gitlab_admin_token'],
        'missing': ['gitlab_admin_token'],
      },
    ],
  },
  '/org/access': {
    'model': 'open',
    'private_agents': 'nobody',
    'private_agent_max': 1,
    'private_agent_budget_usd': 10,
    'private_sharing': 'owner',
  },
  '/org/access/preview': {
    'changes': [
      {
        'human_id': 'u2',
        'email': 'bo@example.org',
        'agent_id': 'a1',
        'agent_name': 'Mara',
        'from': 'own',
        'to': 'view',
      },
    ],
  },
  '/org/recording-level': {'level': 'standard', 'retention_days': 30},
  '/org/chat-tone': {'address': 'du', 'tone': '', 'emoji': '', 'note': ''},
  '/org/voice-provider': {
    'base_url': 'https://speech.example.org',
    'model': 'tts',
    'voice': '',
    'key_set': true,
    'transcribe': false,
    'transcribe_model': '',
    'effective': {'source': 'own', 'base_url': 'https://speech.example.org'},
  },
  '/org/voice-provider/voices': {'listed': false, 'voices': <Object>[]},
  '/org/voices': {
    'slots': {'chat': null, 'customers': null, 'publications': null},
  },
  '/voices': [
    {
      'id': 'v1',
      'name': 'Plain',
      'source': 'described',
      'released_card': 'x',
      'exemplars': [<String, Object>{}],
    },
  ],
  '/build': {'source_system': 'github', 'source_project': 'example/covey'},
  '/targets': <Object>[],
  '/org/chart': {'agents': <Object>[]},
  '/users': [
    {'id': 'u1', 'display_name': 'Ada', 'email': 'ada@example.org', 'role': 'org_admin'},
  ],
  '/agents': [
    {'status': 'working'},
    {'status': 'sleeping'},
  ],
  '/cost/org': {'total_usd': 3.5},
  '/platform/doctor': {
    'blocking': 1,
    'findings': [
      {'ok': false, 'blocking': true, 'what': 'egress', 'detail': 'closed', 'remedy': 'open it'},
      {'ok': false, 'blocking': false, 'what': 'home store', 'detail': 'not confirmed'},
    ],
  },
  '/platform/lint': [
    {
      'agent_id': 'a1',
      'slug': 'mara',
      'findings': [
        {'rule': 'loop', 'severity': 'warn', 'message': 'no guard'},
      ],
    },
  ],
  '/org/sso': {
    'available': true,
    'redirect_uri': 'https://c.example.org/cb',
    'config': {'issuer': 'https://login.example.org', 'client_id': 'covey', 'default_role': 'auditor'},
    'domains': [
      {'domain': 'example.org', 'token': 'tok', 'record': '_covey.example.org'},
    ],
  },
}, failing: failing);

void main() {
  testWidgets('the master data is read and each setting writes its route', (tester) async {
    LevelPref.level.value = Level.tech;
    addTearDown(() => LevelPref.level.value = Level.standard);
    final i = _instance();
    await show(tester, OrganisationPage(i.admin()), size: const Size(800, 9000));
    expect(find.text('We make things'), findsOneWidget);

    await tap(tester, find.widgetWithText(TextButton, 'edit').first);
    await type(tester, find.byType(TextField).first, 'New words');
    await tap(tester, find.byKey(const ValueKey('sheet-save')));
    expect(i.bodyOf('PATCH /org/description'), {'description': 'New words'});

    await type(tester, field('New profile field'), 'Desk');
    await tap(tester, button('Add'));
    expect(i.bodyOf('POST /org/profile-fields'), {'label': 'Desk'});
    await tap(tester, find.byTooltip('Delete'));
    await tap(tester, find.byKey(const ValueKey('confirm-yes')));
    expect(i.writes.last.$1, 'DELETE /org/profile-fields/f1');

    await tap(tester, find.text('Trial: draft configuration changes from the chat'));
    expect(i.bodyOf('PATCH /org/chat-config-proposals'), {'enabled': true});

    await tap(tester, button('Preview the switch to scoped'));
    expect(find.textContaining('bo@example.org'), findsOneWidget);
    await tap(tester, button('Switch to scoped'));
    expect(i.bodyOf('PUT /org/access'), {'model': 'scoped'});

    await type(tester, field('Keep the transcript (days)'), '7');
    await tap(tester, find.widgetWithText(FilledButton, 'Save').last);
    expect(i.bodyOf('PATCH /org/recording-retention'), {'retention_days': 7});

    await type(tester, field('Key'), 'made-up-key');
    await tap(tester, button('Test'));
    expect(i.writes.last.$1, 'POST /org/voice-provider/test');
    await tap(tester, button('Remove key'));
    await tap(tester, find.byKey(const ValueKey('confirm-yes')));
    expect((i.bodyOf('PATCH /org/voice-provider') as Map)['key'], '');
    expect(find.text('made-up-key'), findsNothing);

    await choose(
      tester,
      find.descendant(of: find.byKey(const ValueKey('slot:chat')), matching: find.byType(InkWell)),
      'Plain',
    );
    expect(i.bodyOf('PATCH /org/voices'), {'chat': 'v1'});
  });

  testWidgets('a refused change is said where it was made', (tester) async {
    final i = _instance(failing: {'PATCH /org/description': 'too long'});
    await show(tester, OrganisationPage(i.admin()), size: const Size(800, 9000));
    await tap(tester, find.widgetWithText(TextButton, 'edit').first);
    await tap(tester, find.byKey(const ValueKey('sheet-save')));
    expect(find.text('too long'), findsOneWidget);
  });

  testWidgets('usage and diagnostics', (tester) async {
    final i = _instance();
    await show(tester, OrganisationPage(i.admin(system: true)));
    await tap(tester, find.byKey(const ValueKey('organisation:usage')));
    expect(find.text('of them busy'), findsOneWidget);
    // The diagnostics are a place of their own (#886).
    await show(tester, OrganisationPage(i.admin(system: true), key: UniqueKey(), only: OrganisationTab.diagnostics));
    expect(find.text('no guard'), findsOneWidget);
    await tap(tester, button('It is in our backup'));
    expect(i.bodyOf('POST /platform/doctor/home-store-backup'), {'confirmed': true});
  });

  testWidgets('the doctor is for system admins', (tester) async {
    final i = _instance();
    await show(tester, Scaffold(body: SingleChildScrollView(child: Diagnostics(i.admin()))));
    expect(find.text('egress'), findsNothing);
    expect(i.asked, isNot(contains('/platform/doctor')));
  });

  testWidgets('single sign-on: provider, domains, and what needs the browser', (tester) async {
    final i = _instance();
    await show(tester, Scaffold(body: SingleChildScrollView(child: SsoSettings(i.admin()))));
    expect(find.textContaining('a key must not be able to mint'), findsOneWidget);
    await tap(tester, button('Change'));
    await type(tester, field('Client secret'), 'made-up');
    await tap(tester, find.byKey(const ValueKey('sheet-save')));
    expect(i.bodyOf('PUT /org/sso'), {
      'issuer': 'https://login.example.org',
      'client_id': 'covey',
      'secret': 'made-up',
      'default_role': 'auditor',
    });
    await tap(tester, button('Check'));
    expect(i.writes.last.$1, 'POST /org/sso/domains/example.org/verify');
    await type(tester, field('Domain'), 'example.com');
    await tap(tester, button('Add'));
    expect(i.bodyOf('POST /org/sso/domains'), {'domain': 'example.com'});
    await tap(tester, find.byTooltip('Remove'));
    await tap(tester, find.byKey(const ValueKey('confirm-yes')));
    expect(i.writes.last.$1, 'DELETE /org/sso/domains/example.org');
  });

  testWidgets('another role sees no single sign-on', (tester) async {
    final i = _instance();
    await show(tester, Scaffold(body: SsoSettings(i.admin(role: 'agent_owner'))));
    expect(find.text('Single sign-on'), findsNothing);
  });

  for (final size in sizes) {
    testWidgets('fits $size', (tester) async {
      final i = _instance();
      await show(tester, OrganisationPage(i.admin(system: true)), size: size);
      for (final tab in ['profile', 'usage']) {
        await tap(tester, find.byKey(ValueKey('organisation:$tab')));
        for (var n = 0; n < 14; n++) {
          await tester.drag(find.byType(ListView).first, const Offset(0, -500));
          await tester.pump();
        }
        expect(tester.takeException(), isNull, reason: tab);
        await tester.drag(find.byType(ListView).first, const Offset(0, 20000));
        await settle(tester);
      }
    });
  }

  testWidgets('the mail server the addresses are created on (#984)', (tester) async {
    final i = _instance(failing: {'DELETE /org/mail-server': 'still in use'});
    i.reads['/org/mail-server'] = {
      'server': {'kind': 'mailcow', 'domain': 'agents.example', 'api': 'https://mail.example.org'},
    };
    await show(tester, OrganisationPage(i.admin()), size: const Size(800, 9000));
    expect(find.text('Connected for agents.example'), findsOneWidget);
    Finder at(String k) => find.byKey(ValueKey('mail-server-$k'));
    bool ready() => tester.widget<TextButton>(at('save')).onPressed != null;

    await tap(tester, at('remove'));
    expect(i.writes, isEmpty, reason: 'it asks first');
    await tap(tester, at('remove'));
    expect(find.text('still in use'), findsOneWidget);

    // The stored key stays unless a new one is typed.
    await tap(tester, at('edit'));
    await type(tester, at('domain'), 'team.example');
    await tap(tester, at('save'));
    expect(i.bodyOf('PUT /org/mail-server'), {
      'kind': 'mailcow',
      'domain': 'team.example',
      'api': 'https://mail.example.org',
      'key': '',
      'host': '',
    });

    // Another kind of server needs its own.
    await tap(tester, at('edit'));
    await choose(tester, find.text('mailcow').last, 'Microsoft 365');
    for (final (k, v) in [('key', 't:a:s'), ('app', 't:b:s'), ('licence', 'x')]) {
      await type(tester, at(k), v);
      expect(ready(), isFalse);
    }
    await type(tester, at('country'), 'DE');
    expect(ready(), isTrue);
  });
}
