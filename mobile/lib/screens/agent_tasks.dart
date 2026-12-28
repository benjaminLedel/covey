import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../agent_work.dart';
import '../api.dart';
import '../chat_text.dart';
import '../feed.dart' show clip;
import '../format.dart';
import '../i18n.dart';
import '../icons.dart';
import '../level.dart';
import '../live.dart';
import '../models.dart';
import '../theme.dart';
import 'agent_parts.dart';

/// The agent's tasks, beside the conversation (#869, the web's
/// AgentAufgaben): what runs, what is open, what is done — and the field
/// that gives it a new one. A task unfolds to what it says and what can be
/// done with it (#873). The list is the short form; the board with its
/// columns, the search and the archive stay on the web.
class AgentTasks extends StatefulWidget {
  const AgentTasks({super.key, required this.api, required this.me, required this.agent, this.onRecording});

  final CoveyApi api;
  final Me me;
  final AgentDetail agent;

  /// Opens the recording of one task.
  final void Function(AgentTask task, String title)? onRecording;

  @override
  State<AgentTasks> createState() => _AgentTasksState();
}

class _AgentTasksState extends State<AgentTasks> {
  static const _short = 5;

  final _title = TextEditingController();
  List<AgentTask>? _tasks;
  Map<String, RunningTask> _running = const {};

  /// What the agent repeats on its own account (#957).
  List<Routine> _routines = const [];
  bool _acting = false;
  String? _error;
  bool _creating = false;

  /// The task that stands unfolded.
  String? _open;
  StreamSubscription<void>? _live;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    LevelPref.level.addListener(_changed);
    _title.addListener(_changed);
    _load();
    _live = LiveEvents.instance.of({'task'}, agentId: widget.agent.id).listen((_) => _load());
    // The net under the event stream.
    _poll = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!LiveEvents.instance.connected) _load();
    });
  }

  @override
  void dispose() {
    LevelPref.level.removeListener(_changed);
    _live?.cancel();
    _poll?.cancel();
    _title.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    try {
      final tasks = await widget.api.agentBacklog(widget.agent.id);
      if (!mounted) return;
      setState(() => _tasks = tasks);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
      return;
    }
    try {
      final routines = await widget.api.routines(widget.agent.id);
      if (mounted) setState(() => _routines = routines);
    } on ApiException {
      // An older instance knows none.
    }
    // The step a running task is at; a seat that may not read it gets the
    // list without.
    try {
      final running = await widget.api.running();
      if (mounted) setState(() => _running = {for (final r in running) r.taskId: r});
    } on ApiException {
      // The list stands without the step.
    }
  }

  Future<void> _create() async {
    final title = _title.text.trim();
    if (title.isEmpty || _creating) return;
    setState(() {
      _creating = true;
      _error = null;
    });
    try {
      await widget.api.createTask(widget.agent.id, title);
      _title.clear();
      await _load();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  // Each key written out: tool/sync_locales.dart finds keys only that way.
  static String? _step(BuildContext context, String step) => switch (step) {
    'runtime' => context.t('team.schritt.runtime'),
    'tool_use' => context.t('team.schritt.tool_use'),
    'credential' => context.t('team.schritt.credential'),
    'approval' => context.t('team.schritt.approval'),
    'guardrail' => context.t('team.schritt.guardrail'),
    'lifecycle' => context.t('team.schritt.lifecycle'),
    'action' => context.t('team.schritt.action'),
    '' => null,
    _ => step,
  };

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final a = widget.agent;
    final level = LevelPref.level.value;
    final may = AgentAccess.canWork(widget.me.role, a.access);
    final list = _tasks ?? const <AgentTask>[];
    final running = [
      for (final t in list)
        if (t.state == 'in_progress') t,
    ];
    final open = [
      for (final t in list)
        if (t.state != 'in_progress' && !t.finished && !t.later) t,
    ];
    final later = [
      for (final t in list)
        if (t.later) t,
    ]..sort((x, y) => x.notBefore!.compareTo(y.notBefore!));
    final done = [
      for (final t in list)
        if (t.finished) t,
    ]..sort((x, y) => (y.updatedAt ?? DateTime(0)).compareTo(x.updatedAt ?? DateTime(0)));
    final hint = context.t('team.aufgaben.neu', args: {'name': a.displayName});

    return SingleChildScrollView(
      padding: sheetPadding(context, top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // A stopped agent takes no work; neither does a seat that may only
          // look.
          if (may && !a.killed)
            Row(
              children: [
                Expanded(
                  child: Semantics(
                    label: hint,
                    child: TextField(
                      key: const ValueKey('task-new'),
                      controller: _title,
                      textCapitalization: TextCapitalization.sentences,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => _create(),
                      style: context.type.bodyMedium?.copyWith(color: c.textPrimary),
                      decoration: InputDecoration(
                        hintText: hint,
                        isDense: true,
                        hintStyle: context.type.bodyMedium?.copyWith(color: c.textMuted),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  key: const ValueKey('task-create'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(44, 46),
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                  ),
                  onPressed: _title.text.trim().isEmpty || _creating ? null : _create,
                  child: Text(context.t('team.aufgaben.anlegen')),
                ),
              ],
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 10, 4, 0),
              child: Text(_error!, style: context.type.bodyMedium?.copyWith(color: c.textDanger)),
            ),
          if (_tasks == null && _error == null)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(context.t('common.loading'), style: context.type.bodySmall),
            ),
          if (running.isNotEmpty) _group(context, context.t('team.aufgaben.laeuft'), running, level),
          if (open.isNotEmpty) _group(context, context.t('team.aufgaben.offen'), open, level),
          if (later.isNotEmpty) _group(context, context.t('team.aufgaben.spaeter'), later, level),
          if (_routines.isNotEmpty) _regular(context, may),
          if (_tasks != null && running.isEmpty && open.isEmpty && later.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 14, 4, 0),
              child: Text(
                context.t('team.aufgaben.nichtsOffen'),
                style: context.type.bodyMedium?.copyWith(color: c.textSecondary),
              ),
            ),
          if (done.isNotEmpty) _group(context, context.t('team.aufgaben.erledigt'), done.take(_short).toList(), level),
        ],
      ),
    );
  }

  /// How often, in the reader's language (the web's `rhythmus`).
  static String _rhythm(BuildContext context, Routine r) {
    if (r.everySeconds > 0) {
      return context.t(
        'agent.heartbeat.schedule_interval',
        args: {'delta': fmtDelta(Duration(seconds: r.everySeconds))},
      );
    }
    final time = r.clock;
    if (r.monthDay > 0) return context.t('team.aufgaben.taktMonat', args: {'day': '${r.monthDay}', 'time': time});
    if (r.weekdays.isNotEmpty) {
      if (r.weekdays.join() == '12345') return context.t('team.aufgaben.taktWerktags', args: {'time': time});
      final lang = Strings.of(context).language;
      final name = r.weekdays.length == 1 ? DateFormat.EEEE(lang) : DateFormat.E(lang);
      // 1 January 2023 was a Sunday; the week is told from Monday on.
      final days = [...r.weekdays]..sort((a, b) => ((a + 6) % 7).compareTo((b + 6) % 7));
      final names = [for (final d in days) name.format(DateTime(2023, 1, 1 + d))].join(', ');
      return context.t('team.aufgaben.taktWochentage', args: {'days': names, 'time': time});
    }
    if (r.days > 1) return context.t('team.aufgaben.taktTage', args: {'n': '${r.days}', 'time': time});
    return context.t('agent.heartbeat.schedule_daily', args: {'time': time});
  }

  Future<void> _routine(Future<void> Function() run) async {
    setState(() {
      _acting = true;
      _error = null;
    });
    try {
      await run();
      await _load();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  Widget _regular(BuildContext context, bool may) {
    final c = context.colors;
    final lang = Strings.of(context).language;
    final title = context.t('team.aufgaben.regelmaessig');
    return Semantics(
      container: true,
      label: title,
      child: SheetBox(
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: context.type.labelMedium?.copyWith(color: c.textSecondary)),
            for (final (i, r) in _routines.indexed) ...[
              if (i > 0) Divider(height: 0.6, color: c.hairline),
              const SizedBox(height: 10),
              Text(
                r.redacted ? context.t('agent.backlog.redactedTitle') : r.title,
                style: context.type.bodyMedium?.copyWith(color: c.textPrimary, fontWeight: FontWeight.w500),
              ),
              const SizedBox(height: 1),
              Text(
                [
                  _rhythm(context, r),
                  if (r.nextAt != null)
                    context.t(
                      'team.aufgaben.naechstesMal',
                      args: {'when': DateFormat.MMMEd(lang).add_Hm().format(r.nextAt!)},
                    ),
                ].join(' · '),
                style: context.type.bodySmall?.copyWith(color: c.textSecondary),
              ),
              if (may)
                Wrap(
                  spacing: 16,
                  children: [
                    if (!widget.agent.killed)
                      SheetLink(
                        key: ValueKey('routine-run:${r.id}'),
                        label: context.t('team.aufgaben.jetztLauf'),
                        quiet: true,
                        onTap: _acting || r.pending
                            ? null
                            : () => _routine(() => widget.api.runRoutine(widget.agent.id, r.id)),
                      ),
                    SheetLink(
                      key: ValueKey('routine-end:${r.id}'),
                      label: context.t('team.aufgaben.beenden'),
                      quiet: true,
                      danger: true,
                      onTap: _acting ? null : () => _end(r),
                    ),
                  ],
                )
              else
                const SizedBox(height: 10),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _end(Routine r) async {
    final yes = await confirmDanger(
      context,
      title: context.t(
        'team.aufgaben.beendenFrage',
        args: {'title': r.redacted ? context.t('agent.backlog.redactedTitle') : r.title},
      ),
      yes: context.t('team.aufgaben.beenden'),
    );
    if (yes && mounted) await _routine(() => widget.api.endRoutine(widget.agent.id, r.id));
  }

  Widget _group(BuildContext context, String title, List<AgentTask> tasks, Level level) {
    final c = context.colors;
    return Semantics(
      container: true,
      label: title,
      child: SheetBox(
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: context.type.labelMedium?.copyWith(color: c.textSecondary)),
            const SizedBox(height: 2),
            for (var i = 0; i < tasks.length; i++) ...[
              if (i > 0) Divider(height: 0.6, color: c.hairline),
              _row(context, tasks[i], level),
            ],
          ],
        ),
      ),
    );
  }

  Widget _row(BuildContext context, AgentTask t, Level level) {
    final c = context.colors;
    final lang = Strings.of(context).language;
    final name = t.redacted ? context.t('agent.backlog.redactedTitle') : t.title;
    final run = _running[t.id];
    final quiet = t.state == 'done' || t.state == 'cancelled';
    final stateKey = 'status.${t.state}';
    final state = context.t(stateKey);
    final since = run?.since;
    final line = [
      if (t.later) context.t('team.aufgaben.kommt') else state == stateKey ? t.state : state,
      if (run != null) ?_step(context, run.step),
      if (since != null)
        fmtDelta(DateTime.now().difference(since))
      else if (t.later)
        DateFormat.MMMEd(lang).add_Hm().format(t.notBefore!)
      else if (t.updatedAt != null)
        DateFormat.MMMd(lang).format(t.updatedAt!),
      if (t.requester != null && t.requestedBy != widget.me.id)
        context.t('team.aufgaben.fuer', args: {'name': t.requester!}),
      // Where the work came from is a technical detail.
      if (level == Level.tech && t.origin.isNotEmpty) t.origin,
    ].join(' · ');
    final open = _open == t.id;
    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 7, right: 10),
            child: Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                // Orange where the agent waits for somebody.
                color: taskTone(context, t.state),
              ),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  name,
                  style: context.type.bodyMedium?.copyWith(
                    color: quiet ? c.textSecondary : c.textPrimary,
                    fontWeight: quiet ? FontWeight.w400 : FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  line,
                  style: context.type.bodySmall?.copyWith(
                    color: c.textSecondary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 8, top: 5),
            child: AnimatedRotation(
              turns: open ? 0.25 : 0,
              duration: const Duration(milliseconds: 150),
              child: Icon(AppIcons.chevron.of(context), size: 14, color: c.textMuted),
            ),
          ),
        ],
      ),
    );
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
            child: row,
          ),
        ),
        if (open)
          Padding(
            padding: const EdgeInsets.only(left: 18),
            child: TaskDetail(
              api: widget.api,
              task: t,
              name: name,
              may: AgentAccess.canWork(widget.me.role, widget.agent.access),
              onRecording: widget.onRecording == null ? null : () => widget.onRecording!(t, name),
              onChanged: () async {
                if (mounted) setState(() => _open = null);
                await _load();
              },
            ),
          ),
      ],
    );
  }
}

/// The colour of a task's state; orange where the agent waits for somebody.
Color taskTone(BuildContext context, String state) {
  final c = context.colors;
  return switch (state) {
    'in_progress' => c.textPrimary,
    'blocked' => c.signal,
    'failed' => c.textDanger,
    'done' => c.textSuccess,
    _ => c.textMuted,
  };
}

/// What an unfolded task says, and what may be done with it. The server
/// checks again; this leaves out what it would refuse.
class TaskDetail extends StatefulWidget {
  const TaskDetail({
    super.key,
    required this.api,
    required this.task,
    required this.name,
    required this.may,
    required this.onChanged,
    this.onRecording,
    this.onConversation,
  });

  final CoveyApi api;
  final AgentTask task;
  final String name;
  final bool may;
  final Future<void> Function() onChanged;
  final VoidCallback? onRecording;
  final VoidCallback? onConversation;

  @override
  State<TaskDetail> createState() => _TaskDetailState();
}

class _TaskDetailState extends State<TaskDetail> {
  bool _acting = false;
  String? _error;

  Future<void> _act(Future<void> Function(String id) run) async {
    setState(() {
      _acting = true;
      _error = null;
    });
    try {
      await run(widget.task.id);
      await widget.onChanged();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  Future<void> _move() async {
    final at = widget.task.notBefore!, now = DateTime.now();
    final day = await showDatePicker(
      context: context,
      initialDate: at,
      firstDate: now,
      lastDate: DateTime(now.year + 1, now.month, now.day),
    );
    if (day == null || !mounted) return;
    final time = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(at));
    if (time == null || !mounted) return;
    final until = DateTime(day.year, day.month, day.day, time.hour, time.minute);
    await _act((id) => widget.api.putOffTask(id, until));
  }

  Future<void> _discard() async {
    final yes = await confirmDanger(
      context,
      title: context.t('agent.backlog.discardConfirm', args: {'title': widget.name}),
      yes: context.t('agent.backlog.discard'),
    );
    if (yes && mounted) await _act(widget.api.cancelTask);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = widget.task;
    final may = widget.may;
    final small = context.type.bodyMedium!.copyWith(color: c.textPrimary);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (t.redacted) SheetHint(context.t('agent.backlog.redactedHint')),
          for (final text in [t.body, t.result])
            if (text.trim().isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: SelectionArea(
                  child: ChatText(clip(text, 1200), color: c.textPrimary, style: small),
                ),
              ),
          if (t.error.isNotEmpty) SheetError(clip(t.error, 600)),
          if (_error != null) SheetError(_error!),
          Wrap(
            spacing: 16,
            children: [
              if (widget.onConversation != null)
                SheetLink(
                  key: ValueKey('task-conversation:${t.id}'),
                  label: context.t('place.toConversation'),
                  quiet: true,
                  onTap: widget.onConversation,
                ),
              if (widget.onRecording != null)
                SheetLink(
                  key: ValueKey('task-recording:${t.id}'),
                  label: context.t('agent.backlog.showRecording'),
                  quiet: true,
                  onTap: widget.onRecording,
                ),
              if (may && (t.state == 'failed' || t.state == 'cancelled'))
                SheetLink(
                  key: ValueKey('task-retry:${t.id}'),
                  label: context.t('agent.backlog.reschedule'),
                  quiet: true,
                  onTap: _acting ? null : () => _act(widget.api.retryTask),
                ),
              if (may && t.finished)
                SheetLink(
                  key: ValueKey('task-archive:${t.id}'),
                  label: context.t('agent.backlog.archive'),
                  quiet: true,
                  onTap: _acting ? null : () => _act(widget.api.archiveTask),
                ),
              if (may && t.later) ...[
                SheetLink(
                  key: ValueKey('task-now:${t.id}'),
                  label: context.t('team.aufgaben.jetzt'),
                  quiet: true,
                  onTap: _acting ? null : () => _act((id) => widget.api.putOffTask(id, null)),
                ),
                SheetLink(
                  key: ValueKey('task-move:${t.id}'),
                  label: context.t('team.aufgaben.verschieben'),
                  quiet: true,
                  onTap: _acting ? null : _move,
                ),
              ],
              if (may && !t.finished)
                SheetLink(
                  key: ValueKey('task-discard:${t.id}'),
                  label: context.t('agent.backlog.discard'),
                  quiet: true,
                  danger: true,
                  onTap: _acting ? null : _discard,
                ),
            ],
          ),
        ],
      ),
    );
  }
}
