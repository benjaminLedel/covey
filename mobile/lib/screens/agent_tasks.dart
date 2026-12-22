import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../api.dart';
import '../format.dart';
import '../i18n.dart';
import '../level.dart';
import '../live.dart';
import '../models.dart';
import '../theme.dart';

/// The agent's tasks, beside the conversation (#869, the web's
/// AgentAufgaben): what runs, what is open, what is done — and the field
/// that gives it a new one. The list is the short form; the board with its
/// columns, the search and the archive stay on the web.
class AgentTasks extends StatefulWidget {
  const AgentTasks({super.key, required this.api, required this.me, required this.agent});

  final CoveyApi api;
  final Me me;
  final AgentDetail agent;

  @override
  State<AgentTasks> createState() => _AgentTasksState();
}

class _AgentTasksState extends State<AgentTasks> {
  static const _short = 5;

  final _title = TextEditingController();
  List<AgentTask>? _tasks;
  Map<String, RunningTask> _running = const {};
  String? _error;
  bool _creating = false;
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
        if (t.state != 'in_progress' && !t.finished) t,
    ];
    final done = [
      for (final t in list)
        if (t.finished) t,
    ]..sort((x, y) => (y.updatedAt ?? DateTime(0)).compareTo(x.updatedAt ?? DateTime(0)));
    final hint = context.t('team.aufgaben.neu', args: {'name': a.displayName});

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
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
          if (_tasks != null && running.isEmpty && open.isEmpty)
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

  Widget _group(BuildContext context, String title, List<AgentTask> tasks, Level level) {
    final c = context.colors;
    return Semantics(
      container: true,
      label: title,
      child: Container(
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
        decoration: BoxDecoration(color: c.surface2, borderRadius: BorderRadius.circular(18)),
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
      state == stateKey ? t.state : state,
      if (run != null) ?_step(context, run.step),
      if (since != null)
        fmtDelta(DateTime.now().difference(since))
      else if (t.updatedAt != null)
        DateFormat.MMMd(lang).format(t.updatedAt!),
      // Where the work came from is a technical detail.
      if (level == Level.tech && t.origin.isNotEmpty) t.origin,
    ].join(' · ');
    return Padding(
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
                color: switch (t.state) {
                  'in_progress' => c.textPrimary,
                  'blocked' => c.signal,
                  'failed' => c.textDanger,
                  'done' => c.textSuccess,
                  _ => c.textMuted,
                },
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
        ],
      ),
    );
  }
}
