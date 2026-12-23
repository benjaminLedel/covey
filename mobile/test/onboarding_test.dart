import 'dart:convert';

import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/level.dart';
import 'package:covey_mobile/prefs.dart';
import 'package:covey_mobile/screens/home.dart';
import 'package:covey_mobile/screens/onboarding.dart';
import 'package:covey_mobile/screens/thread.dart';
import 'package:covey_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';

// The first start (#873): one question to everybody, and the setup's steps to
// whoever may take them while something is open.

http.Response _json(Object? body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

CoveyApi _api({String role = 'org_admin', bool closed = false, bool refuse = false, List<(String, Object?)>? sent}) {
  var engine = false;
  var org = false;
  return CoveyApi(
    Uri.parse('https://c.example'),
    'k',
    client: MockClient((req) async {
      final p = req.url.path.replaceFirst('/api/v1', '');
      final body = req.method == 'GET' || req.body.isEmpty ? null : jsonDecode(req.body);
      if (req.method != 'GET') sent?.add(('${req.method} $p', body));
      const agent = {'id': 'a9', 'slug': 'runa', 'display_name': 'Runa', 'access': 'own'};
      switch ('${req.method} $p') {
        case 'POST /setup/engine':
          if (refuse) return _json({'error': 'the key was refused'}, 400);
          engine = true;
        case 'POST /setup/org':
          org = true;
        case 'POST /names/roll':
          return _json({'name': 'Runa', 'slug': 'runa'});
        case 'POST /templates/v1/instantiate':
          return _json({'agent': agent});
        case 'POST /agents':
          return _json(agent, 201);
        case 'POST /conversations':
          return _json({'id': 'c1', 'kind': 'direct', 'members': []});
        case 'POST /conversations/c1/messages':
          return _json({
            'message': {'id': 'm1', 'text': (body as Map)['text'], 'at': '2026-03-02T09:00:00Z'},
          });
      }
      if (req.method != 'GET') return _json({});
      return switch (p) {
        '/auth/me' => _json({
          'Email': 'a@b.c',
          'DisplayName': 'Ada',
          'Role': role,
          'TeamSurface': true,
          'CanWrite': true,
        }),
        '/setup/state' => _json({
          'engine_done': engine,
          'org_done': org,
          'people_done': false,
          'closed': closed,
          'org_name': 'Beispiel',
          'engines': [
            {
              'name': 'claude-code',
              'label': 'Claude Code',
              'credentials': [
                {'kind': 'api_key', 'label': 'API-Schlüssel', 'secret': 'ANTHROPIC_API_KEY'},
                {'kind': 'subscription', 'label': 'Abo', 'secret': 'CLAUDE_TOKEN'},
              ],
            },
          ],
        }),
        '/templates' => _json([
          {'id': 'v1', 'name': 'Recherche', 'description': 'Sucht und fasst zusammen'},
          {
            'id': 'v2',
            'name': 'Personal',
            'bundle': {
              'agent': {'slug': 'people'},
            },
          },
        ]),
        '/inbox' => _json({'items': [], 'pending': 0}),
        '/agents' || '/departments' || '/conversations' => _json([]),
        '/agents/a9' => _json({...agent, 'hired_at': '2026-03-02T09:00:00Z'}),
        '/me/notes' => _json({'notes': [], 'summarize': false}),
        _ => http.Response('', 404),
      };
    }),
  );
}

late Strings _de;

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
}

Future<void> _pump(WidgetTester tester, CoveyApi api, {Size size = const Size(430, 1400)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: coveyTheme(Brightness.light),
      builder: (context, child) => StringsScope(strings: _de, child: child!),
      home: HomeScreen(api: api, onDisconnect: () {}),
    ),
  );
  await _settle(tester);
}

Future<void> _tap(WidgetTester tester, String key) async {
  final at = find.byKey(ValueKey(key));
  await tester.ensureVisible(at);
  await tester.tap(at);
  await _settle(tester);
}

Future<void> _type(WidgetTester tester, String key, String text) async {
  await tester.enterText(find.byKey(ValueKey(key)), text);
  await tester.pump();
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await initializeDateFormatting();
    _de = await Strings.load(const Locale('de'));
  });
  setUp(() {
    Prefs.instance.inMemory({'tour.team': '1'});
    LevelPref.level.value = Level.standard;
  });
  tearDown(() {
    Prefs.instance.inMemory({'tour.team': '1', 'level': 'standard'});
    LevelPref.level.value = Level.standard;
  });

  testWidgets('a member is asked one thing, once', (tester) async {
    await _pump(tester, _api(role: 'member'));
    expect(find.byType(LevelScreen), findsOneWidget);
    await _tap(tester, 'first-level:simple');
    expect(find.byType(LevelScreen), findsNothing);
    expect(await Prefs.instance.read('level'), 'simple');
    await tester.pumpWidget(const SizedBox());

    await _pump(tester, _api(role: 'member'));
    expect(find.byType(LevelScreen), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an administrator of an organisation that is set up gets the one question too', (tester) async {
    await _pump(tester, _api(closed: true));
    expect(find.byType(LevelScreen), findsOneWidget);
    expect(find.byType(SetupScreen), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the setup: from the name to the first task, ending in the conversation', (tester) async {
    final sent = <(String, Object?)>[];
    await _pump(tester, _api(sent: sent));
    expect(find.byType(SetupScreen), findsOneWidget);
    await _type(tester, 'setup-name', 'Ada K.');
    await _tap(tester, 'setup-level:tech');
    await _tap(tester, 'setup-next');
    expect(await Prefs.instance.read('level'), 'tech');

    await _tap(tester, 'credential:subscription');
    await _type(tester, 'setup-value', 'geheim');
    expect(tester.widget<TextField>(find.byKey(const ValueKey('setup-value'))).obscureText, isTrue);
    await _tap(tester, 'setup-next');

    await _type(tester, 'setup-org-text', 'Wir prüfen Rechnungen.');
    await _tap(tester, 'setup-next');

    // The People department has its own card; its template is not a second one.
    expect(find.byKey(const ValueKey('pick:people')), findsOneWidget);
    expect(find.byKey(const ValueKey('pick:v2')), findsNothing);
    await _tap(tester, 'pick:v1');
    await _tap(tester, 'setup-next');
    // What it works with comes before its first task (#917).
    expect(find.text('Womit soll Runa arbeiten?'), findsOneWidget);
    await _tap(tester, 'setup-next');
    expect(find.text('Runa ist bereit.'), findsOneWidget);
    await _type(tester, 'setup-task', 'Stell dich vor.');
    await _tap(tester, 'setup-next');

    expect(
      [
        for (final (route, body) in sent) [route, body],
      ],
      [
        [
          'PATCH /auth/me',
          {'display_name': 'Ada K.'},
        ],
        [
          'POST /setup/engine',
          {'engine': 'claude-code', 'kind': 'subscription', 'value': 'geheim'},
        ],
        [
          'POST /setup/org',
          {'name': 'Beispiel', 'description': 'Wir prüfen Rechnungen.'},
        ],
        [
          'POST /names/roll',
          {'for': 'Recherche Sucht und fasst zusammen'},
        ],
        [
          'POST /templates/v1/instantiate',
          {'slug': 'runa', 'display_name': 'Runa'},
        ],
        ['POST /agents/a9/hire', <String, Object?>{}],
        [
          'POST /conversations',
          {
            'kind': 'direct',
            'member': {'kind': 'agent', 'id': 'a9'},
          },
        ],
        [
          'POST /conversations/c1/messages',
          {'text': 'Stell dich vor.'},
        ],
      ],
    );
    expect(find.byType(SetupScreen), findsNothing);
    expect(find.byType(ThreadScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the first agent can be described in one\'s own words (#906)', (tester) async {
    final sent = <(String, Object?)>[];
    await _pump(tester, _api(sent: sent));
    await _tap(tester, 'setup-next');
    await _tap(tester, 'setup-skip');
    await _tap(tester, 'setup-skip');
    FilledButton next() => tester.widget(find.byKey(const ValueKey('setup-next')));
    expect(next().onPressed, isNull);
    await _type(tester, 'new-agent-job', 'Du prüfst Rechnungen.');
    // A role chosen in between leaves what was written.
    await _tap(tester, 'pick:v1');
    await _tap(tester, 'new-agent-job');
    await _tap(tester, 'setup-next');
    // What it works with comes before its first task (#917).
    expect(find.text('Womit soll Runa arbeiten?'), findsOneWidget);
    await _tap(tester, 'setup-next');
    expect(find.text('Runa ist bereit.'), findsOneWidget);
    final made = sent.where((s) => s.$1 != 'PATCH /auth/me').toList();
    expect([for (final s in made) s.$1], ['POST /names/roll', 'POST /agents', 'PUT /agents/a9/config']);
    expect(made.first.$2, {'for': 'Du prüfst Rechnungen.'});
    expect(jsonEncode(made.last.$2), contains('Du prüfst Rechnungen.'));
  });

  testWidgets('a refused credential stays on its page, in the words of the server', (tester) async {
    await _pump(tester, _api(refuse: true));
    await _tap(tester, 'setup-next');
    await _type(tester, 'setup-value', 'falsch');
    await _tap(tester, 'setup-next');
    expect(find.text('the key was refused'), findsOneWidget);
    expect(find.byKey(const ValueKey('setup-value')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('later leads into the app and does not come back by itself; the settings lead back', (tester) async {
    await _pump(tester, _api());
    await _tap(tester, 'setup-later');
    expect(find.byType(SetupScreen), findsNothing);
    expect(await Prefs.instance.read('level'), 'standard');
    await tester.tap(
      find.byWidgetPredicate((w) => w is Semantics && w.properties.label == _de.t('nav.userMenu')).first,
    );
    await _settle(tester);
    await _tap(tester, 'settings-setup');
    expect(find.byKey(const ValueKey('setup-value')), findsOneWidget, reason: 'at what is still open');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('both fit the smallest windows', (tester) async {
    for (final size in const [Size(466, 678), Size(320, 568), Size(951, 669), Size(669, 951)]) {
      Prefs.instance.inMemory({'tour.team': '1'});
      await _pump(tester, _api(), size: size);
      for (var i = 0; i < 4; i++) {
        expect(tester.takeException(), isNull, reason: '$size, page $i');
        final skip = find.byKey(const ValueKey('setup-skip'));
        await tester.tap(skip.evaluate().isEmpty ? find.byKey(const ValueKey('setup-next')) : skip);
        await _settle(tester);
      }
      await tester.pumpWidget(const SizedBox());
      Prefs.instance.inMemory({'tour.team': '1'});
      await _pump(tester, _api(role: 'member'), size: size);
      expect(tester.takeException(), isNull, reason: '$size, the question');
      await tester.pumpWidget(const SizedBox());
    }
  });
}
