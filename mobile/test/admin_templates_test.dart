import 'package:covey_mobile/admin/targets_forms.dart';
import 'package:covey_mobile/admin/templates.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'admin_targets_support.dart';

final _get = <String, Object?>{
  '/templates': [
    {
      'id': 't1',
      'name': 'Support colleague with a rather long name',
      'description': 'Answers tickets and escalates what needs a person. ' * 3,
      'builtin': false,
      'created_at': '2026-03-01T00:00:00Z',
      'bundle': {
        'agent': {'slug': 'support', 'runtime': 'claude-code', 'model': 'a-model'},
        'files': {'PLAYBOOKS.md': 'play', 'SOUL.md': 'soul'},
        'stages': [1],
        'secrets': {
          'org_keys': ['zammad_token'],
        },
      },
    },
    {'id': 't2', 'name': 'Built in', 'builtin': true, 'bundle': <String, Object?>{}},
  ],
  '/agents': [
    {'id': 'a1', 'slug': 'bo', 'display_name': 'Bo'},
  ],
};

const _made = {
  'agent': {'id': 'a9', 'slug': 'x', 'display_name': 'Newcomer'},
  'warnings': <String>[],
};

void main() {
  setUpAll(initializeDateFormatting);

  testWidgets('renders, previews and fits every width', (tester) async {
    await atAllSizes(tester, () => TemplatesPage(admin(get: _get)));
    await pumpPage(tester, TemplatesPage(admin(get: _get)));
    expect(there('template-delete:t2'), isFalse);
    await tap(tester, 'template-preview:t1');
    expect(find.text('soul'), findsOneWidget);
    await tap(tester, 'file:PLAYBOOKS.md');
    expect(find.text('play'), findsOneWidget);
  });

  testWidgets('create an agent, delete, save from an agent, import a bundle', (tester) async {
    final sent = <(String, Object?)>[];
    pickJson = () async => '{"kind":"covey.agent-config"}';
    await pumpPage(
      tester,
      TemplatesPage(
        admin(get: _get, sent: sent, answer: {'POST /templates/t1/instantiate': _made, 'POST /agents/import': _made}),
      ),
    );
    await tap(tester, 'template-use:t1');
    await tap(tester, 'sheet-save');
    expect(
      [sent.last.$1, sent.last.$2],
      [
        'POST /templates/t1/instantiate',
        {
          'slug': 'support-colleague-with-a-rather-long-name',
          'display_name': 'Support colleague with a rather long name',
        },
      ],
    );
    await tap(tester, 'made-close');

    await tap(tester, 'template-delete:t1');
    await tap(tester, 'confirm-yes');
    expect(sent.last.$1, 'DELETE /templates/t1');

    await tap(tester, 'templates-from-agent');
    await tap(tester, 'save-agent');
    await tester.tap(find.text('Bo').last);
    await settle(tester);
    await tap(tester, 'sheet-save');
    expect(
      [sent.last.$1, sent.last.$2],
      [
        'POST /templates',
        {'name': 'Bo', 'description': '', 'from_agent_id': 'a1'},
      ],
    );

    await tap(tester, 'templates-import');
    await tap(tester, 'bundle-file');
    expect(
      [sent.last.$1, sent.last.$2],
      [
        'POST /agents/import',
        {'kind': 'covey.agent-config'},
      ],
    );
  });

  testWidgets('a taken slug is asked anew', (tester) async {
    final sent = <(String, Object?)>[];
    pickJson = () async => '{}';
    await pumpPage(
      tester,
      TemplatesPage(admin(get: _get, sent: sent, fail: {'POST /agents/import': (409, 'slug exists')})),
    );
    await tap(tester, 'templates-import');
    await tap(tester, 'bundle-file');
    expect(find.text('slug exists'), findsOneWidget);
    await type(tester, 'bundle-slug', 'other');
    await tap(tester, 'sheet-save');
    expect(sent.last.$1, 'POST /agents/import?slug=other');
  });

  testWidgets('a role without the right sees no action; a server error is shown', (tester) async {
    await pumpPage(tester, TemplatesPage(admin(get: _get, role: 'auditor')));
    expect(there('template-use:t1'), isFalse);
    expect(there('template-delete:t1'), isFalse);
    expect(there('templates-import'), isFalse);
    await tester.pumpWidget(const SizedBox());
    await pumpPage(tester, TemplatesPage(admin(get: _get, fail: {'GET /templates': (500, 'no templates today')})));
    expect(find.text('no templates today'), findsOneWidget);
  });
}
