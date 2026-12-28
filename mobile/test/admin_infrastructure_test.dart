import 'package:covey_mobile/admin/infrastructure.dart';
import 'package:covey_mobile/admin/infrastructure_runners.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'admin_members_support.dart';

const _runner = {
  'id': 'r1-abc',
  'kind': 'remote',
  'name': 'build-host',
  'version': 'v1',
  'last_seen_at': '2026-12-01T10:00:00Z',
  'log_level': 'info',
  'extra_tags': ['gpu'],
  'assigned_images': <String>[],
  'live': {
    'connected': true,
    'version': 'v1',
    'sandboxes': 1,
    'max_sandboxes': 4,
    'features': ['log_shipping'],
    'reported_tags': ['arm64'],
  },
  'capacity': {'total_bytes': 1000000, 'free_bytes': 200000, 'work_dir': '/srv/work'},
};

Instance _instance({
  Map<String, String> failing = const {},
  Map<String, Object> limit = const {'amount': 5, 'unit': 'usd', 'window_secs': 18000},
}) => Instance(
  {
    '/runtimes': [
      {
        'name': 'claude-code',
        'label': 'Claude Code',
        'description': 'An engine',
        'endpoint': {'default': 'https://llm.example.org'},
        'capabilities': {'resume': true},
        'credentials': [
          {'kind': 'api_key', 'label': 'API key', 'secret': 'anthropic_api_key'},
        ],
        'setup': [
          {'text': 'Set `ANTHROPIC_API_KEY`'},
        ],
      },
    ],
    '/runtime-instances': [
      {
        'id': 's1',
        'engine': 'claude-code',
        'display_name': 'Team seat',
        'model': '',
        'env': {'TZ': 'Europe/Berlin'},
        'base_url': '',
        'models': <String>[],
        'effort_levels': <String>[],
        'can_carry_blocking': true,
        'bindings': <Object>[],
        'creds': [
          {
            'ord': 0,
            'kind': 'api_key',
            'secret_key': 'anthropic_api_key',
            'secret_slot': 0,
            'label': 'Main key',
            'limit': limit,
            'usage': {'usd': 1, 'tokens': 10},
            'window_secs': 18000,
            'metered': true,
          },
        ],
      },
    ],
    '/agents': [
      {'id': 'a1', 'display_name': 'Mara', 'runtime': 'claude-code', 'runtime_id': ''},
    ],
    '/secrets': [
      {
        'key': 'anthropic_api_key',
        'values': [
          {'slot': 0, 'prefix': 'sk-'},
        ],
      },
    ],
    '/workplaces': [
      {
        'name': 'dev',
        'label': 'Developer',
        'description': 'Tools',
        'image': 'ghcr.io/example/dev@sha256:0123456789abcdef',
        'tag': 'dev-v1',
        'available': false,
        'kind': 'own',
        'agents': <Object>[],
        'provides': {
          'tools': [
            {'name': 'go', 'version': '1.2'},
          ],
        },
      },
    ],
    '/service-images': [
      {'id': 'p1', 'pattern': 'postgres:*', 'note': 'db'},
    ],
    '/runners': [_runner],
    '/runners/health': {
      'ready': false,
      'problems': ['no image'],
    },
    '/runners/registration-tokens': [
      {'id': 't1', 'created_at': '2026-12-01T10:00:00Z', 'expires_at': '2099-01-01T00:00:00Z'},
    ],
    '/platform/home-store': {'enabled': true, 'bytes': 100, 'logical_bytes': 400, 'agents': 2},
    '/runners/r1-abc/logs': [
      {'id': 1, 'ts': '2026-12-01T10:00:00Z', 'level': 'info', 'msg': 'started', 'agent_id': 'a1-xyz'},
    ],
  },
  answers: {
    'POST /runners/registration-tokens': {'token': 'made-up-token'},
    'POST /platform/home-store/cleanup?preview=true': {'preview': true, 'blocks_removed': 3, 'freed_bytes': 100},
  },
  failing: failing,
);

/// The runner lists read again on a timer; the tree goes before the test ends.
Future<void> _leave(WidgetTester tester) => tester.pumpWidget(const SizedBox());

void main() {
  testWidgets('seats: create, environment, limit, pause, move, remove', (tester) async {
    final i = _instance();
    await show(tester, InfrastructurePage(i.admin()));
    expect(find.text('Team seat'), findsOneWidget);

    await tap(tester, button('Create seat'));
    await choose(tester, find.text('—'), 'Claude Code');
    await type(tester, field('Name'), 'Second');
    await tap(tester, find.byKey(const ValueKey('sheet-save')));
    expect(i.bodyOf('POST /runtime-instances'), {'engine': 'claude-code', 'display_name': 'Second'});

    await tap(tester, button('Environment (1)'));
    await type(tester, field('Environment variables of the sandbox'), 'TZ=UTC\n# c\nA=b=c');
    await tap(tester, button('Save environment'));
    expect(i.bodyOf('PUT /runtime-instances/s1/env'), {
      'env': {'TZ': 'UTC', 'A': 'b=c'},
    });

    await tap(tester, find.byTooltip('pause'));
    expect(i.bodyOf('PATCH /runtime-instances/s1/credentials/0'), {'paused': true});
    i.writes.clear();
    await tap(tester, find.byTooltip('Limit'));
    await type(tester, field('Cap'), '9');
    await tap(tester, button('Save limit'));
    expect(i.bodyOf('PATCH /runtime-instances/s1/credentials/0'), {
      'limit': {'amount': 9, 'unit': 'usd', 'window_secs': 18000},
    });

    await tap(tester, button('Move Mara here'));
    expect(i.bodyOf('POST /agents/a1/runtime-instance'), {'runtime_id': 's1'});

    await tap(tester, find.byTooltip('Delete').first);
    await tap(tester, find.byKey(const ValueKey('confirm-yes')));
    expect(i.writes.last.$1, 'DELETE /runtime-instances/s1');
  });

  testWidgets('what was used without a limit carries one currency sign', (tester) async {
    final i = _instance(limit: const {'amount': 0, 'unit': '', 'window_secs': 0});
    await show(tester, InfrastructurePage(i.admin()));
    final line = tester.widget<Text>(find.textContaining(r'1.00 $')).data!;
    expect(r'$'.allMatches(line), hasLength(1));
  });

  testWidgets('another role changes no seat', (tester) async {
    final i = _instance();
    await show(tester, InfrastructurePage(i.admin(role: 'agent_owner')));
    expect(find.text('Create seat'), findsNothing);
    expect(find.byTooltip('Delete'), findsNothing);
    expect(find.byTooltip('pause'), findsNothing);
  });

  testWidgets('workplaces and service images', (tester) async {
    final i = _instance();
    await show(tester, InfrastructurePage(i.admin()));
    await tap(tester, find.byKey(const ValueKey('infra:workplaces')));
    await tap(tester, button('Fetch now'));
    expect(i.writes.last.$1, 'POST /workplaces/dev/pull');
    await tap(tester, button('Add a workplace of your own'));
    await type(tester, field('Name (what you pick on the agent)'), 'mine');
    await type(tester, field('Image'), 'registry.example.org/x:1');
    await tap(tester, find.byKey(const ValueKey('sheet-save')));
    expect((i.bodyOf('POST /workplaces') as Map)['image'], 'registry.example.org/x:1');
    await tap(tester, find.byTooltip('Delete'));
    await tap(tester, find.byKey(const ValueKey('confirm-yes')));
    expect(i.writes.last.$1, 'DELETE /workplaces/dev');
    await tap(tester, find.byTooltip('Remove'));
    await tap(tester, find.byKey(const ValueKey('confirm-yes')));
    expect(i.writes.last.$1, 'DELETE /service-images/p1');
  });

  testWidgets('runners: tokens, cleanup, pause, and the host\'s own page', (tester) async {
    final i = _instance();
    await show(tester, InfrastructurePage(i.admin()));
    await tap(tester, find.byKey(const ValueKey('infra:runners')));
    expect(find.text('no image'), findsOneWidget);
    await tap(tester, button('Create a registration token'));
    expect(find.textContaining('--token made-up-token'), findsOneWidget);
    await tap(tester, find.byTooltip('Revoke'));
    await tap(tester, find.byKey(const ValueKey('confirm-yes')));
    expect(i.writes.last.$1, 'POST /runners/registration-tokens/t1/revoke');
    await tap(tester, button('Preview'));
    await tap(tester, button('Clean up now'));
    await tap(tester, find.byKey(const ValueKey('confirm-yes')));
    expect(i.writes.last.$1, 'POST /platform/home-store/cleanup?preview=false');
    await tap(tester, find.byTooltip('Pause'));
    expect(i.bodyOf('PATCH /runners/r1-abc'), {'paused': true});

    i.writes.clear();
    await tap(tester, find.byKey(const ValueKey('runner:r1-abc')));
    await type(tester, field('Name'), 'renamed');
    await tap(tester, find.widgetWithText(FilledButton, 'Save').first);
    expect(i.bodyOf('PATCH /runners/r1-abc'), {'name': 'renamed'});

    await tap(tester, find.byKey(const ValueKey('runner:workplaces')));
    await tap(tester, button('Developer'));
    expect(i.bodyOf('POST /runners/r1-abc/pull'), {'workplace': 'dev'});

    await tap(tester, find.byKey(const ValueKey('runner:log')));
    expect(find.textContaining('started'), findsOneWidget);
    await tap(tester, find.byKey(const ValueKey('sends:debug')));
    expect(i.bodyOf('POST /runners/r1-abc/log-level'), {'level': 'debug'});
    await tap(tester, button('agent a1'));
    expect(i.asked.last, contains('agent=a1-xyz'));

    await tap(tester, find.byKey(const ValueKey('runner:maintenance')));
    await tap(tester, find.widgetWithText(SwitchListTile, 'Update automatically'));
    expect(i.writes.last.$2, {'auto_update': false});
    await tap(tester, button('Update to the newest version'));
    expect(i.writes.last.$1, 'POST /runners/r1-abc/update');
    await tap(tester, button('Delete registration'));
    await tap(tester, find.byKey(const ValueKey('confirm-yes')));
    expect(i.writes.last.$1, 'DELETE /runners/r1-abc');
    await _leave(tester);
  });

  testWidgets('a role that does not manage runners only reads; a refusal is shown', (tester) async {
    final i = _instance();
    await show(tester, InfrastructurePage(i.admin(role: 'auditor')));
    await tap(tester, find.byKey(const ValueKey('infra:runners')));
    expect(find.byTooltip('Pause'), findsNothing);
    expect(find.text('Create a registration token'), findsNothing);
    await _leave(tester);

    final refused = _instance(failing: {'PATCH /runners/r1-abc': 'not yours'});
    await show(tester, InfrastructurePage(refused.admin()));
    await tap(tester, find.byKey(const ValueKey('infra:runners')));
    await tap(tester, find.byTooltip('Pause'));
    expect(find.text('not yours'), findsOneWidget);
    await _leave(tester);
  });

  for (final size in sizes) {
    testWidgets('fits $size', (tester) async {
      final i = _instance();
      Future<void> scroll() async {
        for (var n = 0; n < 10; n++) {
          await tester.drag(find.byType(ListView).last, const Offset(0, -500));
          await tester.pump();
        }
      }

      await show(tester, InfrastructurePage(i.admin()), size: size);
      for (final tab in ['runtimes', 'workplaces', 'runners']) {
        await tap(tester, find.byKey(ValueKey('infra:$tab')));
        await scroll();
        expect(tester.takeException(), isNull, reason: tab);
        await tester.drag(find.byType(ListView).last, const Offset(0, 20000));
        await settle(tester);
      }
      await show(tester, RunnerPage(i.admin(), id: 'r1-abc'), size: size);
      for (final tab in ['identity', 'workplaces', 'log', 'state', 'maintenance']) {
        await tap(tester, find.byKey(ValueKey('runner:$tab')));
        await scroll();
        expect(tester.takeException(), isNull, reason: tab);
        await tester.drag(find.byType(ListView).last, const Offset(0, 20000));
        await settle(tester);
      }
      await _leave(tester);
    });
  }
}
