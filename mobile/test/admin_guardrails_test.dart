import 'package:covey_mobile/admin/guardrails.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'admin_costs_support.dart';

Object? _reads(String p, Map<String, String> q) => switch (p) {
  '/agents' => [
    {'id': 'a1', 'slug': 'bea', 'display_name': 'Bea', 'status': 'sleeping'},
  ],
  '/guardrails' => [
    {
      'id': 'r1',
      'scope_level': 'agent',
      'agent_id': 'a1',
      'rule_type': 'require_approval',
      'pattern': 'zammad:reply_external',
      'params': null,
      'enabled': true,
    },
    {
      'id': 'r2',
      'scope_level': 'global',
      'rule_type': 'budget_limit',
      'pattern': '*',
      'params': {'usd': 25, 'period': 'month'},
      'enabled': false,
    },
  ],
  '/guardrails/events' => [
    {
      'id': 1,
      'agent_id': 'a1',
      'kind': 'guardrail',
      'payload': {'rule': 'deny_action', 'action': 'mail:send'},
      'created_at': '2026-03-02T09:00:00Z',
    },
  ],
  _ => null,
};

void main() {
  setUpAll(prepare);

  testWidgets('lists rules and hits, pauses and removes', (tester) async {
    final sent = <(String, Object?)>[];
    await show(tester, GuardrailsPage(fakeAdmin(_reads, sent: sent)));
    expect(find.text('zammad:reply_external'), findsWidgets);
    expect(find.text('mail:send'), findsOneWidget);
    expect(find.textContaining('≤ 25,00 \$'), findsOneWidget);

    await tapOn(tester, find.byKey(const ValueKey('toggle:r1')));
    expect(sent.last.$1, 'PATCH /guardrails/r1');
    expect(sent.last.$2, {'enabled': false});

    await tapOn(tester, find.byKey(const ValueKey('remove:r1')));
    expect(sent, hasLength(1));
    await tapOn(tester, find.byKey(const ValueKey('confirm-yes')));
    expect(sent.last.$1, 'DELETE /guardrails/r1');
  });

  testWidgets('creates a rule, a budget for one agent, and tests one', (tester) async {
    final sent = <(String, Object?)>[];
    await show(
      tester,
      GuardrailsPage(
        fakeAdmin(
          _reads,
          sent: sent,
          answer: (m, p) => p == '/guardrails/test'
              ? {
                  'subject': 'zammad',
                  'decision': 'deny',
                  'rule': {'rule_type': 'deny_system', 'pattern': 'zammad', 'scope_level': 'global'},
                }
              : null,
        ),
      ),
    );
    await tester.enterText(find.byKey(const ValueKey('rule-pattern')), 'gitlab:*');
    await tester.pump();
    await tapOn(tester, find.byKey(const ValueKey('rule-create')));
    expect(sent.last.$1, 'POST /guardrails');
    expect(sent.last.$2, {'rule_type': 'require_approval', 'pattern': 'gitlab:*', 'scope_level': 'global'});

    await tapOn(tester, find.byKey(const ValueKey('rule-type')));
    await tester.tap(find.byKey(const ValueKey('pick:budget_limit')));
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey('rule-cap')), '12,5');
    await tapOn(tester, find.byKey(const ValueKey('rule-scope')));
    await tester.tap(find.byKey(const ValueKey('pick:a1')));
    await settle(tester);
    await tapOn(tester, find.byKey(const ValueKey('rule-create')));
    expect(sent.last.$2, {
      'rule_type': 'budget_limit',
      'pattern': '*',
      'scope_level': 'agent',
      'agent_id': 'a1',
      'params': {'usd': 12.5, 'period': 'lifetime'},
    });

    await tester.enterText(find.byKey(const ValueKey('test-subject')), 'zammad');
    await tester.pump();
    await tapOn(tester, find.byKey(const ValueKey('test-run')));
    expect(sent.last.$1, 'POST /guardrails/test');
    expect(sent.last.$2, {'subject': 'zammad'});
    expect(find.text(tr('guardrails.decisionLabels.deny')), findsOneWidget);
  });

  testWidgets('offers no change to a member', (tester) async {
    await show(tester, GuardrailsPage(fakeAdmin(_reads, role: 'member')));
    expect(find.byKey(const ValueKey('rule-create')), findsNothing);
    expect(find.byKey(const ValueKey('toggle:r1')), findsNothing);
    expect(find.byKey(const ValueKey('remove:r1')), findsNothing);
    expect(find.byKey(const ValueKey('test-run')), findsOneWidget);
  });

  testWidgets('says what the server refused', (tester) async {
    await show(tester, GuardrailsPage(fakeAdmin(_reads, failing: true)));
    expect(find.text('boom'), findsOneWidget);
  });

  for (final size in sizes) {
    testWidgets('fits $size', (tester) async {
      await show(tester, GuardrailsPage(fakeAdmin(_reads)), size: size);
      expect(tester.takeException(), isNull);
      await scrollThrough(tester);
    });
  }
}
