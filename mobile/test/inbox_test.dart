import 'dart:convert';

import 'package:covey_mobile/admin/areas.dart';
import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/icons.dart';
import 'package:covey_mobile/live.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/screens/home.dart';
import 'package:covey_mobile/screens/inbox_space.dart';
import 'package:covey_mobile/screens/team_space.dart';
import 'package:covey_mobile/screens/thread.dart';
import 'package:covey_mobile/theme.dart';
import 'package:covey_mobile/ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'places.dart';

// The inbox (#794): everything that waits for the person, grouped by kind
// with a count each and oldest first within a group; decided in place; the
// count on the capsule; the first space when something waits; and the Team
// space without the waiting list.

Future<Widget> _app(Widget home) async {
  await initializeDateFormatting();
  final strings = await Strings.load(const Locale('de'));
  return MaterialApp(
    theme: coveyTheme(Brightness.light),
    builder: (context, child) => StringsScope(strings: strings, child: child!),
    home: home,
  );
}

http.Response _json(Object? body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

const _bea = '11111111-2222-3333-4444-555555555555';
const _cem = '66666666-2222-3333-4444-555555555555';

Me _me([String role = 'org_admin']) =>
    Me(email: 'ada@example.org', displayName: 'Ada', role: role, teamSurface: true, canWrite: true);

Map<String, Object?> _approval(String id, String agentId, String name, String action, String at) => {
  'type': 'approval',
  'id': id,
  'agent_id': agentId,
  'agent_slug': name.toLowerCase(),
  'agent_name': name,
  'title': action,
  'status': 'pending',
  'pending': true,
  'created_at': at,
  'approval': {
    'id': id,
    'action': action,
    'params': {'ticket': 7},
    'status': 'pending',
  },
};

Map<String, Object?> _question(String taskId, String agentId, String name, String title, String text, String at) => {
  'type': 'question',
  'id': taskId,
  'task_id': taskId,
  'agent_id': agentId,
  'agent_slug': name.toLowerCase(),
  'agent_name': name,
  'title': title,
  'status': 'pending',
  'pending': true,
  'created_at': at,
  'question': {'task_id': taskId, 'task_title': title, 'text': text, 'asked_at': at},
};

Map<String, Object?> _proposal() => {
  'type': 'proposal',
  'id': 'it-1',
  'agent_id': _bea,
  'agent_slug': 'bea',
  'agent_name': 'Bea',
  'title': 'Seltener nachsehen',
  'status': 'pending',
  'pending': true,
  'created_at': '2026-10-19T08:00:00Z',
  'item': {
    'id': 'it-1',
    'kind': 'proposal',
    'rationale': 'Die Queue ist nachts leer.',
    'needs_security': false,
    'conflicts': <String>[],
  },
};

Map<String, Object?> _workflow() => {
  'workflow': 'refunds',
  'name': 'Erstattungen',
  'run': 'run-1',
  'case': 'T-42',
  'step': 'Freigabe',
  'question': 'Erstatten?',
  'options': ['ja', 'nein'],
  'since': '2026-10-20T08:00:00Z',
};

Map<String, Object?> _application() => {
  'id': 'a-1',
  'slug': 'dora',
  'display_name': 'Dora',
  'job_title': 'Support',
  'budget_usd': 25,
  'created_at': '2026-10-20T08:00:00Z',
  'accesses': <Object>[],
  'ready': true,
  'missing_secrets': <String>[],
};

Map<String, Object?> _agent(String id, String name) => {
  'id': id,
  'slug': name.toLowerCase(),
  'display_name': name,
  'hired_at': '2026-09-01T00:00:00Z',
  'job_title': 'Support',
  'status': 'sleeping',
};

/// An instance with what waits; the decide routes take the decided entry
/// out of the list, as the server does.
class _Instance {
  _Instance({
    List<Map<String, Object?>>? waiting,
    List<Map<String, Object?>>? workflows,
    List<Map<String, Object?>>? apps,
  }) : waiting = waiting ?? [],
       workflows = workflows ?? [],
       apps = apps ?? [];

  List<Map<String, Object?>> waiting;
  List<Map<String, Object?>> workflows;
  List<Map<String, Object?>> apps;
  final posts = <(String, Map<String, dynamic>)>[];
  var inboxReads = 0;

  /// What POST /tasks/{id}/reply answers with; null answers 200 and takes
  /// the question out, as the server does.
  (int, String)? replyFails;

  CoveyApi api() => CoveyApi(
    Uri.parse('https://c.example'),
    'k',
    client: MockClient((req) async {
      final p = req.url.path;
      if (req.method == 'POST') {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        posts.add((p, body));
        final m = RegExp(r'/approvals/([^/]+)/decide$').firstMatch(p);
        if (m != null) waiting = waiting.where((e) => e['id'] != m[1]).toList();
        final r = RegExp(r'/tasks/([^/]+)/reply$').firstMatch(p);
        final x = RegExp(r'/tasks/([^/]+)/cancel$').firstMatch(p);
        if (x != null) waiting = waiting.where((e) => e['id'] != x[1]).toList();
        if (r != null) {
          final fail = replyFails;
          if (fail != null) return _json({'error': fail.$2}, fail.$1);
          waiting = waiting.where((e) => e['id'] != r[1]).toList();
          return _json({'woken': true, 'note': {}});
        }
        return _json({});
      }
      if (p.endsWith('/auth/me')) {
        return _json({
          'Email': 'a@b.c',
          'DisplayName': 'Ada',
          'Role': 'org_admin',
          'TeamSurface': true,
          'CanWrite': true,
        });
      }
      if (p.endsWith('/inbox')) {
        inboxReads++;
        return _json({'items': waiting, 'pending': waiting.length, 'total': waiting.length});
      }
      if (p.endsWith('/workflows/mine')) return _json(workflows);
      if (p.endsWith('/applications')) return _json(apps);
      if (p.endsWith('/agents')) return _json([_agent(_bea, 'Bea'), _agent(_cem, 'Cem')]);
      if (p.endsWith('/departments')) return _json([]);
      if (p.endsWith('/me/notes')) return _json({'notes': [], 'summarize': false});
      return http.Response('', 404);
    }),
  );
}

/// Everything at once: two approvals (the younger first, as the server's
/// "urgent" order may give them), an agent's question, a workflow approval,
/// an application and an open point.
_Instance _full() => _Instance(
  waiting: [
    _question('t-1', _bea, 'Bea', 'Globex-Rechnung', 'Darf ich Globex 5000 EUR erstatten?', '2026-10-22T08:00:00Z'),
    _approval('ap-2', _cem, 'Cem', 'gitlab.merge', '2026-10-21T08:00:00Z'),
    _approval('ap-1', _bea, 'Bea', 'zammad.reply', '2026-10-20T08:00:00Z'),
    _proposal(),
  ],
  workflows: [_workflow()],
  apps: [_application()],
);

Future<void> _space(WidgetTester tester, _Instance inst, {void Function(String, String)? onOpen}) async {
  tester.view.physicalSize = const Size(800, 3200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    await tester.runAsync(
          () => _app(
            Scaffold(
              body: InboxSpace(
                api: inst.api(),
                me: _me(),
                onOpen: onOpen == null ? null : (id, name, _, _) => onOpen(id, name),
              ),
            ),
          ),
        )
        as Widget,
  );
  await _settle(tester);
}

String _count(WidgetTester tester, InboxGroup g) =>
    tester.widget<Text>(find.byKey(ValueKey('inbox-count:${g.name}'))).data!;

double _top(WidgetTester tester, Finder f) => tester.getTopLeft(f).dy;

void main() {
  tearDown(() {
    inboxOpen.value = 0;
    LiveEvents.instance.stop();
  });

  testWidgets('what waits is grouped by kind, with a count each, oldest first', (tester) async {
    await _space(tester, _full());

    final heads = [for (final g in InboxGroup.values) find.byKey(ValueKey('inbox-group:${g.name}'))];
    for (final h in heads) {
      expect(h, findsOneWidget);
    }
    // In the order of the kinds: questions, agents, workflows, applications,
    // open points.
    for (var i = 1; i < heads.length; i++) {
      expect(_top(tester, heads[i - 1]), lessThan(_top(tester, heads[i])));
    }
    expect(find.text('Rückfragen'), findsOneWidget);
    expect(find.text('Kollegen warten auf dich'), findsOneWidget);
    expect(find.text('Freigaben in Abläufen'), findsOneWidget);
    expect(find.text('Neue Kollegen'), findsOneWidget);
    expect(find.text('Verbesserungsvorschläge'), findsOneWidget);
    expect(_count(tester, InboxGroup.questions), '1');
    expect(_count(tester, InboxGroup.agents), '2');
    expect(_count(tester, InboxGroup.workflows), '1');
    expect(_count(tester, InboxGroup.applications), '1');
    expect(_count(tester, InboxGroup.improvements), '1');

    // Oldest first within the group, whatever order the server sent.
    expect(_top(tester, find.text('zammad.reply')), lessThan(_top(tester, find.text('gitlab.merge'))));
    // The cards are the conversation's: the workflow names itself, the
    // application and the open point stand with their own.
    expect(find.text('Erstattungen · T-42'), findsOneWidget);
    expect(find.text('Dora'), findsOneWidget);
    expect(find.text('Seltener nachsehen'), findsOneWidget);

    // The question in full, with the task it is about, above the approvals
    // although it is the youngest: the questions are the first group.
    expect(find.text('Darf ich Globex 5000 EUR erstatten?'), findsOneWidget);
    expect(find.text('Globex-Rechnung'), findsOneWidget);
    expect(_top(tester, find.text('Globex-Rechnung')), lessThan(_top(tester, find.text('zammad.reply'))));

    expect(inboxOpen.value, 6, reason: 'the badge counts everything in the inbox, the questions too');
    expect(find.text('6 warten auf dich'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an approval decided in place leaves the inbox and the count', (tester) async {
    final inst = _full();
    await _space(tester, inst);
    await tester.tap(find.widgetWithText(FilledButton, 'Freigeben').first);
    await _settle(tester);
    expect(inst.posts.single.$1, endsWith('/approvals/ap-1/decide'));
    expect(inst.posts.single.$2, {'approve': true});
    expect(find.text('zammad.reply'), findsNothing, reason: 'decided, the card goes at once');
    expect(_count(tester, InboxGroup.agents), '1');
    expect(inboxOpen.value, 5);

    // A workflow decided here counts no more either.
    await tester.tap(find.text('nein'));
    await _settle(tester);
    expect(inboxOpen.value, 4);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets("the agent's line opens its thread, where an answer is written", (tester) async {
    final opened = <(String, String)>[];
    await _space(tester, _full(), onOpen: (id, name) => opened.add((id, name)));
    await tester.tap(find.text('Cem'));
    await _settle(tester);
    expect(opened, [(_cem, 'Cem')]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a question answered in place is sent and leaves the inbox', (tester) async {
    final inst = _full();
    await _space(tester, inst);
    final field = find.byKey(const ValueKey('question-reply:t-1'));
    await tester.enterText(field, 'Ja, bitte erstatten.');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('question-send:t-1')));
    await _settle(tester);
    expect(inst.posts.single.$1, endsWith('/tasks/t-1/reply'));
    expect(inst.posts.single.$2, {'text': 'Ja, bitte erstatten.'});
    expect(find.text('Darf ich Globex 5000 EUR erstatten?'), findsNothing, reason: 'answered, the card goes at once');
    expect(find.byKey(const ValueKey('inbox-group:questions')), findsNothing);
    expect(inboxOpen.value, 5);

    // The next read confirms it: the server no longer lists the question.
    await tester.pump(const Duration(seconds: 4));
    await _settle(tester);
    expect(find.text('Darf ich Globex 5000 EUR erstatten?'), findsNothing);
    expect(inboxOpen.value, 5);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a long question is cut, and discarded after a confirmation (#891)', (tester) async {
    final long = [for (var i = 0; i < 30; i++) '- Möglichkeit $i'].join('\n');
    final inst = _Instance(
      waiting: [
        _question('t-1', _bea, 'Bea', 'Globex-Rechnung', long, '2026-10-22T08:00:00Z'),
        _question('t-2', _cem, 'Cem', 'Acme', 'Kurz gefragt?', '2026-10-22T09:00:00Z'),
      ],
    );
    await _space(tester, inst);
    // Only the long one offers the rest.
    expect(find.text('Mehr zeigen'), findsOneWidget);
    final card = find.byKey(const ValueKey('question:t-1'));
    final short = tester.getSize(card).height;
    expect(short, lessThan(380));
    await tester.tap(find.text('Mehr zeigen'));
    await _settle(tester);
    expect(tester.getSize(card).height, greaterThan(short + 200));
    await tester.tap(find.text('Weniger zeigen'));
    await _settle(tester);
    expect(tester.getSize(card).height, short);

    await tester.tap(find.byKey(const ValueKey('question-discard:t-1')));
    await _settle(tester);
    expect(find.textContaining('Die Aufgabe endet ohne Antwort'), findsOneWidget);
    await tester.tap(find.text('Abbrechen'));
    await _settle(tester);
    expect(inst.posts, isEmpty);
    await tester.tap(find.byKey(const ValueKey('question-discard:t-1')));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('confirm-yes')));
    await _settle(tester);
    expect(inst.posts.single.$1, endsWith('/tasks/t-1/cancel'));
    expect(card, findsNothing);
    expect(find.text('Kurz gefragt?'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a refused answer stays in place and says why', (tester) async {
    final inst = _Instance(
      waiting: [_question('t-1', _bea, 'Bea', 'Globex-Rechnung', 'Darf ich erstatten?', '2026-10-22T08:00:00Z')],
    )..replyFails = (409, 'the agent is stopped (kill switch) and takes no messages until it is released');
    await _space(tester, inst);
    await tester.enterText(find.byKey(const ValueKey('question-reply:t-1')), 'Ja');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('question-send:t-1')));
    await _settle(tester);
    expect(inst.posts.single.$1, endsWith('/tasks/t-1/reply'));
    expect(find.text('Darf ich erstatten?'), findsOneWidget, reason: 'not answered, the question stays');
    expect(find.textContaining('kill switch'), findsOneWidget);
    expect(inboxOpen.value, 1);

    // A seat the route refuses is told in its own words.
    inst.replyFails = (403, 'forbidden');
    await tester.tap(find.byKey(const ValueKey('question-send:t-1')));
    await _settle(tester);
    expect(find.textContaining('Deine Rolle kann diese Rückfrage nicht beantworten'), findsOneWidget);
    expect(find.text('Darf ich erstatten?'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets("a question's agent line opens the thread with its context", (tester) async {
    final opened = <(String, String)>[];
    await _space(
      tester,
      _Instance(
        waiting: [_question('t-1', _cem, 'Cem', 'Globex-Rechnung', 'Darf ich erstatten?', '2026-10-22T08:00:00Z')],
      ),
      onOpen: (id, name) => opened.add((id, name)),
    );
    await tester.tap(find.text('Cem'));
    await _settle(tester);
    expect(opened, [(_cem, 'Cem')]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an empty inbox says that nothing waits', (tester) async {
    await _space(tester, _Instance());
    expect(find.text('Nichts wartet auf dich.'), findsOneWidget);
    for (final g in InboxGroup.values) {
      expect(find.byKey(ValueKey('inbox-group:${g.name}')), findsNothing);
    }
    expect(inboxOpen.value, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an approval event reads the inbox again', (tester) async {
    final inst = _Instance();
    await _space(tester, inst);
    expect(find.text('Nichts wartet auf dich.'), findsOneWidget);
    final reads = inst.inboxReads;
    inst.waiting = [_approval('ap-1', _bea, 'Bea', 'zammad.reply', '2026-10-20T08:00:00Z')];
    LiveEvents.instance.inject(const LiveEvent('approval', _bea, {}));
    await tester.pump(const Duration(seconds: 1));
    await _settle(tester);
    expect(inst.inboxReads, greaterThan(reads));
    expect(find.text('zammad.reply'), findsOneWidget);
    expect(inboxOpen.value, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the Team space keeps who is there, without the waiting list', (tester) async {
    final inst = _full();
    await tester.pumpWidget(
      await tester.runAsync(
            () => _app(
              Scaffold(
                body: TeamSpace(api: inst.api(), me: _me(), onOpen: (_, _, _, _) {}),
              ),
            ),
          )
          as Widget,
    );
    await _settle(tester);
    expect(find.text('Bea'), findsOneWidget);
    expect(find.text('Cem'), findsOneWidget);
    expect(find.text('Wartet auf dich'), findsNothing, reason: 'the waiting items stand in the inbox');
    expect(find.text('zammad.reply'), findsNothing);
    expect(find.bySemanticsLabel(RegExp('Warten auf dich')), findsWidgets, reason: 'the row says who waits');
    await tester.pumpWidget(const SizedBox());
  });

  group('home', () {
    Future<void> home(WidgetTester tester, _Instance inst) async {
      await tester.pumpWidget(
        await tester.runAsync(() => _app(HomeScreen(api: inst.api(), onDisconnect: () {}))) as Widget,
      );
      await _settle(tester);
    }

    testWidgets('opens on the team: what waits, then who works; the entry carries the count', (tester) async {
      await home(tester, _full());
      final capsule = tester.widget<SpaceCapsule>(find.byType(SpaceCapsule));
      expect([for (final s in capsule.spaces) s.label], ['Team', 'Gespräche', 'Aufgaben', 'Wissen', 'Verwaltung']);
      expect(capsule.selected, 0);
      expect(capsule.badges.take(2), [same(teamCount), same(talksCount)]);
      expect((teamCount.value, talksCount.value, talksCount.waits), (3, 3, true));
      expect(inboxOpen.value, 6);
      expect(find.text('zammad.reply'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('with nothing waiting the team is there at once', (tester) async {
      await home(tester, _Instance());
      expect(tester.widget<SpaceCapsule>(find.byType(SpaceCapsule)).selected, 0);
      expect(find.text('Bea'), findsOneWidget);
      await look(tester, 'list');
      expect(find.text('Bea'), findsOneWidget);
      expect(find.text('Cem'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('on a wide window the places stand in a rail, in their order', (tester) async {
      tester.view.physicalSize = const Size(1000, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await home(tester, _full());
      expect(find.byType(SpaceCapsule), findsNothing);
      final tops = [
        for (final n in ['Team', 'Gespräche', 'Aufgaben', 'Wissen', 'Verwaltung']) _top(tester, find.byTooltip(n)),
      ];
      expect(tops, [...tops]..sort());
      expect(find.text('zammad.reply'), findsOneWidget);
      expect(find.text('3'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
    });
  });

  // The three layouts (#869) and what happens to an open conversation when
  // the window changes width under it: a foldable phone's outer display
  // (466 pt), its inner one (669 pt), a wide window.
  group('layouts', () {
    Future<void> size(WidgetTester tester, double w, double h) async {
      tester.view.physicalSize = Size(w, h);
      tester.view.devicePixelRatio = 1;
      await _settle(tester);
    }

    testWidgets('a conversation keeps its draft from a page to a pane and back', (tester) async {
      addTearDown(tester.view.reset);
      tester.view.physicalSize = const Size(466, 678);
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(
        await tester.runAsync(() => _app(HomeScreen(api: _Instance().api(), onDisconnect: () {}))) as Widget,
      );
      await _settle(tester);

      // Closed: one column, the conversation is a page over the list.
      await goTo(tester, AppIcons.chat);
      await tester.tap(find.text('Bea'));
      await _settle(tester);
      expect(find.byType(ThreadScreen), findsOneWidget);
      expect(find.byType(BackButton), findsOneWidget, reason: 'a page over the list');
      await tester.enterText(find.byType(TextField).last, 'halb geschrieben');
      final state = tester.state(find.byType(ThreadScreen));

      // Unfolded: the list and the conversation side by side, no sidebar.
      await size(tester, 669, 951);
      expect(find.byType(ThreadScreen), findsOneWidget);
      expect(tester.state(find.byType(ThreadScreen)), same(state), reason: 'the same conversation, not a new one');
      expect(find.text('halb geschrieben'), findsOneWidget);
      final capsule = tester.widget<SpaceCapsule>(find.byType(SpaceCapsule));
      expect(capsule.labels, isFalse, reason: 'no room for a name in the column');
      expect(find.byType(BackButton), findsNothing, reason: 'beside the list there is nothing to go back to');
      expect(find.text('Cem'), findsOneWidget, reason: 'the list stands beside the conversation');
      expect(
        tester.getTopLeft(find.byType(ThreadScreen)).dx,
        greaterThan(tester.getTopRight(find.byType(SpaceCapsule)).dx),
      );

      // Turned: wide enough for the sidebar.
      await size(tester, 951, 669);
      expect(find.byType(SpaceCapsule), findsNothing);
      expect(find.byTooltip('Gespräche'), findsOneWidget);
      expect(tester.state(find.byType(ThreadScreen)), same(state));
      expect(find.text('halb geschrieben'), findsOneWidget);

      // Closed again: a page, and leaving it leaves nothing open.
      await size(tester, 466, 678);
      expect(tester.state(find.byType(ThreadScreen)), same(state));
      expect(find.text('halb geschrieben'), findsOneWidget);
      await tester.pageBack();
      await _settle(tester);
      expect(find.byType(ThreadScreen), findsNothing);
      expect(find.byType(SpaceCapsule), findsOneWidget);
      await size(tester, 669, 951);
      expect(find.byType(ThreadScreen), findsNothing, reason: 'what was left does not come back');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('only the pane at the right edge keeps clear of a status bar there', (tester) async {
      addTearDown(tester.view.reset);
      // A foldable's inner display on its side, as the simulator reports it.
      tester.view.physicalSize = const Size(951, 669);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(right: 84, bottom: 34);
      await tester.pumpWidget(
        await tester.runAsync(() => _app(HomeScreen(api: _Instance().api(), onDisconnect: () {}))) as Widget,
      );
      await _settle(tester);
      await goTo(tester, AppIcons.chat);
      await tester.tap(find.text('Bea'));
      await _settle(tester);
      double right(Type t) => MediaQuery.paddingOf(tester.element(find.byType(t))).right;
      expect(right(TeamSpace), 0, reason: 'the list stands in the middle');
      expect(right(ThreadScreen), 84);
      // The open conversation is marked in the list, in its agent's plumage.
      final marked = find.byWidgetPredicate((w) => w is Semantics && w.properties.selected == true && w.child is Material);
      expect(find.descendant(of: marked, matching: find.text('Bea')), findsOneWidget);
      expect(find.descendant(of: find.byType(TeamSpace), matching: marked), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the empty pane names what the list beside it holds', (tester) async {
      addTearDown(tester.view.reset);
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(
        await tester.runAsync(() => _app(HomeScreen(api: _full().api(), onDisconnect: () {}))) as Widget,
      );
      await _settle(tester);
      await goTo(tester, AppIcons.chat);
      expect(find.textContaining('Kollegen, um das Gespräch'), findsOneWidget);
      await goTo(tester, AppIcons.book);
      await look(tester, 'notes');
      expect(find.textContaining('Kollegen, um das Gespräch'), findsNothing);
      expect(find.textContaining('eine Notiz oder leg'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a wide window names the places and holds the list under them', (tester) async {
      addTearDown(tester.view.reset);
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(
        await tester.runAsync(() => _app(HomeScreen(api: _full().api(), onDisconnect: () {}))) as Widget,
      );
      await _settle(tester);
      expect(find.text('covey'), findsOneWidget);
      // The places by name, and the conversations under them whichever place
      // is open (#886).
      for (final place in [AppIcons.team, AppIcons.checked, AppIcons.book, AppIcons.chat]) {
        await goTo(tester, place);
        expect(tester.getRect(find.byType(TeamSpace)).right, lessThan(305));
        expect(tester.getRect(find.byType(TeamSpace)).top, greaterThan(150));
      }
      // The administration unfolds there instead.
      await goTo(tester, AppIcons.gear);
      expect(find.byType(TeamSpace), findsNothing);
      expect(find.byType(AdminNav), findsOneWidget);
      await goTo(tester, AppIcons.chat);
      // Beside a conversation there is room for the agent's panel.
      await tester.tap(find.descendant(of: find.byType(TeamSpace), matching: find.text('Bea')).first);
      await _settle(tester);
      expect(tester.getSize(find.byType(ThreadScreen)).width, greaterThan(760));
      final thread = tester.state(find.byType(ThreadScreen));
      // Folded by hand, and unfolded again.
      for (final folded in [true, false]) {
        await tester.tap(find.byKey(const ValueKey('sidebar-fold')));
        await _settle(tester);
        expect(find.text('covey'), folded ? findsNothing : findsOneWidget);
        expect(tester.state(find.byType(ThreadScreen)), same(thread));
      }
      // Narrower, and in a low window, the rail of icons; the conversation stays.
      for (final (w, h) in [(1000.0, 800.0), (1280.0, 560.0)]) {
        await size(tester, w, h);
        expect(find.text('covey'), findsNothing);
        expect(tester.state(find.byType(ThreadScreen)), same(thread));
      }
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('no layout overflows at the sizes of the devices it is for', (tester) async {
      addTearDown(tester.view.reset);
      tester.view.physicalSize = const Size(466, 678);
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(
        await tester.runAsync(() => _app(HomeScreen(api: _full().api(), onDisconnect: () {}))) as Widget,
      );
      await _settle(tester);
      // Outer and inner display of a foldable in both directions, a small
      // phone, a phone on its side, tablets upright, shared and on their side.
      for (final (w, h) in [
        (466.0, 678.0), (678.0, 466.0), (669.0, 951.0), (951.0, 669.0),
        (375.0, 667.0), (956.0, 440.0), (834.0, 1210.0), (1210.0, 834.0),
        (507.0, 1032.0), (694.0, 1032.0), (1376.0, 1032.0), (1440.0, 900.0), (1120.0, 600.0), (1180.0, 748.0), (640.0, 480.0),
      ]) {
        await size(tester, w, h);
        for (final place in [AppIcons.gear, AppIcons.team, AppIcons.chat, AppIcons.checked, AppIcons.book]) {
          await goTo(tester, place);
          final e = tester.takeException();
          expect(e, isNull, reason: 'at $w x $h: ${e is FlutterError ? e.toStringDeep() : e}');
          expect(find.byType(BackButton), findsNothing, reason: 'a place never opens a page by itself, at $w x $h');
        }
      }
      await tester.pumpWidget(const SizedBox());
    });
  });

  test('entries are grouped by kind: questions first, approvals with the agents, the rest as open points', () {
    final page = InboxPage.fromJson({
      'items': [
        _approval('ap-1', _bea, 'Bea', 'x', '2026-10-20T08:00:00Z'),
        _question('t-1', _bea, 'Bea', 'Globex', 'Darf ich?', '2026-10-21T08:00:00Z'),
        _proposal(),
      ],
    });
    expect(
      [for (final e in page.items) groupOf(e)],
      [InboxGroup.agents, InboxGroup.questions, InboxGroup.improvements],
    );
    final q = page.items[1].question!;
    expect((q.taskId, q.taskTitle, q.text), ('t-1', 'Globex', 'Darf ich?'));
    expect(InboxGroup.values.first, InboxGroup.questions);
  });
}
