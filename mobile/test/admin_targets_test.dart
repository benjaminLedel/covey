import 'package:covey_mobile/admin/targets.dart';
import 'package:covey_mobile/admin/targets_bits.dart';
import 'package:covey_mobile/admin/targets_setup.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'admin_targets_support.dart';

final _long = 'A target system with a rather long description that has to wrap. ' * 3;

Map<String, Object?> _get({bool enabled = false}) => {
  '/targets': [
    {
      'name': 'zammad',
      'label': 'Zammad',
      'description': _long,
      'kind': 'builtin',
      'category': 'ticketing',
      'enabled': true,
      'setup_doc': 'Create a token.',
    },
    {
      'name': 'weather',
      'label': 'Weather service with a long name for narrow windows',
      'kind': 'mcp',
      'enabled': enabled,
      'manifest': {
        'url': 'https://mcp.example.org/mcp',
        'tools': [
          {'name': 'forecast', 'description': 'Says the weather.\nSecond line.'},
        ],
      },
    },
  ],
  '/teamsapp': {
    'available': true,
    'site_configured': true,
    'bot': {'name': 'covey', 'app_id': 'app-1', 'tenant_id': 'tenant-1'},
    'endpoint': 'https://c.example.org/api/webhooks/teamsapp/1',
    'redirect_uris': ['https://c.example.org/api/teamsapp/signin'],
    'sso_resource': 'api://c.example.org/app-1',
    'channel_agents': <String, Object?>{},
  },
  '/teamsapp/channels': [
    {'team': 'Support', 'channel': 'General', 'channel_id': 'c1'},
  ],
  '/teamsuser': {
    'available': true,
    'can_delegate': true,
    'me': 'h1',
    'delegations': [
      {'agent_id': 'a1', 'human_id': 'h1', 'ms_user': 'ada@example.org'},
    ],
  },
  '/agents': [
    {'id': 'a1', 'slug': 'bo', 'display_name': 'Bo', 'status': 'idle', 'hired_at': '2026-01-01T00:00:00Z'},
  ],
  '/agents/a1/config': {
    'version': 3,
    'files': {'SOUL.md': 'me', 'ACCESS.md': '- system: github\n- system: zammad scope: read\n'},
  },
  '/targets/zammad/setup': {
    'name': 'zammad',
    'label': 'Zammad',
    'enabled': true,
    'credentials': [
      {'key': 'zammad_url', 'kind': 'url', 'stored': true},
      {'key': 'zammad_token', 'kind': 'token', 'stored': true},
    ],
    'scopes': ['read', 'write', 'admin'],
    'webhook': {
      'supported': true,
      'url': 'https://c.example.org/api/webhooks/zammad/<agent-slug>',
      'secret_env': 'zammad_webhook_secret',
      'secret_set': false,
    },
    'probe': true,
    'agents': [
      {'id': 'a1', 'slug': 'bo', 'display_name': 'Bo', 'access': false},
    ],
    'setup_doc': 'Create a token.',
  },
  '/marketplace': {
    'enabled': true,
    'source': 'https://plugins.example.org/index.json',
    'error': 'timeout',
    'entries': [
      {
        'name': 'jira',
        'label': 'Jira',
        'description': _long,
        'kind': 'wasm',
        'publisher': 'Example',
        'version': '1.0',
        'homepage': 'https://example.org',
      },
      {'name': 'old', 'label': 'Old', 'kind': 'custom', 'publisher': 'Example', 'installed': true},
    ],
  },
  '/integrations/github': {'can_create': true, 'installed': false},
};

void main() {
  setUpAll(initializeDateFormatting);

  testWidgets('lists the systems, filters, and fits every width', (tester) async {
    await atAllSizes(tester, () => TargetsPage(admin(get: _get())));
    await pumpPage(tester, TargetsPage(admin(get: _get())));
    expect(find.text('Zammad'), findsOneWidget);
    await type(tester, 'targets-search', 'weather');
    expect(there('target:zammad'), isFalse);
    expect(there('target:weather'), isTrue);
    await type(tester, 'targets-search', '');
    await tap(tester, 'targets:active');
    expect(there('target:weather'), isFalse);
    await tap(tester, 'targets:store');
    expect(there('catalog-install:jira'), isTrue);
  });

  testWidgets('a role without the right sees no action', (tester) async {
    await pumpPage(tester, TargetsPage(admin(get: _get(), role: 'member')));
    expect(there('targets-mcp'), isFalse);
    expect(there('target-setup:zammad'), isFalse);
    expect(there('teams-edit'), isFalse);
    expect(there('teams-connect'), isFalse);
    expect(there('teams-revoke:a1'), isFalse);
    await tap(tester, 'targets:store');
    expect(there('catalog-install:jira'), isFalse);
    expect(there('catalog-remove:old'), isFalse);
  });

  testWidgets('details: activate, discover and delete; a server error is shown', (tester) async {
    final sent = <(String, Object?)>[];
    await pumpPage(
      tester,
      TargetsPage(admin(get: _get(), sent: sent, fail: {'POST /targets/weather/discover': (502, 'no answer')})),
    );
    await tap(tester, 'target:weather');
    await tap(tester, 'target-toggle');
    await type(tester, 'target-token', 't0ken');
    await tap(tester, 'target-discover');
    expect(find.text('no answer'), findsOneWidget);
    await tap(tester, 'target-delete');
    await tap(tester, 'confirm-yes');
    expect(sent.map((s) => s.$1), [
      'PATCH /targets/weather',
      'POST /targets/weather/discover',
      'DELETE /targets/weather',
    ]);
    expect(sent[0].$2, {'enabled': true});
    expect(sent[1].$2, {'token': 't0ken'});
  });

  testWidgets('a manifest and an MCP server are sent', (tester) async {
    final sent = <(String, Object?)>[];
    await pumpPage(tester, TargetsPage(admin(get: _get(), sent: sent)));
    await tap(tester, 'targets-manifest');
    await type(tester, 'manifest', '{"name":"x"}');
    await tap(tester, 'sheet-save');
    expect(
      [sent.last.$1, sent.last.$2],
      [
        'POST /targets',
        {'name': 'x'},
      ],
    );
    await tap(tester, 'targets-mcp');
    await type(tester, 'mcp-name', 'news');
    await type(tester, 'mcp-url', 'https://mcp.example.org');
    await tap(tester, 'sheet-save');
    expect(sent.last.$1, 'POST /targets/mcp');
    expect((sent.last.$2 as Map)['name'], 'news');
  });

  testWidgets('the catalogue installs, removes and opens the source', (tester) async {
    final sent = <(String, Object?)>[];
    final opened = <Uri>[];
    openBrowser = (u) async {
      opened.add(u);
      return true;
    };
    await pumpPage(tester, TargetsPage(admin(get: _get(), sent: sent)));
    await tap(tester, 'targets:store');
    await tap(tester, 'catalog-install:jira');
    await tap(tester, 'catalog-remove:old');
    await tap(tester, 'confirm-yes');
    await tap(tester, 'catalog-source:jira');
    expect(sent.map((s) => s.$1), ['POST /marketplace/jira/install', 'DELETE /targets/old']);
    expect(opened.single.toString(), 'https://example.org');
  });

  testWidgets('Teams: bot, channel default and revoking', (tester) async {
    final sent = <(String, Object?)>[];
    await pumpPage(tester, TargetsPage(admin(get: _get(), sent: sent)));
    await tap(tester, 'teams-edit');
    await type(tester, 'teams-secret', 's3cret');
    await tap(tester, 'sheet-save');
    expect(sent.last.$1, 'PUT /teamsapp/bot');
    expect((sent.last.$2 as Map)['secret'], 's3cret');
    expect(find.text('s3cret'), findsNothing);
    await tap(tester, 'teams-channels');
    await tap(tester, 'channel:c1');
    await tester.tap(find.text('Bo').last);
    await settle(tester);
    expect(
      [sent.last.$1, sent.last.$2],
      [
        'PUT /teamsapp/channel-agent',
        {'channel_id': 'c1', 'agent_id': 'a1'},
      ],
    );
    await tap(tester, 'teams-revoke:a1');
    await tap(tester, 'confirm-yes');
    expect(sent.last.$1, 'DELETE /teamsuser/delegations/a1');
  });

  testWidgets('the assistant writes the access over the config as read, then hands out the keys', (tester) async {
    final sent = <(String, Object?)>[];
    await pumpPage(tester, TargetSetupPage(admin(get: _get(), sent: sent), 'zammad'));
    await tap(tester, 'setup-step:credentials');
    await type(tester, 'cred:zammad_token', 'abc');
    await tap(tester, 'cred-save:zammad_token');
    expect(
      [sent.last.$1, sent.last.$2],
      [
        'PUT /secrets/zammad_token',
        {'value': 'abc', 'sensitive': true},
      ],
    );
    expect(find.text('abc'), findsNothing);

    await tap(tester, 'setup-step:access');
    await tap(tester, 'setup-agent');
    await tester.tap(find.text('Bo (bo)').last);
    await settle(tester);
    sent.clear();
    await tap(tester, 'setup-access');
    expect(sent.map((s) => s.$1), [
      'PUT /agents/a1/config',
      'PUT /secrets/zammad_url/agents/a1',
      'PUT /secrets/zammad_token/agents/a1',
    ]);
    expect((sent.first.$2 as Map)['files'], {
      'SOUL.md': 'me',
      'ACCESS.md': '- system: github\n- system: zammad scope: read,write\n',
    });

    await tap(tester, 'setup-step:probe');
    await tap(tester, 'setup-probe');
    expect(
      [sent.last.$1, sent.last.$2],
      [
        'POST /targets/zammad/probe',
        {'agent_id': 'a1'},
      ],
    );
  });

  testWidgets('nothing is saved while the config cannot be read', (tester) async {
    final sent = <(String, Object?)>[];
    await pumpPage(
      tester,
      TargetSetupPage(admin(get: _get(), sent: sent, fail: {'GET /agents/a1/config': (500, 'broken')}), 'zammad'),
    );
    await tap(tester, 'setup-step:access');
    await tap(tester, 'setup-agent');
    await tester.tap(find.text('Bo (bo)').last);
    await settle(tester);
    expect(find.text('broken'), findsOneWidget);
    await tap(tester, 'setup-access');
    expect(sent, isEmpty);
  });

  testWidgets('the assistant fits every width', (tester) async {
    await atAllSizes(tester, () => TargetSetupPage(admin(get: _get()), 'zammad'));
  });
}
