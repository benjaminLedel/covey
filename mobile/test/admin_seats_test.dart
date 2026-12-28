import 'package:covey_mobile/admin/infrastructure_runtimes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'admin_members_support.dart';

// The capacity of a seat (#884): keys and subscriptions, their limits, where
// a gateway points, and what the seat says when nobody can work on it.

Map<String, Object?> _cred([Map<String, Object?> more = const {}]) => {
  'ord': 0,
  'kind': 'subscription',
  'secret_key': 'made_up_token',
  'secret_slot': 2,
  'label': 'Team plan',
  'limit': <String, Object?>{},
  'usage': {'usd': 0, 'tokens': 0},
  'window_secs': 18000,
  'metered': false,
  ...more,
};

Instance _instance({
  List<Map<String, Object?>>? creds,
  Map<String, Object?> seat = const {},
  List<Object?>? secrets,
  Map<String, String> failing = const {},
}) => Instance({
  '/runtimes': [
    {
      'name': 'gateway',
      'label': 'Gateway',
      'description': 'An engine',
      'endpoint': {'default': 'https://llm.example.org'},
      'capabilities': {'resume': true},
      'credentials': [
        {'kind': 'subscription', 'label': 'Plan', 'secret': 'made_up_token'},
        {'kind': 'api_key', 'label': 'Key', 'secret': 'made_up_key'},
      ],
    },
  ],
  '/runtime-instances': [
    {
      'id': 's1',
      'engine': 'gateway',
      'display_name': 'Team seat',
      'can_carry_blocking': true,
      'bindings': [
        {'ord': 0, 'agent_id': 'a1', 'reason': 'limit'},
      ],
      'creds': creds ?? [_cred()],
      ...seat,
    },
  ],
  '/agents': [
    {'id': 'a1', 'display_name': 'Mara', 'runtime': 'gateway', 'runtime_id': 's1'},
  ],
  '/secrets':
      secrets ??
      [
        {
          'key': 'made_up_token',
          'values': [
            {'slot': 0, 'prefix': 'aa'},
            {'slot': 2, 'prefix': 'bb'},
          ],
        },
      ],
}, failing: failing);

void main() {
  Future<void> open(WidgetTester tester, Instance i, {String role = 'org_admin'}) => show(
    tester,
    Scaffold(
      body: SingleChildScrollView(child: Runtimes(i.admin(role: role))),
    ),
  );
  const cred = '/runtime-instances/s1/credentials/0';

  testWidgets('capacity is added from a stored key; its name is the engine\'s, not typed', (tester) async {
    final i = _instance(creds: []);
    await open(tester, i);
    expect(find.text('No capacity configured — nobody can work on this seat.'), findsOneWidget);
    await tap(tester, button('Add capacity'));
    await choose(tester, find.text('made_up_token (aa…)'), 'made_up_token #2 (bb…)');
    await type(tester, field('Label'), ' second plan ');
    await tap(tester, find.byKey(const ValueKey('sheet-save')));
    expect(i.bodyOf('POST /runtime-instances/s1/credentials'), {
      'kind': 'subscription',
      'secret_key': 'made_up_token',
      'secret_slot': 2,
      'label': 'second plan',
    });
  });

  testWidgets('without the stored key it says which one is missing and adds nothing', (tester) async {
    final i = _instance(secrets: []);
    await open(tester, i);
    await tap(tester, button('Add capacity'));
    expect(find.textContaining('No secret named “made_up_token” is stored'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('sheet-save'))).onPressed, isNull);
    expect(i.writes, isEmpty);
  });

  testWidgets('a parked capacity says until when and why, and is released by hand', (tester) async {
    final i = _instance(
      creds: [
        _cred({'cooldown_until': '2099-01-01T00:00:00Z', 'cooldown_reason': 'HTTP 429'}),
      ],
    );
    await open(tester, i);
    expect(find.textContaining(RegExp('parked until .*2099.*HTTP 429')), findsOneWidget);
    await tap(tester, find.byTooltip('release'));
    expect(i.bodyOf('PATCH $cred'), {'cooldown': false});
  });

  testWidgets('a cooldown that is over parks nothing', (tester) async {
    await open(
      tester,
      _instance(
        creds: [
          _cred({'cooldown_until': '2020-01-01T00:00:00Z'}),
        ],
      ),
    );
    expect(find.textContaining('parked until'), findsNothing);
    expect(find.byTooltip('release'), findsNothing);
  });

  testWidgets('a paused capacity is resumed, not paused again', (tester) async {
    final i = _instance(
      creds: [
        _cred({'paused_at': '2026-03-02T09:00:00Z'}),
      ],
    );
    await open(tester, i);
    expect(find.textContaining('paused since'), findsOneWidget);
    await tap(tester, find.byTooltip('resume'));
    expect(i.bodyOf('PATCH $cred'), {'paused': false});
  });

  testWidgets('a subscription is limited in tokens, and a comma is a decimal point', (tester) async {
    final i = _instance();
    await open(tester, i);
    await tap(tester, find.byTooltip('Limit'));
    await type(tester, field('Cap'), '2500000');
    await type(tester, field('Window (h)'), '2,5');
    await tap(tester, button('Save limit'));
    expect(i.bodyOf('PATCH $cred'), {
      'limit': {'amount': 2500000, 'unit': 'tokens', 'window_secs': 9000},
    });
  });

  testWidgets('a refused limit stays open with the server\'s words', (tester) async {
    await open(tester, _instance(failing: {'PATCH $cred': 'the window is too long'}));
    await tap(tester, find.byTooltip('Limit'));
    await type(tester, field('Cap'), '7');
    await tap(tester, button('Save limit'));
    expect(find.text('the window is too long'), findsOneWidget);
    expect(tester.widget<TextField>(field('Cap')).controller!.text, '7');
  });

  testWidgets('what was used is told in the limit\'s unit, the provider\'s own figure beside it', (tester) async {
    await open(
      tester,
      _instance(
        creds: [
          _cred({
            'limit': {'amount': 4000000, 'unit': 'tokens', 'window_secs': 18000},
            'usage': {'usd': 3, 'tokens': 1500000},
            'reported': {'window_percent': 40, 'week_percent': -1, 'stale': true},
          }),
        ],
      ),
    );
    expect(find.text('1.5 M of 4.0 M in 5 h (estimated)'), findsOneWidget);
    expect(
      find.text('reported by the provider: 40% of the window, —% of the week · up to an hour old'),
      findsOneWidget,
    );
    expect(find.textContaining('you do not pay it'), findsOneWidget);
    expect(find.text('Mara (dodged — its own capacity was at the limit)'), findsOneWidget);
  });

  testWidgets('capacity is removed after a yes', (tester) async {
    final i = _instance();
    await open(tester, i);
    await tap(tester, find.byTooltip('Delete').last);
    expect(find.text('Really remove this capacity?'), findsOneWidget);
    expect(i.writes, isEmpty);
    await tap(tester, find.byKey(const ValueKey('confirm-yes')));
    expect(i.writes.single.$1, 'DELETE $cred');
  });

  testWidgets('a gateway\'s address and models are saved together', (tester) async {
    final i = _instance(
      seat: {
        'base_url': 'https://old.example.org',
        'models': ['m1'],
        'effort_levels': ['low', 'high'],
      },
    );
    await open(tester, i);
    await tap(tester, button('Endpoint'));
    await type(tester, field('Address of the instance'), ' https://new.example.org ');
    await type(tester, field('Models served there'), 'm1\nm2');
    await tap(tester, button('Save endpoint'));
    final body = i.bodyOf('PUT /runtime-instances/s1/endpoint')! as Map;
    expect(body['base_url'], 'https://new.example.org');
    expect(body['models'], ['m1', 'm2']);
    expect((body['effort_levels'] as List).map((e) => '$e'.trim()), ['low', 'high']);
  });

  testWidgets('a line that is no variable is named, and nothing is saved', (tester) async {
    final i = _instance();
    await open(tester, i);
    await tap(tester, button('Environment'));
    await type(tester, field('Environment variables of the sandbox'), 'TZ=UTC\nnonsense');
    await tap(tester, button('Save environment'));
    expect(find.text('Line 2 is not of the form NAME=value.'), findsOneWidget);
    expect(i.writes, isEmpty);
  });

  testWidgets('another role sees the state of the capacity and none of its levers', (tester) async {
    await open(tester, _instance(), role: 'agent_owner');
    expect(find.textContaining('made_up_token#2'), findsOneWidget);
    for (final lever in ['pause', 'Limit', 'Delete']) {
      expect(find.byTooltip(lever), findsNothing);
    }
    expect(find.text('Add capacity'), findsNothing);
    expect(find.text('Create seat'), findsNothing);
  });
}
