import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/face.dart';
import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/screens/agent_profile.dart';
import 'package:covey_mobile/screens/new_agent.dart';
import 'package:covey_mobile/screens/plus_menu.dart';
import 'package:covey_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'system_font.dart';

// A new colleague, page by page, and the menu it starts from (#888, #889).

http.Response _json(Object? body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

const _templates = [
  {
    'id': 't1',
    'name': 'Support-Triage',
    'description': 'Liest neue Tickets, ordnet sie zu und schlägt eine Antwort vor.',
    'bundle': {
      'agent': {
        'slug': 'support',
        'look': {'plumage': 'teal', 'build': 'tall', 'facing': 'left'},
      },
    },
  },
  {
    'id': 't2',
    'name': 'Web-Recherche',
    'description': 'Sucht, vergleicht und fasst mit Quellen zusammen.',
    'bundle': {},
  },
  {
    'id': 't3',
    'name': 'QA-Tester',
    'description': 'Prüft Änderungen im Browser und schreibt auf, was nicht stimmt.',
    'bundle': {},
  },
  {
    'id': 't0',
    'name': 'Personalabteilung',
    'bundle': {
      'agent': {'slug': 'people'},
    },
  },
];

/// What the names were asked for (#901).
final _rolledFor = <String>[];

CoveyApi _api(List<(String, Object?)> sent, {bool taken = false}) => CoveyApi(
  Uri.parse('https://c.example'),
  'k',
  client: MockClient((req) async {
    final p = '${req.method} ${req.url.path.replaceFirst('/api/v1', '')}';
    if (p == 'POST /names/roll') {
      _rolledFor.add((jsonDecode(req.body) as Map)['for'] as String);
    } else if (req.method != 'GET') {
      sent.add((p, req.body.isEmpty ? null : jsonDecode(req.body)));
    }
    const agent = {'id': 'a9', 'slug': 'runa', 'display_name': 'Runa', 'runtime': 'claude-code'};
    return switch (p) {
      'GET /templates' => _json(_templates),
      'POST /names/roll' => _json({'name': 'Runa', 'slug': 'runa'}),
      'POST /templates/t1/instantiate' =>
        taken
            ? _json({'error': 'slug runa already exists'}, 409)
            : _json({
                'agent': agent,
                'warnings': [
                  'the agent was created as a draft — check it and hire it, then it starts working',
                  'org secret zammad_token is missing on this instance',
                ],
              }, 201),
      'GET /agents/a1/logins' ||
      'GET /agents/old/logins' ||
      'GET /agents/a1/sessions' ||
      'GET /agents/old/sessions' => _json(const <Object>[]),
      'GET /agents/a9/systems' => _json([
        {'name': 'zammad', 'label': 'Zammad', 'access': true, 'enabled': true},
        {'name': 'email', 'label': 'Email (IMAP/SMTP)', 'access': false, 'enabled': true, 'suggested': true},
        {'name': 'jira', 'label': 'Jira', 'access': false, 'enabled': false},
      ]),
      'POST /agents' => _json(agent, 201),
      'POST /conversations' => _json({'id': 'c1', 'kind': 'direct', 'members': []}),
      'POST /conversations/c1/messages' => _json({
        'message': {'id': 'm1', 'text': 'x', 'at': '2026-03-02T09:00:00Z'},
      }),
      'PATCH /agents/a1/profile' => _json({'slug': 'bea', ...jsonDecode(req.body) as Map}),
      // An instance from before looks (#888).
      'PATCH /agents/old/profile' => _json({'slug': 'bea'}),
      _ => _json({}),
    };
  }),
);

late Strings _de;
final _shot = GlobalKey();

Future<void> _picture(WidgetTester tester, String name) async {
  final dir = Platform.environment['SHOTS_DIR'];
  if (dir == null) return;
  await tester.runAsync(() async {
    final b = _shot.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final data = await (await b.toImage(pixelRatio: 2)).toByteData(format: ui.ImageByteFormat.png);
    File('$dir/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
  });
}

Future<void> _show(WidgetTester tester, Size size, Widget Function(BuildContext) page) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    RepaintBoundary(
      key: _shot,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        builder: (context, child) => StringsScope(strings: _de, child: child!),
        theme: coveyThemeFor(Brightness.light, size.width).copyWith(platform: TargetPlatform.iOS),
        home: Builder(builder: page),
      ),
    ),
  );
  await _settle(tester);
}

/// The birds never come to rest, so a page is given its time instead.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

Future<void> _tap(WidgetTester tester, String key) async {
  final f = find.byKey(ValueKey(key));
  if (f.evaluate().isEmpty) await tester.scrollUntilVisible(f, 200, scrollable: find.byType(Scrollable).first);
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f);
  await _settle(tester);
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    _de = await Strings.load(const Locale('de'));
    if (Platform.environment['SHOTS_DIR'] != null) await loadFontsForPictures();
  });
  tearDown(() => birdLooks.value = const {});
  final me = Me.fromJson(const {'Email': 'a@b.c', 'DisplayName': 'Ada', 'Role': 'org_admin', 'TeamSurface': true});

  for (final (name, size) in [('phone', const Size(402, 874)), ('wide', const Size(1280, 860))]) {
    testWidgets('role, bird and first task, on a $name', (tester) async {
      final sent = <(String, Object?)>[];
      Object? out;
      await _show(tester, size, (context) => const Scaffold());
      final nav = tester.state<NavigatorState>(find.byType(Navigator));
      nav
          .push(MaterialPageRoute<AgentDetail>(builder: (_) => NewAgentScreen(admin: (api: _api(sent), me: me))))
          .then((a) => out = a);
      await _settle(tester);
      await _settle(tester);
      expect(find.text('Personalabteilung'), findsNothing, reason: 'she comes with the setup');
      await _picture(tester, 'new-$name-0');
      await _tap(tester, 'role:t1');
      await _picture(tester, 'new-$name-1');
      await _tap(tester, 'new-agent-next');

      expect(find.widgetWithText(TextField, 'Runa'), findsOneWidget, reason: 'a name to start from');
      expect(find.byKey(const ValueKey('new-agent-slug')), findsNothing);
      await _picture(tester, 'new-$name-2');
      await _tap(tester, 'bird:coral');
      await tester.enterText(find.byKey(const ValueKey('new-agent-name')), 'Jörg Müller');
      await _settle(tester);
      await _tap(tester, 'new-agent-next');
      expect(sent.single.$1, 'POST /templates/t1/instantiate');
      expect(sent.single.$2, {
        'slug': 'joerg-mueller',
        'display_name': 'Jörg Müller',
        'look': {'plumage': 'coral', 'build': 'tall', 'facing': 'left'},
      });

      expect(find.textContaining('zammad_token'), findsOneWidget);
      expect(find.textContaining('created as a draft'), findsNothing);
      // What the role brings and the brief suggests; the rest behind a tap (#917).
      expect(find.text(_de.t('newAgent.accessGiven')), findsOneWidget);
      expect(find.byKey(const ValueKey('connect:email')), findsOneWidget);
      expect(find.text('Jira'), findsNothing);
      await _picture(tester, 'new-$name-3');
      await _tap(tester, 'systems-all');
      expect(find.text('Jira'), findsOneWidget);
      await _tap(tester, 'new-agent-next');
      await _tap(tester, 'new-agent-task');
      await tester.enterText(find.byKey(const ValueKey('new-agent-task')), 'Fang an');
      await _settle(tester);
      await _tap(tester, 'new-agent-next');
      expect(
        [for (final s in sent.skip(1)) s.$1],
        ['POST /agents/a9/hire', 'POST /conversations', 'POST /conversations/c1/messages'],
      );
      expect((out as AgentDetail?)?.id, 'a9');
    });
  }

  testWidgets('a job in one\'s own words becomes the brief', (tester) async {
    final sent = <(String, Object?)>[];
    await _show(tester, const Size(402, 874), (_) => NewAgentScreen(admin: (api: _api(sent), me: me)));
    // Ready to type in, without choosing anything first (#894).
    FilledButton next() => tester.widget(find.byKey(const ValueKey('new-agent-next')));
    expect(next().onPressed, isNull);
    await tester.enterText(find.byKey(const ValueKey('new-agent-job')), 'Du sortierst Rechnungen.');
    await _settle(tester);
    // A role chosen in between leaves what was typed.
    await _tap(tester, 'role:t2');
    await _tap(tester, 'new-agent-job');
    await _tap(tester, 'new-agent-next');
    await _tap(tester, 'new-agent-next');
    expect(_rolledFor.last, 'Du sortierst Rechnungen.', reason: 'the bird fits the work');
    expect([for (final s in sent) s.$1], ['POST /agents', 'PUT /agents/a9/config']);
    expect(jsonEncode(sent.last.$2), contains('Du sortierst Rechnungen.'));
  });

  testWidgets('a taken slug is said, and can then be changed', (tester) async {
    final sent = <(String, Object?)>[];
    await _show(tester, const Size(402, 874), (_) => NewAgentScreen(admin: (api: _api(sent, taken: true), me: me)));
    await _tap(tester, 'role:t1');
    await _tap(tester, 'new-agent-next');
    await _tap(tester, 'new-agent-next');
    expect(find.text('slug runa already exists'), findsOneWidget);
    expect(find.byKey(const ValueKey('new-agent-slug')), findsOneWidget);
  });

  testWidgets('the bird is changed in the profile, by whoever may', (tester) async {
    final sent = <(String, Object?)>[];
    var id = 'a1';
    AgentDetail agent(String access) => AgentDetail.fromJson({
      'id': id,
      'slug': 'bea',
      'display_name': 'Bea',
      'runtime': 'claude-code',
      'hired_at': '2026-03-02T09:00:00Z',
      'access': access,
      'look': {'plumage': 'rose'},
    });
    var read = 0;
    Widget sheet(String access, Me who) => Scaffold(
      body: AgentProfile(
        api: _api(sent),
        me: who,
        agent: agent(access),
        faceState: FaceState.working,
        onTasks: () {},
        onChanged: () async => read++,
      ),
    );
    final member = Me.fromJson(const {'Email': 'b@b.c', 'Role': 'member', 'TeamSurface': true});
    await _show(tester, const Size(402, 1400), (_) => sheet('view', member));
    expect(find.byKey(const ValueKey('bird-change')), findsNothing);

    await _show(tester, const Size(402, 1400), (_) => sheet('own', me));
    await _tap(tester, 'bird-change');
    await _tap(tester, 'bird:blue');
    await _picture(tester, 'profile');
    await _tap(tester, 'sheet-save');
    expect(sent.single.$1, 'PATCH /agents/a1/profile');
    // The parts nobody chose are bea's own (face_test.dart).
    expect(sent.single.$2, {
      'look': {'plumage': 'blue', 'build': 'broad', 'facing': 'left'},
    });
    expect(read, 1);
    expect(birdLooks.value['bea']?.plumage, 'blue');

    id = 'old';
    await _show(tester, const Size(402, 1400), (_) => const SizedBox());
    await _show(tester, const Size(402, 1400), (_) => sheet('own', me));
    await _tap(tester, 'bird-change');
    await _tap(tester, 'bird:green');
    await _tap(tester, 'sheet-save');
    expect(find.text(_de.t('bird.oldServer')), findsOneWidget);
  });

  for (final (name, size) in [('phone', const Size(402, 874)), ('wide', const Size(1280, 860))]) {
    testWidgets('the + on a $name', (tester) async {
      PlusChoice? got;
      await _show(
        tester,
        size,
        (context) => Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: Builder(
              builder: (button) => TextButton(
                onPressed: () async {
                  final box = button.findRenderObject()! as RenderBox;
                  got = await showPlusMenu(
                    context,
                    at: box.localToGlobal(Offset.zero) & box.size,
                    talk: true,
                    agent: true,
                    audio: true,
                  );
                },
                child: const Text('plus'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('plus'));
      await _settle(tester);
      await _picture(tester, 'plus-$name');
      expect(find.byType(BottomSheet), name == 'phone' ? findsOneWidget : findsNothing);
      await _tap(tester, 'new-agent');
      expect(got, PlusChoice.agent);
    });
  }
}
