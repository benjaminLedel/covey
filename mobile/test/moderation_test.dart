import 'dart:convert';

import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/screens/thread.dart';
import 'package:covey_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';

/// Reporting a message and blocking a person (#1033).
http.Response _json(Object body, [int status = 200]) =>
    http.Response.bytes(utf8.encode(jsonEncode(body)), status, headers: {'content-type': 'application/json'});

Future<Widget> _app(Widget home) async {
  final strings = await Strings.load(const Locale('de'));
  return MaterialApp(
    theme: coveyTheme(Brightness.light),
    builder: (context, child) => StringsScope(strings: strings, child: child!),
    home: home,
  );
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    for (var j = 0; j < 4; j++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }
}

final _me = Me.fromJson({
  'ID': 'me',
  'Email': 'ada@example.org',
  'DisplayName': 'Ada',
  'TeamSurface': true,
  'CanWrite': true,
});

Map<String, Object?> _member(String id, String name) => {'kind': 'human', 'id': id, 'name': name, 'role': 'member'};

final _direct = {
  'id': 'c1',
  'kind': 'direct',
  'members': [_member('me', 'Ada'), _member('bob', 'Bob')],
};

/// An instance with one person, Bob, who wrote one line.
class _Instance {
  _Instance({this.knows = true});

  final bool knows;
  final blocked = <String>{};
  Map<String, dynamic>? report;

  late final api = CoveyApi(
    Uri.parse('https://c.example'),
    'k',
    client: MockClient((req) async {
      final p = req.url.path;
      if (p.contains('/blocks') && !knows) return http.Response('404 page not found', 404);
      if (p.endsWith('/blocks')) {
        return _json({
          'blocked': [...blocked],
        });
      }
      if (p.endsWith('/blocks/bob')) {
        req.method == 'PUT' ? blocked.add('bob') : blocked.remove('bob');
        return http.Response('', 204);
      }
      if (p.endsWith('/report')) {
        report = {'path': p, ...jsonDecode(req.body) as Map<String, dynamic>};
        if (report!['block'] == true) blocked.add('bob');
        return _json({'id': 'r1'}, 201);
      }
      if (p.endsWith('/conversations/c1')) return _json(_direct);
      if (p.endsWith('/conversations/c1/messages')) {
        final hidden = blocked.contains('bob');
        return _json({
          'messages': [
            if (req.url.queryParameters['after'] == null) ...[
              _line('m0', 'me', 'Ada', 'Hallo Bob', false),
              _line('m1', 'bob', 'Bob', hidden ? '' : 'Etwas Unfreundliches', hidden),
            ],
          ],
          'more': false,
          'pending': false,
        });
      }
      if (p.endsWith('/agents/a1/thread')) {
        return _json({
          'conversation_id': 'c9',
          'pending': false,
          'entries': [
            {
              'kind': 'answer',
              'id': 't1',
              'message_id': 'm9',
              'task_id': 't1',
              'task_title': '',
              'task_state': 'done',
              'author': 'agent',
              'text': 'Eine Antwort',
              'at': '2026-03-02T10:00:00Z',
            },
          ],
        });
      }
      return http.Response('', 404);
    }),
  );

  static Map<String, Object?> _line(String id, String by, String name, String text, bool hidden) => {
    'id': id,
    'conversation_id': 'c1',
    'author_kind': 'human',
    'author_id': by,
    'author_name': name,
    'text': text,
    'kind': 'text',
    'created_at': '2026-03-02T10:0${id[1]}:00Z',
    if (hidden) 'blocked': true,
  };

  Widget direct() => ThreadScreen.conversation(api: api, me: _me, conversation: Conversation.fromJson(_direct));
}

Future<void> _open(WidgetTester tester, Widget screen) async {
  await tester.pumpWidget(await tester.runAsync(() => _app(screen)) as Widget);
  await _settle(tester);
}

void main() {
  setUpAll(() => initializeDateFormatting());

  testWidgets('an answer of an agent is reported by its message, with a reason', (tester) async {
    final i = _Instance();
    await _open(tester, ThreadScreen(api: i.api, agentId: 'a1', agentName: 'Bea', me: _me));
    await tester.tap(find.byKey(const ValueKey('report:m9')));
    await _settle(tester);
    expect(find.byKey(const ValueKey('report-block')), findsNothing, reason: 'an agent is stopped, not blocked');
    await tester.tap(find.byKey(const ValueKey('report-send')));
    await _settle(tester);
    expect(i.report, isNull, reason: 'not without a reason');
    await tester.tap(find.byKey(const ValueKey('report-dangerous')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('report-send')));
    await _settle(tester);
    expect(i.report, {
      'path': '/api/v1/conversations/c9/messages/m9/report',
      'reason': 'dangerous',
      'note': '',
      'block': false,
    });
    expect(find.text('Danke für deine Meldung'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('report-close')));
    await _settle(tester);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('reporting and blocking in one step hides the person, and it can be undone', (tester) async {
    final i = _Instance();
    await _open(tester, i.direct());
    expect(find.text('Etwas Unfreundliches'), findsOneWidget);
    expect(find.byKey(const ValueKey('report:m0')), findsNothing, reason: 'not one’s own');
    await tester.tap(find.byKey(const ValueKey('report:m1')));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('report-offensive')));
    await tester.ensureVisible(find.byKey(const ValueKey('report-block')));
    await tester.tap(find.byKey(const ValueKey('report-block')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('report-send')));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('report-close')));
    await _settle(tester);
    expect(find.text('Etwas Unfreundliches'), findsNothing);
    expect(find.text('Du hast Bob blockiert. Ihr könnt euch hier nicht schreiben.'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.byKey(const ValueKey('unblock')).last);
    await _settle(tester);
    expect(find.text('Etwas Unfreundliches'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a person is blocked from the head of the conversation', (tester) async {
    final i = _Instance();
    await _open(tester, i.direct());
    await tester.tap(find.byKey(const ValueKey('person-menu')));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('block')));
    await _settle(tester);
    expect(i.blocked, {'bob'});
    expect(find.byType(TextField), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an instance from before offers neither', (tester) async {
    await _open(tester, _Instance(knows: false).direct());
    expect(find.text('Etwas Unfreundliches'), findsOneWidget);
    expect(find.byKey(const ValueKey('report:m1')), findsNothing);
    expect(find.byKey(const ValueKey('person-menu')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
