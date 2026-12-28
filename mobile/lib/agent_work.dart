import 'dart:typed_data';

import 'api.dart';
import 'models.dart';

// What the panel beside a conversation shows of an agent's workplace, memory,
// tools and record (#873), and the routes it comes from. The shapes are the
// web's (web/src/api.ts), reduced to what the app shows.

DateTime? _time(Object? v) => v is String ? DateTime.tryParse(v)?.toLocal() : null;
String _s(Object? v) => v is String ? v : '';
int _n(Object? v) => v is num ? v.toInt() : 0;
double _d(Object? v) => v is num ? v.toDouble() : 0;
List<String> _strings(Object? v) => [
  for (final s in (v as List? ?? const []))
    if (s is String) s,
];
List<T> _list<T>(Object? v, T Function(Map<String, dynamic>) of) => [
  for (final e in (v is List ? v : const []))
    if (e is Map<String, dynamic>) of(e),
];

// --- Files -------------------------------------------------------------------

class FileEntry {
  FileEntry.fromJson(Map<String, dynamic> j)
    : name = _s(j['name']),
      path = _s(j['path']),
      isDir = j['is_dir'] as bool? ?? false,
      size = _n(j['size']),
      changed = _time(j['mod_time']),
      symlink = _s(j['symlink']),
      outside = j['outside'] as bool? ?? false;

  final String name;
  final String path;
  final bool isDir;
  final int size;
  final DateTime? changed;
  final String symlink;

  /// The link leads out of the home; the server does not follow it.
  final bool outside;
}

class FileListing {
  FileListing.fromJson(Map<String, dynamic> j)
    : exists = j['exists'] as bool? ?? true,
      truncated = j['truncated'] as bool? ?? false,
      readOnly = j['read_only'] as bool? ?? false,
      readOnlyReason = _s(j['read_only_reason']),
      entries = _list(j['entries'], FileEntry.fromJson);

  /// False: the home was never made, the agent never woken.
  final bool exists;
  final bool truncated;

  /// Read from the last snapshot because the machine is not connected.
  final bool readOnly;
  final String readOnlyReason;
  final List<FileEntry> entries;
}

class FileContent {
  FileContent.fromJson(Map<String, dynamic> j)
    : path = _s(j['path']),
      size = _n(j['size']),
      changed = _time(j['mod_time']),
      truncated = j['truncated'] as bool? ?? false,
      preview = _s(j['preview']),
      content = _s(j['content']);

  final String path;
  final int size;
  final DateTime? changed;
  final bool truncated;

  /// `text`, `markdown`, `csv`, `image`, `pdf` or `binary`.
  final String preview;
  final String content;
}

class FilesUsage {
  FilesUsage.fromJson(Map<String, dynamic> j)
    : exists = j['exists'] as bool? ?? false,
      total = _n(j['total_bytes']),
      free = _n(j['free_bytes']),
      checkoutBytes = _n(j['checkout_bytes']),
      checkouts = (j['checkouts'] as List? ?? const []).length;

  final bool exists;
  final int total;
  final int free;
  final int checkoutBytes;
  final int checkouts;

  int get used => total - free;
  double get share => total <= 0 ? 0 : (used / total).clamp(0, 1);
}

/// The snapshots the platform keeps of the workplace (GET /agents/{id}/home).
class HomeStore {
  HomeStore.fromJson(Map<String, dynamic> j)
    : enabled = j['enabled'] as bool? ?? false,
      latestAt = _time((j['latest'] as Map?)?['created_at']),
      blocks = _n((j['latest'] as Map?)?['blocks_up']),
      bytes = _n((j['latest'] as Map?)?['bytes_up']),
      seconds = _n((j['latest'] as Map?)?['duration_ms']) / 1000,
      failedAt = _time((j['last_failure'] as Map?)?['at']),
      failure = _s((j['last_failure'] as Map?)?['error']),
      runner = _s(j['runner_name']),
      builtin = j['runner_kind'] == 'builtin',
      folders = _list(j['top_dirs'], (d) => (path: _s(d['path']), bytes: _n(d['bytes']), files: _n(d['files']))),
      total = _n(j['total_bytes']),
      exclusive = _n(j['exclusive_bytes']);

  final bool enabled;
  final DateTime? latestAt;
  final int blocks;
  final int bytes;
  final double seconds;
  final DateTime? failedAt;
  final String failure;
  final String runner;

  /// The runner inside the control plane, which has no name of its own.
  final bool builtin;

  /// What takes the most room.
  final List<({String path, int bytes, int files})> folders;
  final int total;
  final int exclusive;
}

// --- Memory ------------------------------------------------------------------

class WikiPage {
  WikiPage.fromJson(Map<String, dynamic> j)
    : id = _s(j['id']),
      agentId = _s(j['agent_id']),
      slug = _s(j['slug']),
      title = _s(j['title']),
      content = _s(j['content']),
      links = _strings(j['links']),
      source = _s(j['source']),
      type = _s(j['type']),
      changed = _time(j['updated_at']) ?? _time(j['created_at']);

  final String id;

  /// Who keeps the page.
  final String agentId;
  final String slug;
  final String title;
  final String content;
  final List<String> links;
  final String source;

  /// kunde, projekt, system, person, problem, thema; empty = not classified.
  final String type;
  final DateTime? changed;

  String get name => title.isNotEmpty ? title : slug;
}

class WikiLogEntry {
  WikiLogEntry.fromJson(Map<String, dynamic> j)
    : id = _n(j['id']),
      op = _s(j['op']),
      slug = _s(j['page_slug']),
      summary = _s(j['summary']),
      at = _time(j['created_at']);

  final int id;
  final String op;
  final String slug;
  final String summary;
  final DateTime? at;
}

class WikiHealth {
  WikiHealth.fromJson(Map<String, dynamic> j)
    : counts = {
        'orphan': _n(j['orphans']),
        'dead_link': _n(j['dead_links']),
        'untyped': _n(j['untyped']),
        'episodic': _n(j['episodic']),
        'duplicate': _n(j['duplicate']),
        'stub': _n(j['stubs']),
      },
      findings = _list(j['findings'], (f) => (kind: _s(f['kind']), slug: _s(f['slug'])));

  /// How often each kind of finding occurs.
  final Map<String, int> counts;
  final List<({String kind, String slug})> findings;
}

class DreamAction {
  DreamAction.fromJson(Map<String, dynamic> j)
    : id = _s(j['id']),
      kind = _s(j['kind']),
      before = _s(j['before']),
      after = _s(j['after']),
      reason = _s(j['reason']),
      undone = j['undone_at'] != null;

  final String id;

  /// `retitle` or `merge`.
  final String kind;
  final String before;
  final String after;
  final String reason;
  final bool undone;
}

/// One tidying of the memory, at night or asked for.
class Dream {
  Dream.fromJson(Map<String, dynamic> j)
    : id = _s(j['id']),
      nightly = j['trigger'] == 'nightly',
      status = _s(j['status']),
      error = _s(j['error']),
      phase = _s(j['phase']),
      lookedAt = _n(j['looked_at']),
      skipped = _n(j['skipped']),
      story = _s(j['story']),
      started = _time(j['started_at']),
      finished = _time(j['finished_at']),
      actions = _list(j['actions'], DreamAction.fromJson);

  final String id;
  final bool nightly;
  final String status;
  final String error;
  final String phase;
  final int lookedAt;
  final int skipped;
  final String story;
  final DateTime? started;
  final DateTime? finished;
  final List<DreamAction> actions;

  bool get running => status == 'running';
}

// --- Tools -------------------------------------------------------------------

/// An MCP server connected to the organisation, with the tools it offers.
class McpServer {
  McpServer({required this.name, required this.label, required this.enabled, required this.tools});

  factory McpServer.fromJson(Map<String, dynamic> j) {
    final manifest = j['manifest'];
    return McpServer(
      name: _s(j['name']),
      label: _s(j['label']),
      enabled: j['enabled'] as bool? ?? true,
      tools: _list(
        manifest is Map ? manifest['tools'] : null,
        (t) => (name: _s(t['name']), description: _s(t['description'])),
      ),
    );
  }

  final String name;
  final String label;
  final bool enabled;
  final List<({String name, String description})> tools;
}

typedef SkillFile = ({String path, String content, String encoding});

class Skill {
  Skill.fromJson(this.raw)
    : id = _s(raw['id']),
      name = _s(raw['name']),
      description = _s(raw['description']),
      own = raw['origin'] == 'agent',
      assignedTo = _strings(raw['assigned_to']),
      files = _list(raw['files'], (f) => (path: _s(f['path']), content: _s(f['content']), encoding: _s(f['encoding'])));

  /// As the server sent it: a save replaces the whole skill, so what the app
  /// does not show has to go back as it came.
  final Map<String, dynamic> raw;
  final String id;
  final String name;
  final String description;

  /// The agent's own; otherwise linked from the library.
  final bool own;
  final List<String> assignedTo;
  final List<SkillFile> files;
}

/// What a skill import found, or did.
class SkillImport {
  SkillImport.fromJson(Map<String, dynamic> j)
    : imported = _n(j['imported']),
      skills = _list(
        j['skills'],
        (s) => (
          name: _s(s['name']),
          description: _s(s['description']),
          files: _n(s['files']),
          exists: s['exists'] as bool? ?? false,
          problems: _strings(s['problems']),
          skipped: _strings(s['skipped']),
        ),
      );

  final int imported;
  final List<FoundSkill> skills;
}

/// A skill of an archive: what is wrong with it, and which of its files are
/// left out.
typedef FoundSkill = ({
  String name,
  String description,
  int files,
  bool exists,
  List<String> problems,
  List<String> skipped,
});

// --- Record ------------------------------------------------------------------

typedef Count = ({String key, int count});
Count _count(Map<String, dynamic> j) => (key: _s(j['key']), count: _n(j['count']));

/// What the platform itself wrote down about an agent's work (spec/21).
class WorkRecord {
  WorkRecord.fromJson(Map<String, dynamic> j)
    : byState = _list((j['throughput'] as Map?)?['by_state'], _count),
      byOrigin = _list((j['throughput'] as Map?)?['by_origin'], _count),
      tasks = _list(
        (j['throughput'] as Map?)?['tasks'],
        (t) => (
          id: _s(t['id']),
          title: _s(t['title']),
          state: _s(t['state']),
          origin: _s(t['origin']),
          created: _time(t['created_at']),
          cost: _d(t['cost_usd']),
        ),
      ),
      aborts = _list(j['aborts'], _count),
      work = _list(j['work'], (w) => (action: _s(w['action']), ok: _n(w['ok']), failed: _n(w['failed']))),
      indicators = _list(
        j['indicators'],
        (i) => (
          title: _s(i['title']).isNotEmpty ? _s(i['title']) : _s(i['key']),
          goal: _d(i['goal']),
          count: _d(i['count']),
          unit: i['unit_usd'] == null ? null : _d(i['unit_usd']),
        ),
      ),
      costTotal = _d((j['cost'] as Map?)?['total_usd']),
      costTasks = _n((j['cost'] as Map?)?['tasks']),
      costPerTask = _d((j['cost'] as Map?)?['per_task_usd']),
      approvals = _list((j['friction'] as Map?)?['approvals'], _count),
      denied = _list((j['friction'] as Map?)?['denied'], _count),
      proposals = _list((j['friction'] as Map?)?['proposals'], _count),
      stuck = _list(
        j['stuck'],
        (s) => (title: _s(s['title']), key: _s(s['correlation_key']), since: _time(s['blocked_since'])),
      ),
      findings = _list(j['findings'], (f) => (rule: _s(f['rule']), message: _s(f['message']))),
      notes = _strings(j['notes']);

  final List<Count> byState, byOrigin, aborts, approvals, denied, proposals;
  final List<({String id, String title, String state, String origin, DateTime? created, double cost})> tasks;
  final List<({String action, int ok, int failed})> work;
  final List<({String title, double goal, double count, double? unit})> indicators;
  final double costTotal, costPerTask;
  final int costTasks;
  final List<({String title, String key, DateTime? since})> stuck;
  final List<({String rule, String message})> findings;

  /// What was cut from the record, in the server's words.
  final List<String> notes;
}

typedef AgentReview = ({String summary, DateTime? from, DateTime? to, DateTime? at});

// --- Routes ------------------------------------------------------------------

String _q(String v) => Uri.encodeQueryComponent(v);

extension AgentWork on CoveyApi {
  Future<List<T>> _all<T>(String path, T Function(Map<String, dynamic>) of) async => _list(await get(path), of);
  Future<T> _one<T>(String path, T Function(Map<String, dynamic>) of) async =>
      of((await get(path) as Map<String, dynamic>?) ?? const {});

  // Tasks.
  Future<void> cancelTask(String id) => post('/tasks/$id/cancel', const {});

  /// Moves the moment a task that was put off starts; null is now (#956).
  Future<void> putOffTask(String id, DateTime? until) =>
      post('/tasks/$id/put-off', {'until': until?.toUtc().toIso8601String()});

  /// What the agent repeats on its own account (#957).
  Future<List<Routine>> routines(String agent) async => [
    for (final r in (await get('/agents/$agent/routines') as List? ?? const []))
      if (r is Map<String, dynamic>) Routine.fromJson(r),
  ];
  Future<void> runRoutine(String agent, String id) => post('/agents/$agent/routines/$id/run', const {});
  Future<void> endRoutine(String agent, String id) => delete('/agents/$agent/routines/$id');
  Future<void> retryTask(String id) => post('/tasks/$id/retry', const {});
  Future<void> archiveTask(String id) => post('/tasks/$id/archive', const {});

  // Files.
  Future<FileListing> files(String agent, String dir) =>
      _one('/agents/$agent/files?path=${_q(dir)}', FileListing.fromJson);
  Future<FilesUsage> filesUsage(String agent) => _one('/agents/$agent/files/usage', FilesUsage.fromJson);
  Future<FileContent> fileContent(String agent, String path) =>
      _one('/agents/$agent/files/content?path=${_q(path)}', FileContent.fromJson);
  Future<void> writeFile(String agent, String path, String content) =>
      put('/agents/$agent/files/content', {'path': path, 'content': content});
  Future<Uint8List> filePreview(String agent, String path) =>
      largeBytes('/agents/$agent/files/preview?path=${_q(path)}');
  Future<Uint8List> fileDownload(String agent, String path) =>
      largeBytes('/agents/$agent/files/download?path=${_q(path)}');
  Future<Uint8List> folderZip(String agent, String path) => largeBytes('/agents/$agent/files/zip?path=${_q(path)}');
  Future<void> deleteFile(String agent, String path) => delete('/agents/$agent/files?path=${_q(path)}');
  Future<void> makeFolder(String agent, String path) => post('/agents/$agent/files/dir', {'path': path});
  Future<void> moveFile(String agent, String from, String to) =>
      post('/agents/$agent/files/move', {'from': from, 'to': to});
  Future<void> uploadFiles(String agent, String dir, List<Attachment> files) =>
      upload('/agents/$agent/files/upload?path=${_q(dir)}', files);
  Future<HomeStore> homeStore(String agent) => _one('/agents/$agent/home', HomeStore.fromJson);
  Future<void> backupHome(String agent) => post('/agents/$agent/home/snapshots', const {});

  // Memory.
  Future<List<WikiPage>> memories(String agent, {String q = ''}) =>
      _all(q.isEmpty ? '/agents/$agent/memories' : '/agents/$agent/memories?q=${_q(q)}', WikiPage.fromJson);

  /// The pages of every agent whose work this seat sees (#886), newest first.
  Future<List<WikiPage>> allPages({String q = ''}) =>
      _all(q.isEmpty ? '/wiki/pages' : '/wiki/pages?q=${_q(q)}', WikiPage.fromJson);
  Future<void> addMemory(String agent, {required String title, required String content, required String type}) =>
      post('/agents/$agent/memories', {'content': content, 'title': title, 'type': type});
  Future<void> updateMemory(String id, {required String title, required String content}) =>
      patch('/memories/$id', {'content': content, 'title': title});
  Future<void> deleteMemory(String id) => delete('/memories/$id');
  Future<List<WikiLogEntry>> wikiLog(String agent) => _all('/agents/$agent/wiki/log', WikiLogEntry.fromJson);
  Future<WikiHealth> wikiHealth(String agent) => _one('/agents/$agent/wiki/health', WikiHealth.fromJson);
  Future<List<Dream>> dreams(String agent) => _all('/agents/$agent/dreams', Dream.fromJson);
  Future<void> startDream(String agent) => post('/agents/$agent/dreams', const {});
  Future<void> undoDreamAction(String id) => post('/dream-actions/$id/undo', const {});

  // Tools.
  Future<List<McpServer>> mcpServers() async => [
    for (final t in await get('/targets') as List? ?? const [])
      if (t is Map<String, dynamic> && t['kind'] == 'mcp') McpServer.fromJson(t),
  ];

  /// The tools of [server] the agent is narrowed to; empty is all of them.
  Future<List<String>> mcpTools(String agent, String server) async =>
      _strings(await get('/agents/$agent/tools/${Uri.encodeComponent(server)}'));
  Future<void> setMcpTools(String agent, String server, List<String> tools) =>
      put('/agents/$agent/tools/${Uri.encodeComponent(server)}', {'tools': tools});
  Future<List<Skill>> agentSkills(String agent) => _all('/agents/$agent/skills', Skill.fromJson);
  Future<List<Skill>> skillLibrary() => _all('/skills', Skill.fromJson);
  Future<Skill> skill(String id) => _one('/skills/$id', Skill.fromJson);
  Future<void> linkSkill(String id, String agent) => put('/skills/$id/agents/$agent', const {});
  Future<void> unlinkSkill(String id, String agent) => delete('/skills/$id/agents/$agent');
  Future<void> createSkill(String agent, Map<String, Object?> skill) => post('/agents/$agent/skills', skill);
  Future<void> saveSkill(String id, Map<String, Object?> skill) => put('/skills/$id', skill);
  Future<void> deleteSkill(String id) => delete('/skills/$id');

  /// From a link, or from a ZIP archive ([zip]); one of the two.
  Future<SkillImport> importSkills(
    String agent, {
    String url = '',
    Uint8List? zip,
    required bool dryRun,
    required bool replace,
    List<String>? names,
  }) async {
    final route = '/agents/$agent/skills/import';
    final answer = zip == null
        ? await post(route, {'url': url, 'dry_run': dryRun, 'replace': replace, 'names': ?names})
        : await postBytes(
            '$route?dry_run=${dryRun ? 1 : 0}&replace=${replace ? 1 : 0}'
                '${names == null ? '' : '&names=${_q(names.join(','))}'}',
            zip,
            'application/zip',
          );
    return SkillImport.fromJson(answer as Map<String, dynamic>);
  }

  // Record.
  Future<WorkRecord> workRecord(String agent, int days) =>
      _one('/agents/$agent/work-record?days=$days', WorkRecord.fromJson);
  Future<List<AgentReview>> agentReviews(String agent) => _all(
    '/agents/$agent/reviews',
    (r) => (
      summary: _s(r['summary']),
      from: _time(r['period_from']),
      to: _time(r['period_to']),
      at: _time(r['created_at']),
    ),
  );
  Future<Uint8List> recordingBlob(String id) => largeBytes('/recordings/blobs/$id');
}
