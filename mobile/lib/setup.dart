import 'api.dart';
import 'face.dart';
import 'models.dart';

// The setup of an organisation (#873, spec/20), as the web's onboarding does
// it: a credential for the model, what the organisation does, the first
// colleague and its first task. Every step also goes by hand on the web.

/// The roles the setup routes answer.
bool maySetUp(String role) => role == 'org_admin' || role == 'agent_owner';

/// How one engine is paid for: an API key or a subscription.
typedef EngineCredential = ({String kind, String label, String secret});

typedef Engine = ({String name, String label, List<EngineCredential> credentials});

String _s(Object? v) => v is String ? v : '';
List<T> _list<T>(Object? v, T Function(Map<String, dynamic>) of) => [
  for (final e in (v is List ? v : const []))
    if (e is Map<String, dynamic>) of(e),
];

class SetupState {
  SetupState.fromJson(Map<String, dynamic> j)
    : engineDone = j['engine_done'] as bool? ?? false,
      orgDone = j['org_done'] as bool? ?? false,
      peopleDone = j['people_done'] as bool? ?? false,
      peopleId = _s(j['people_id']),
      closed = j['closed'] as bool? ?? false,
      orgName = _s(j['org_name']),
      orgDescription = _s(j['org_description']),
      llmAvailable = j['llm_available'] as bool? ?? false,
      engines = [
        for (final e in _list<Engine>(
          j['engines'],
          (e) => (
            name: _s(e['name']),
            label: _s(e['label']),
            credentials: _list(
              e['credentials'],
              (c) => (kind: _s(c['kind']), label: _s(c['label']), secret: _s(c['secret'])),
            ),
          ),
        ))
          if (e.credentials.isNotEmpty) e,
      ];

  final bool engineDone;
  final bool orgDone;
  final bool peopleDone;

  /// The People department, where there is one.
  final String peopleId;

  /// Somebody ended the setup as it stood.
  final bool closed;
  final String orgName;
  final String orgDescription;

  /// Whether a new colleague can be written for this organisation, or comes
  /// from the template as it is.
  final bool llmAvailable;
  final List<Engine> engines;

  int get done => [engineDone, orgDone, peopleDone].where((d) => d).length;
  bool get open => !closed && done < 3;
}

/// A role somebody can be hired for.
class AgentTemplate {
  AgentTemplate.fromJson(Map<String, dynamic> j)
    : id = _s(j['id']),
      name = _s(j['name']),
      description = _s(j['description']),
      slug = _s(((j['bundle'] as Map?)?['agent'] as Map?)?['slug']),
      look = switch (((j['bundle'] as Map?)?['agent'] as Map?)?['look']) {
        final Map<String, dynamic> l => BirdLook.fromJson(l),
        _ => null,
      };

  final String id;
  final String name;
  final String description;

  /// The slug its bundle names; empty where it names none.
  final String slug;

  /// The bird its bundle brings; null where it leaves that to the slug.
  final BirdLook? look;

  /// What it is for, in its own words.
  String get work => '$name $description';

  /// What its bird is drawn from: a template is no colleague yet.
  String get bird => slug.isNotEmpty ? slug : name;
}

/// The setup where it is still open for this seat; null where it is done,
/// closed, or the instance does not say.
Future<SetupState?> openSetup(CoveyApi api) async {
  try {
    final state = await api.setupState();
    return state.open ? state : null;
  } on ApiException {
    return null;
  }
}

extension Setup on CoveyApi {
  Future<SetupState> setupState() async => SetupState.fromJson(await get('/setup/state') as Map<String, dynamic>);
  Future<void> closeSetup() => post('/setup/close', const {});
  Future<void> setMyName(String name) => patch('/auth/me', {'display_name': name});

  /// Checked by the server against the provider before it is stored.
  Future<void> setupEngine({required String engine, required String kind, required String value}) =>
      post('/setup/engine', {'engine': engine, 'kind': kind, 'value': value});
  Future<void> setupOrg({required String name, required String description}) =>
      post('/setup/org', {'name': name, 'description': description});

  Future<AgentDetail> setupPeople({required String language, required bool onboard}) async {
    final out = await post('/setup/people?lang=$language', {'onboard': onboard}) as Map<String, dynamic>;
    return AgentDetail.fromJson(out['agent'] as Map<String, dynamic>);
  }

  Future<List<AgentTemplate>> templates(String language) async =>
      _list(await get('/templates?lang=$language'), AgentTemplate.fromJson);

  /// A draft from [template], under a rolled name: a template names a role,
  /// not a person.
  Future<AgentDetail> draftFrom(AgentTemplate template, String language) async {
    final rolled = await rollName(language, work: template.work);
    final out =
        await post('/templates/${template.id}/instantiate', {'slug': rolled.slug, 'display_name': rolled.name})
            as Map<String, dynamic>;
    return AgentDetail.fromJson(out['agent'] as Map<String, dynamic>);
  }

  /// A new agent as somebody put it together (#889): from [template], or with
  /// [job] as its brief. What the instance wants done by hand comes back as
  /// warnings.
  Future<({AgentDetail agent, List<String> warnings})> newAgent({
    AgentTemplate? template,
    required String name,
    required String slug,
    required BirdLook look,
    String soul = '',
  }) async {
    final who = {'slug': slug, 'display_name': name, 'look': look.toJson()};
    if (template != null) {
      final out = await post('/templates/${template.id}/instantiate', who) as Map<String, dynamic>;
      return (
        agent: AgentDetail.fromJson(out['agent'] as Map<String, dynamic>),
        warnings: [for (final w in (out['warnings'] as List? ?? const [])) _s(w)],
      );
    }
    final agent = AgentDetail.fromJson(await post('/agents', who) as Map<String, dynamic>);
    await put('/agents/${agent.id}/config', {
      'files': {'SOUL.md': soul},
    });
    return (agent: agent, warnings: const <String>[]);
  }

  /// A proposed name whose bird fits [work], a role or a description (#901).
  /// An instance older than that draws one without it.
  Future<({String name, String slug})> rollName(String language, {String work = ''}) async {
    Object? answer;
    try {
      answer = await post('/names/roll?lang=$language', {'for': work});
    } on ApiException catch (e) {
      if (e.status != 404 && e.status != 405) rethrow;
      answer = await get('/names/roll?lang=$language');
    }
    final j = answer as Map<String, dynamic>;
    return (name: _s(j['name']), slug: _s(j['slug']));
  }

  /// An empty look goes back to the slug's bird. False where the instance is
  /// older than looks: it ignores the field and answers without it.
  Future<bool> setLook(String id, BirdLook look) async {
    final j = await patch('/agents/$id/profile', {'look': look.toJson()}) as Map<String, dynamic>;
    AgentDetail.fromJson(j);
    return look.isEmpty || j['look'] is Map;
  }

  Future<void> hire(String id) => post('/agents/$id/hire', const {});
}
