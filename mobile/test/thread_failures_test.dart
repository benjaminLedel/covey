import 'dart:async';

import 'package:covey_mobile/drafts.dart';
import 'package:covey_mobile/level.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/screens/thread.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'fake_instance.dart';

// A conversation when things do not go through: a message refused, no
// connection, an answer nobody waited for, and what was typed meanwhile.

FakeInstance _instance() => FakeInstance({
  '/agents/a1/thread': {
    'pending': false,
    'entries': [
      {'kind': 'message', 'id': 'm1', 'author': 'chat:ada@example.org', 'text': 'Hallo', 'at': '2026-03-02T09:00:00Z'},
      {
        'kind': 'question',
        'id': 'q1',
        'task_id': 't1',
        'task_title': 'Rechnung',
        'author': 'agent',
        'text': 'Darf ich antworten?',
        'task_state': 'blocked',
        'at': '2026-03-02T09:30:00Z',
      },
    ],
  },
  '/inbox': {'items': [], 'pending': 0},
});

void main() {
  setUpAll(initializeDateFormatting);
  setUp(() {
    Drafts.instance.clear(Drafts.agent('a1'));
    LevelPref.level.value = Level.simple;
  });
  tearDown(() => LevelPref.level.value = Level.standard);

  final field = find.byType(TextField);
  final send = find.byTooltip('Senden');
  String typed(WidgetTester tester) => tester.widget<TextField>(field).controller!.text;

  /// Until the message at the lower edge has left the composer free again.
  Future<void> snackGone(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
  }

  Future<void> open(WidgetTester tester, FakeInstance on) =>
      show(tester, ThreadScreen(api: on.api, agentId: 'a1', agentName: 'Bea', me: seat()));

  for (final (what, refusal, words) in [
    ('no connection', (0, 'Netzwerk nicht erreichbar'), 'Netzwerk nicht erreichbar'),
    ('a role that may only read', (403, 'forbidden'), 'Deine Rolle darf mitlesen, aber nicht schreiben.'),
    ('the team surface switched off', (403, 'team surface is off'), 'Schreiben ist noch nicht freigeschaltet'),
    ('a reason of the server', (409, 'Bea ist gestoppt'), 'Bea ist gestoppt'),
  ]) {
    testWidgets('$what: the message is not lost, and the reason is said', (tester) async {
      final on = _instance()..fail['POST /agents/a1/messages'] = refusal;
      await open(tester, on);
      await tester.enterText(field, 'Bitte prüfen');
      await tapOn(tester, send);
      expect(find.textContaining(words), findsOneWidget);
      expect(typed(tester), 'Bitte prüfen');
      on.fail.clear();
      await snackGone(tester);
      await tapOn(tester, send);
      expect(on.writes.last, wrote('POST /agents/a1/messages', {'text': 'Bitte prüfen'}));
      expect(typed(tester), isEmpty);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('pressed twice, a message goes once', (tester) async {
    final on = _instance();
    final hold = on.hold = Completer<void>();
    await open(tester, on);
    await tester.enterText(field, 'Bitte prüfen');
    await tapOn(tester, send);
    await tester.tap(send, warnIfMissed: false);
    await settle(tester);
    hold.complete();
    await settle(tester);
    expect(on.writes.where((w) => w.$1.endsWith('/messages')), hasLength(1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('what is typed while a message is on its way stays', (tester) async {
    final on = _instance();
    final hold = on.hold = Completer<void>();
    await open(tester, on);
    await tester.enterText(field, 'Bitte prüfen');
    await tapOn(tester, send);
    await tester.enterText(field, 'Und noch etwas');
    hold.complete();
    await settle(tester);
    expect(typed(tester), 'Und noch etwas');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('left while a message is on its way, it does not come back as a draft', (tester) async {
    final on = _instance();
    final hold = on.hold = Completer<void>();
    await open(tester, on);
    await tester.enterText(field, 'Bitte prüfen');
    await tapOn(tester, send);
    await tester.pumpWidget(const SizedBox());
    hold.complete();
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(Drafts.instance.read(Drafts.agent('a1')), isEmpty);
  });

  testWidgets('typed on behind a message on its way, only the rest stays', (tester) async {
    final on = _instance();
    final hold = on.hold = Completer<void>();
    await open(tester, on);
    await tester.enterText(field, 'Bitte prüfen');
    await tapOn(tester, send);
    await tester.enterText(field, 'Bitte prüfen Und noch etwas');
    hold.complete();
    await settle(tester);
    expect(typed(tester), 'Und noch etwas');
    expect(Drafts.instance.read(Drafts.agent('a1')), 'Und noch etwas');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('left while a message is on its way that is then refused, it is a draft again', (tester) async {
    final on = _instance();
    final hold = on.hold = Completer<void>();
    await open(tester, on);
    await tester.enterText(field, 'Bitte prüfen');
    await tapOn(tester, send);
    on.fail['POST /agents/a1/messages'] = (500, 'kaputt');
    await tester.pumpWidget(const SizedBox());
    expect(Drafts.instance.read(Drafts.agent('a1')), isEmpty, reason: 'it is on its way');
    hold.complete();
    await settle(tester);
    expect(Drafts.instance.read(Drafts.agent('a1')), 'Bitte prüfen');
  });

  testWidgets('an answer nobody waited for is noted, not failed', (tester) async {
    final on = _instance();
    await open(tester, on);
    await tapOn(tester, find.widgetWithText(FilledButton, 'Antworten'));
    await tester.enterText(field, 'Ja');
    await tapOn(tester, find.byTooltip('Antworten'));
    expect(
      on.writes.where((w) => w.$1.startsWith('POST /tasks')).single,
      wrote('POST /tasks/t1/reply', {'text': 'Ja'}),
    );
    expect(find.textContaining('Niemand hat darauf gewartet'), findsOneWidget);
    expect(typed(tester), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a refused answer stays an answer to that question', (tester) async {
    final on = _instance()..fail['POST /tasks/t1/reply'] = (500, 'Die Datenbank antwortet nicht');
    await open(tester, on);
    await tapOn(tester, find.widgetWithText(FilledButton, 'Antworten'));
    await tester.enterText(field, 'Ja');
    await tapOn(tester, find.byTooltip('Antworten'));
    expect(find.text('Antwort auf: Rechnung'), findsOneWidget);
    expect(typed(tester), 'Ja');
    // Given up, the text is a message again.
    await snackGone(tester);
    await tapOn(tester, find.byTooltip('Abbrechen'));
    expect(find.text('Antwort auf: Rechnung'), findsNothing);
    await tapOn(tester, send);
    expect(on.writes.last.$1, 'POST /agents/a1/messages');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a conversation that does not load says so, and what was read stays when the net goes', (tester) async {
    final on = _instance()..fail['GET /agents/a1/thread'] = (0, 'kein Netz');
    await open(tester, on);
    expect(find.textContaining('Konnte nicht laden'), findsOneWidget);
    on.fail.clear();
    await tester.pump(const Duration(seconds: 61));
    await settle(tester);
    expect(find.textContaining('Konnte nicht laden'), findsNothing);
    expect(find.text('Darf ich antworten?'), findsOneWidget);
    on.fail['GET /agents/a1/thread'] = (0, 'kein Netz');
    await tester.pump(const Duration(seconds: 61));
    await settle(tester);
    expect(find.textContaining('Konnte nicht laden'), findsOneWidget);
    expect(find.text('Darf ich antworten?'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a conversation is read back page by page', (tester) async {
    Map<String, Object?> line(int n) => {
      'id': 'm$n',
      'conversation_id': 'c1',
      'author_kind': 'human',
      'author_id': 'h2',
      'author_name': 'Jonas',
      'text': 'Zeile $n',
      'created_at': '2026-03-02T09:0$n:00Z',
    };
    const conv = {
      'id': 'c1',
      'kind': 'direct',
      'members': [
        {'kind': 'human', 'id': 'h1', 'name': 'Ada'},
        {'kind': 'human', 'id': 'h2', 'name': 'Jonas'},
      ],
    };
    final before = Uri(queryParameters: {'before': '2026-03-02T09:03:00.000Z', 'before_id': 'm3'}).query;
    final on = FakeInstance({
      '/conversations/c1': conv,
      '/conversations/c1/messages': {
        'messages': [line(3), line(4)],
        'more': true,
        'pending': false,
      },
      '/conversations/c1/messages?$before': {
        'messages': [line(1), line(2)],
        'more': false,
        'pending': false,
      },
    });
    await show(tester, ThreadScreen.conversation(api: on.api, conversation: Conversation.fromJson(conv), me: seat()));
    expect(find.text('Zeile 1'), findsNothing);
    await tapOn(tester, find.text('Ältere Nachrichten zeigen'));
    expect(
      [
        for (final n in [1, 2, 3, 4]) tester.getTopLeft(find.text('Zeile $n')).dy,
      ],
      orderedEquals(
        [
          for (final n in [1, 2, 3, 4]) tester.getTopLeft(find.text('Zeile $n')).dy,
        ]..sort(),
      ),
    );
    expect(find.text('Ältere Nachrichten zeigen'), findsNothing, reason: 'there are none');
    await tester.pumpWidget(const SizedBox());
  });
}
