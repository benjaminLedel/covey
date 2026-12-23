import 'package:covey_mobile/admin/costs.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'admin_costs_support.dart';

const _tokens = {
  'input_tokens': 100,
  'output_tokens': 2000,
  'cache_read_tokens': 1500000,
  'cache_creation_tokens': 300,
};

final _bucket = {..._tokens, 'period': '2026-03-02T00:00:00Z', 'total_usd': 3.5, 'entries': 4};

Object? _reads(String p, Map<String, String> q) => switch (p) {
  '/agents' => [
    {'id': 'a1', 'slug': 'bea', 'display_name': 'Bea', 'status': 'sleeping'},
  ],
  '/cost/org' => {
    ..._tokens,
    'total_usd': 12.3,
    'entries': 7,
    'bucket': 'day',
    'series': [_bucket, _bucket],
    'agents': [
      {..._tokens, 'agent_id': 'a1', 'slug': 'bea', 'display_name': 'Bea', 'total_usd': 12.3, 'entries': 7},
    ],
    'models': [
      {..._tokens, 'model': 'modell-x', 'total_usd': 12.3, 'entries': 7},
    ],
    'credentials': [
      {..._tokens, 'secret_key': 'llm_key', 'slot': 2, 'label': '', 'total_usd': 1.5, 'entries': 1},
    ],
  },
  '/agents/a1/cost/series' => [_bucket],
  '/cost/runs' || '/agents/a1/cost/runs' => [
    {
      ..._tokens,
      'task_id': 't1',
      'agent_id': 'a1',
      'slug': 'bea',
      'title': 'Ein sehr langer Titel einer Aufgabe, die nicht in eine Zeile passt',
      'state': 'done',
      'origin': 'chat',
      'total_usd': 0.0042,
      'entries': 1,
      'actions': 0,
      'started_at': '2026-03-02T09:00:00Z',
      'ended_at': '2026-03-02T09:01:00Z',
    },
  ],
  '/cost/indicators' => {
    'indicators': [
      {
        'key': 'tickets',
        'title': 'Tickets',
        'count': 6,
        'prev_count': 3,
        'unit_usd': 2.0,
        'prev_unit_usd': 3.0,
        'returned': 1,
        'series': [1, 2, 3],
      },
      {'key': 'x', 'title': 'Nichts', 'count': 0, 'prev_count': 0},
    ],
    'failed': 2,
    'total_usd': 12.3,
    'quality': {'decided': 4, 'denied': 1, 'response_seconds': 90},
  },
  '/agents/a1/cost/indicators' => 403,
  _ => null,
};

void main() {
  setUpAll(prepare);

  testWidgets('shows the organisation and asks again for another choice', (tester) async {
    final read = <String>[];
    await show(tester, CostsPage(fakeAdmin(_reads, read: read)), size: const Size(430, 4000));
    expect(find.text(tr('costs.totalCost')), findsOneWidget);
    expect(find.text('12,30 \$'), findsWidgets);
    expect(find.text('modell-x'), findsOneWidget);
    expect(find.text('llm_key #2'), findsOneWidget);
    expect(find.text('Tickets'), findsOneWidget);
    expect(find.text(tr('costs.runs.idle')), findsOneWidget);
    expect(read, contains('/cost/org?days=30&bucket=day'));
    expect(find.bySemanticsLabel(RegExp('3,50')), findsWidgets);

    await tapOn(tester, find.byKey(const ValueKey('cost-slot:0')));
    expect(find.byKey(const ValueKey('cost-readout')), findsOneWidget);
    await tapOn(tester, find.byKey(const ValueKey('cost-metric:tokens')));
    expect(find.textContaining(tr('costs.ofWhichCached')), findsOneWidget);

    await tapOn(tester, find.byKey(const ValueKey('cost-range:week')));
    expect(read, contains('/cost/org?days=7&bucket=day'));
    await tapOn(tester, find.byKey(const ValueKey('cost-bucket:hour')));
    expect(read, contains('/cost/org?days=7&bucket=hour'));

    await tapOn(tester, find.byKey(const ValueKey('cost-scope')));
    await tester.tap(find.byKey(const ValueKey('pick:a1')));
    await settle(tester);
    expect(read, contains('/agents/a1/cost/series?days=7&bucket=hour'));
    expect(read, contains('/agents/a1/cost/runs?days=7&limit=25'));
    expect(find.text(tr('costs.indicators.restricted')), findsOneWidget);
    expect(find.text(tr('costs.byAgent')), findsNothing);
  });

  testWidgets('says what the server refused', (tester) async {
    await show(tester, CostsPage(fakeAdmin(_reads, failing: true)));
    expect(find.text('boom'), findsOneWidget);
  });

  for (final size in sizes) {
    testWidgets('fits $size', (tester) async {
      await show(tester, CostsPage(fakeAdmin(_reads)), size: size);
      expect(tester.takeException(), isNull);
      await scrollThrough(tester);
    });
  }
}
