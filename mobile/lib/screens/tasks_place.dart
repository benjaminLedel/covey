import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../api.dart';
import '../face.dart';
import '../i18n.dart';
import '../icons.dart';
import '../live.dart';
import '../models.dart';
import '../roster.dart';
import '../theme.dart';
import '../ui.dart';
import 'agent_parts.dart';
import 'agent_tasks.dart';
import 'live_place.dart';

enum TasksShown { open, finished }

/// Every agent's tasks in one list (#886): what is open and what is done, who
/// has it, and a new one for whoever is picked.
class TasksPlace extends StatefulWidget {
  const TasksPlace({
    super.key,
    required this.api,
    required this.me,
    required this.roster,
    required this.onOpen,
    this.bottomClearance = capsuleClearance,
  });

  final CoveyApi api;
  final Me me;
  final Roster roster;
  final OpenThread onOpen;
  final double bottomClearance;

  @override
  State<TasksPlace> createState() => _TasksPlaceState();
}

class _TasksPlaceState extends State<TasksPlace> {
  final _title = TextEditingController();
  TasksShown _shown = TasksShown.open;
  List<AgentTask>? _finished;
  Agent? _for;
  String? _open;
  String? _error;
  bool _creating = false;

  /// Why the finished ones could not be read; gone once they are.
  String? _finishedError;
  StreamSubscription<void>? _live;

  @override
  void initState() {
    super.initState();
    _title.addListener(() => setState(() {}));
    _live = LiveEvents.instance.of({'task'}).listen((_) {
      if (_shown == TasksShown.finished) unawaited(_loadFinished());
    });
  }

  @override
  void dispose() {
    _live?.cancel();
    _title.dispose();
    super.dispose();
  }

  Future<void> _loadFinished() async {
    try {
      final t = await widget.api.allTasks(finished: true);
      if (mounted) {
        setState(() {
          _finished = t;
          _finishedError = null;
        });
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _finishedError = e.message);
    }
  }

  Future<void> _reload() async {
    await widget.roster.load();
    if (_shown == TasksShown.finished) await _loadFinished();
  }

  /// Agents that take work: not stopped, and this seat may give them some.
  List<Agent> get _takers => [
    for (final a in widget.roster.agents ?? const <Agent>[])
      if (!a.killed && AgentAccess.canWork(widget.me.role, a.access)) a,
  ];

  Future<void> _pick() async {
    final picked = await showModalBottomSheet<Agent>(
      context: context,
      isScrollControlled: true,
      constraints: BoxConstraints(maxWidth: 520, maxHeight: MediaQuery.sizeOf(context).height * 0.7),
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.only(bottom: 16),
          children: [
            SectionTitle(context.t('place.giveTo')),
            InsetGroup(
              children: [
                for (final a in _takers)
                  GroupRow(
                    key: ValueKey('taker:${a.id}'),
                    leading: Face(
                      slug: a.slug,
                      state: faceStateOf(killed: a.killed, status: a.status),
                      size: 36,
                    ),
                    title: a.displayName,
                    subtitle: a.jobTitle.isEmpty ? a.slug : a.jobTitle,
                    onTap: () => Navigator.pop(context, a),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
    if (picked != null && mounted) setState(() => _for = picked);
  }

  Future<void> _create() async {
    final title = _title.text.trim();
    if (title.isEmpty || _creating) return;
    if (_for == null) {
      await _pick();
      if (_for == null) return;
    }
    setState(() {
      _creating = true;
      _error = null;
    });
    try {
      await widget.api.createTask(_for!.id, title);
      _title.clear();
      _shown = TasksShown.open;
      await widget.roster.load();
    } on ApiException catch (e) {
      _error = e.message;
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.roster,
    builder: (context, _) {
      final open = widget.roster.tasks;
      final tasks = _shown == TasksShown.open ? open : _finished;
      final unread = _shown == TasksShown.finished
          ? _finishedError
          : tasks == null
          ? widget.roster.tasksError
          : null;
      final failed = _error ?? (unread == null ? null : '$unread');
      return SpaceScroll(
        title: context.t('place.tasks'),
        compact: true,
        bottomClearance: widget.bottomClearance,
        onRefresh: _reload,
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_takers.isNotEmpty) _new(context),
                  if (failed != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Text(
                        context.t('mobile.fehler', args: {'error': failed}),
                        style: context.type.bodyMedium?.copyWith(color: context.colors.textDanger),
                      ),
                    ),
                  const SizedBox(height: 10),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: CapsuleTabs<TasksShown>(
                      name: 'tasks',
                      selected: _shown,
                      onSelect: (s) {
                        setState(() {
                          _shown = s;
                          _open = null;
                        });
                        if (s == TasksShown.finished) unawaited(_loadFinished());
                      },
                      tabs: [
                        (
                          TasksShown.open,
                          open == null || open.isEmpty
                              ? context.t('place.open')
                              : '${context.t('place.open')} · ${open.length}',
                        ),
                        (TasksShown.finished, context.t('place.finished')),
                      ],
                    ),
                  ),
                  const SizedBox(height: 4),
                ],
              ),
            ),
          ),
          if (tasks == null && failed == null)
            SliverToBoxAdapter(child: EmptyNote(context.t('common.loading')))
          else if (tasks != null && tasks.isEmpty)
            SliverToBoxAdapter(
              child: EmptyNote(context.t(_shown == TasksShown.open ? 'place.noTasks' : 'place.noFinished')),
            ),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: SliverList.separated(
              itemCount: tasks?.length ?? 0,
              separatorBuilder: (context, _) => Divider(height: 0.6, color: context.colors.hairline),
              itemBuilder: (context, i) => _row(context, tasks![i]),
            ),
          ),
        ],
      );
    },
  );

  Widget _new(BuildContext context) {
    final hint = context.t('place.newTask');
    final a = _for;
    final field = Semantics(
      label: hint,
      child: TextField(
        key: const ValueKey('tasks-new'),
        controller: _title,
        textCapitalization: TextCapitalization.sentences,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _create(),
        style: context.type.bodyLarge,
        decoration: InputDecoration(hintText: hint, isDense: true),
      ),
    );
    final who = OutlinedButton.icon(
      key: const ValueKey('tasks-for'),
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(44, 46),
        padding: const EdgeInsets.symmetric(horizontal: 14),
      ),
      onPressed: _pick,
      icon: a == null
          ? Icon(AppIcons.person.of(context), size: 18)
          : Face(
              slug: a.slug,
              state: faceStateOf(killed: a.killed, status: a.status),
              size: 24,
            ),
      label: Text(a?.displayName ?? context.t('place.giveTo'), maxLines: 1, overflow: TextOverflow.ellipsis),
    );
    final add = FilledButton(
      key: const ValueKey('tasks-create'),
      style: FilledButton.styleFrom(
        minimumSize: const Size(44, 46),
        padding: const EdgeInsets.symmetric(horizontal: 18),
      ),
      onPressed: _title.text.trim().isEmpty || _creating ? null : _create,
      child: Text(context.t('place.create')),
    );
    return LayoutBuilder(
      builder: (context, box) => box.maxWidth < 560
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                field,
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: Align(alignment: AlignmentDirectional.centerStart, child: who),
                    ),
                    const SizedBox(width: 8),
                    add,
                  ],
                ),
              ],
            )
          : Row(
              children: [
                Expanded(child: field),
                const SizedBox(width: 8),
                ConstrainedBox(constraints: const BoxConstraints(maxWidth: 200), child: who),
                const SizedBox(width: 8),
                add,
              ],
            ),
    );
  }

  Widget _row(BuildContext context, AgentTask t) {
    final c = context.colors;
    final a = widget.roster.agent(t.agentId);
    final name = t.redacted ? context.t('agent.backlog.redactedTitle') : t.title;
    final key = 'status.${t.state}';
    final state = context.t(key);
    final line = [
      state == key ? t.state : state,
      if (t.updatedAt != null) DateFormat.MMMd(Strings.of(context).language).format(t.updatedAt!),
    ].join(' · ');
    final open = _open == t.id;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: open,
          child: InkWell(
            key: ValueKey('task:${t.id}'),
            borderRadius: BorderRadius.circular(10),
            onTap: () => setState(() => _open = open ? null : t.id),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 11),
              child: Row(
                children: [
                  Container(
                    width: 9,
                    height: 9,
                    margin: const EdgeInsets.only(left: 4, right: 14),
                    decoration: BoxDecoration(shape: BoxShape.circle, color: taskTone(context, t.state)),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(name, maxLines: 2, overflow: TextOverflow.ellipsis, style: context.type.titleSmall),
                        const SizedBox(height: 1),
                        Text(line, style: context.type.bodySmall?.copyWith(color: c.textSecondary)),
                      ],
                    ),
                  ),
                  if (a != null) ...[
                    const SizedBox(width: 10),
                    Face(
                      slug: a.slug,
                      state: faceStateOf(killed: a.killed, status: a.status),
                      size: 30,
                    ),
                    const SizedBox(width: 6),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 110),
                      child: Text(
                        a.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.type.bodyMedium,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        if (open)
          TaskDetail(
            api: widget.api,
            task: t,
            name: name,
            may: a != null && AgentAccess.canWork(widget.me.role, a.access),
            onChanged: () async {
              setState(() => _open = null);
              await _reload();
            },
            onConversation: a == null || !widget.me.canChat
                ? null
                : () => widget.onOpen(a.id, a.displayName, a.slug, faceStateOf(killed: a.killed, status: a.status)),
          ),
      ],
    );
  }
}
