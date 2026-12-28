import 'api.dart';

/// A login an agent signs in with (#961); the password is never given back.
typedef AgentLogin = ({String site, String username, bool code, bool own});

/// Where an agent is signed in (#980); [by] is the person who did it for it.
typedef AgentSession = ({String site, DateTime? since, String by});

extension LoginsApi on CoveyApi {
  Future<List<AgentLogin>> logins(String agentId) async => [
    for (final l in (await get('/agents/$agentId/logins') as List? ?? const []).cast<Map<String, dynamic>>())
      (
        site: l['site'] as String? ?? '',
        username: l['username'] as String? ?? '',
        code: l['code'] as bool? ?? false,
        own: l['own'] as bool? ?? false,
      ),
  ];

  /// Stores one, over what was there for the site, and wakes the work that
  /// waited for it.
  Future<void> putLogin(
    String agentId, {
    required String site,
    required String username,
    required String password,
    String codeKey = '',
  }) => put('/agents/$agentId/logins', {'site': site, 'username': username, 'password': password, 'code_key': codeKey});

  Future<List<AgentSession>> sessions(String agentId) async => [
    for (final s in (await get('/agents/$agentId/sessions') as List? ?? const []).cast<Map<String, dynamic>>())
      (
        site: s['site'] as String? ?? '',
        since: DateTime.tryParse(s['since'] as String? ?? '')?.toLocal(),
        by: s['by'] as String? ?? '',
      ),
  ];

  /// Signs the agent out of a site.
  Future<void> deleteSession(String agentId, String site) =>
      delete('/agents/$agentId/sessions?site=${Uri.encodeQueryComponent(site)}');

  Future<void> deleteLogin(String agentId, String site) =>
      delete('/agents/$agentId/logins?site=${Uri.encodeQueryComponent(site)}');
}
