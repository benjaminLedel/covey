import 'api.dart';

/// A login an agent signs in with (#961); the password is never given back.
typedef AgentLogin = ({String site, String username, bool code});

extension LoginsApi on CoveyApi {
  Future<List<AgentLogin>> logins(String agentId) async => [
    for (final l in (await get('/agents/$agentId/logins') as List? ?? const []).cast<Map<String, dynamic>>())
      (site: l['site'] as String? ?? '', username: l['username'] as String? ?? '', code: l['code'] as bool? ?? false),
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

  Future<void> deleteLogin(String agentId, String site) =>
      delete('/agents/$agentId/logins?site=${Uri.encodeQueryComponent(site)}');
}
