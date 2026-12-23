import 'dart:convert';

import 'package:flutter/material.dart';

import 'api.dart';
import 'i18n.dart';
import 'icons.dart';
import 'level.dart';
import 'models.dart';
import 'theme.dart';

/// One step of a piece of work, as the conversation shows it (#864, #869):
/// the tool that was used, what it was used on, and how it ended.
class WorkStep {
  WorkStep({required this.key, required this.name, required this.detail, this.pending = true, this.failed = false});

  final String key;
  final String name;
  final String detail;
  bool pending;
  bool failed;
}

/// "mcp__zammad__ticket_search" reads as "zammad · ticket_search".
String toolName(String name) => name.startsWith('mcp__') ? name.split('__').skip(1).join(' · ') : name;

/// The one line of argument preview: the command, the file, the pattern.
String toolDetail(String name, Object? input) {
  if (input is! Map) return '';
  if (name == 'Bash' && input['command'] is String) return input['command'] as String;
  for (final k in const ['file_path', 'pattern', 'url']) {
    if (input[k] is String) return input[k] as String;
  }
  return input.entries.map((e) => '${e.key}: ${e.value is String ? e.value : jsonEncode(e.value)}').join(' · ');
}

/// The steps in a run's events, in order — the tool calls the runtime made,
/// each joined with its result by the call's id (the web's `stepsOf`, without
/// the narrative around it).
List<WorkStep> stepsOf(Iterable<RecordingEvent> events) {
  final out = <WorkStep>[];
  final byId = <String, WorkStep>{};
  for (final e in events) {
    if (e.kind != 'runtime') continue;
    final message = e.payload['message'];
    final blocks = message is Map && message['content'] is List ? message['content'] as List : const [];
    switch (e.payload['type']) {
      case 'assistant':
        var n = 0;
        for (final b in blocks) {
          if (b is! Map || b['type'] != 'tool_use') continue;
          final id = b['id'] is String ? b['id'] as String : '';
          final name = b['name'] is String ? b['name'] as String : 'Tool';
          final step = WorkStep(
            key: id.isNotEmpty ? id : '${e.id}-${n++}',
            name: toolName(name),
            detail: toolDetail(name, b['input']),
          );
          out.add(step);
          if (id.isNotEmpty) byId[id] = step;
        }
      case 'user':
        for (final b in blocks) {
          if (b is! Map || b['type'] != 'tool_result') continue;
          final step = byId[b['tool_use_id']];
          if (step == null) continue;
          step.pending = false;
          step.failed = b['is_error'] == true;
        }
    }
  }
  return out;
}

/// One command in the agent's shell and what came back.
class ShellRun {
  ShellRun(this.command);
  final String command;
  String output = '';
  bool failed = false;
}

/// The shell commands among a recording's events, oldest first, whichever
/// order they arrive in. What came back is cut: a build log is not read here.
List<ShellRun> shellRuns(Iterable<RecordingEvent> events) {
  final out = <ShellRun>[];
  final byId = <String, ShellRun>{};
  for (final e in events.toList()..sort((a, b) => a.id.compareTo(b.id))) {
    final message = e.payload['message'];
    if (e.kind != 'runtime' || message is! Map || message['content'] is! List) continue;
    for (final b in message['content'] as List) {
      if (b is! Map) continue;
      final input = b['input'];
      if (b['type'] == 'tool_use' && b['name'] == 'Bash' && input is Map && input['command'] is String) {
        final run = ShellRun(input['command'] as String);
        out.add(run);
        if (b['id'] is String) byId[b['id'] as String] = run;
      } else if (b['type'] == 'tool_result') {
        final run = byId[b['tool_use_id']];
        if (run == null) continue;
        final said = b['content'];
        final text = said is List
            ? [
                for (final x in said)
                  if (x is Map && x['text'] is String) x['text'],
              ].join('\n')
            : '${said ?? ''}';
        run
          ..failed = b['is_error'] == true
          ..output = text.length > 2000 ? '${text.substring(0, 2000)}…' : text;
      }
    }
  }
  return out;
}

/// The steps per task, from the newest events of the agent's recording. One
/// request covers the tasks of the conversation one is looking at; a task
/// older than that window is fetched once it is unfolded.
class StepsIndex {
  StepsIndex(List<RecordingEvent> events) {
    final perTask = <String, List<RecordingEvent>>{};
    for (final e in events) {
      final t = e.taskId;
      if (t != null) (perTask[t] ??= []).add(e);
    }
    // A full window starts in the middle of a task: its count would be too
    // small, so that one is left to be fetched whole.
    if (events.length >= _window) {
      final cut = events.where((e) => e.taskId != null).firstOrNull?.taskId;
      if (cut != null) perTask.remove(cut);
    }
    perTask.forEach((id, list) => _steps[id] = stepsOf(list));
    _whole = events.length < _window;
  }

  static const _window = 500;

  final _steps = <String, List<WorkStep>>{};
  bool _whole = false;

  /// The task's steps where the window holds it. A window that is not full
  /// is the whole recording: a task without events in it took no step, and
  /// that is known, not open. Null: not known, to be fetched.
  List<WorkStep>? of(String taskId) => _steps[taskId] ?? (_whole ? const [] : null);
}

/// The steps of a piece of work, in the conversation where its answer stands
/// (web/src/team/Schritte.tsx). The caller leaves it out on [Level.simple];
/// on standard it is one quiet line, "n steps", that unfolds; on tech it
/// stands unfolded, each step with its command.
class StepsView extends StatefulWidget {
  const StepsView({
    super.key,
    required this.api,
    required this.agentId,
    required this.taskId,
    required this.known,
    required this.running,
    required this.level,
  });

  final CoveyApi api;
  final String agentId;
  final String taskId;

  /// The steps, where the window of the recording holds the task.
  final List<WorkStep>? known;

  /// The task is being worked on right now.
  final bool running;
  final Level level;

  @override
  State<StepsView> createState() => _StepsViewState();
}

class _StepsViewState extends State<StepsView> {
  static const _preview = 8;

  bool? _chosen;
  bool _all = false;
  List<WorkStep>? _fetched;
  bool _loading = false;
  bool _failed = false;

  bool get _tech => widget.level == Level.tech;
  bool get _open => _chosen ?? (_tech && widget.known != null);

  Future<void> _fetch() async {
    if (_loading || widget.known != null || _fetched != null) return;
    setState(() => _loading = true);
    try {
      final events = await widget.api.recording(widget.agentId, taskId: widget.taskId);
      if (!mounted) return;
      setState(() {
        _fetched = events == null ? null : stepsOf(events);
        _failed = events == null;
      });
    } on ApiException {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _toggle() {
    setState(() => _chosen = !_open);
    if (_open) _fetch();
  }

  static String _state(BuildContext context, String state) => switch (state) {
    'run' => context.t('chat.stepState.run'),
    'failed' => context.t('chat.stepState.failed'),
    _ => context.t('chat.stepState.done'),
  };

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final steps = widget.known ?? _fetched;
    // A task that is done and took no step has nothing to unfold.
    if (steps != null && steps.isEmpty && !widget.running) return const SizedBox.shrink();
    final shown = steps != null && !_all && steps.length > _preview
        ? steps.sublist(steps.length - _preview)
        : (steps ?? const <WorkStep>[]);
    final title = widget.running
        ? context.t('chat.stepsRunning')
        : steps == null
        ? context.t('chat.stepsShow')
        : steps.length == 1
        ? context.t('chat.steps_one', args: {'count': 1})
        : context.t('chat.steps_other', args: {'count': steps.length});
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          button: true,
          expanded: _open,
          child: InkWell(
            key: ValueKey('steps:${widget.taskId}'),
            onTap: _toggle,
            borderRadius: BorderRadius.circular(8),
            child: ConstrainedBox(
              // The line reads small; the place to tap is not.
              constraints: const BoxConstraints(minHeight: 32),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        style: context.type.bodySmall?.copyWith(color: widget.running ? c.textSecondary : c.textMuted),
                      ),
                    ),
                    const SizedBox(width: 2),
                    AnimatedRotation(
                      turns: _open ? 0.25 : 0,
                      duration: const Duration(milliseconds: 150),
                      child: Icon(AppIcons.chevron.of(context), size: 14, color: c.textMuted),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (_open)
          Container(
            margin: const EdgeInsets.only(top: 2, bottom: 4),
            constraints: const BoxConstraints(maxWidth: 560),
            decoration: BoxDecoration(color: c.surface2, borderRadius: BorderRadius.circular(12)),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_loading)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    child: Text(context.t('common.loading'), style: context.type.bodySmall),
                  ),
                if (steps != null && steps.length > shown.length)
                  InkWell(
                    onTap: () => setState(() => _all = true),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      child: Text(
                        context.t('chat.stepsAll', args: {'n': steps.length}),
                        style: context.type.bodySmall?.copyWith(color: c.textSecondary),
                      ),
                    ),
                  ),
                for (var i = 0; i < shown.length; i++) ...[
                  if (i > 0 || (steps != null && steps.length > shown.length)) Divider(height: 0.6, color: c.hairline),
                  _StepRow(step: shown[i], running: widget.running, tech: _tech, stateOf: _state),
                ],
                if (_failed || (steps != null && steps.isEmpty))
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    child: Text(context.t('chat.stepsNone'), style: context.type.bodySmall),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _StepRow extends StatelessWidget {
  const _StepRow({required this.step, required this.running, required this.tech, required this.stateOf});

  final WorkStep step;
  final bool running;
  final bool tech;
  final String Function(BuildContext, String) stateOf;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    // An open call in a task that has ended was cut off, not running.
    final state = step.failed
        ? 'failed'
        : step.pending && running
        ? 'run'
        : 'done';
    final detail = step.detail.length > 600 ? '${step.detail.substring(0, 600)} …' : step.detail;
    final stateStyle = context.type.labelSmall?.copyWith(color: state == 'failed' ? c.textDanger : c.textMuted);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: switch (state) {
                    'failed' => c.textDanger,
                    'run' => c.textPrimary,
                    _ => c.textMuted,
                  },
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  step.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.type.bodySmall?.copyWith(color: c.textPrimary),
                ),
              ),
              if (tech || state == 'failed') ...[
                const SizedBox(width: 8),
                Text(stateOf(context, state), style: stateStyle),
              ],
            ],
          ),
          // The command, on the technical level only.
          if (tech && detail.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 17, top: 2),
              child: Text(
                detail,
                maxLines: 5,
                overflow: TextOverflow.ellipsis,
                style: context.type.bodySmall?.copyWith(
                  fontFamily: 'Menlo',
                  fontSize: 12,
                  height: 1.45,
                  color: c.textSecondary,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
