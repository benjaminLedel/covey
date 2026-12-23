import 'package:covey_mobile/admin/skills.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'admin_targets_support.dart';

final _skill = <String, Object?>{
  'id': 's1',
  'name': 'ticket-triage-with-a-rather-long-name',
  'description': 'Use this when a ticket comes in and has to be sorted. ' * 3,
  'assigned_to': ['a1'],
  'license': 'MIT',
  'files': [
    {'path': 'SKILL.md', 'content': 'Do it.'},
    {'path': 'img.png', 'content': 'AAAA', 'encoding': 'base64'},
  ],
};

final _get = <String, Object?>{
  '/skills': [_skill],
  '/skills/s1': _skill,
  '/agents': [
    {'id': 'a1', 'slug': 'bo', 'display_name': 'Bo'},
    {'id': 'a2', 'slug': 'cy', 'display_name': 'Cy'},
  ],
};

void main() {
  testWidgets('renders and fits every width', (tester) async {
    await atAllSizes(tester, () => SkillsPage(admin(get: _get)));
    await pumpPage(tester, SkillsPage(admin(get: _get)));
    expect(find.text('ticket-triage-with-a-rather-long-name'), findsOneWidget);
    expect(find.text('Bo'), findsOneWidget);
  });

  testWidgets('unlink, link, edit and delete', (tester) async {
    final sent = <(String, Object?)>[];
    await pumpPage(tester, SkillsPage(admin(get: _get, sent: sent)));
    await tap(tester, 'skill-unlink:s1:a1');
    await tap(tester, 'skill-link:s1:a1');
    await tester.tap(find.text('Cy').last);
    await settle(tester);
    await tap(tester, 'skill-edit:s1');
    await type(tester, 'skill-text', 'Do it well.');
    await tap(tester, 'sheet-save');
    await tap(tester, 'skill-delete:s1');
    await tap(tester, 'confirm-yes');
    expect(sent.map((s) => s.$1), [
      'DELETE /skills/s1/agents/a1',
      'PUT /skills/s1/agents/a2',
      'PUT /skills/s1',
      'DELETE /skills/s1',
    ]);
    final body = sent[2].$2 as Map;
    expect(body['license'], 'MIT');
    expect((body['files'] as List).length, 2);
    expect((body['files'] as List).first, {'path': 'SKILL.md', 'content': 'Do it well.'});
  });

  testWidgets('new and import', (tester) async {
    final sent = <(String, Object?)>[];
    await pumpPage(
      tester,
      SkillsPage(
        admin(
          get: _get,
          sent: sent,
          answer: {
            'POST /skills/import': {
              'imported': 0,
              'skills': [
                {'name': 'pdf', 'description': 'PDFs', 'files': 2},
              ],
            },
          },
        ),
      ),
    );
    await tap(tester, 'skills-new');
    await type(tester, 'skill-name', 'n');
    await type(tester, 'skill-description', 'd');
    await type(tester, 'skill-text', 't');
    await tap(tester, 'sheet-save');
    expect(sent.last.$1, 'POST /skills');
    await tap(tester, 'skills-import');
    await type(tester, 'skill-url', 'https://example.org/repo');
    await tap(tester, 'sheet-save');
    expect((sent.last.$2 as Map)['dry_run'], true);
    await tap(tester, 'sheet-save');
    expect((sent.last.$2 as Map)['names'], ['pdf']);
  });

  testWidgets('a role without the right sees no action; a server error is shown', (tester) async {
    await pumpPage(tester, SkillsPage(admin(get: _get, role: 'member')));
    expect(there('skills-new'), isFalse);
    expect(there('skill-edit:s1'), isFalse);
    expect(there('skill-unlink:s1:a1'), isFalse);
    await tester.pumpWidget(const SizedBox());
    await pumpPage(tester, SkillsPage(admin(get: _get, fail: {'GET /skills': (500, 'library down')})));
    expect(find.text('library down'), findsOneWidget);
  });
}
