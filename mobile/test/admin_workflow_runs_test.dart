import 'package:covey_mobile/admin/workflows_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'admin_members_support.dart';

// What runs in a workflow (#884): deciding, starting a case by hand, and
// what is stuck.

Map<String, Object?> _run(String id, String step, String state, [Map<String, Object?> more = const {}]) => {
  'id': id,
  'case': '#$id',
  'title': 'Case $id',
  'step': step,
  'state': state,
  'since': '2026-03-01T09:00:00Z',
  'log': [
    {'at': '2026-03-01T09:00:00Z', 'step': step, 'text': 'arrived'},
  ],
  ...more,
};

Instance _instance({
  List<Map<String, Object?>>? runs,
  String who = 'ada',
  String mode = 'on',
  Map<String, String> failing = const {},
}) {
  final all =
      runs ??
      [
        _run('7', 'h', 'waiting', {
          'vars': {
            'b': {'mr': '!12'},
          },
        }),
        _run('8', 'b', 'working', {'assignee': 'bea', 'stuck': true}),
        _run('9', 'b', 'queued'),
        _run('3', 'e', 'done'),
      ];
  return Instance(
    {
      '/workflows/w1': {
        'id': 'w1',
        'slug': 'ticket',
        'name': 'Ticket',
        'version': 3,
        'mode': mode,
        'owner': 'ada',
        'source': '',
        'steps': [
          {
            'id': 'b',
            'kind': 'agent',
            'title': 'Build',
            'role': 'Engineering',
            'next': {'out': 'h'},
          },
          {
            'id': 'h',
            'kind': 'approval',
            'title': 'Send?',
            'who': who,
            'ask': 'Send {{b.mr}}?',
            'options': ['send', 'stop'],
            'next': {'send': 'e', 'stop': 'e'},
          },
          {'id': 'e', 'kind': 'end', 'title': 'Done'},
        ],
      },
      '/workflows/w1/runs': all,
      for (final r in all) '/workflows/w1/runs/${r['id']}': r,
      '/agents': [
        {'slug': 'bea', 'display_name': 'Bea', 'hired_at': '2026-01-01T00:00:00Z'},
      ],
      '/targets': <Object>[],
    },
    answers: {
      'POST /workflows/w1/runs': {'id': '9'},
    },
    failing: failing,
  );
}

void main() {
  Finder key(String k) => find.byKey(ValueKey(k));

  Future<void> open(WidgetTester tester, Instance i, {String role = 'org_admin', String tab = 'run'}) async {
    await show(
      tester,
      WorkflowPage(i.admin(role: role), ref: 'w1'),
      size: const Size(1400, 2400),
    );
    await tap(tester, key('wf-tab:$tab'));
  }

  testWidgets('an approval is decided with one of its answers, and its question names the case', (tester) async {
    final i = _instance();
    await open(tester, i);
    await tap(tester, key('case:7'));
    expect(find.text('Send !12?'), findsOneWidget);
    await tap(tester, key('decide:send'));
    expect(i.writes.where((w) => w.$1.endsWith('/decide')).single, isA<(String, Object?)>());
    expect(i.bodyOf('POST /workflows/w1/runs/7/decide'), {'option': 'send'});
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('somebody else\'s decision cannot be taken by a seat that does not manage', (tester) async {
    final i = _instance(who: 'bo');
    await open(tester, i, role: 'member');
    await tap(tester, key('run-filter:all'));
    await tap(tester, key('case:7'));
    expect(tester.widget<ButtonStyleButton>(key('decide:send')).onPressed, isNull);
    expect(key('wf-end'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('who is asked decides, without managing the workflow', (tester) async {
    final i = _instance();
    await open(tester, i, role: 'member');
    await tap(tester, key('run-filter:mine'));
    expect(key('case:8'), findsNothing);
    await tap(tester, key('case:7'));
    await tap(tester, key('decide:stop'));
    expect(i.bodyOf('POST /workflows/w1/runs/7/decide'), {'option': 'stop'});
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a refused decision is said in the server\'s words', (tester) async {
    await open(tester, _instance(failing: {'POST /workflows/w1/runs/7/decide': 'somebody has decided already'}));
    await tap(tester, key('case:7'));
    await tap(tester, key('decide:send'));
    expect(find.textContaining('somebody has decided already'), findsWidgets);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a case is started by hand; a refusal keeps what was typed', (tester) async {
    final i = _instance(failing: {'POST /workflows/w1/runs': 'this case is under way'});
    await open(tester, i);
    await tap(tester, key('wf-start'));
    expect(tester.widget<FilledButton>(key('sheet-save')).onPressed, isNull, reason: 'a case has to be named');
    await type(tester, key('wf-start-case'), ' #431 ');
    await type(tester, key('wf-start-title'), 'Printer');
    await tap(tester, key('sheet-save'));
    expect(i.bodyOf('POST /workflows/w1/runs'), {
      'case': '#431',
      'vars': {'title': 'Printer'},
    });
    expect(find.text('this case is under way'), findsWidgets);
    expect(tester.widget<TextField>(key('wf-start-case')).controller!.text, ' #431 ');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a started case opens', (tester) async {
    await open(tester, _instance());
    await tap(tester, key('wf-start'));
    await type(tester, key('wf-start-case'), '#9');
    await tap(tester, key('sheet-save'));
    expect(key('wf-run-back'), findsOneWidget);
    expect(find.text('Case 9'), findsWidgets);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the list is searched by number and title; finished ones stand apart', (tester) async {
    await open(tester, _instance());
    await tap(tester, key('run-filter:all'));
    expect(key('case:3'), findsOneWidget);
    await type(tester, key('wf-run-search'), '#8');
    await settle(tester);
    expect(key('case:8'), findsOneWidget);
    expect(key('case:9'), findsNothing);
    await type(tester, key('wf-run-search'), 'zzz');
    await settle(tester);
    expect(find.text('No run matches this filter.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('live: what is stuck and what waits for me comes first, and leads into the list', (tester) async {
    await open(tester, _instance(), tab: 'live');
    expect(find.descendant(of: key('stat:attention'), matching: find.text('1')), findsOneWidget);
    expect(key('case:7'), findsOneWidget);
    expect(key('case:8'), findsOneWidget);
    expect(key('case:9'), findsNothing, reason: 'it only waits its turn');
    await tap(tester, key('stat:queued'));
    expect(key('case:9'), findsOneWidget);
    expect(key('case:8'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a question that reaches nobody says so', (tester) async {
    await open(
      tester,
      _instance(
        runs: [
          _run('5', 'b', 'working', {
            'assignee': 'bea',
            'parked': {'question': 'Which printer?', 'asked': ''},
          }),
        ],
      ),
    );
    await tap(tester, key('case:5'));
    expect(find.text('Which printer?'), findsOneWidget);
    expect(find.text('asks, but the question reaches nobody'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('switched off, nothing can be started and it says so', (tester) async {
    await open(tester, _instance(mode: 'off'));
    expect(key('wf-start'), findsNothing);
    await tap(tester, key('wf-tab:live'));
    expect(find.text('The workflow is off'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
