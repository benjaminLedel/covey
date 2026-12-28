import 'api.dart';

/// One side of a mail server (#984); security is tls or starttls.
typedef MailEndpoint = ({String host, int port, String security});

typedef Mailbox = ({String address, bool automatic, String wake, DateTime? seenAt, String error});

/// Where an address is served, as far as its domain says.
typedef MailFound = ({MailEndpoint? imap, MailEndpoint? smtp, String user, bool microsoft});

class AgentMailbox {
  AgentMailbox.fromJson(Map<String, dynamic> j)
    : domain = j['domain'] as String? ?? '',
      mayChange = j['may_change'] as bool? ?? false,
      mailbox = switch (j['mailbox']) {
        final Map<String, dynamic> m => (
          address: m['address'] as String? ?? '',
          automatic: m['automatic'] as bool? ?? false,
          wake: m['wake'] as String? ?? 'known',
          seenAt: DateTime.tryParse(m['seen_at'] as String? ?? '')?.toLocal(),
          error: m['error'] as String? ?? '',
        ),
        _ => null,
      };

  /// Where covey can create an address itself; empty without a server.
  final String domain;
  final bool mayChange;
  final Mailbox? mailbox;
}

MailEndpoint? _endpoint(Object? j) => j is! Map<String, dynamic>
    ? null
    : (
        host: j['host'] as String? ?? '',
        port: (j['port'] as num?)?.toInt() ?? 0,
        security: j['security'] as String? ?? 'tls',
      );

Map<String, dynamic> _json(MailEndpoint e) => {'host': e.host, 'port': e.port, 'security': e.security};

extension MailboxApi on CoveyApi {
  Future<AgentMailbox> mailbox(String agentId) async =>
      AgentMailbox.fromJson(await get('/agents/$agentId/mailbox') as Map<String, dynamic>);

  Future<void> giveMailbox(String agentId, String name) => post('/agents/$agentId/mailbox', {'name': name});

  Future<MailFound> findMailServer(String agentId, String address) async {
    final j = await post('/agents/$agentId/mailbox/find', {'address': address}) as Map<String, dynamic>;
    return (
      imap: _endpoint(j['imap']),
      smtp: _endpoint(j['smtp']),
      user: j['user'] as String? ?? '',
      microsoft: j['microsoft'] as bool? ?? false,
    );
  }

  Future<void> putMailbox(
    String agentId, {
    required String address,
    required String user,
    required String password,
    required MailEndpoint imap,
    required MailEndpoint smtp,
    required bool checked,
  }) => put('/agents/$agentId/mailbox', {
    'address': address,
    'user': user,
    'password': password,
    'imap': _json(imap),
    'smtp': _json(smtp),
    'checked': checked,
  });

  Future<void> wakeByMail(String agentId, String wake) => patch('/agents/$agentId/mailbox', {'wake': wake});

  Future<void> deleteMailbox(String agentId) => delete('/agents/$agentId/mailbox');
}

/// The name of an agent as the part before the @.
String mailName(String name) {
  const plain = {
    'ä': 'ae', 'ö': 'oe', 'ü': 'ue', 'ß': 'ss', 'á': 'a', 'à': 'a', 'â': 'a', 'ã': 'a', 'å': 'a', 'é': 'e', //
    'è': 'e', 'ê': 'e', 'ë': 'e', 'í': 'i', 'ì': 'i', 'î': 'i', 'ï': 'i', 'ó': 'o', 'ò': 'o', 'ô': 'o', //
    'õ': 'o', 'ú': 'u', 'ù': 'u', 'û': 'u', 'ç': 'c', 'ñ': 'n', 'ł': 'l', 'ś': 's', 'ż': 'z', 'ź': 'z', 'ń': 'n',
  };
  return name
      .toLowerCase()
      .split('')
      .map((c) => plain[c] ?? c)
      .join()
      .replaceAll(RegExp('[^a-z0-9]+'), '.')
      .replaceAll(RegExp(r'^\.+|\.+$'), '');
}
