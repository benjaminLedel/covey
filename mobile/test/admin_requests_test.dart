import 'package:covey_mobile/admin/requests.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'admin_costs_support.dart';

const _entry = {
  'id': 7,
  'created_at': '2026-03-02T09:00:00Z',
  'agent_slug': 'bea',
  'direction': 'out',
  'system': 'zammad',
  'method': 'POST',
  'url': 'https://help.example.org/api/v1/tickets/with/a/very/long/path?expand=true',
  'status': 422,
  'duration_ms': 120,
  'resp_bytes': 30,
};

Object? _reads(String p, Map<String, String> q) => switch (p) {
  '/agents' => [
    {'id': 'a1', 'slug': 'bea', 'display_name': 'Bea', 'status': 'sleeping'},
  ],
  '/platform/requests' => {
    'enabled': true,
    'bodies': true,
    'retention_hours': 72,
    'dropped': 2,
    'systems': ['zammad'],
    'entries': [_entry],
  },
  '/platform/requests/7' => {..._entry, 'req_body': '{"title":"x"}', 'error': 'refused', 'bodies_shown': true},
  _ => null,
};

void main() {
  setUpAll(prepare);

  testWidgets('lists, filters and opens a request', (tester) async {
    final read = <String>[];
    await show(tester, RequestsPage(fakeAdmin(_reads, read: read)));
    expect(find.text('POST /api/v1/tickets/with/a/very/long/path?expand=true'), findsOneWidget);
    expect(read, contains('/platform/requests?limit=150'));

    await tapOn(tester, find.byKey(const ValueKey('req-direction')));
    await tester.tap(find.byKey(const ValueKey('pick:out')));
    await settle(tester);
    await tapOn(tester, find.byKey(const ValueKey('req-system')));
    await tester.tap(find.byKey(const ValueKey('pick:zammad')));
    await settle(tester);
    await tapOn(tester, find.byKey(const ValueKey('req-agent')));
    await tester.tap(find.byKey(const ValueKey('pick:a1')));
    await settle(tester);
    await tapOn(tester, find.descendant(of: find.byKey(const ValueKey('req-errors')), matching: find.byType(Switch)));
    await tester.enterText(find.byType(TextField), 'tick');
    await tester.pump(const Duration(milliseconds: 500));
    await settle(tester);
    expect(
      read,
      contains('/platform/requests?limit=150&direction=out&system=zammad&agent_id=a1&only_errors=true&q=tick'),
    );

    await tapOn(tester, find.byKey(const ValueKey('request:7')));
    expect(find.text('{"title":"x"}'), findsOneWidget);
    expect(find.text('refused'), findsOneWidget);
    expect(find.text(tr('requests.noBody')), findsOneWidget);
  });

  testWidgets('clears after asking', (tester) async {
    final sent = <(String, Object?)>[];
    await show(tester, RequestsPage(fakeAdmin(_reads, sent: sent, role: 'security')));
    await tapOn(tester, find.byKey(const ValueKey('requests-clear')));
    expect(sent, isEmpty);
    await tapOn(tester, find.byKey(const ValueKey('confirm-yes')));
    expect(sent.single.$1, 'DELETE /platform/requests');
  });

  testWidgets('offers no clearing to a member', (tester) async {
    await show(tester, RequestsPage(fakeAdmin(_reads, role: 'member')));
    expect(find.byKey(const ValueKey('requests-clear')), findsNothing);
  });

  testWidgets('says when the log is off, and what the server refused', (tester) async {
    await show(tester, RequestsPage(fakeAdmin((p, q) => p == '/agents' ? [] : {'enabled': false, 'entries': []})));
    expect(find.text(tr('requests.disabled')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await show(tester, RequestsPage(fakeAdmin(_reads, failing: true)));
    expect(find.text('boom'), findsOneWidget);
  });

  for (final size in sizes) {
    testWidgets('fits $size', (tester) async {
      await show(tester, RequestsPage(fakeAdmin(_reads)), size: size);
      expect(tester.takeException(), isNull);
      await scrollThrough(tester);
    });
  }
}
