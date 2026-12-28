/// The state of one opened workflow: the document being changed, what the
/// server says about it, and its runs. The page, the canvas and the inspector
/// all read it, also where the inspector is a page of its own.
library;

import 'dart:async';
import 'dart:ui' show Offset;

import 'package:flutter/foundation.dart';

import '../api.dart';
import 'kit.dart';
import 'workflows_model.dart';

typedef Json = Map<String, Object?>;

Json jsonMap(Object? v) => v is Map ? v.cast<String, Object?>() : <String, Object?>{};
List<Json> jsonList(Object? v) => v is List ? [for (final x in v) jsonMap(x)] : <Json>[];

bool canManageWorkflows(Admin a) => a.me.role == 'org_admin' || a.me.role == 'agent_owner';

/// An approval names its person by e-mail, by the part before the @, or by
/// display name — the API decides the same way.
bool namesMe(Object? who, Admin a) {
  final w = '${who ?? ''}'.trim().toLowerCase();
  if (w.isEmpty) return false;
  final email = a.me.email.toLowerCase();
  return w == email || w == email.split('@').first || w == a.me.displayName.trim().toLowerCase();
}

class WorkflowCase {
  WorkflowCase({
    required this.id,
    required this.no,
    required this.title,
    required this.by,
    required this.age,
    required this.level,
    required this.state,
    required this.block,
    this.why,
    this.asked,
    this.mine = false,
  });

  final String id, no, title, by, block;
  final Duration age;

  /// 0 stuck, 1 needs somebody, 2 fine.
  final int level;
  final String state;

  /// The key of the line that says why, and whom it names.
  final String? why, asked;
  final bool mine;
}

int byAttention(WorkflowCase a, WorkflowCase b) {
  if (a.level != b.level) return a.level - b.level;
  if (a.mine != b.mine) return a.mine ? -1 : 1;
  return b.age.compareTo(a.age);
}

class WorkflowEditor extends ChangeNotifier {
  WorkflowEditor(this.admin, this.ref, {this.runId});

  final Admin admin;

  /// The id or slug the workflow is addressed by.
  final String ref;

  Json? workflow;
  WfDoc? doc;
  bool dirty = false;

  /// Counts the changes, so a save knows whether more came meanwhile (#972).
  int _edits = 0;
  int _loaded = 0;

  /// Counts the documents taken up, so that fields start over.
  int generation = 0;
  List<Json> problems = const [];
  bool saving = false;
  String message = '';
  String error = '';

  List<Json> agents = const [];
  List<String> systems = const [];
  List<Json> runs = const [];
  String? runId;
  Json? run;

  Timer? _poll;
  Timer? _check;
  bool _gone = false;

  String get _path => '/workflows/${Uri.encodeComponent(ref)}';
  bool get manage => canManageWorkflows(admin);
  int get version => (workflow?['version'] as num?)?.toInt() ?? 0;
  CoveyApi get api => admin.api;

  /// What is shown and saved: the server's text until something was changed.
  String get source => doc == null
      ? ''
      : dirty
      ? toSource(doc!)
      : doc!.source.isEmpty
      ? toSource(doc!)
      : doc!.source;

  void start() {
    load();
    _extras();
    _poll = Timer.periodic(const Duration(seconds: 5), (_) => loadRuns());
  }

  @override
  void dispose() {
    _gone = true;
    _poll?.cancel();
    _check?.cancel();
    super.dispose();
  }

  void changed() {
    if (!_gone) notifyListeners();
  }

  Future<void> load() async {
    try {
      final w = jsonMap(await api.get(_path));
      workflow = w;
      final v = (w['version'] as num?)?.toInt() ?? 0;
      if (!dirty && v != _loaded) {
        doc = fromWorkflow(w);
        _loaded = v;
        generation++;
        problems = const [];
      }
      error = '';
      changed();
      await loadRuns();
    } on ApiException catch (e) {
      error = e.message;
      changed();
    }
  }

  Future<void> _extras() async {
    try {
      agents = jsonList(await api.get('/agents'));
      changed();
    } on ApiException {
      // Without the list a role shows its members by slug.
    }
    try {
      systems = [
        for (final t in jsonList(await api.get('/targets')))
          if (t['enabled'] == true && t['personal'] != true) '${t['name'] ?? ''}',
      ]..sort();
      changed();
    } on ApiException {
      // The choice of systems stays empty.
    }
  }

  Future<void> loadRuns() async {
    if (workflow == null) return;
    try {
      runs = jsonList(await api.get('$_path/runs'));
      final open = runId;
      if (open != null) run = jsonMap(await api.get('$_path/runs/${Uri.encodeComponent(open)}'));
      changed();
    } on ApiException catch (e) {
      error = e.message;
      changed();
    }
  }

  Future<void> openRun(String? id) async {
    runId = id;
    run = null;
    changed();
    await loadRuns();
  }

  /* ---- changes ---- */

  void edit(void Function(WfDoc d) f) {
    final d = doc;
    if (d == null) return;
    f(d);
    dirty = true;
    _edits++;
    message = '';
    changed();
    _scheduleCheck();
  }

  void _scheduleCheck() {
    _check?.cancel();
    _check = Timer(const Duration(milliseconds: 400), () => check(source));
  }

  Future<void> check(String text) async {
    try {
      problems = jsonList(jsonMap(await api.post('/workflows/check', {'source': text}))['problems']);
      changed();
    } on ApiException {
      // Saving checks again and says it then.
    }
  }

  String addBlock(String type, String title, Offset at) {
    var n = 1;
    while (doc!.blocks.containsKey('${type[0]}$n')) {
      n++;
    }
    final id = '${type[0]}$n';
    edit((d) {
      d.order.add(id);
      d.blocks[id] = blankBlock(type, id, title);
      d.positions[id] = Offset((at.dx / 10).round() * 10, (at.dy / 10).round() * 10);
    });
    return id;
  }

  void removeBlock(String id) => edit((d) {
    d.blocks.remove(id);
    d.order.remove(id);
    d.links.removeWhere((l) => l.from == id || l.to == id);
  });

  /// One way on per exit: a new connection replaces the old one.
  void connect(String from, String port, String? to) {
    if (to != null && (from == to || doc?.blocks[to]?.type == 'trigger')) return;
    edit((d) {
      d.links.removeWhere((l) => l.from == from && l.port == port);
      if (to != null) d.links.add(WfLink(from, port, to));
    });
  }

  /* ---- writing ---- */

  /// [saved] is the line that says it went through, by its version. What was
  /// changed while it was under way stays, to be saved next.
  Future<bool> save({String? text, required String Function(int version) saved}) async {
    saving = true;
    message = '';
    changed();
    final body = text ?? source;
    final edits = _edits;
    try {
      final res = jsonMap(await api.put(_path, {'source': body}));
      if (_edits == edits) {
        dirty = false;
        _loaded = 0;
      }
      message = res['warning'] as String? ?? saved((res['version'] as num?)?.toInt() ?? version + 1);
      await load();
      return true;
    } on ApiException catch (e) {
      message = e.message;
      // A refusal names its problems; the check says them per step.
      if (e.status == 422) await check(body);
      return false;
    } finally {
      saving = false;
      changed();
    }
  }

  Future<String?> _write(Future<void> Function() act) async {
    try {
      await act();
      await loadRuns();
      return null;
    } on ApiException catch (e) {
      return e.message;
    }
  }

  Future<String?> delete() async {
    try {
      await api.delete(_path);
      return null;
    } on ApiException catch (e) {
      return e.message;
    }
  }

  Future<String?> startRun(String caseRef, String title) async {
    String? id;
    final failed = await _write(() async {
      final r = jsonMap(
        await api.post('$_path/runs', {
          'case': caseRef,
          'vars': {if (title.isNotEmpty) 'title': title},
        }),
      );
      id = r['id'] as String?;
    });
    if (failed == null && id != null) await openRun(id);
    return failed;
  }

  Future<String?> decide(String id, String option) =>
      _write(() => api.post('$_path/runs/${Uri.encodeComponent(id)}/decide', {'option': option}));

  Future<String?> cancelRun(String id, String reason) =>
      _write(() => api.post('$_path/runs/${Uri.encodeComponent(id)}/cancel', {'reason': reason}));

  /// The address that starts a run, with a fresh token in it. Kept by nobody.
  Future<String> newToken() async => jsonMap(await api.post('$_path/token', const {}))['url'] as String? ?? '';

  /* ---- reading ---- */

  Json? agent(String slug) {
    for (final a in agents) {
      if (a['slug'] == slug) return a;
    }
    return null;
  }

  /// Hired and not stopped.
  bool available(String slug) {
    final a = agent(slug);
    return a != null && a['hired_at'] != null && a['killed'] != true;
  }

  /// A colleague step whose role nobody available holds.
  bool unstaffed(WfBlock b) => b.type == 'agent' && !(doc!.roles[b.str('role')] ?? const []).any(available);

  /// The open runs, as cases at their step.
  List<WorkflowCase> cases() {
    final now = DateTime.now();
    return [
      for (final r in runs)
        if (isOpenRun(r)) _case(r, now),
    ];
  }

  WorkflowCase _case(Json r, DateTime now) {
    final step = doc?.blocks[r['step']];
    final since = DateTime.tryParse('${r['since'] ?? ''}');
    final age = since == null || since.isAfter(now) ? Duration.zero : now.difference(since);
    final mine = step?.type == 'approval' && r['state'] == 'waiting' && namesMe(step!.cfg['who'], admin);
    final parked = r['parked'] == null ? null : jsonMap(r['parked']);
    final asked = '${parked?['asked'] ?? ''}';
    final stuck = r['stuck'] == true, empty = r['unstaffed'] == true;
    return WorkflowCase(
      id: '${r['id'] ?? ''}',
      no: '${r['case'] ?? ''}',
      title: '${r['title'] ?? r['case'] ?? ''}',
      by: '${r['assignee'] ?? ''}',
      block: '${r['step'] ?? ''}',
      age: age,
      state: parked != null
          ? 'waiting'
          : r['state'] == 'working' || r['state'] == 'queued'
          ? '${r['state']}'
          : 'waiting',
      level: parked != null
          ? (asked.isNotEmpty ? 1 : 0)
          : stuck || empty
          ? 0
          : mine
          ? 1
          : 2,
      why: parked != null
          ? (asked.isNotEmpty ? 'workflows.live.whyAsked' : 'workflows.live.whyAskedNobody')
          : stuck
          ? 'workflows.live.whyStuck'
          : empty
          ? 'workflows.live.whyUnstaffed'
          : null,
      asked: asked,
      mine: mine,
    );
  }

  /// What waits on somebody who does not know it: the live tab's mark.
  int get stuckCount => runs
      .where(
        (r) =>
            isOpenRun(r) &&
            (r['stuck'] == true || r['unstaffed'] == true) &&
            '${jsonMap(r['parked'])['asked'] ?? ''}'.isEmpty,
      )
      .length;
}
