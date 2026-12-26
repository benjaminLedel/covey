import 'api.dart';

/// Where an agent may use somebody's details without asking again (#962).
typedef DetailConsent = ({String id, String agent, String site, List<String> fields});

/// A person's own details: the fields there are, what is known, what was
/// allowed for good.
typedef MyDetails = ({List<String> fields, Map<String, String> details, List<DetailConsent> consents});

extension DetailsApi on CoveyApi {
  Future<MyDetails> myDetails() async {
    final j = await get('/me/details') as Map<String, dynamic>;
    List<String> names(Object? l) => [...?(l as List?)?.whereType<String>()];
    return (
      fields: names(j['fields']),
      details: {for (final MapEntry(:key, :value) in (j['details'] as Map? ?? const {}).entries) '$key': '$value'},
      consents: [
        for (final c in (j['consents'] as List? ?? const []).cast<Map<String, dynamic>>())
          (
            id: c['id'] as String? ?? '',
            agent: c['agent'] as String? ?? '',
            site: c['site'] as String? ?? '',
            fields: names(c['fields']),
          ),
      ],
    );
  }

  Future<void> putMyDetails(Map<String, String> details) => put('/me/details', details);

  Future<void> withdrawDetails(String consent) => delete('/me/details/consents/$consent');

  /// Answers a task that waits for them; [always] holds for the site from now
  /// on.
  Future<void> shareDetails(String taskId, Map<String, String> details, {required bool always}) =>
      post('/tasks/$taskId/details', {'always': always, 'details': details});
}
