import 'dart:convert';

import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/level.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/prefs.dart';
import 'package:covey_mobile/screens/thread.dart';
import 'package:covey_mobile/steps.dart';
import 'package:covey_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// What a conversation shows of an agent's steps on each of the three levels
// of detail (#869).

Future<Widget> _app(Widget home) async {
  final strings = await Strings.load(const Locale('de'));
  return MaterialApp(
    theme: coveyTheme(Brightness.light),
    builder: (context, child) => StringsScope(strings: strings, child: child!),
    home: home,
  );
}

http.Response _json(Object body) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

final _me = Me(email: 'a@b.c', displayName: 'Ada', role: 'org_admin', teamSurface: true);

final _thread = {
  'pending': false,
  'entries': [
    {
      'kind': 'message',
      'id': 'm1',
      'task_id': 't1',
      'task_title': 'Rechnung',
      'author': 'chat:a@b.c',
      'text': 'Bitte die Rechnung prüfen',
      'task_state': 'blocked',
    },
    {
      'kind': 'question',
      'id': 'q1',
      'task_id': 't1',
      'task_title': 'Rechnung',
      'author': 'agent',
      'text': 'Darf ich Globex direkt antworten?',
      'task_state': 'blocked',
    },
  ],
};

Map<String, Object?> _event(int id, Map<String, Object?> payload) => {
  'id': id,
  'agent_id': 'a1',
  'task_id': 't1',
  'kind': 'runtime',
  'payload': payload,
};

final _recording = [
  _event(1, {
    'type': 'assistant',
    'message': {
      'content': [
        {
          'type': 'tool_use',
          'id': 'c1',
          'name': 'Bash',
          'input': {'command': 'grep -r 4711 invoices/'},
        },
      ],
    },
  }),
  _event(2, {
    'type': 'user',
    'message': {
      'content': [
        {'type': 'tool_result', 'tool_use_id': 'c1', 'content': 'ok'},
      ],
    },
  }),
  _event(3, {
    'type': 'assistant',
    'message': {
      'content': [
        {
          'type': 'tool_use',
          'id': 'c2',
          'name': 'mcp__zammad__ticket_search',
          'input': {'query': 'Globex'},
        },
      ],
    },
  }),
  _event(4, {
    'type': 'user',
    'message': {
      'content': [
        {'type': 'tool_result', 'tool_use_id': 'c2', 'content': 'no', 'is_error': true},
      ],
    },
  }),
];

CoveyApi _api({List<String>? asked}) => CoveyApi(
  Uri.parse('https://c.example'),
  'k',
  client: MockClient((req) async {
    final p = req.url.path.replaceFirst('/api/v1', '');
    asked?.add('${req.method} $p');
    if (p == '/agents/a1/thread') return _json(_thread);
    if (p == '/agents/a1/recording') return _json(_recording);
    if (p == '/agents/a1/placement') return _json({'runner_name': 'runner-a', 'live': true});
    if (p == '/inbox') return _json({'items': [], 'pending': 0});
    return http.Response('', 404);
  }),
);

Future<void> _pumpThread(WidgetTester tester, CoveyApi api) async {
  await tester.pumpWidget(
    await tester.runAsync(
          () => _app(ThreadScreen(api: api, agentId: 'a1', agentName: 'Bea', agentSlug: 'bea', me: _me)),
        )
        as Widget,
  );
  await _settle(tester);
}

void main() {
  setUp(() => LevelPref.level.value = Level.standard);
  tearDown(() {
    LevelPref.level.value = Level.standard;
    Prefs.instance.inMemory({'tour.team': '1', 'level': 'standard'});
  });

  test('the steps of a run are its tool calls, each joined with its result', () {
    final steps = stepsOf([for (final e in _recording) RecordingEvent.fromJson(e)]);
    expect(steps.map((s) => s.name), ['Bash', 'zammad · ticket_search']);
    expect(steps.first.detail, 'grep -r 4711 invoices/');
    expect(steps.first.pending, isFalse);
    expect(steps.first.failed, isFalse);
    expect(steps.last.failed, isTrue);
  });

  testWidgets('standard: the steps are one line that unfolds, without the commands', (tester) async {
    await _pumpThread(tester, _api());
    expect(find.text('2 Schritte'), findsOneWidget);
    expect(find.text('Bash'), findsNothing, reason: 'folded until tapped');

    await tester.tap(find.text('2 Schritte'));
    await _settle(tester);
    expect(find.text('Bash'), findsOneWidget);
    expect(find.text('zammad · ticket_search'), findsOneWidget);
    expect(find.text('fehlgeschlagen'), findsOneWidget, reason: 'a failed step says so on every level that shows it');
    expect(find.textContaining('grep -r 4711'), findsNothing, reason: 'the command is the technical level');
    expect(find.textContaining('läuft auf'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('technical: the steps stand unfolded with their commands, and the head says where the agent runs', (
    tester,
  ) async {
    LevelPref.level.value = Level.tech;
    await _pumpThread(tester, _api());
    expect(find.text('Bash'), findsOneWidget);
    expect(find.textContaining('grep -r 4711'), findsOneWidget);
    expect(find.textContaining('läuft auf runner-a'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('simple: no steps and no recording read — the question and its answer button stay', (tester) async {
    LevelPref.level.value = Level.simple;
    final asked = <String>[];
    await _pumpThread(tester, _api(asked: asked));
    expect(find.text('2 Schritte'), findsNothing);
    expect(asked, isNot(contains('GET /agents/a1/recording')));
    expect(asked, isNot(contains('GET /agents/a1/placement')));
    // A level hides detail, never what the person is asked to do.
    expect(find.text('Darf ich Globex direkt antworten?'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Antworten'), findsOneWidget);

    // Choosing more shows more, without leaving the conversation.
    LevelPref.level.value = Level.standard;
    await _settle(tester);
    expect(find.text('2 Schritte'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
