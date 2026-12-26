import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'live.dart';
import 'models.dart';

/// Who works here and on what (#886): read once for the places that show
/// everybody — the live view, the list, the tasks, the pages.
class Roster extends ChangeNotifier {
  Roster(this.api) {
    unawaited(load());
    _live = LiveEvents.instance.of({'roster', 'agent_status', 'task'}).listen((_) => unawaited(load()));
    _poll = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!LiveEvents.instance.connected) unawaited(load());
    });
  }

  final CoveyApi api;
  late final StreamSubscription<void> _live;
  late final Timer _poll;
  final _reads = Latest();
  bool _gone = false;

  /// The colleagues, by name; null until read.
  List<Agent>? agents;
  List<Department> departments = const [];

  /// The open tasks of everybody whose work this seat sees; null until read.
  List<AgentTask>? tasks;

  /// Why the colleagues could not be read; the rest is a detail beside who is
  /// there.
  Object? error;

  /// Why the tasks could not be read, for the place that shows them (#973).
  Object? tasksError;

  Agent? agent(String? id) => agents?.where((a) => a.id == id).firstOrNull;

  String department(Agent a) => departments.where((d) => d.id == a.departmentId).firstOrNull?.name ?? '';

  /// These agents by department, in the departments' order; whoever has none
  /// comes last, under an empty name.
  List<(String, List<Agent>)> byDepartment(List<Agent> who) => [
    for (final d in departments) (d.name, who.where((a) => a.departmentId == d.id).toList()),
    ('', who.where((a) => !departments.any((d) => d.id == a.departmentId)).toList()),
  ].where((g) => g.$2.isNotEmpty).toList();

  /// What an agent is working on right now.
  AgentTask? workOf(String agentId) =>
      tasks?.where((t) => t.agentId == agentId && t.state == 'in_progress' && !t.redacted).firstOrNull;

  Future<void> load() async {
    final ticket = _reads.begin();
    Future<(T?, Object?)> read<T>(Future<T> from) async {
      try {
        return (await from, null);
      } catch (e) {
        return (null, e);
      }
    }

    final ((a, noAgents), (d, _), (t, noTasks)) = await (
      read(api.agents()),
      read(api.departments()),
      read(api.allTasks()),
    ).wait;
    if (_gone || !_reads.isCurrent(ticket)) return;
    if (a != null) {
      agents = a.where((x) => x.isColleague).toList()
        ..sort((x, y) => x.displayName.toLowerCase().compareTo(y.displayName.toLowerCase()));
    }
    error = noAgents;
    tasksError = noTasks;
    departments = d ?? departments;
    tasks = t ?? tasks;
    notifyListeners();
  }

  @override
  void dispose() {
    _gone = true;
    _live.cancel();
    _poll.cancel();
    super.dispose();
  }
}
