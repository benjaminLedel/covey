import 'package:covey_mobile/admin/egress.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'admin_costs_support.dart';

final _template = {
  'id': 't1',
  'name': 'Helpdesk',
  'description': 'Produktion',
  'hosts': [
    {'id': 'h1', 'pattern': 'help.example.org', 'note': 'API'},
  ],
  'agents': [
    {'id': 'a1', 'slug': 'bea', 'display_name': 'Bea'},
  ],
};

Object? _reads(String p, Map<String, String> q) => switch (p) {
  '/agents' => [
    {'id': 'a1', 'slug': 'bea', 'display_name': 'Bea', 'status': 'sleeping'},
  ],
  '/egress' => {
    'enforced': true,
    'open': false,
    'defaults': [
      {'id': 'd1', 'pattern': 'pkg.example.org', 'note': ''},
    ],
    'env': ['env.example.org'],
    'runners': [
      {'id': 'r1', 'name': 'werkbank', 'egress': 'off', 'enforced': false},
    ],
  },
  '/egress/stats' => {
    'allowed_24h': 41,
    'blocked_24h': 3,
    'top_blocked': [
      {'host': 'tracker.example.org', 'count': 3},
    ],
  },
  '/egress/templates' => [_template],
  '/egress/builtin' => [
    {
      'slug': 'npm',
      'name': 'npm',
      'description': 'Pakete',
      'imported': false,
      'hosts': [
        {'pattern': 'registry.example.org', 'note': ''},
      ],
    },
  ],
  '/egress/log' => [
    {
      'id': 1,
      'agent_slug': 'bea',
      'host': 'a-very-long-host-name-that-has-to-wrap.example.org',
      'method': 'CONNECT',
      'allowed': false,
      'created_at': '2026-03-02T09:00:00Z',
    },
  ],
  _ => null,
};

Future<void> _templates(WidgetTester tester) => tapOn(tester, find.byKey(const ValueKey('egress-view:templates')));

void main() {
  setUpAll(prepare);

  testWidgets('overview: status, switch, base hosts and log', (tester) async {
    final sent = <(String, Object?)>[];
    final read = <String>[];
    await show(
      tester,
      EgressPage(fakeAdmin(_reads, sent: sent, read: read)),
      size: const Size(430, 4000),
    );
    expect(find.text(tr('egress.runnerOff', args: {'name': 'werkbank'})), findsOneWidget);
    expect(find.text('pkg.example.org'), findsOneWidget);
    expect(find.text('env.example.org'), findsOneWidget);
    expect(find.text(tr('egress.llmHint')), findsOneWidget);

    await tapOn(tester, find.byKey(const ValueKey('egress-open')));
    expect(sent.last.$1, 'PATCH /egress/open');
    expect(sent.last.$2, {'open': true});

    await tester.enterText(find.byKey(const ValueKey('host-pattern')), 'api.anthropic.com');
    await tester.enterText(find.byKey(const ValueKey('host-note')), 'Modell');
    await tester.pump();
    await tapOn(tester, find.byKey(const ValueKey('host-add')));
    expect(sent.last.$1, 'POST /egress/defaults');
    expect(sent.last.$2, {'pattern': 'api.anthropic.com', 'note': 'Modell'});

    await tapOn(tester, find.byKey(const ValueKey('host-remove:d1')));
    await tapOn(tester, find.byKey(const ValueKey('confirm-yes')));
    expect(sent.last.$1, 'DELETE /egress/defaults/d1');

    await tapOn(tester, find.descendant(of: find.byKey(const ValueKey('log-blocked')), matching: find.byType(Switch)));
    expect(read, contains('/egress/log?limit=100&blocked=true'));
    await tapOn(tester, find.byKey(const ValueKey('log-agent')));
    await tester.tap(find.byKey(const ValueKey('pick:a1')));
    await settle(tester);
    expect(read, contains('/egress/log?limit=100&agent=a1&blocked=true'));
  });

  testWidgets('templates: create, adopt, change and delete one', (tester) async {
    final sent = <(String, Object?)>[];
    await show(
      tester,
      EgressPage(fakeAdmin(_reads, sent: sent, answer: (m, p) => p == '/egress/templates' ? {'id': 't1'} : null)),
    );
    await _templates(tester);
    expect(find.text('Helpdesk'), findsOneWidget);

    await tapOn(tester, find.byKey(const ValueKey('adopt:npm')));
    expect(sent.last.$1, 'POST /egress/builtin/npm');

    await tapOn(tester, find.byKey(const ValueKey('template-new')));
    await tester.enterText(find.byKey(const ValueKey('template-name')), 'Wiki');
    await tester.pump();
    await tapOn(tester, find.byKey(const ValueKey('sheet-save')));
    expect(sent.last.$1, 'POST /egress/templates');
    expect(sent.last.$2, {'name': 'Wiki', 'description': ''});

    // The new one opens by itself.
    expect(find.text('help.example.org'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('host-pattern')), '*.example.org');
    await tester.pump();
    await tapOn(tester, find.byKey(const ValueKey('host-add')));
    expect(sent.last.$1, 'POST /egress/templates/t1/hosts');
    expect(sent.last.$2, {'pattern': '*.example.org', 'note': ''});

    await tapOn(tester, find.byKey(const ValueKey('host-remove:h1')));
    await tapOn(tester, find.byKey(const ValueKey('confirm-yes')));
    expect(sent.last.$1, 'DELETE /egress/template-hosts/h1');

    await tapOn(tester, find.byKey(const ValueKey('template-delete')));
    expect(find.text(tr('egress.deleteWithAgentsOne', args: {'count': 1})), findsOneWidget);
    await tapOn(tester, find.byKey(const ValueKey('confirm-yes')));
    expect(sent.last.$1, 'DELETE /egress/templates/t1');
    expect(find.byKey(const ValueKey('template-delete')), findsNothing);
  });

  testWidgets('offers no change to an auditor', (tester) async {
    await show(tester, EgressPage(fakeAdmin(_reads, role: 'auditor')), size: const Size(430, 4000));
    expect(find.byKey(const ValueKey('egress-open')), findsNothing);
    expect(find.byKey(const ValueKey('host-add')), findsNothing);
    expect(find.byKey(const ValueKey('host-remove:d1')), findsNothing);
    await _templates(tester);
    expect(find.byKey(const ValueKey('template-new')), findsNothing);
    expect(find.byKey(const ValueKey('adopt:npm')), findsNothing);
    await tapOn(tester, find.byKey(const ValueKey('template:t1')));
    expect(find.byKey(const ValueKey('template-delete')), findsNothing);
    expect(find.byKey(const ValueKey('host-add')), findsNothing);
    expect(find.byKey(const ValueKey('host-remove:h1')), findsNothing);
  });

  testWidgets('says what the server refused', (tester) async {
    await show(tester, EgressPage(fakeAdmin(_reads, failing: true)));
    expect(find.text('boom'), findsOneWidget);
  });

  for (final size in sizes) {
    testWidgets('fits $size', (tester) async {
      await show(tester, EgressPage(fakeAdmin(_reads)), size: size);
      expect(tester.takeException(), isNull);
      await scrollThrough(tester);
    });
    testWidgets('templates fit $size', (tester) async {
      await show(tester, EgressPage(fakeAdmin(_reads)), size: size);
      await _templates(tester);
      await scrollThrough(tester);
    });
  }
}
