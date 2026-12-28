import 'dart:convert';

import 'package:covey_mobile/agent_work.dart';
import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/face.dart';
import 'package:covey_mobile/feed.dart';
import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/pdf.dart';
import 'package:covey_mobile/screens/agent_files.dart';
import 'package:covey_mobile/screens/agent_panel.dart';
import 'package:covey_mobile/screens/agent_tools.dart';
import 'package:covey_mobile/theme.dart';
import 'package:covey_mobile/wiki.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';

// The rest of the agent's panel (#873): what can be done with a task, its
// workplace, its memory, its tools and its activity.

http.Response _json(Object? body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
}

Map<String, Object?> _event(int id, String kind, Map<String, Object?> payload, {String? task}) => {
  'id': id,
  'kind': kind,
  'task_id': ?task,
  'payload': payload,
  'created_at': '2026-03-02T09:0$id:00Z',
};

Map<String, Object?> _said(String text) => {
  'type': 'assistant',
  'message': {
    'content': [
      {'type': 'text', 'text': text},
    ],
  },
};

Map<String, Object?> _call(String id, String name, Map<String, Object?> input) => {
  'type': 'assistant',
  'message': {
    'content': [
      {'type': 'tool_use', 'id': id, 'name': name, 'input': input},
    ],
  },
};

Map<String, Object?> _result(String id, String text, {bool error = false}) => {
  'type': 'user',
  'message': {
    'content': [
      {'type': 'tool_result', 'tool_use_id': id, 'content': text, 'is_error': error},
    ],
  },
};

final _recording = [
  _event(1, 'lifecycle', {'status': 'triggered'}, task: 't4'),
  _event(2, 'runtime', _said('Ich lege den Beleg ab.'), task: 't4'),
  _event(3, 'runtime', _call('c1', 'Bash', {'command': 'mv beleg.pdf archiv/'}), task: 't4'),
  _event(4, 'runtime', _result('c1', 'verschoben'), task: 't4'),
  _event(5, 'lifecycle', {'status': 'task_done'}, task: 't4'),
];

/// An instance with one agent; [sent] collects what was written to it.
CoveyApi _api({List<(String, Object?)>? sent, String access = 'own', List<String>? read}) => CoveyApi(
  Uri.parse('https://c.example'),
  'k',
  client: MockClient((req) async {
    final p = req.url.path.replaceFirst('/api/v1', '');
    final q = req.url.queryParameters;
    if (req.method != 'GET') {
      sent?.add((
        '${req.method} $p${req.url.hasQuery ? '?${Uri.decodeQueryComponent(req.url.query)}' : ''}',
        req.bodyBytes.isEmpty
            ? null
            : req.headers['content-type']!.startsWith('application/json')
            ? jsonDecode(req.body)
            : req.bodyBytes,
      ));
      if (p.endsWith('/skills/import')) {
        return _json({
          'dry_run': q['dry_run'] == '1',
          'imported': q['dry_run'] == '1' ? 0 : 1,
          'skills': [
            {
              'name': 'bericht',
              'description': 'Freitags',
              'files': 2,
              'problems': [],
              'skipped': ['.DS_Store'],
            },
            {
              'name': 'Kaputt',
              'files': 1,
              'problems': ['invalid skill name'],
            },
          ],
        });
      }
      return _json({});
    }
    read?.add('$p?${req.url.query}');
    return switch (p) {
      '/agents/a1' => _json({
        'id': 'a1',
        'slug': 'bea',
        'display_name': 'Bea',
        'status': 'sleeping',
        'hired_at': '2026-01-01T00:00:00Z',
        'access': access,
      }),
      '/agents/a1/backlog' => _json([
        {'id': 't2', 'title': 'Mahnung schreiben', 'state': 'open', 'body': 'An den Kunden.'},
        {'id': 't3', 'title': 'Konto abgleichen', 'state': 'failed', 'error': 'Kein Zugang'},
        {
          'id': 't5',
          'title': 'Beim Lieferanten nachsehen',
          'state': 'open',
          'requested_by': 'h9',
          'requester': 'Bo Berg',
          'not_before': DateTime.now().add(const Duration(days: 2)).toUtc().toIso8601String(),
        },
        {'id': 't4', 'title': 'Beleg ablegen', 'state': 'done', 'result': 'Liegt im Archiv.'},
      ]),
      '/agents/a1/routines' => _json([
        {
          'id': 'r1',
          'title': 'Zahlen schicken',
          'parts': {
            'weekdays': [4, 1],
            'clock': '09:00',
          },
          'next_at': DateTime.now().add(const Duration(days: 2)).toUtc().toIso8601String(),
        },
        {
          'id': 'r2',
          'redacted': true,
          'title': '…',
          'every_seconds': 7200,
          'pending': true,
          'parts': <String, Object?>{},
          'next_at': DateTime.now().add(const Duration(hours: 2)).toUtc().toIso8601String(),
        },
      ]),
      '/agents/a1/recording' => _json([
        for (final e in _recording)
          if (q['task_id'] == null || e['task_id'] == q['task_id']) e,
      ]),
      '/agents/a1/work-record' => _json({
        'throughput': {
          'by_state': [
            {'key': 'done', 'count': 4},
            {'key': 'failed', 'count': 1},
          ],
          'by_origin': [],
          'tasks': [],
        },
        'aborts': [
          {'key': 'max_turns', 'count': 2},
        ],
        'work': [
          {'action': 'zammad.reply', 'ok': 3, 'failed': 1},
        ],
        'indicators': [],
        'cost': {'total_usd': 2.5, 'tasks': 5, 'per_task_usd': 0.5},
        'friction': {'approvals': [], 'denied': [], 'proposals': []},
        'findings': [],
        'stuck': [],
      }),
      '/agents/a1/reviews' => _json([
        {
          'summary': 'Arbeitet sorgfältig.',
          'period_from': '2026-02-01T00:00:00Z',
          'period_to': '2026-03-01T00:00:00Z',
          'created_at': '2026-03-01T00:00:00Z',
        },
      ]),
      '/agents/a1/files' => _json(switch (q['path']) {
        'berichte' => {
          'path': 'berichte',
          'exists': true,
          'entries': [
            {'name': 'zahlen.csv', 'path': 'berichte/zahlen.csv', 'is_dir': false, 'size': 20},
          ],
        },
        _ => {
          'path': '',
          'exists': true,
          'entries': [
            {'name': 'berichte', 'path': 'berichte', 'is_dir': true, 'size': 0},
            {'name': 'notiz.txt', 'path': 'notiz.txt', 'is_dir': false, 'size': 2048},
            {'name': 'angebot.pdf', 'path': 'angebot.pdf', 'is_dir': false, 'size': 4096},
          ],
        },
      }),
      '/agents/a1/files/usage' => _json({
        'exists': true,
        'total_bytes': 1000,
        'free_bytes': 100,
        'checkout_bytes': 0,
        'checkouts': [],
      }),
      '/agents/a1/files/content' => _json({
        'path': q['path'],
        'size': 20,
        'preview': switch (q['path']!.split('.').last) {
          'csv' => 'csv',
          'pdf' => 'pdf',
          _ => 'text',
        },
        'content': q['path']!.endsWith('.csv') ? 'Monat,Summe\nMai,"1,5"' : 'Hallo',
      }),
      '/agents/a1/files/preview' => http.Response.bytes([1, 2, 3], 200),
      '/agents/a1/memories' => _json([
        if (q['q'] == null || q['q'] == 'globex')
          {
            'id': 'p1',
            'slug': 'globex',
            'title': 'Globex',
            'content': 'Zahlt spät. Ansprechpartner ist [[ada-keller]], siehe [[verschwunden]].',
            'links': ['ada-keller', 'verschwunden'],
            'type': 'kunde',
            'updated_at': '2026-03-02T09:00:00Z',
          },
        if (q['q'] == null)
          {
            'id': 'p2',
            'slug': 'ada-keller',
            'title': 'Ada Keller',
            'content': 'Leitet den Einkauf.',
            'type': 'person',
            'updated_at': '2026-03-01T09:00:00Z',
          },
      ]),
      '/agents/a1/wiki/health' => _json({
        'dead_links': 1,
        'findings': [
          {'kind': 'dead_link', 'slug': 'globex'},
        ],
      }),
      '/agents/a1/wiki/log' => _json([
        {
          'id': 1,
          'op': 'write',
          'page_slug': 'globex',
          'summary': 'ergänzt: Globex',
          'created_at': '2026-03-02T09:00:00Z',
        },
      ]),
      '/agents/a1/dreams' => _json([
        {
          'id': 'd1',
          'trigger': 'nightly',
          'status': 'done',
          'looked_at': 2,
          'skipped': 0,
          'started_at': '2026-03-02T02:00:00Z',
          'finished_at': '2026-03-02T02:00:09Z',
          'actions': [
            {'id': 'x1', 'kind': 'retitle', 'before': 'Anruf am Montag', 'after': 'Globex', 'reason': 'Ein Vorgang'},
          ],
        },
      ]),
      '/agents/a1/systems' => _json([
        {
          'name': 'zammad',
          'label': 'Zammad',
          'access': true,
          'enabled': true,
          'doc': 'Aktionen: ticket_search {"query":…}, ticket_reply {"id":…}',
        },
        {'name': 'jira', 'label': 'Jira', 'access': false, 'enabled': false},
        {'name': 'gitlab', 'label': 'GitLab', 'access': false, 'enabled': true},
      ]),
      '/targets/gitlab/setup' => _json({
        'scopes': ['read', 'write'],
        'credentials': [
          {'key': 'gitlab_token', 'stored': true},
          {'key': 'gitlab_url', 'stored': false},
        ],
      }),
      '/agents/a1/config' => _json({
        'version': 1,
        'files': {'SOUL.md': 'Bea', 'ACCESS.md': '- system: zammad scope: read\n'},
      }),
      '/targets' => _json([
        {
          'name': 'websuche',
          'label': 'Websuche',
          'kind': 'mcp',
          'enabled': true,
          'manifest': {
            'tools': [
              {'name': 'search', 'description': 'Sucht'},
              {'name': 'fetch', 'description': 'Holt eine Seite'},
            ],
          },
        },
        {'name': 'zammad', 'kind': 'builtin'},
      ]),
      '/agents/a1/tools/websuche' => _json([]),
      '/agents/a1/skills' => _json([
        {'id': 's1', 'name': 'mahnen', 'description': 'Wenn gemahnt wird', 'origin': 'agent', 'files': []},
      ]),
      '/skills' => _json([]),
      '/skills/s1' => _json({
        'id': 's1',
        'name': 'mahnen',
        'description': 'Wenn gemahnt wird',
        'license': 'MIT',
        'files': [
          {'path': 'SKILL.md', 'content': 'Freundlich bleiben.'},
          {'path': 'vorlage.txt', 'content': 'Sehr geehrte'},
          {'path': 'logo.png', 'content': 'AAAA', 'encoding': 'base64'},
        ],
      }),
      _ => http.Response('', 404),
    };
  }),
);

late Strings _de;

Future<ValueNotifier<AgentPanelTab>> _pump(
  WidgetTester tester,
  CoveyApi api,
  AgentPanelTab tab, {
  String role = 'org_admin',
}) async {
  tester.view.physicalSize = const Size(430, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final open = ValueNotifier(tab);
  await tester.pumpWidget(
    MaterialApp(
      theme: coveyTheme(Brightness.light),
      builder: (context, child) => StringsScope(strings: _de, child: child!),
      home: AgentPanel(
        api: api,
        me: Me(email: 'a@b.c', displayName: 'Ada', role: role, teamSurface: true),
        agentId: 'a1',
        name: 'Bea',
        slug: 'bea',
        faceState: FaceState.sleeping,
        tab: open,
      ),
    ),
  );
  await _settle(tester);
  return open;
}

Future<void> _tap(WidgetTester tester, String key) async {
  final at = find.byKey(ValueKey(key));
  await tester.ensureVisible(at);
  await tester.pump(const Duration(milliseconds: 200));
  await tester.tap(at);
  await _settle(tester);
}

Finder _rich(String text) => find.textContaining(text, findRichText: true);

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await initializeDateFormatting();
    _de = await Strings.load(const Locale('de'));
  });

  group('the plural forms', () {
    test('a count picks the form its language uses', () {
      Strings of(String language, Map<String, String> map) =>
          Strings(language, map, const {'n_one': 'x', 'n_other': 'y'});
      expect(of('de', {'n_one': 'eine', 'n_other': '{{count}} viele'}).t('n', count: 1), 'eine');
      expect(of('de', {'n_one': 'eine', 'n_other': '{{count}} viele'}).t('n', count: 0), '0 viele');
      final pl = of('pl', {'n_one': 'a', 'n_few': 'b', 'n_many': 'c', 'n_other': 'd'});
      expect(
        [
          for (final n in [1, 3, 5]) pl.t('n', count: n),
        ],
        ['a', 'b', 'c'],
      );
      // The older shape: a base text and a form for one.
      expect(of('de', {'n': 'alle', 'n_one': 'eine'}).t('n', count: 4), 'alle');
    });
  });

  group('the feed', () {
    List<FeedItem> feed(List<Map<String, Object?>> events) => buildFeed([
      for (final e in events) RecordingEvent.fromJson(jsonDecode(jsonEncode(e)) as Map<String, dynamic>),
    ], _de);

    test('a call and its result are one entry, inside the turn; the newest comes first', () {
      final items = feed(_recording);
      expect(items.first, isA<FeedDay>());
      expect((items[1] as FeedLine).text, 'Aufgabe abgeschlossen');
      final turn = items[2] as FeedTurn;
      expect(turn.voice, ['Ich lege den Beleg ab.']);
      final call = turn.rows.single as ToolCall;
      expect(
        (call.name, call.detail, call.pending, call.result),
        ('Bash', 'mv beleg.pdf archiv/', false, 'verschoben'),
      );
      expect((items[3] as FeedLine).text, 'Geweckt — beginnt zu arbeiten');
    });

    test('a phase is one line that changes, and equal lines are counted', () {
      final items = feed([
        _event(1, 'lifecycle', {'status': 'preparing', 'phase': 'image'}),
        _event(2, 'lifecycle', {'status': 'preparing', 'phase': 'image', 'bytes': 50, 'bytes_total': 100}),
        _event(3, 'lifecycle', {'status': 'sleeping'}),
        _event(4, 'lifecycle', {'status': 'sleeping'}),
      ]);
      expect((items[1] as FeedLine).count, 2);
      final phase = items[2] as FeedPhase;
      expect((phase.share, phase.done), (0.5, false));
      expect(items, hasLength(3));
    });

    test('two sub-runs at once stay two blocks, and a failed result fails its block', () {
      Map<String, Object?> sub(String run, Map<String, Object?> p) => {
        ...p,
        'covey_sub_agent': {'dir': '/home/agent/repos/$run', 'run': run, 'task': 'Prüfe $run'},
      };
      final items = feed([
        _event(1, 'runtime', sub('a', _call('c', 'Read', {'file_path': 'x'}))),
        _event(2, 'runtime', sub('b', _said('Hallo'))),
        _event(3, 'runtime', sub('a', {'type': 'result', 'is_error': true, 'total_cost_usd': 0.5})),
      ]);
      final runs = items.whereType<FeedSubRun>().toList();
      expect(
        [for (final r in runs) (r.dir, r.running, r.failed)],
        [('repos/b', true, false), ('repos/a', false, true)],
      );
      expect(runs.last.meta, contains('1 Tool-Aufruf'));
    });
  });

  test('a page says why it links, and the log does not say its title twice', () {
    expect(linkContext('Erstens.\n- Gehört zu [[globex]]. Danach.', 'globex'), 'Gehört zu globex');
    expect(logDetail('ergänzt: Globex', 'Globex'), '');
    expect(logDetail('ergänzt: Zahlungsziel', 'Globex'), 'Zahlungsziel');
  });

  test('the graph holds every page inside its frame and drops dead links', () {
    final pages = [
      for (final (slug, links) in [
        ('a', ['b', 'weg']),
        ('b', ['a']),
        ('c', <String>[]),
      ])
        WikiPage.fromJson({'slug': slug, 'links': links}),
    ];
    final g = wikiGraph(pages);
    expect(g.edges, [(0, 1), (1, 0)]);
    expect(g.nodes.every((n) => n.at.x > 0 && n.at.x < 1 && n.at.y > 0 && n.at.y < 1), isTrue);
    expect(wikiDegrees(pages), {'a': 3, 'b': 3, 'c': 0});
  });

  test('a table keeps separators and quotes inside a field', () {
    expect(csvRows('a,b\n"1,5","sagt ""ja"""\n'), [
      ['a', 'b'],
      ['1,5', 'sagt "ja"'],
    ]);
    expect(csvRows(''), isEmpty);
  });

  test('the names of the actions come out of the prompt', () {
    expect(actionNames('Nutze ticket_search {"q":1} und (ticket_reply {"id":2}), ticket_search {'), [
      'ticket_search',
      'ticket_reply',
    ]);
  });

  testWidgets('the tabs follow what the seat may see', (tester) async {
    List<String> tabs() => [
      for (final t in AgentPanelTab.values)
        if (find.byKey(ValueKey('panel-tab:${t.name}')).evaluate().isNotEmpty) t.name,
    ];
    await _pump(tester, _api(), AgentPanelTab.profile);
    expect(tabs(), ['profile', 'tasks', 'browser', 'files', 'activity']);
    await tester.pumpWidget(const SizedBox());

    // A member may look at the work, not into the workplace.
    await _pump(tester, _api(access: 'view'), AgentPanelTab.files, role: 'member');
    expect(tabs(), ['profile', 'tasks', 'browser', 'activity']);
    await tester.pumpWidget(const SizedBox());

    await _pump(tester, _api(access: 'meta'), AgentPanelTab.activity, role: 'member');
    expect(tabs(), ['profile']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('what is put off stands by itself, can be moved and started now (#956)', (tester) async {
    final sent = <(String, Object?)>[];
    await _pump(tester, _api(sent: sent), AgentPanelTab.tasks);
    expect(find.text('Wiedervorlage'), findsOneWidget);
    expect(find.textContaining('kommt wieder'), findsOneWidget);
    expect(find.textContaining('für Bo Berg'), findsOneWidget, reason: 'whom the work is for (#962)');
    await _tap(tester, 'task:t5');
    await _tap(tester, 'task-move:t5');
    expect(find.byType(DatePickerDialog), findsOneWidget);
    await tester.tap(find.text('OK'));
    await _settle(tester);
    expect(find.byType(TimePickerDialog), findsOneWidget);
    await tester.tap(find.text('OK'));
    await _settle(tester);
    await _tap(tester, 'task:t5');
    await _tap(tester, 'task-now:t5');
    expect([for (final s in sent) s.$1], ['POST /tasks/t5/put-off', 'POST /tasks/t5/put-off']);
    final until = DateTime.parse((sent.first.$2! as Map)['until'] as String);
    expect(until.difference(DateTime.now()).inHours, inInclusiveRange(46, 48));
    expect(sent.last.$2, {'until': null});
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('what the agent repeats stands by itself, runs now and ends (#957)', (tester) async {
    final sent = <(String, Object?)>[];
    await _pump(tester, _api(sent: sent), AgentPanelTab.tasks);
    expect(find.text('Regelmäßig'), findsOneWidget);
    expect(find.textContaining('Mo, Do um 09:00'), findsOneWidget);
    expect(find.textContaining('alle 2 h'), findsOneWidget);
    // From a conversation this person is not in: that it repeats, not what.
    expect(find.text('Aufgabe aus einem Gespräch'), findsOneWidget);
    await _tap(tester, 'routine-run:r2');
    expect(sent, isEmpty, reason: 'its last run is still open');
    await _tap(tester, 'routine-run:r1');
    await _tap(tester, 'routine-end:r1');
    expect(find.textContaining('„Zahlen schicken“ beenden?'), findsOneWidget);
    await _tap(tester, 'confirm-yes');
    expect([for (final s in sent) s.$1], ['POST /agents/a1/routines/r1/run', 'DELETE /agents/a1/routines/r1']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('discarding a task asks first; a failed one goes back, a finished one away', (tester) async {
    final sent = <(String, Object?)>[];
    await _pump(tester, _api(sent: sent), AgentPanelTab.tasks);

    await _tap(tester, 'task:t2');
    expect(_rich('An den Kunden.'), findsOneWidget);
    expect(find.byKey(const ValueKey('task-archive:t2')), findsNothing);
    await _tap(tester, 'task-discard:t2');
    expect(find.text('Aufgabe „Mahnung schreiben“ verwerfen?'), findsOneWidget);
    await tester.tap(find.text('Abbrechen'));
    await _settle(tester);
    expect(sent, isEmpty);
    await _tap(tester, 'task-discard:t2');
    await _tap(tester, 'confirm-yes');

    await _tap(tester, 'task:t3');
    expect(find.text('Kein Zugang'), findsOneWidget);
    await _tap(tester, 'task-retry:t3');
    await _tap(tester, 'task:t4');
    expect(find.byKey(const ValueKey('task-retry:t4')), findsNothing);
    await _tap(tester, 'task-archive:t4');
    expect([for (final s in sent) s.$1], ['POST /tasks/t2/cancel', 'POST /tasks/t3/retry', 'POST /tasks/t4/archive']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('who may only look sees the task and its recording, and changes nothing', (tester) async {
    final read = <String>[];
    final tab = await _pump(
      tester,
      _api(access: 'view', read: read),
      AgentPanelTab.tasks,
      role: 'member',
    );
    await _tap(tester, 'task:t4');
    expect(find.byKey(const ValueKey('task-archive:t4')), findsNothing);
    await _tap(tester, 'task-recording:t4');
    expect(tab.value, AgentPanelTab.activity);
    expect(read, contains('/agents/a1/recording?task_id=t4'));
    expect(find.text('Aufgabe: Beleg ablegen'), findsOneWidget);
    await _tap(tester, 'recording-all');
    expect(find.text('Aufgabe: Beleg ablegen'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the activity reads as a story or as the events, and beside it stands the record', (tester) async {
    await _pump(tester, _api(), AgentPanelTab.activity);
    expect(_rich('Ich lege den Beleg ab.'), findsOneWidget);
    expect(find.text('verschoben'), findsNothing);
    await tester.tap(find.text('Bash'));
    await _settle(tester);
    expect(find.text('verschoben'), findsOneWidget);

    await _tap(tester, 'recording:raw');
    expect(find.text('runtime · assistant'), findsNWidgets(2));

    await _tap(tester, 'activity:record');
    expect(_rich('Arbeitet sorgfältig.'), findsOneWidget);
    expect(find.text('Am Turn-Limit'), findsOneWidget);
    expect(find.text('zammad.reply'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('files: into a folder, a table as a table, a text changed and saved', (tester) async {
    final sent = <(String, Object?)>[];
    await _pump(tester, _api(sent: sent), AgentPanelTab.files);
    expect(find.textContaining('90 %'), findsOneWidget);
    await _tap(tester, 'entry:berichte');
    await _tap(tester, 'entry:berichte/zahlen.csv');
    expect(find.byType(DataTable), findsOneWidget);
    expect(find.text('1,5'), findsOneWidget);
    await _tap(tester, 'file-source');
    expect(find.byType(DataTable), findsNothing);
    await _tap(tester, 'sheet-back');
    await _tap(tester, 'crumb:');

    await _tap(tester, 'entry:notiz.txt');
    expect(find.byKey(const ValueKey('sheet-save')), findsNothing, reason: 'nothing to save yet');
    await tester.enterText(find.byKey(const ValueKey('file-text')), 'Hallo Welt');
    await tester.pump();
    await _tap(tester, 'sheet-save');
    expect(sent.single.$1, 'PUT /agents/a1/files/content');
    expect(sent.single.$2, {'path': 'notiz.txt', 'content': 'Hallo Welt'});
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a new folder is made where one is; a name with a slash is refused; deleting asks', (tester) async {
    final sent = <(String, Object?)>[];
    await _pump(tester, _api(sent: sent), AgentPanelTab.files);
    await _tap(tester, 'entry:berichte');
    await _tap(tester, 'files-folder');
    await tester.enterText(find.byKey(const ValueKey('ask-text')), 'a/b');
    await tester.pump();
    expect(tester.widget<TextButton>(find.byKey(const ValueKey('ask-ok'))).onPressed, isNull);
    await tester.enterText(find.byKey(const ValueKey('ask-text')), 'mai');
    await tester.pump();
    await _tap(tester, 'ask-ok');
    expect(sent.single.$2, {'path': 'berichte/mai'});

    await _tap(tester, 'entry-menu:berichte/zahlen.csv');
    await tester.tap(find.text('Löschen'));
    await _settle(tester);
    expect(sent, hasLength(1));
    await _tap(tester, 'confirm-yes');
    expect(sent.last.$1, 'DELETE /agents/a1/files?path=berichte/zahlen.csv');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the security role looks into the workplace and changes nothing there', (tester) async {
    await _pump(tester, _api(access: 'view'), AgentPanelTab.files, role: 'security');
    expect(find.byKey(const ValueKey('entry:notiz.txt')), findsOneWidget);
    expect(find.byKey(const ValueKey('files-upload')), findsNothing);
    await _tap(tester, 'entry:notiz.txt');
    expect(find.byKey(const ValueKey('file-text')), findsNothing);
    expect(find.text('Hallo'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('memory: a page opens, its links lead on, and a dead one does not', (tester) async {
    await _pump(tester, _api(), AgentPanelTab.memory);
    expect(find.text('Kunden'), findsOneWidget);
    await _tap(tester, 'page:globex');
    expect(find.text('Seite existiert noch nicht'), findsOneWidget);
    await tester.tap(find.text('ada-keller'));
    await _settle(tester);
    expect(_rich('Leitet den Einkauf.'), findsOneWidget);
    expect(find.text('Ansprechpartner ist ada-keller, siehe verschwunden'), findsOneWidget, reason: 'the backlink');
    await _tap(tester, 'sheet-back');

    // A finding narrows the list to its pages.
    await _tap(tester, 'quality:dead_link');
    expect(find.byKey(const ValueKey('page:globex')), findsOneWidget);
    expect(find.byKey(const ValueKey('page:ada-keller')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('memory: search, something to remember, a page forgotten, a dream taken back', (tester) async {
    final sent = <(String, Object?)>[];
    await _pump(tester, _api(sent: sent), AgentPanelTab.memory);
    await tester.enterText(find.byType(TextField).first, 'globex');
    await tester.pump(const Duration(milliseconds: 300));
    await _settle(tester);
    expect(find.text('Treffer'), findsOneWidget);
    expect(find.byKey(const ValueKey('page:ada-keller')), findsNothing);
    await tester.enterText(find.byType(TextField).first, '');
    await _settle(tester);

    await _tap(tester, 'memory-add');
    await tester.enterText(find.byKey(const ValueKey('memory-text')), 'Wird geduzt.');
    await tester.pump();
    await _tap(tester, 'sheet-save');
    expect(sent.last.$1, 'POST /agents/a1/memories');
    expect(sent.last.$2, {'content': 'Wird geduzt.', 'title': '', 'type': ''});

    await _tap(tester, 'page:globex');
    await _tap(tester, 'page-forget');
    await _tap(tester, 'confirm-yes');
    expect(sent.last.$1, 'DELETE /memories/p1');

    await _tap(tester, 'memory:log');
    expect(find.textContaining('bearbeitet'), findsOneWidget);
    await _tap(tester, 'memory:dreams');
    expect(find.text('1 Titel umbenannt'), findsOneWidget);
    await _tap(tester, 'dream:d1');
    await _tap(tester, 'dream-undo:x1');
    expect(sent.last.$1, 'POST /dream-actions/x1/undo');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('tools: actions from the prompt; an MCP server narrowed; a skill saved whole', (tester) async {
    final sent = <(String, Object?)>[];
    await _pump(tester, _api(sent: sent), AgentPanelTab.tools);
    expect(find.text('ticket_search'), findsOneWidget);
    // Off for the organisation: said, and where to set it up; no button (#882).
    expect(find.text('Jira'), findsOneWidget);
    expect(find.byKey(const ValueKey('set-up:jira')), findsOneWidget);
    expect(find.byKey(const ValueKey('connect:jira')), findsNothing);

    // One that is on is connected here: scopes, the line, the stored key.
    await _tap(tester, 'connect:gitlab');
    await _tap(tester, 'scope:write');
    await _tap(tester, 'connect-save');
    final puts = [
      for (final s in sent)
        if (s.$1.startsWith('PUT')) s,
    ];
    expect([for (final p in puts) p.$1], ['PUT /agents/a1/config', 'PUT /secrets/gitlab_token/agents/a1']);
    expect((puts.first.$2! as Map)['files'], {
      'SOUL.md': 'Bea',
      'ACCESS.md': '- system: zammad scope: read\n- system: gitlab scope: read\n',
    });

    await _tap(tester, 'tools:mcp');
    expect(find.text('alle erlaubt'), findsOneWidget);
    await _tap(tester, 'mcp-tool:websuche:fetch');
    await _tap(tester, 'sheet-save');
    expect(sent.last.$1, 'PUT /agents/a1/tools/websuche');
    expect(sent.last.$2, {
      'tools': ['search'],
    });

    await _tap(tester, 'tools:skills');
    await _tap(tester, 'skill-edit:s1');
    await tester.enterText(find.byKey(const ValueKey('skill-text')), 'Bestimmt bleiben.');
    await tester.pump();
    await _tap(tester, 'sheet-save');
    final (route, body) = sent.last;
    expect(route, 'PUT /skills/s1');
    expect((body! as Map)['license'], 'MIT');
    expect((body as Map)['files'], [
      {'path': 'SKILL.md', 'content': 'Bestimmt bleiben.'},
      {'path': 'vorlage.txt', 'content': 'Sehr geehrte'},
      {'path': 'logo.png', 'content': 'AAAA', 'encoding': 'base64'},
    ], reason: 'what was not touched goes back as it came');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a skill: its files changed, added and removed, the name stands', (tester) async {
    final sent = <(String, Object?)>[];
    await _pump(tester, _api(sent: sent), AgentPanelTab.tools);
    await _tap(tester, 'tools:skills');
    await _tap(tester, 'skill-edit:s1');
    expect(tester.widget<TextField>(find.byKey(const ValueKey('skill-name'))).enabled, isFalse);
    expect(find.byKey(const ValueKey('skill-file-remove:SKILL.md')), findsNothing);
    expect(find.byKey(const ValueKey('skill-file:logo.png')), findsNothing, reason: 'no text, nothing to edit');
    expect(find.textContaining('3 B'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('skill-file:vorlage.txt')), 'Guten Tag');
    await _tap(tester, 'skill-file-remove:logo.png');
    await _tap(tester, 'skill-file-add');
    await tester.enterText(find.byKey(const ValueKey('ask-text')), 'vorlage.txt');
    await tester.pump();
    expect(tester.widget<TextButton>(find.byKey(const ValueKey('ask-ok'))).onPressed, isNull, reason: 'taken');
    await tester.enterText(find.byKey(const ValueKey('ask-text')), 'refs/fristen.md');
    await tester.pump();
    await _tap(tester, 'ask-ok');
    await tester.enterText(find.byKey(const ValueKey('skill-file:refs/fristen.md')), '14 Tage');
    // Open from the start: the skill has a licence.
    await tester.enterText(find.byKey(const ValueKey('skill-metadata')), 'version: 1.0\nohne\nurl: https://a.example');
    await tester.pump();
    await _tap(tester, 'sheet-save');
    final body = sent.last.$2! as Map;
    expect(body['files'], [
      {'path': 'SKILL.md', 'content': 'Freundlich bleiben.'},
      {'path': 'vorlage.txt', 'content': 'Guten Tag'},
      {'path': 'refs/fristen.md', 'content': '14 Tage'},
    ]);
    expect(body['metadata'], {'version': '1.0', 'url': 'https://a.example'});
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('skills from a ZIP file: checked first, then what is ticked', (tester) async {
    final before = pickArchive;
    addTearDown(() => pickArchive = before);
    pickArchive = () async => (name: 'skills.zip', bytes: Uint8List.fromList([80, 75]));
    final sent = <(String, Object?)>[];
    await _pump(tester, _api(sent: sent), AgentPanelTab.tools);
    await _tap(tester, 'tools:skills');
    await _tap(tester, 'skill-import');
    await _tap(tester, 'skill-from:file');
    await _tap(tester, 'skill-zip');
    expect(find.textContaining('skills.zip'), findsOneWidget);
    await _tap(tester, 'sheet-save');
    expect(sent.last.$1, 'POST /agents/a1/skills/import?dry_run=1&replace=0');
    expect(sent.last.$2, [80, 75]);
    expect(find.text('invalid skill name'), findsOneWidget);
    expect(find.textContaining('.DS_Store'), findsOneWidget);
    await _tap(tester, 'sheet-save');
    expect(sent.last.$1, 'POST /agents/a1/skills/import?dry_run=0&replace=0&names=bericht');
    expect(find.text('1 Skill importiert.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a PDF: its pages, one full screen; one the system refuses is offered for saving', (tester) async {
    final calls = <String>[];
    var refuse = false;
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(PdfDoc.channel, (call) async {
      calls.add(call.method);
      return switch (call.method) {
        'open' when refuse => throw PlatformException(code: 'unsupported'),
        'open' => {
          'id': 1,
          'pages': [595.0, 842.0, 842.0, 595.0],
        },
        'page' => png,
        _ => null,
      };
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(PdfDoc.channel, null));
    for (refuse in [false, true]) {
      await _pump(tester, _api(), AgentPanelTab.files);
      await _tap(tester, 'entry:angebot.pdf');
      if (refuse) {
        expect(find.byType(PdfPage), findsNothing);
        expect(find.byKey(const ValueKey('file-download')), findsOneWidget);
        expect(find.textContaining('Binärdatei'), findsOneWidget);
      } else {
        expect(find.byType(PdfPage), findsNWidgets(2));
        expect(tester.getSize(find.byType(PdfPage).last).aspectRatio, closeTo(842 / 595, 0.01));
        await _tap(tester, 'pdf-page:0');
        expect(find.byType(InteractiveViewer), findsOneWidget);
        await tester.tap(find.byType(CloseButton));
        await _settle(tester);
        await _tap(tester, 'sheet-back');
        expect(calls.last, 'close');
      }
      await tester.pumpWidget(const SizedBox());
    }
  });

  // The iPhone Duo's displays and the edges the system keeps on them, as the
  // simulator gives them: outer, inner on its side, inner upright.
  const duo = [
    (Size(466, 678), FakeViewPadding(right: 84, bottom: 34)),
    (Size(951, 669), FakeViewPadding(right: 84, bottom: 34)),
    (Size(669, 951), FakeViewPadding(top: 82, bottom: 34)),
  ];
  for (final (size, edges) in duo) {
    testWidgets('every tab fits the iPhone Duo at ${size.width.toInt()} x ${size.height.toInt()}', (tester) async {
      final tab = await _pump(tester, _api(), AgentPanelTab.profile);
      tester.view.physicalSize = size;
      tester.view.padding = edges;
      tester.view.viewPadding = edges;
      for (final t in AgentPanelTab.values) {
        tab.value = t;
        await _settle(tester);
        expect(tester.takeException(), isNull, reason: t.name);
        // The open capsule and the content keep clear of the edge the system
        // takes at the side.
        // Memory and tools belong to the profile, the terminal to the
        // technical level.
        final own = find.byKey(ValueKey('panel-tab:${t.name}'));
        final capsule = tester.getRect(
          own.evaluate().isNotEmpty ? own : find.byKey(const ValueKey('panel-tab:profile')),
        );
        expect(capsule.left, greaterThanOrEqualTo(0), reason: t.name);
        expect(capsule.right, lessThanOrEqualTo(size.width - edges.right), reason: t.name);
        final page = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;
        final list = tester.getRect(page);
        expect(list.right, lessThanOrEqualTo(size.width - edges.right), reason: t.name);
        // The last line comes to rest above the home indicator.
        final scroll = tester.state<ScrollableState>(page);
        scroll.position.jumpTo(scroll.position.maxScrollExtent);
        await _settle(tester);
        expect(tester.takeException(), isNull, reason: '${t.name}, at its end');
      }
      await tester.pumpWidget(const SizedBox());
    });
  }
}
