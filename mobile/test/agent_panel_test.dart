import 'dart:convert';

import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/level.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/prefs.dart';
import 'package:covey_mobile/screens/agent_panel.dart';
import 'package:covey_mobile/screens/agent_parts.dart';
import 'package:covey_mobile/screens/agent_profile.dart';
import 'package:covey_mobile/screens/thread.dart';
import 'package:covey_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';

// The conversation without bubbles, and the agent beside it (#869): its
// profile sheet and its tasks, in a column where the thread screen is wide
// enough and as a pushed page where it is not.

Future<Widget> _app(Widget home) async {
  final strings = await Strings.load(const Locale('de'));
  return MaterialApp(
    theme: coveyTheme(Brightness.light),
    builder: (context, child) => StringsScope(strings: strings, child: child!),
    home: home,
  );
}

http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
}

final _me = Me(email: 'a@b.c', displayName: 'Ada', role: 'org_admin', teamSurface: true, id: 'h1');

final _thread = {
  'pending': false,
  'tasks': [
    {'id': 't2', 'title': 'Mahnung schreiben', 'state': 'in_progress'},
  ],
  'entries': [
    {
      'kind': 'message',
      'id': 'm1',
      'author': 'chat:a@b.c',
      'text': 'Bitte die Rechnung prüfen',
      'at': '2026-03-02T09:00:00Z',
    },
    {'kind': 'answer', 'id': 'm2', 'author': 'agent', 'text': 'Mache ich.', 'at': '2026-03-02T09:01:00Z'},
    {
      'kind': 'message',
      'id': 'm3',
      'task_id': 't9',
      'task_title': 'Ticket 12',
      'author': 'webhook:zammad',
      'text': 'Ein Kunde fragt nach der Rechnung.',
      'task_state': 'done',
      'at': '2026-03-02T09:20:00Z',
    },
    {
      'kind': 'question',
      'id': 'q1',
      'task_id': 't1',
      'task_title': 'Rechnung',
      'author': 'agent',
      'text': 'Darf ich Globex direkt antworten?',
      'task_state': 'blocked',
      'at': '2026-03-02T09:30:00Z',
    },
  ],
};

const _files = {
  'SOUL.md': '# Bea\n\nDu prüfst Rechnungen.',
  'PLAYBOOKS.md': '# Playbooks\n\n## Rechnung prüfen\n\nErst die Nummer.\n',
  'ACCESS.md': '- system: zammad\n',
  'HEARTBEAT.md': '',
};

/// A fake instance for one agent. [sent] collects what was written.
CoveyApi _api({
  List<(String, Object?)>? sent,
  String access = 'own',
  Object? thread,
  List<Object>? logins,
  List<Object>? sessions,
}) {
  var files = Map<String, String>.of(_files);
  var version = 3;
  final tasks = <Map<String, Object?>>[
    {'id': 't2', 'title': 'Mahnung schreiben', 'state': 'in_progress', 'origin': 'chat:a@b.c'},
    {'id': 't3', 'title': 'Konto abgleichen', 'state': 'open', 'origin': 'heartbeat:konto'},
    {'id': 't4', 'title': 'Beleg ablegen', 'state': 'done', 'origin': 'chat:a@b.c'},
  ];
  return CoveyApi(
    Uri.parse('https://c.example'),
    'k',
    client: MockClient((req) async {
      final p = req.url.path.replaceFirst('/api/v1', '');
      if (req.method != 'GET') {
        final body = req.body.isEmpty ? null : jsonDecode(req.body);
        sent?.add(('${req.method} $p', body));
        if (req.method == 'PUT' && p == '/agents/a1/config') {
          files = ((body as Map)['files'] as Map).cast<String, String>();
          return _json({'version': ++version, 'files': files});
        }
        if (p == '/agents/a1/tasks') {
          tasks.add({'id': 't5', 'title': (body as Map)['title'], 'state': 'open', 'origin': 'manual:a@b.c'});
          return _json({}, 201);
        }
        return _json({});
      }
      return switch (p) {
        '/agents/a1/thread' => _json(thread ?? _thread),
        '/me/connections' => _json({
          'offered': ['google'],
          'connections': const <Object>[],
        }),
        '/me/details' => _json({
          'fields': ['first_name', 'street', 'email'],
          'details': {'first_name': 'Ada', 'email': 'ada@example.org'},
          'consents': const <Object>[],
        }),
        '/agents/a1/logins' when logins != null => _json(logins),
        '/agents/a1/sessions' when sessions != null => _json(sessions),
        '/agents/a1' => _json({
          'id': 'a1',
          'slug': 'bea',
          'display_name': 'Bea',
          'job_title': 'Buchhaltung',
          'status': 'working',
          'hired_at': '2026-01-01T00:00:00Z',
          'owner_id': 'h1',
          'model': 'sonnet',
          'runtime': 'claude-code',
          'access': access,
        }),
        '/agents/a1/config' => _json({'version': version, 'files': files}),
        '/agents/a1/systems' => _json([
          {
            'name': 'zammad',
            'label': 'Zammad',
            'access': true,
            'scopes': ['read'],
          },
          {'name': 'jira', 'label': 'Jira', 'access': false},
        ]),
        '/agents/a1/heartbeats' => _json([
          {'name': 'Kontoabgleich', 'every_seconds': 3600, 'source': 'config'},
        ]),
        '/agents/a1/backlog' => _json(tasks),
        '/agents/a1/placement' => _json({'runner_name': 'runner-a', 'live': true}),
        '/agents/a1/cost' => _json({'total_usd': 1.5}),
        '/guardrails' => _json([
          {'rule_type': 'require_approval', 'pattern': 'zammad.reply', 'enabled': true, 'scope_level': 'org'},
        ]),
        '/org/chart' => _json({
          'humans': [
            {'id': 'h1', 'display_name': 'Ada', 'email': 'a@b.c'},
          ],
          'agents': [],
        }),
        '/org/running' => _json([]),
        '/departments' => _json([]),
        '/inbox' => _json({'items': [], 'pending': 0}),
        _ => http.Response('', 404),
      };
    }),
  );
}

Future<void> _pumpThread(WidgetTester tester, CoveyApi api, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    await tester.runAsync(
          () => _app(ThreadScreen(api: api, agentId: 'a1', agentName: 'Bea', agentSlug: 'bea', me: _me)),
        )
        as Widget,
  );
  await _settle(tester);
}

/// The colour a line of the conversation is written in: the style ChatText
/// hands its text, under the default style Text.rich wraps it in.
Color? _ink(WidgetTester tester, Finder line) =>
    (tester.widget<RichText>(line).text as TextSpan).children!.first.style?.color;

const _phone = Size(430, 900);
const _wide = Size(1000, 800);

void main() {
  test('a paragraph flows; headings, lists and code keep their lines', () {
    expect(
      flowed(
        '# Role\nYou take issues that are small\nand well described.\n\n- one\n  still one\n- two\n\n```\na\nb\n```\nafter',
      ),
      '# Role\nYou take issues that are small and well described.\n\n- one still one\n- two\n\n```\na\nb\n```\nafter',
    );
  });

  setUpAll(initializeDateFormatting);
  setUp(() {
    PanelPref.open.value = false;
    LevelPref.level.value = Level.standard;
  });
  tearDown(() {
    PanelPref.open.value = false;
    LevelPref.level.value = Level.standard;
  });

  testWidgets('everybody speaks from the left under their name, the person too, and nothing is a bubble', (
    tester,
  ) async {
    await _pumpThread(tester, _api(), _phone);
    final c = CoveyColors.light;

    // The person's own line: under their name, in the same column as the
    // agent's, in ink on the page.
    expect(find.text('Ada'), findsOneWidget);
    final mine = find.textContaining('Bitte die Rechnung prüfen', findRichText: true);
    final theirs = find.textContaining('Mache ich.', findRichText: true);
    expect(tester.getTopLeft(mine).dx, tester.getTopLeft(theirs).dx);
    expect(tester.getTopLeft(mine).dx, lessThan(80), reason: 'on the left, not pushed to the right edge');
    expect(_ink(tester, mine), c.textPrimary);
    final inked = find.byWidgetPredicate(
      (w) => w is Container && w.decoration is BoxDecoration && (w.decoration! as BoxDecoration).color == c.accentSolid,
    );
    expect(inked, findsNothing, reason: 'no ink bubble');

    // The field says whom it writes to.
    expect(tester.widget<TextField>(find.byType(TextField)).decoration?.hintText, 'Nachricht an Bea');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a question: the dot and the word are orange, the text is ink on a quiet fill', (tester) async {
    await _pumpThread(tester, _api(), _phone);
    final c = CoveyColors.light;

    final dot = tester.widget<Container>(find.byKey(const ValueKey('wait-dot')));
    expect((dot.decoration! as BoxDecoration).color, c.signal);
    expect(tester.widget<Text>(find.text('Frage')).style?.color, c.textWait);

    final question = find.textContaining('Darf ich Globex direkt antworten?', findRichText: true);
    expect(_ink(tester, question), c.textPrimary);
    final card = tester.widget<Container>(find.byKey(const ValueKey('card:q1')));
    expect((card.decoration! as BoxDecoration).color, c.surface2);

    // The answer is still chosen at the question; the banner's sentence is
    // not orange either.
    await tester.tap(find.widgetWithText(FilledButton, 'Antworten'));
    await tester.pump();
    expect(tester.widget<Text>(find.text('Antwort auf: Rechnung')).style?.color, c.textSecondary);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('work that came from elsewhere is a quiet line that unfolds, its source by the level', (tester) async {
    await _pumpThread(tester, _api(), _phone);
    expect(find.text('webhook'), findsOneWidget);
    expect(find.text('Ticket 12'), findsOneWidget);
    expect(find.textContaining('Ein Kunde fragt', findRichText: true), findsNothing);
    await tester.tap(find.text('Ticket 12'));
    await _settle(tester);
    expect(find.textContaining('Ein Kunde fragt', findRichText: true), findsOneWidget);

    LevelPref.level.value = Level.simple;
    await _settle(tester);
    expect(find.text('webhook'), findsNothing);
    expect(find.text('Auftrag'), findsOneWidget);
    LevelPref.level.value = Level.tech;
    await _settle(tester);
    expect(find.text('webhook:zammad'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('wide: the panel opens beside the conversation and is remembered', (tester) async {
    await _pumpThread(tester, _api(), _wide);
    expect(find.byType(AgentPanel), findsNothing, reason: 'closed until somebody opens it');

    await tester.tap(find.byKey(const ValueKey('panel-toggle')));
    await _settle(tester);
    expect(find.byType(AgentPanel), findsOneWidget);
    expect(PanelPref.open.value, isTrue);
    // A column to the right of the messages, not a page over them.
    final panel = tester.getRect(find.byType(AgentPanel));
    expect(panel.width, inInclusiveRange(360, 400));
    expect(panel.right, 1000);
    expect(tester.getRect(find.byType(TextField).first).right, lessThan(panel.left));
    expect(find.byType(BackButton), findsNothing);

    // The sheet: who it is, what it is told, what it reaches.
    expect(find.text('Buchhaltung'), findsOneWidget);
    expect(find.text('Mahnung schreiben'), findsOneWidget, reason: 'the task being worked on');
    expect(find.textContaining('Du prüfst Rechnungen.', findRichText: true), findsOneWidget);
    expect(find.text('Rechnung prüfen'), findsOneWidget);
    expect(find.text('Zammad'), findsOneWidget);
    expect(find.text('Jira'), findsNothing, reason: 'a system the agent does not reach');

    // The head closes it again, and that is remembered too.
    await tester.tap(find.byKey(const ValueKey('panel-close')));
    await _settle(tester);
    expect(find.byType(AgentPanel), findsNothing);
    expect(PanelPref.open.value, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the share between conversation and panel is drawn freely and kept (#883)', (tester) async {
    PanelPref.width.value = null;
    addTearDown(() => PanelPref.width.value = null);
    await _pumpThread(tester, _api(), const Size(1300, 800));
    await tester.tap(find.byKey(const ValueKey('panel-toggle')));
    await _settle(tester);
    double panel() => tester.getSize(find.byType(AgentPanel)).width;
    final grip = find.byKey(const ValueKey('panel-grip'));
    expect(panel(), 400);
    await tester.drag(grip, const Offset(-200, 0));
    await tester.pump();
    expect(panel(), greaterThan(560));
    // As far as both can still be read.
    await tester.drag(grip, const Offset(-900, 0));
    await tester.pump();
    expect(panel(), 1300 - 360);
    await tester.drag(grip, const Offset(1200, 0));
    await tester.pump();
    expect(panel(), 320);
    expect(await Prefs.instance.read('panel.width'), '320');
    await _settle(tester);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('narrow: the panel is a page pushed over the conversation, with the way back', (tester) async {
    PanelPref.open.value = true;
    await _pumpThread(tester, _api(), _phone);
    expect(find.byType(AgentPanel), findsNothing, reason: 'no room beside the conversation');

    await tester.tap(find.byKey(const ValueKey('thread-head')));
    await _settle(tester);
    expect(find.byType(AgentPanel), findsOneWidget);
    expect(tester.getRect(find.byType(AgentPanel)).width, 430);
    expect(find.byKey(const ValueKey('panel-close')), findsNothing);
    expect(find.byType(BackButton), findsOneWidget);

    await tester.pageBack();
    await _settle(tester);
    expect(find.byType(AgentPanel), findsNothing);
    expect(find.byType(ThreadScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a group or a colleague has no panel', (tester) async {
    tester.view.physicalSize = _wide;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final conv = Conversation(
      id: 'c1',
      kind: 'direct',
      members: [
        ConversationMember.fromJson({'kind': 'human', 'id': 'h1', 'name': 'Ada'}),
        ConversationMember.fromJson({'kind': 'human', 'id': 'h2', 'name': 'Jonas'}),
      ],
    );
    final api = CoveyApi(
      Uri.parse('https://c.example'),
      'k',
      client: MockClient((req) async {
        if (req.url.path.endsWith('/messages')) return _json({'messages': [], 'more': false, 'pending': false});
        return _json({
          'id': 'c1',
          'kind': 'direct',
          'members': [
            {'kind': 'human', 'id': 'h1', 'name': 'Ada'},
            {'kind': 'human', 'id': 'h2', 'name': 'Jonas'},
          ],
        });
      }),
    );
    PanelPref.open.value = true;
    await tester.pumpWidget(
      await tester.runAsync(() => _app(ThreadScreen.conversation(api: api, conversation: conv, me: _me))) as Widget,
    );
    await _settle(tester);
    expect(find.byKey(const ValueKey('panel-toggle')), findsNothing);
    expect(find.byKey(const ValueKey('thread-head')), findsNothing);
    expect(find.byType(AgentPanel), findsNothing);
    expect(tester.widget<TextField>(find.byType(TextField)).decoration?.hintText, 'Nachricht an Jonas');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the brief is changed on the sheet and saved as the whole set of files', (tester) async {
    final sent = <(String, Object?)>[];
    await _pumpThread(tester, _api(sent: sent), _wide);
    await tester.tap(find.byKey(const ValueKey('panel-toggle')));
    await _settle(tester);

    await tester.tap(find.byKey(const ValueKey('brief-change')));
    await _settle(tester);
    final save = find.byKey(const ValueKey('profile-save'));
    expect(tester.widget<FilledButton>(save).onPressed, isNull, reason: 'nothing changed yet');
    await tester.enterText(find.byKey(const ValueKey('brief-field')), '# Bea\n\nDu prüfst Rechnungen und Mahnungen.');
    await tester.pump();
    await tester.ensureVisible(save);
    await tester.pump();
    await tester.tap(save);
    await _settle(tester);

    final put = sent.singleWhere((s) => s.$1 == 'PUT /agents/a1/config');
    expect((put.$2! as Map)['files'], {..._files, 'SOUL.md': '# Bea\n\nDu prüfst Rechnungen und Mahnungen.'});
    // The field is gone, the new text stands, and the version moved on.
    expect(find.byKey(const ValueKey('brief-field')), findsNothing);
    expect(find.textContaining('Rechnungen und Mahnungen', findRichText: true), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a login the agent asks for goes into a form, not into the chat (#961)', (tester) async {
    final sent = <(String, Object?)>[];
    final ask = {
      ..._thread,
      'entries': [
        {
          'kind': 'question',
          'id': 'q1',
          'task_id': 't1',
          'author': 'agent',
          'text': 'Für die Bestellung.',
          'task_state': 'blocked',
          'login': 'shop.example.org',
          'at': '2026-03-02T09:30:00Z',
        },
      ],
    };
    await _pumpThread(tester, _api(sent: sent, thread: ask), _phone);
    await tester.tap(find.byKey(const ValueKey('enter-login')));
    await _settle(tester);
    expect(find.text('Anmeldung für shop.example.org'), findsOneWidget);
    expect(find.byKey(const ValueKey('login-site')), findsNothing, reason: 'the site is not up for change');
    expect(tester.widget<TextField>(find.byKey(const ValueKey('login-password'))).obscureText, isTrue);
    await tester.enterText(find.byKey(const ValueKey('login-user')), 'ada');
    await tester.enterText(find.byKey(const ValueKey('login-password')), 'geheim');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('login-save')));
    await _settle(tester);
    final (path, body) = sent.singleWhere((s) => s.$1.contains('/logins'));
    expect(path, 'PUT /agents/a1/logins');
    expect(body, {'site': 'shop.example.org', 'username': 'ada', 'password': 'geheim', 'code_key': ''});
    expect(sent.where((s) => s.$1.endsWith('/messages') || s.$1.endsWith('/reply')), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('only the person the work is for connects their account (#985)', (tester) async {
    Map<String, Object?> ask(String whom) => {
      ..._thread,
      'entries': [
        {
          'kind': 'question',
          'id': 'q1',
          'task_id': 't1',
          'author': 'agent',
          'text': 'Für deinen Kalender.',
          'task_state': 'blocked',
          'connect': 'google',
          'connect_for': whom,
          'at': '2026-03-02T09:30:00Z',
        },
      ],
    };
    await _pumpThread(tester, _api(thread: ask('somebody-else')), _phone);
    expect(find.byKey(const ValueKey('answer')), findsOneWidget);
    expect(find.byKey(const ValueKey('connect-account')), findsNothing);
    await tester.pumpWidget(const SizedBox());

    await _pumpThread(tester, _api(thread: ask(_me.id)), _phone);
    await tester.tap(find.byKey(const ValueKey('connect-account')));
    await _settle(tester);
    expect(find.text('Google verbinden'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('what the agent said unasked can be muted, one matter at a time (#986)', (tester) async {
    final sent = <(String, Object?)>[];
    await _pumpThread(
      tester,
      _api(
        sent: sent,
        thread: {
          ..._thread,
          'entries': [
            {
              'kind': 'answer',
              'id': 'm1',
              'author': 'agent',
              'text': 'Zwei Dinge.',
              'at': '2026-03-02T09:30:00Z',
              'notices': [
                {'id': 'n1', 'about': 'Angebot'},
                {'id': 'n2', 'about': 'Termin'},
              ],
            },
          ],
        },
      ),
      _phone,
    );
    await tester.tap(find.byKey(const ValueKey('mute-n1')));
    await _settle(tester);
    expect(sent.map((s) => s.$1), contains('POST /agents/a1/notices/n1/mute'));
    expect(find.byKey(const ValueKey('mute-n1')), findsNothing);
    expect(find.byKey(const ValueKey('mute-n2')), findsOneWidget);
    expect(find.textContaining('meldet sich'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('only the person the work is for shares their details, once or always (#962)', (tester) async {
    final sent = <(String, Object?)>[];
    Map<String, Object?> ask(String whom) => {
      ..._thread,
      'entries': [
        {
          'kind': 'question',
          'id': 'q1',
          'task_id': 't1',
          'author': 'agent',
          'text': 'Für die Bestellung.',
          'task_state': 'blocked',
          'details': 'shop.example.org/first_name,street',
          'details_for': whom,
          'at': '2026-03-02T09:30:00Z',
        },
      ],
    };
    await _pumpThread(tester, _api(sent: sent, thread: ask('somebody-else')), _phone);
    expect(find.byKey(const ValueKey('answer')), findsOneWidget);
    expect(find.byKey(const ValueKey('share-details')), findsNothing);
    await tester.pumpWidget(const SizedBox());

    await _pumpThread(tester, _api(sent: sent, thread: ask(_me.id)), _phone);
    await tester.tap(find.byKey(const ValueKey('share-details')));
    await _settle(tester);
    expect(find.text('Angaben für shop.example.org'), findsOneWidget);
    // What is known stands there; what the page did not ask for does not.
    expect(find.text('Ada'), findsOneWidget);
    expect(find.byKey(const ValueKey('detail-email')), findsNothing);
    await tester.enterText(find.byKey(const ValueKey('detail-first_name')), ' ');
    await tester.enterText(find.byKey(const ValueKey('detail-street')), 'Kranichweg 47');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('details-always')));
    await _settle(tester);
    final (path, body) = sent.singleWhere((s) => s.$1.contains('/details'));
    expect(path, 'POST /tasks/t1/details');
    expect(body, {
      'always': true,
      'details': {'street': 'Kranichweg 47'},
    });
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the profile lists the logins and removes one, without a password anywhere (#961)', (tester) async {
    final sent = <(String, Object?)>[];
    final logins = [
      {'site': 'shop.example.org', 'username': 'ada', 'code': true},
    ];
    await _pumpThread(tester, _api(sent: sent, logins: logins), _wide);
    await tester.tap(find.byKey(const ValueKey('panel-toggle')));
    await _settle(tester);
    final line = find.byKey(const ValueKey('login:shop.example.org'));
    await tester.ensureVisible(line);
    await tester.pump();
    expect(find.text('ada · mit Einmalcode'), findsOneWidget);
    await tester.tap(find.descendant(of: line, matching: find.byType(SheetIcon)));
    await _settle(tester);
    bool removed((String, Object?) s) => s.$1 == 'DELETE /agents/a1/logins';
    expect(sent.where(removed), isEmpty, reason: 'it asks first');
    await tester.tap(find.descendant(of: line, matching: find.byType(SheetLink)));
    await _settle(tester);
    expect(sent.where(removed), hasLength(1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the profile lists where the agent is signed in, and signs it out (#980)', (tester) async {
    final sent = <(String, Object?)>[];
    final sessions = [
      {'site': 'example.com', 'since': '2026-12-20T10:00:00Z', 'by': 'Ada'},
      {'site': 'example.org', 'since': '2026-12-21T10:00:00Z'},
    ];
    await _pumpThread(tester, _api(sent: sent, logins: const [], sessions: sessions), _wide);
    await tester.tap(find.byKey(const ValueKey('panel-toggle')));
    await _settle(tester);
    final line = find.byKey(const ValueKey('session:example.com'));
    await tester.ensureVisible(line);
    await tester.pump();
    expect(find.text('Angemeldet bei'), findsOneWidget);
    expect(find.descendant(of: line, matching: find.textContaining('durch Ada')), findsOneWidget);
    await tester.tap(find.descendant(of: line, matching: find.byType(SheetIcon)));
    await _settle(tester);
    bool out((String, Object?) s) => s.$1 == 'DELETE /agents/a1/sessions';
    expect(sent.where(out), isEmpty, reason: 'it asks first');
    await tester.tap(find.descendant(of: line, matching: find.byType(SheetLink)));
    await _settle(tester);
    expect(sent.where(out), hasLength(1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a seat that may not manage the agent reads the brief and cannot change it', (tester) async {
    await _pumpThread(tester, _api(access: 'work'), _wide);
    await tester.tap(find.byKey(const ValueKey('panel-toggle')));
    await _settle(tester);
    expect(find.textContaining('Du prüfst Rechnungen.', findRichText: true), findsOneWidget);
    expect(find.byKey(const ValueKey('brief-change')), findsNothing);
    expect(find.byKey(const ValueKey('way-add')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the tasks tab groups the backlog and gives the agent a new task', (tester) async {
    final sent = <(String, Object?)>[];
    await _pumpThread(tester, _api(sent: sent), _phone);
    await tester.tap(find.byKey(const ValueKey('thread-head')));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('panel-tab:tasks')));
    await _settle(tester);

    expect(find.text('Läuft gerade'), findsOneWidget);
    expect(find.text('Offen'), findsOneWidget);
    expect(find.text('Zuletzt erledigt'), findsOneWidget);
    expect(find.text('Konto abgleichen'), findsOneWidget);
    expect(find.textContaining('heartbeat:konto'), findsNothing, reason: 'the origin is the technical level');

    final create = find.byKey(const ValueKey('task-create'));
    expect(tester.widget<FilledButton>(create).onPressed, isNull);
    await tester.enterText(find.byKey(const ValueKey('task-new')), ' Beleg 4711 suchen ');
    await tester.pump();
    await tester.tap(create);
    await _settle(tester);
    expect(sent.singleWhere((s) => s.$1 == 'POST /agents/a1/tasks').$2, {'title': 'Beleg 4711 suchen', 'body': ''});
    expect(find.text('Beleg 4711 suchen'), findsOneWidget, reason: 'the list was read again');
    expect(tester.widget<TextField>(find.byKey(const ValueKey('task-new'))).controller?.text, isEmpty);

    LevelPref.level.value = Level.tech;
    await _settle(tester);
    expect(find.textContaining('heartbeat:konto'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('stopping from the sheet stops the conversation: the composer gives way', (tester) async {
    final sent = <(String, Object?)>[];
    await _pumpThread(tester, _api(sent: sent), _wide);
    LevelPref.level.value = Level.simple;
    await tester.tap(find.byKey(const ValueKey('panel-toggle')));
    await _settle(tester);
    // The stop control is there on the simple level too; the model is not.
    expect(find.text('Sprachmodell'), findsNothing);
    final stop = find.byKey(const ValueKey('agent-stop'));
    await tester.ensureVisible(stop);
    await tester.pump();
    await tester.tap(stop);
    await _settle(tester);
    expect(sent.map((s) => s.$1), contains('POST /agents/a1/kill'));
    await tester.pumpWidget(const SizedBox());
  });

  test('PLAYBOOKS.md reads as ways of working, and one is added or removed without touching the rest', () {
    const text = '# Playbooks\n\n## Eins\n\nA\n\n```\n## kein Titel\n```\n\n## Zwei\n\nB\n';
    final ways = waysOfWorking(text);
    expect(ways.map((w) => w.title), ['Eins', 'Zwei']);
    expect(withoutSection(text, ways.first), '# Playbooks\n\n## Zwei\n\nB\n');
    expect(withSection('', 'Neu', ' so '), '# Playbooks\n\n## Neu\n\nso\n');
    expect(withSection(text, 'Drei', 'C'), '${text.trimRight()}\n\n## Drei\n\nC\n');
    // Changed where it stands (#881), the first and the last.
    expect(sectionText(text, ways.last), 'B');
    final first = withChangedSection(text, ways.first, 'Eins neu', ' A2 ');
    expect(first, '# Playbooks\n\n## Eins neu\n\nA2\n\n## Zwei\n\nB\n');
    expect(withChangedSection(text, ways.last, 'Zwei', 'B2'), endsWith('## Zwei\n\nB2\n'));
  });
}
