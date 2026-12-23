import 'package:covey_mobile/admin/audit.dart';
import 'package:covey_mobile/chat_files.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'admin_costs_support.dart';

Object? _reads(String p, Map<String, String> q) => switch (p) {
  '/audit' => [
    {
      'id': 1,
      'actor_email': 'ada@example.org',
      'actor_role': 'org_admin',
      'method': 'DELETE',
      'path': '/api/v1/guardrails/a-long-identifier-0000-0000-000000000000',
      'status': 204,
      'created_at': '2026-03-02T09:00:00Z',
    },
    {
      'id': 2,
      'actor_email': 'bo@example.org',
      'actor_role': 'member',
      'method': 'POST',
      'path': '/api/v1/secrets',
      'status': 403,
      'created_at': '2026-03-02T09:01:00Z',
    },
  ],
  '/audit/conversations' => {
    'conversations': [
      {
        'id': 'c1',
        'kind': 'direct',
        'messages': 2,
        'last_message_at': '2026-03-02T09:00:00Z',
        'members': [
          {'name': 'Ada'},
          {'name': 'Bea'},
        ],
      },
    ],
    'legacy': [
      {'agent_id': 'a1', 'agent_name': 'Bea', 'messages': 5, 'last_at': '2026-01-02T09:00:00Z'},
    ],
  },
  '/audit/conversations/c1' when q['format'] != null => 'time,text',
  '/audit/conversations/c1' => {
    'messages': [
      {'id': 'm1', 'author_kind': 'human', 'author_name': 'Ada', 'text': 'Hallo', 'created_at': '2026-03-02T09:00:00Z'},
    ],
  },
  '/audit/legacy-threads/a1' => {
    'messages': [
      {'id': 'm2', 'author': 'chat:bo@example.org', 'text': 'Alt', 'created_at': '2026-01-02T09:00:00Z'},
    ],
  },
  _ => null,
};

void main() {
  setUpAll(prepare);

  testWidgets('shows the trail, searches and filters it', (tester) async {
    await show(tester, AuditPage(fakeAdmin(_reads)));
    expect(find.textContaining('DELETE /guardrails/'), findsOneWidget);
    expect(find.text(tr('audit.count', count: 2)), findsOneWidget);
    await tapOn(
      tester,
      find.descendant(of: find.byKey(const ValueKey('audit-rejected')), matching: find.byType(Switch)),
    );
    expect(find.textContaining('DELETE /guardrails/'), findsNothing);
    expect(find.text('POST /secrets'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'nothing-like-this');
    await tester.pump();
    expect(find.text(tr('audit.empty')), findsOneWidget);
  });

  testWidgets('reads a conversation and saves its export', (tester) async {
    final read = <String>[];
    final saved = <String>[];
    final before = saveFile;
    saveFile = ({required fileName, required bytes, required mimeType}) async {
      saved.add('$fileName $mimeType');
      return Uri.parse('file:///tmp/x');
    };
    addTearDown(() => saveFile = before);
    await show(tester, AuditPage(fakeAdmin(_reads, read: read, role: 'auditor')));
    await tapOn(tester, find.byKey(const ValueKey('audit-view:conversations')));
    expect(find.text('Ada · Bea'), findsOneWidget);

    await tapOn(tester, find.byKey(const ValueKey('export:c1')));
    await tester.tap(find.text(tr('audit.exportCsv')));
    await settle(tester);
    expect(read, contains('/audit/conversations/c1?format=csv'));
    expect(saved, ['conversation-c1.csv text/csv']);

    await tapOn(tester, find.byKey(const ValueKey('talk:c1')));
    expect(find.text('Hallo'), findsOneWidget);
    await tester.pageBack();
    await settle(tester);
    await tapOn(tester, find.byKey(const ValueKey('talk:a1')));
    expect(find.textContaining('bo@example.org'), findsOneWidget);
  });

  testWidgets('security sees no conversations and asks for none', (tester) async {
    final read = <String>[];
    await show(tester, AuditPage(fakeAdmin(_reads, read: read, role: 'security')));
    expect(find.byKey(const ValueKey('audit-view:conversations')), findsNothing);
    expect(read, isNot(contains('/audit/conversations')));
  });

  testWidgets('says what the server refused, and counts nothing then', (tester) async {
    await show(tester, AuditPage(fakeAdmin(_reads, failing: true)));
    expect(find.text('boom'), findsOneWidget);
  });

  for (final size in sizes) {
    testWidgets('fits $size', (tester) async {
      await show(tester, AuditPage(fakeAdmin(_reads)), size: size);
      expect(tester.takeException(), isNull);
      await scrollThrough(tester);
      await show(tester, AuditPage(fakeAdmin(_reads)), size: size);
    });
  }
}
