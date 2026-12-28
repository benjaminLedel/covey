import 'package:flutter/foundation.dart';

import 'api.dart';

/// A person's own account at Google or Microsoft, and who works in it (#985).
typedef Connection = ({
  String provider,
  String email,
  List<String> capabilities,
  bool ended,
  List<({String id, String name, String org})> agents,
});

typedef MyConnections = ({List<String> offered, List<Connection> connections});

/// Counts up when a sign-in came back from the browser, so that what shows
/// the accounts reads them again.
final connectionsChanged = ValueNotifier<int>(0);

String providerName(String provider) => switch (provider) {
  'google' => 'Google',
  'microsoft' => 'Microsoft',
  _ => provider,
};

const connectAreas = ['mail', 'calendar', 'files'];

/// 'none', 'read' or 'write' per area.
Map<String, String> rightsOf(List<String> caps) => {
  for (final a in connectAreas)
    a: caps.contains('$a:write')
        ? 'write'
        : caps.contains('$a:read')
        ? 'read'
        : 'none',
};

/// Where the provider lists the apps with access.
Uri providerApps(String provider, String email) => Uri.parse(
  provider == 'google'
      ? 'https://myaccount.google.com/connections'
      : RegExp(r'@(outlook|hotmail|live|msn)\.', caseSensitive: false).hasMatch(email)
      ? 'https://account.live.com/consent/Manage'
      : 'https://myapps.microsoft.com',
);

Connection _connection(Map<String, dynamic> j) => (
  provider: j['provider'] as String? ?? '',
  email: j['email'] as String? ?? '',
  capabilities: [...?(j['capabilities'] as List?)?.whereType<String>()],
  ended: j['ended'] as bool? ?? false,
  agents: [
    for (final a in (j['agents'] as List? ?? const []).cast<Map<String, dynamic>>())
      (id: a['id'] as String? ?? '', name: a['name'] as String? ?? '', org: a['org'] as String? ?? ''),
  ],
);

extension ConnectionsApi on CoveyApi {
  Future<MyConnections> myConnections() async {
    final j = await get('/me/connections') as Map<String, dynamic>;
    return (
      offered: [...?(j['offered'] as List?)?.whereType<String>()],
      connections: [
        for (final c in (j['connections'] as List? ?? const []).cast<Map<String, dynamic>>()) _connection(c),
      ],
    );
  }

  /// Begins a sign-in; the answer is the provider's page. It comes back to
  /// the app as covey://connect.
  Future<Uri> startConnection(String provider, Map<String, String> rights, {String? agentId}) async {
    final j = await post('/me/connections/$provider', {
      'capabilities': [
        for (final MapEntry(:key, :value) in rights.entries)
          if (value != 'none') '$key:$value',
      ],
      'agent_id': ?agentId,
      'app': true,
    });
    return Uri.parse((j as Map)['url'] as String);
  }

  /// Ends it with this login; one that somebody else began connects nothing.
  Future<Connection> finishConnection(String state, String code) async {
    final j = await post('/me/connections/finish', {'state': state, 'code': code}) as Map<String, dynamic>;
    return _connection(j['connection'] as Map<String, dynamic>);
  }

  Future<void> shareConnection(String provider, String agentId) =>
      put('/me/connections/$provider/agents/$agentId', const {});
  Future<void> unshareConnection(String provider, String agentId) =>
      delete('/me/connections/$provider/agents/$agentId');

  /// Whether the provider ended the access as well.
  Future<bool> endConnection(String provider) async =>
      ((await delete('/me/connections/$provider')) as Map?)?['ended'] as bool? ?? false;
}
