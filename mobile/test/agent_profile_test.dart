import 'package:covey_mobile/api_mailbox.dart';
import 'package:covey_mobile/face.dart';
import 'package:covey_mobile/level.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/screens/agent_parts.dart';
import 'package:covey_mobile/screens/agent_profile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'fake_instance.dart';

// The sheet of one agent (#869) where it writes, where the server refuses,
// and what each seat is offered. test/agent_panel_test.dart has the sheet in
// its place beside the conversation.

const _files = {
  'SOUL.md': '# Bea\n\nDu prüfst Rechnungen.',
  'PLAYBOOKS.md': '# Playbooks\n\n## Rechnung prüfen\n\nErst die Nummer.\n\n## Mahnen\n\nHöflich bleiben.\n',
  'ACCESS.md': '- system: zammad\n',
};

FakeInstance _instance() => FakeInstance(
  {
    '/agents/a1/config': {'version': 3, 'files': _files},
    '/agents/a1/systems': [
      {'name': 'zammad', 'label': 'Zammad', 'access': true},
    ],
    '/agents/a1/heartbeats': [],
    '/agents/a1/logins': [],
    '/agents/a1/cost': {'total_usd': 1.5},
    '/agents/a1/host': {'computer': null},
    '/guardrails': [
      {'rule_type': 'require_approval', 'pattern': 'zammad.reply', 'enabled': true, 'scope_level': 'org'},
      {'rule_type': 'deny_tool', 'pattern': 'zammad.delete', 'enabled': true, 'scope_level': 'org'},
      {'rule_type': 'deny_tool', 'pattern': 'jira.close', 'enabled': false, 'scope_level': 'org'},
    ],
    '/org/chart': {
      'humans': [
        {'id': 'h1', 'display_name': 'Ada', 'email': 'ada@example.org'},
      ],
      'agents': [],
    },
    '/departments': [],
  },
  {
    'PUT /agents/a1/config': {'version': 4, 'files': _files},
  },
);

void main() {
  setUpAll(initializeDateFormatting);
  setUp(() => LevelPref.level.value = Level.standard);

  Finder key(String k) => find.byKey(ValueKey(k));
  bool there(String k) => key(k).evaluate().isNotEmpty;

  Future<void> open(
    WidgetTester tester,
    FakeInstance on, {
    String role = 'org_admin',
    String access = 'own',
    String status = 'sleeping',
    bool hired = true,
    bool killed = false,
    String? independence,
    Future<void> Function()? onChanged,
  }) => show(
    tester,
    Scaffold(
      body: AgentProfile(
        api: on.api,
        me: seat(role: role),
        agent: AgentDetail.fromJson({
          'id': 'a1',
          'slug': 'bea',
          'display_name': 'Bea',
          'status': status,
          'access': access,
          'owner_id': 'h1',
          'killed': killed,
          'independence': ?independence,
          'asked_30d': 7,
          if (hired) 'hired_at': '2026-01-01T00:00:00Z',
        }),
        faceState: FaceState.sleeping,
        onTasks: () {},
        onChanged: onChanged ?? () async {},
      ),
    ),
    size: const Size(500, 2400),
  );

  testWidgets('a way of working is changed where it stands, the others and the other files stay', (tester) async {
    final on = _instance();
    await open(tester, on);
    final way = waysOfWorking(_files['PLAYBOOKS.md']!).first;
    await tapOn(tester, key('way-change:${way.from}'));
    expect(tester.widget<FilledButton>(key('profile-save')).onPressed, isNull, reason: 'nothing changed yet');
    await tester.enterText(key('way-text'), 'Erst das Datum.');
    await tester.pump();
    await tapOn(tester, key('profile-save'));
    expect(
      on.writes.single,
      wrote('PUT /agents/a1/config', {
        'files': {
          ..._files,
          'PLAYBOOKS.md': '# Playbooks\n\n## Rechnung prüfen\n\nErst das Datum.\n\n## Mahnen\n\nHöflich bleiben.\n',
        },
      }),
    );
  });

  testWidgets('a new one needs a title and a text; removing one asks first', (tester) async {
    final on = _instance();
    await open(tester, on);
    await tapOn(tester, key('way-add'));
    await tester.enterText(key('way-title'), 'Ablegen');
    await tester.pump();
    expect(tester.widget<FilledButton>(key('profile-save')).onPressed, isNull);
    await tester.enterText(key('way-text'), 'Nach Jahr.');
    await tester.pump();
    await tapOn(tester, key('profile-save'));
    String saved() => ((on.writes.last.$2! as Map)['files'] as Map)['PLAYBOOKS.md'] as String;
    expect(saved(), '${_files['PLAYBOOKS.md']!.trimRight()}\n\n## Ablegen\n\nNach Jahr.\n');

    final mahnen = key('way:${waysOfWorking(_files['PLAYBOOKS.md']!).last.from}');
    await tapOn(tester, find.descendant(of: mahnen, matching: find.byType(SheetIcon)).last);
    expect(on.writes, hasLength(1), reason: 'it asks first');
    await tapOn(tester, find.descendant(of: mahnen, matching: find.byType(SheetLink)));
    expect(saved(), isNot(contains('Mahnen')));
    expect(saved(), contains('Rechnung prüfen'));
  });

  testWidgets('a refused save says why and keeps what was typed', (tester) async {
    final on = _instance()..fail['PUT /agents/a1/config'] = (422, 'SOUL.md ist zu lang');
    await open(tester, on);
    await tapOn(tester, key('brief-change'));
    await tester.enterText(key('brief-field'), 'Du prüfst alles.');
    await tester.pump();
    await tapOn(tester, key('profile-save'));
    expect(find.text('SOUL.md ist zu lang'), findsOneWidget);
    expect(find.text('Du prüfst alles.'), findsOneWidget);
    expect(tester.widget<FilledButton>(key('profile-save')).onPressed, isNotNull);
  });

  testWidgets('what the guard rails ask for and block is named; one that is off is not', (tester) async {
    await open(tester, _instance());
    expect(find.text('zammad.reply'), findsOneWidget);
    expect(find.text('zammad.delete'), findsOneWidget);
    expect(find.text('jira.close'), findsNothing);
  });

  testWidgets('how independently it works is set with a slider, and a refusal puts it back (#1060)', (tester) async {
    final on = _instance();
    on.answers['PATCH /agents/a1/independence'] = {'ok': true};
    var read = 0;
    await open(tester, on, independence: '', onChanged: () async => read++);
    expect(find.text('Fragt im Zweifel'), findsOneWidget);
    expect(find.textContaining('Fragen in den letzten 30 Tagen: 7'), findsOneWidget);

    Slider slider() => tester.widget<Slider>(key('independence'));
    slider().onChanged!(2);
    await tester.pump();
    expect(find.textContaining('Bea nimmt die naheliegende Lösung'), findsOneWidget);
    expect(read, 0);
    slider().onChangeEnd!(2);
    await tester.pumpAndSettle();
    expect(read, 1);

    on.fail['PATCH /agents/a1/independence'] = (403, 'may not');
    slider().onChanged!(3);
    await tester.pump();
    slider().onChangeEnd!(3);
    await tester.pumpAndSettle();
    expect(find.text('may not'), findsOneWidget);
    expect(slider().value, 1);
  });

  testWidgets('a server without the setting shows no slider; who may not change it cannot', (tester) async {
    await open(tester, _instance());
    expect(there('independence'), isFalse);
    await open(tester, _instance(), role: 'member', access: 'view', independence: 'carry');
    expect(tester.widget<Slider>(key('independence')).onChanged, isNull);
  });

  testWidgets('guard rails that cannot be read are not said to be none', (tester) async {
    final on = _instance()..fail['GET /guardrails'] = (403, 'forbidden');
    await open(tester, on);
    expect(find.text('nichts; keine Regel verlangt eine Freigabe'), findsNothing);
    expect(find.text('Konnte nicht laden: forbidden'), findsOneWidget);
  });

  testWidgets('a brief that could not be read is not said to be empty', (tester) async {
    final on = _instance()..fail['GET /agents/a1/config'] = (500, 'kaputt');
    await open(tester, on);
    expect(there('brief-change'), isFalse, reason: 'saving over what was never read does nothing');
    expect(there('way-add'), isFalse);
    expect(find.text('Konnte nicht laden: kaputt'), findsNWidgets(2), reason: 'the brief and the ways of working');
  });

  testWidgets('each seat is offered what it may do', (tester) async {
    Future<Map<String, bool>> offered(String role, String access) async {
      await open(tester, _instance(), role: role, access: access);
      final out = {
        for (final k in ['brief-change', 'way-add', 'login-add', 'agent-wake', 'agent-stop', 'bird-change'])
          k: there(k),
      };
      await tester.pumpWidget(const SizedBox());
      return out;
    }

    List<String> yes(Map<String, bool> m) => [
      for (final e in m.entries)
        if (e.value) e.key,
    ];
    expect(yes(await offered('agent_owner', 'own')), hasLength(6));
    expect(yes(await offered('org_admin', 'view')), ['login-add', 'agent-stop']);
    expect(yes(await offered('security', 'view')), ['login-add', 'agent-stop']);
    expect(yes(await offered('member', 'work')), isEmpty);
    expect(yes(await offered('member', 'meta')), isEmpty);
  });

  testWidgets('a seat that sees only the badge is asked for nothing it may not read', (tester) async {
    final on = _instance();
    await open(tester, on, role: 'member', access: 'meta');
    expect(find.textContaining('Du prüfst Rechnungen'), findsNothing);
    expect(on.asked.where((p) => p.endsWith('/config') || p.endsWith('/systems') || p == '/guardrails'), isEmpty);
  });

  testWidgets('a stopped agent is resumed; a refusal is said and nothing is read again', (tester) async {
    var read = 0;
    final on = _instance()..fail['POST /agents/a1/resume'] = (409, 'Das Budget ist aufgebraucht');
    await open(tester, on, killed: true, onChanged: () async => read++);
    expect(there('agent-stop'), isFalse);
    await tapOn(tester, key('agent-resume'));
    expect(find.text('Das Budget ist aufgebraucht'), findsOneWidget);
    expect(read, 0);
    on.fail.clear();
    await tapOn(tester, key('agent-resume'));
    expect(on.writes.last.$1, 'POST /agents/a1/resume');
    expect(read, 1);
  });

  testWidgets('a draft is neither woken nor stopped', (tester) async {
    await open(tester, _instance(), hired: false);
    expect(there('agent-wake') || there('agent-stop'), isFalse);
  });

  testWidgets('a login entered beforehand: site, name and password are needed, and a refusal keeps the form', (
    tester,
  ) async {
    final on = _instance()..fail['PUT /agents/a1/logins'] = (400, 'Keine gültige Adresse');
    await open(tester, on);
    await tapOn(tester, key('login-add'));
    bool ready() => tester.widget<TextButton>(key('login-save')).onPressed != null;
    await tester.enterText(key('login-site'), ' shop.example.org ');
    await tester.enterText(key('login-user'), 'ada');
    await tester.pump();
    expect(ready(), isFalse);
    await tester.enterText(key('login-password'), ' geheim ');
    await tester.enterText(key('login-code'), 'JBSW');
    await tester.pump();
    expect(ready(), isTrue);
    await tapOn(tester, key('login-save'));
    expect(find.text('Keine gültige Adresse'), findsOneWidget);
    expect(ready(), isTrue);

    on.fail.clear();
    on.reads['/agents/a1/logins'] = [
      {'site': 'shop.example.org', 'username': 'ada', 'code': true},
      {'site': 'termine.example.org', 'username': 'mia@agents.test', 'own': true},
    ];
    await tapOn(tester, key('login-save'));
    expect(on.writes.last.$2, {
      'site': 'shop.example.org',
      'username': 'ada',
      'password': ' geheim ',
      'code_key': 'JBSW',
    }, reason: 'a password is not trimmed');
    expect(there('login:shop.example.org'), isTrue, reason: 'the list was read again');
    expect(find.textContaining('mia@agents.test · von '), findsOneWidget, reason: 'the agent opened this one itself');
    expect(find.text('geheim'), findsNothing);
  });

  testWidgets('a login that is not entered is not sent', (tester) async {
    final on = _instance();
    await open(tester, on);
    await tapOn(tester, key('login-add'));
    await tester.enterText(key('login-password'), 'geheim');
    await tapOn(tester, find.text('Abbrechen'));
    expect(on.writes, isEmpty);
    expect(there('login-password'), isFalse);
  });

  testWidgets('a wallet: amounts are needed, without shops it always asks, a refusal keeps the form (#983)', (
    tester,
  ) async {
    final on = _instance()..fail['PUT /agents/a1/wallet'] = (400, 'Kein Shop');
    on.reads['/agents/a1/wallet'] = {'provider': 'trial', 'trial': true, 'may_change': true, 'wallet': null};
    await open(tester, on);
    await tapOn(tester, key('wallet-add'));
    bool ready() => tester.widget<TextButton>(key('wallet-save')).onPressed != null;
    Switch ask() => tester.widget<Switch>(find.descendant(of: key('wallet-ask'), matching: find.byType(Switch)));
    expect(ask().value, isTrue);
    expect(ask().onChanged, isNull);
    await tester.enterText(key('wallet-purchase'), 'viel');
    await tester.enterText(key('wallet-month'), '200');
    await tester.pump();
    expect(ready(), isFalse);
    expect(find.textContaining('49,90'), findsOneWidget);
    await tester.enterText(key('wallet-purchase'), '49,90');
    await tester.enterText(key('wallet-shops'), 'shop.example.org\n\n example.com ');
    await tester.pump();
    await tapOn(tester, key('wallet-ask'));
    await tapOn(tester, key('wallet-save'));
    expect(find.text('Kein Shop'), findsOneWidget);
    on.fail.clear();
    on.reads['/agents/a1/wallet'] = {
      'provider': 'trial',
      'trial': true,
      'may_change': true,
      'used': 1250,
      'wallet': {
        'currency': 'EUR',
        'per_purchase': 4990,
        'per_month': 20000,
        'ask': false,
        'merchants': ['shop.example.org'],
      },
      'purchases': [
        for (final (i, st) in ['sent', 'open', 'asked', 'approved', 'refused', 'failed'].indexed)
          {
            'id': '$i',
            'site': 'shop.example.org',
            'amount': 1250,
            'currency': 'EUR',
            'purpose': 'Papier $i',
            'status': st,
            'last4': '5556',
            'at': '2026-12-20T10:00:00Z',
          },
      ],
    };
    await tapOn(tester, key('wallet-save'));
    expect(on.writes.last.$2, {
      'currency': 'EUR',
      'per_purchase': 4990,
      'per_month': 20000,
      'ask': false,
      'merchants': ['shop.example.org', 'example.com'],
    });
    expect(find.textContaining(RegExp(r'12,50\s€ von 200,00\s€')), findsOneWidget);
    expect(find.textContaining('kauft ohne Rückfrage'), findsOneWidget);
    expect(there('purchase:5'), isFalse);
    await tapOn(tester, find.text('Alle zeigen'));
    expect(there('purchase:5'), isTrue);
    await tapOn(tester, find.descendant(of: key('wallet'), matching: find.byType(SheetIcon)));
    expect(on.writes.last.$1, startsWith('PUT'), reason: 'it asks first');
    await tapOn(tester, find.descendant(of: key('wallet'), matching: find.byType(SheetLink)));
    expect(on.writes.last.$1, 'DELETE /agents/a1/wallet');
  });

  testWidgets('a wallet somebody else keeps is only shown, and none where nothing can be bought', (tester) async {
    final on = _instance();
    on.reads['/agents/a1/wallet'] = {
      'provider': 'trial',
      'wallet': {'currency': 'CHF', 'per_purchase': 100, 'per_month': 200, 'ask': true, 'merchants': <String>[]},
    };
    await open(tester, on);
    expect(find.textContaining('fragt vor jedem Kauf'), findsOneWidget);
    expect(find.descendant(of: key('wallet'), matching: find.byType(SheetIcon)), findsNothing);
    final none = _instance();
    none.reads['/agents/a1/wallet'] = {'provider': '', 'may_change': true, 'wallet': null, 'purchases': <Object>[]};
    await tester.pumpWidget(const SizedBox());
    await open(tester, none);
    expect(find.text('Wallet'), findsNothing);
  });

  testWidgets('an address of its own: created in one step, whose mail counts, taken away again (#984)', (tester) async {
    final on = _instance()..fail['POST /agents/a1/mailbox'] = (409, 'Schon vergeben');
    on.reads['/agents/a1/mailbox'] = {'domain': 'agents.example', 'may_change': true, 'mailbox': null};
    await open(tester, on);
    await tapOn(tester, key('mailbox-add'));
    expect(tester.widget<TextField>(key('mail-name')).controller!.text, 'bea');
    expect(find.text('@agents.example'), findsOneWidget);
    await tapOn(tester, key('mail-save'));
    expect(find.text('Schon vergeben'), findsOneWidget);
    on.fail.clear();
    await tester.enterText(key('mail-name'), 'bea.buero');
    on.reads['/agents/a1/mailbox'] = {
      'domain': 'agents.example',
      'may_change': true,
      'mailbox': {'address': 'bea.buero@agents.example', 'automatic': true, 'wake': 'known', 'error': 'login refused'},
    };
    await tapOn(tester, key('mail-save'));
    expect(on.writes.last, wrote('POST /agents/a1/mailbox', {'name': 'bea.buero'}));
    expect(find.text('bea.buero@agents.example'), findsOneWidget);
    expect(find.textContaining('nicht erreichbar: login refused'), findsOneWidget);
    await tapOn(tester, key('mailbox-wake-known'));
    await tapOn(tester, find.text('Alle').last);
    expect(on.writes.last, wrote('PATCH /agents/a1/mailbox', {'wake': 'all'}));
    await tapOn(tester, find.descendant(of: key('mailbox'), matching: find.byType(SheetIcon)));
    expect(on.writes.last.$1, startsWith('PATCH'), reason: 'it asks first');
    await tapOn(tester, find.descendant(of: key('mailbox'), matching: find.byType(SheetLink)));
    expect(on.writes.last.$1, 'DELETE /agents/a1/mailbox');
  });

  testWidgets('a mailbox somebody has: its servers are found, or typed, and Microsoft is explained', (tester) async {
    final on = _instance();
    on.reads['/agents/a1/mailbox'] = {'domain': '', 'may_change': true, 'mailbox': null};
    on.answers['POST /agents/a1/mailbox/find'] = {'microsoft': true};
    await open(tester, on);
    await tapOn(tester, key('mailbox-add'));
    expect(there('mail-kind'), isFalse, reason: 'nothing to choose from');
    await tester.enterText(key('mail-address'), 'bea@example.org');
    await tester.pump();
    await tapOn(tester, key('mail-find'));
    expect(find.textContaining('Microsoft 365'), findsOneWidget);
    expect(there('mail-password'), isFalse);
    on.answers['POST /agents/a1/mailbox/find'] = {
      'imap': {'host': 'imap.example.net', 'port': 993, 'security': 'tls'},
    };
    await tester.enterText(key('mail-address'), 'bea@example.net');
    await tester.pump();
    await tapOn(tester, key('mail-find'));
    expect(find.textContaining('Trag die Server bitte selbst ein'), findsOneWidget);
    await tester.enterText(key('mail-password'), 'geheim');
    await tester.pump();
    expect(tester.widget<TextButton>(key('mail-save')).onPressed, isNull, reason: 'one server is missing');
    await tester.enterText(key('mail-smtp-host'), 'smtp.example.net');
    await tapOn(tester, key('mail-checked'));
    await tapOn(tester, key('mail-save'));
    expect(
      on.writes.last,
      wrote('PUT /agents/a1/mailbox', {
        'address': 'bea@example.net',
        'user': '',
        'password': 'geheim',
        'imap': {'host': 'imap.example.net', 'port': 993, 'security': 'tls'},
        'smtp': {'host': 'smtp.example.net', 'port': 587, 'security': 'starttls'},
        'checked': true,
      }),
    );
  });

  testWidgets('what it looks at by itself: switched on, muted matters taken back, off again (#986)', (tester) async {
    Map<String, Object?> notices({bool on = true, List<Object> muted = const []}) => {
      'on': on,
      'look_at': ['mail', 'calendar', 'conversation', 'work'],
      'begins': <String>[],
      'quiet_from': 20,
      'quiet_until': 8,
      'per_day': 3,
      'mail': false,
      'calendar': true,
      'error': on ? 'budget' : '',
      'muted': muted,
      'lately': [
        if (on) {'id': 'n1', 'about': 'Angebot', 'state': 'begun', 'created_at': '2030-01-02T10:00:00Z'},
      ],
    };
    final on = _instance();
    on.reads['/agents/a1/notices'] = notices(on: false);
    on.reads['/me/connections'] = {
      'offered': ['google'],
      'connections': <Object>[],
    };
    on.answers['PUT /agents/a1/notices'] = notices(
      muted: [
        {'id': 'm1', 'about': 'Newsletter'},
      ],
    );
    await open(tester, on);
    expect(find.textContaining('nur, wenn etwas deine Aufmerksamkeit braucht'), findsOneWidget);
    await tapOn(tester, key('notices-change'));
    await tapOn(tester, key('notices-look-calendar'));
    await tapOn(tester, key('notices-begin-reply'));
    await tapOn(tester, key('notices-save'));
    expect(
      on.writes.last,
      wrote('PUT /agents/a1/notices', {
        'on': true,
        'look_at': ['mail', 'conversation', 'work'],
        'begins': ['reply'],
        'quiet_from': 20,
        'quiet_until': 8,
        'per_day': 3,
      }),
    );
    expect(find.textContaining('Ruhe von 20 bis 8 Uhr'), findsOneWidget);
    expect(find.textContaining('ist aufgebraucht'), findsOneWidget);
    expect(find.textContaining('vorbereitet'), findsOneWidget);
    expect(there('notices-connect-google'), isTrue, reason: 'its mail is watched and no account is shared');
    on.answers['DELETE /agents/a1/notices/muted/m1'] = notices();
    await tapOn(tester, key('unmute-m1'));
    expect(on.writes.last.$1, 'DELETE /agents/a1/notices/muted/m1');
    expect(there('unmute-m1'), isFalse);
    on.answers['PUT /agents/a1/notices'] = notices(on: false);
    await tapOn(tester, key('notices-off'));
    expect((on.writes.last.$2! as Map)['on'], isFalse);
    expect(there('notices-off'), isFalse);
  });

  test('the part before the @ out of a name', () {
    expect(['Mira Jäger', 'Größe 7', ' Bo-Smith ', '美咲'].map(mailName), ['mira.jaeger', 'groesse.7', 'bo.smith', '']);
  });
}
