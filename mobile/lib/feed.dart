import 'dart:convert';

import 'package:intl/intl.dart';

import 'format.dart';
import 'i18n.dart';
import 'models.dart';
import 'steps.dart';

// An agent's recording as a narrative (#873), after the web's ActivityFeed:
// what the agent said, the tools it used with their results, and the lines of
// the platform around them - woken, credential issued, approval asked for.
// The build is pure; the screen that draws it is screens/agent_activity.dart.

enum FeedIcon { bolt, moon, check, shield, key, clock, x, flag, info, box, file, save }

enum FeedTone { plain, muted, ok, warn, danger }

/// A tool the agent used: the call, and its result once there is one.
class ToolCall {
  ToolCall({
    required this.key,
    required this.name,
    required this.detail,
    this.input,
    this.pending = true,
    this.failed = false,
    this.result,
    this.screenshot,
  });

  final String key;
  final String name;
  final String detail;
  final Object? input;
  bool pending;
  bool failed;
  String? result;

  /// The id of a picture the action took.
  final String? screenshot;

  /// How long a call still open has been running, from the runtime's
  /// heartbeat: without it a long call looks like a hang.
  int? elapsedSeconds;
}

sealed class FeedItem {
  FeedItem(this.key, this.time);

  final String key;
  String time;
}

class FeedDay extends FeedItem {
  FeedDay(super.key, super.time);
}

/// One line of the platform or of what guards the agent.
class FeedLine extends FeedItem {
  FeedLine(super.key, super.time, {required this.icon, required this.text, this.tone = FeedTone.plain});

  final FeedIcon icon;
  final String text;
  final FeedTone tone;
  int count = 1;
}

/// The agent at work: what it said and what it did. [rows] holds [ToolCall]s
/// and the [FeedLine]s that fell in between.
class FeedTurn extends FeedItem {
  FeedTurn(super.key, super.time);

  final voice = <String>[];
  final rows = <Object>[];
}

/// The agent waits for something outside.
class FeedParked extends FeedItem {
  FeedParked(super.key, super.time, {required this.title, required this.text});

  final String title;
  final String text;
}

class FeedResult extends FeedItem {
  FeedResult(super.key, super.time, {required this.ok, required this.text, required this.meta});

  final bool ok;
  final String text;
  final String meta;
}

/// The platform preparing or putting away the workplace. One line that
/// changes while it runs, rather than a line per message.
class FeedPhase extends FeedItem {
  FeedPhase(super.key, super.time, this.phase);

  final String phase;
  String detail = '';
  String error = '';
  bool done = false;
  int? bytes, bytesTotal, count, countTotal, ms;

  /// How far it is, where it knows its own end. Null: it does not say.
  double? get share {
    if (bytes != null && bytesTotal != null) return (bytes! / bytesTotal!).clamp(0, 1);
    if (count != null && countTotal != null) return (count! / countTotal!).clamp(0, 1);
    return null;
  }
}

/// A run inside the run: the agent handed work to another one.
class FeedSubRun extends FeedItem {
  FeedSubRun(
    super.key,
    super.time, {
    required this.dir,
    required this.task,
    required this.meta,
    required this.running,
    required this.failed,
    required this.items,
  });

  final String dir;
  final String task;
  final String meta;
  final bool running;
  final bool failed;
  final List<FeedItem> items;
}

/// A tool's result: a string, or a list of blocks with text in them.
String _resultText(Object? content) {
  if (content is String) return content;
  if (content is List) {
    return [
      for (final b in content)
        if (b is Map && b['text'] is String && (b['text'] as String).isNotEmpty) b['text'] as String,
    ].join('\n');
  }
  return content == null ? '' : const JsonEncoder.withIndent('  ').convert(content);
}

/// Runtime lines that make no line of their own: they repeat, piecewise, what
/// another line says whole.
const _quiet = {
  'assistant_message',
  'tool_start',
  'tool_output',
  'tool_end',
  'done',
  'usage',
  'turn_start',
  'turn_end',
  'thinking_time',
  'context_stats',
  'reasoning_summary',
  'rate_limit_event',
};

Map? _markOf(RecordingEvent e) => e.payload['covey_sub_agent'] is Map ? e.payload['covey_sub_agent'] as Map : null;

/// The run a line of a sub-agent belongs to; recordings from before the run
/// had an id are told apart by the directory.
String _runKey(Map mark) =>
    mark['run'] is String && (mark['run'] as String).isNotEmpty ? mark['run'] as String : 'dir:${mark['dir'] ?? ''}';

/// The feed of [events] (oldest first, as the server sends them), the newest
/// day and the newest item first.
List<FeedItem> buildFeed(List<RecordingEvent> events, Strings strings) =>
    _newestFirst(_Build(strings, nested: false).run(events));

List<FeedItem> _newestFirst(List<FeedItem> items) {
  final groups = <List<FeedItem>>[];
  for (final it in items) {
    if (it is FeedDay || groups.isEmpty) groups.add([]);
    groups.last.add(it);
  }
  return [
    for (final g in groups.reversed)
      if (g.first is FeedDay) ...[g.first, ...g.skip(1).toList().reversed] else ...g.reversed,
  ];
}

class _Build {
  _Build(this.strings, {required this.nested});

  final Strings strings;

  /// Inside a sub-run: no days, and no session of its own.
  final bool nested;

  final _items = <FeedItem>[];
  final _tools = <String, ToolCall>{};
  final _phases = <String, FeedPhase>{};
  FeedTurn? _turn;

  FeedTurn _ensure(String time, String key) {
    final open = _turn;
    if (open != null) return open;
    final turn = FeedTurn(key, time);
    _items.add(turn);
    return _turn = turn;
  }

  /// A line outside the agent's turn. Equal ones in a row are one, counted.
  void _event(String key, String time, FeedIcon icon, String text, [FeedTone tone = FeedTone.plain]) {
    _turn = null;
    final last = _items.lastOrNull;
    if (last is FeedLine && last.text == text && last.tone == tone) {
      last
        ..count += 1
        ..time = time;
      return;
    }
    _items.add(FeedLine(key, time, icon: icon, text: text, tone: tone));
  }

  /// A line of what guards the agent: inside its turn where one is open.
  void _gate(String key, String time, FeedIcon icon, String text, FeedTone tone) {
    final line = FeedLine(key, time, icon: icon, text: text, tone: tone);
    final turn = _turn;
    turn == null ? _items.add(line) : turn.rows.add(line);
  }

  void _phase(Map<String, dynamic> p, String time, String key) {
    final phase = '${p['phase'] ?? ''}';
    if (phase.isEmpty) return;
    _turn = null;
    final open = _phases[phase];
    final at = open ?? FeedPhase(key, time, phase);
    int? number(String k) => p[k] is num && (p[k] as num) > 0 ? (p[k] as num).toInt() : null;
    at
      ..time = time
      ..done = p['done'] == true || phase == 'home_synced'
      // Only what a message carries: the opening one has no numbers and must
      // not wipe the last ones out.
      ..bytes = number('bytes') ?? at.bytes
      ..bytesTotal = number('bytes_total') ?? at.bytesTotal
      ..count = number('count') ?? at.count
      ..countTotal = number('count_total') ?? at.countTotal
      ..ms = number('ms') ?? at.ms;
    if (p['detail'] is String && (p['detail'] as String).isNotEmpty) at.detail = p['detail'] as String;
    if (p['error'] is String && (p['error'] as String).isNotEmpty) at.error = p['error'] as String;
    if (open == null) _items.add(at);
    at.done ? _phases.remove(phase) : _phases[phase] = at;
  }

  List<FeedItem> run(List<RecordingEvent> events) {
    final clock = DateFormat.Hm(strings.language);
    final date = DateFormat.yMMMMd(strings.language);
    // Sub-runs are gathered by their id, not by neighbourhood: two of them at
    // once interleave their lines.
    final runs = <String, List<RecordingEvent>>{};
    if (!nested) {
      for (final e in events) {
        final mark = _markOf(e);
        if (mark != null) (runs[_runKey(mark)] ??= []).add(e);
      }
    }
    final shown = <String>{};
    var lastDay = '';
    for (final e in events) {
      final at = e.at;
      final time = at == null ? '' : clock.format(at);
      final key = 'e${e.id}';
      if (!nested && at != null) {
        final day = date.format(at);
        if (day != lastDay) {
          lastDay = day;
          _turn = null;
          _items.add(FeedDay('day-$day', day));
        }
      }
      final mark = nested ? null : _markOf(e);
      if (mark != null) {
        final id = _runKey(mark);
        if (shown.add(id)) {
          _turn = null;
          _items.add(_subRun(runs[id]!, time));
        }
        continue;
      }
      _one(e, time, key);
    }
    return _items;
  }

  void _one(RecordingEvent e, String time, String k) {
    final t = strings.t;
    final p = e.payload;
    String part(Object? v, String Function(String) text) => v == null || '$v'.isEmpty ? '' : text('$v');
    switch (e.kind) {
      case 'runtime':
        _runtime(e, time, k);
      case 'lifecycle':
        _lifecycle(p, time, k);
      case 'credential':
        final system = p['system'] ?? '';
        if (p['granted'] == true) {
          final ttl = p['ttl_secs'];
          _gate(
            k,
            time,
            FeedIcon.key,
            t(
              'activity.credentialGranted',
              args: {
                'system': system,
                'proactive': p['proactive'] == true ? t('activity.credentialProactive') : '',
                'ttl': ttl is num && ttl > 0 ? t('activity.credentialTtl', args: {'min': (ttl / 60).round()}) : '',
              },
            ),
            FeedTone.ok,
          );
        } else {
          _gate(
            k,
            time,
            FeedIcon.key,
            t(
              'activity.credentialDenied',
              args: {
                'system': system,
                'reason': part(p['reason'], (v) => t('activity.credentialDeniedReason', args: {'reason': v})),
              },
            ),
            FeedTone.danger,
          );
        }
      case 'approval':
        final args = {'action': p['action'] ?? ''};
        switch (p['decision']) {
          case 'pending':
            _gate(k, time, FeedIcon.clock, t('activity.approvalPending', args: args), FeedTone.warn);
          case 'denied':
            _gate(k, time, FeedIcon.x, t('activity.approvalDenied', args: args), FeedTone.danger);
          case final d:
            final how = d == 'auto-allow' ? t('activity.approvalAuto') : t('activity.approvalManual');
            _gate(k, time, FeedIcon.shield, t('activity.approvalGranted', args: {...args, 'how': how}), FeedTone.ok);
        }
      case 'guardrail':
        _gate(
          k,
          time,
          FeedIcon.shield,
          t(
            'activity.guardrailTriggered',
            args: {
              'rule': p['rule'] ?? '',
              'what': part(p['action'] ?? p['system'], (v) => t('activity.guardrailWhat', args: {'what': v})),
              'pattern': part(p['pattern'], (v) => t('activity.guardrailPattern', args: {'pattern': v})),
            },
          ),
          FeedTone.danger,
        );
      case 'service':
        String names(Object? list) => [
          for (final s in list is List ? list : const [])
            if (s is Map) '${s['name']} = ${s['image']}',
        ].join(', ');
        final up = names(p['services']);
        if (p['status'] == 'refused' || p['status'] == 'failed') {
          final args = {'services': up, 'error': p['error'] ?? ''};
          _gate(k, time, FeedIcon.shield, t('activity.servicesRefused', args: args), FeedTone.danger);
          return;
        }
        if (up.isNotEmpty) {
          final text = p['status'] == 'running'
              ? t('activity.servicesRunning', args: {'services': up})
              : t('activity.servicesStarted', args: {'services': up});
          _event(k, time, FeedIcon.box, text, FeedTone.muted);
        }
        // Beside what was started, not instead of it: the gap explains a
        // result that is worth less than it looks.
        final refused = names(p['refused']);
        if (refused.isNotEmpty) {
          final text = t('activity.servicesNotAllowed', args: {'services': refused});
          _gate('$k-refused', time, FeedIcon.shield, text, FeedTone.danger);
        }
      case 'file':
        final actor = '${p['actor'] ?? ''}';
        final args = {'path': p['path'] ?? '', 'actor': actor.isEmpty ? t('activity.fileSomebody') : actor};
        _event(k, time, FeedIcon.file, switch (p['op']) {
          'upload' => t('activity.fileUpload', args: args),
          'mkdir' => t('activity.fileMkdir', args: args),
          'move' => t('activity.fileMove', args: args),
          'delete' => t('activity.fileDelete', args: args),
          _ => t('activity.fileWrite', args: args),
        });
      case 'action':
        _ensure(time, k).rows.add(
          ToolCall(
            key: 'action-${e.id}',
            name: t('activity.targetAction', args: {'action': p['action'] ?? ''}),
            detail: toolDetail('', p['params'] ?? p),
            input: p,
            pending: false,
            failed: p['ok'] == false,
            result: p['result'] == null ? null : _resultText(p['result']),
            screenshot: p['screenshot'] is String ? p['screenshot'] as String : null,
          ),
        );
      default:
        _event(k, time, FeedIcon.info, clip(jsonEncode(p), 160), FeedTone.muted);
    }
  }

  void _runtime(RecordingEvent e, String time, String k) {
    final t = strings.t;
    final p = e.payload;
    final type = p['type'];
    if (p['text'] is String && p['message'] == null && type == null) {
      _ensure(time, k).voice.add(p['text'] as String);
      return;
    }
    final message = p['message'];
    final blocks = [
      for (final b in message is Map && message['content'] is List ? message['content'] as List : const [])
        if (b is Map) b,
    ];
    switch (type) {
      case 'system':
        if (nested) return;
        final what = {'what': p['description'] ?? p['summary'] ?? ''};
        switch (p['subtype'] ?? '') {
          case 'task_started':
            _event(k, time, FeedIcon.clock, t('activity.backgroundTaskStarted', args: what), FeedTone.muted);
          case 'task_notification':
            _event(k, time, FeedIcon.clock, t('activity.backgroundTaskEnded', args: what), FeedTone.muted);
          // The runtime's counters come as `system` too; only an `init`, or a
          // line from before the subtypes, is a session.
          case '' || 'init':
            final model = '${p['model'] ?? ''}';
            final args = {
              'model': model.isEmpty ? '' : t('activity.withModel', args: {'model': model}),
            };
            _event(k, time, FeedIcon.info, t('activity.sessionStarted', args: args), FeedTone.muted);
        }
      case 'tool_progress':
        final call = _tools[p['parent_tool_use_id']];
        final elapsed = p['elapsed_time_seconds'];
        if (call != null && call.pending && elapsed is num) call.elapsedSeconds = elapsed.toInt();
      case 'assistant':
        for (final b in blocks) {
          final text = b['text'];
          if (b['type'] == 'text' && text is String && text.isNotEmpty) {
            final open = _turn;
            if (open != null && (open.voice.isNotEmpty || open.rows.isNotEmpty)) _turn = null;
            _ensure(time, k).voice.add(text);
          }
          if (b['type'] == 'tool_use') {
            final id = b['id'] is String ? b['id'] as String : '';
            final name = b['name'] is String ? b['name'] as String : 'Tool';
            final turn = _ensure(time, k);
            final call = ToolCall(
              key: id.isNotEmpty ? id : '${e.id}-${turn.rows.length}',
              name: toolName(name),
              detail: toolDetail(name, b['input']),
              input: b['input'],
            );
            turn.rows.add(call);
            if (id.isNotEmpty) _tools[id] = call;
          }
        }
      case 'user':
        for (final b in blocks) {
          final call = b['type'] == 'tool_result' ? _tools[b['tool_use_id']] : null;
          if (call == null) continue;
          call
            ..result = _resultText(b['content'])
            ..failed = b['is_error'] == true
            ..pending = false;
        }
      case 'result':
        _turn = null;
        final failed = p['is_error'] == true;
        final said = '${p['result'] ?? ''}';
        _items.add(
          FeedResult(
            k,
            time,
            ok: !failed,
            text: said.isNotEmpty ? said : (failed ? t('activity.runFailed') : t('activity.runEnded')),
            meta: _meta(cost: _num(p['total_cost_usd']), usage: [p], turns: _num(p['num_turns'])).join(' · '),
          ),
        );
      default:
        if (_quiet.contains(type) || '$type'.endsWith('_delta')) return;
        _event(k, time, FeedIcon.info, t('activity.runtimeEvent', args: {'type': type ?? '?'}), FeedTone.muted);
    }
  }

  static num _num(Object? v) => v is num ? v : 0;

  List<String> _meta({required num cost, required List<Map> usage, required num turns}) {
    num tokens(String k) => usage.fold(0, (n, p) => n + (p['usage'] is Map ? _num((p['usage'] as Map)[k]) : 0));
    final into = tokens('input_tokens');
    return [
      if (turns > 0) strings.t('activity.subAgentTurns', count: turns.toInt()),
      if (cost > 0) fmtUsd(cost.toDouble(), strings.language),
      if (into > 0) '$into → ${tokens('output_tokens')} Tokens',
    ];
  }

  void _lifecycle(Map<String, dynamic> p, String time, String k) {
    final t = strings.t;
    final status = '${p['status'] ?? ''}';
    final correlation = '${p['correlation_key'] ?? ''}';
    String label(Object? state) {
      final key = 'status.$state';
      final text = t(key);
      return text == key ? '$state' : text;
    }

    void gate(FeedIcon icon, String text, FeedTone tone) {
      _turn = null;
      _items.add(FeedLine(k, time, icon: icon, text: text, tone: tone));
    }

    switch (status) {
      case 'preparing':
        _phase(p, time, k);
      case 'blocked':
        final question = '${p['question'] ?? ''}';
        _turn = null;
        _items.add(
          FeedParked(
            k,
            time,
            title: t('activity.waitingForEvent'),
            text: t(
              'activity.parkedSince',
              args: {
                'question': question.isEmpty ? '' : t('activity.parkedQuestion', args: {'question': question}),
                'correlation': correlation.isEmpty ? '' : t('activity.parkedCorrelation', args: {'key': correlation}),
                'time': time,
              },
            ),
          ),
        );
      case 'wake_on_correlation':
        final args = {
          'key': correlation.isEmpty ? '' : t('activity.wokeOnEventKey', args: {'key': correlation}),
        };
        _event(k, time, FeedIcon.bolt, t('activity.wokeOnEvent', args: args));
      case 'working' || 'triggered' || 'triage':
        _event(k, time, FeedIcon.bolt, t('activity.woke'));
      case 'sleeping':
        _event(k, time, FeedIcon.moon, t('activity.sleeping'), FeedTone.muted);
      case 'task_done':
        gate(FeedIcon.check, t('activity.taskDone'), FeedTone.ok);
      case 'task_failed':
        final why = '${p['error'] ?? ''}'.trim();
        final args = {
          'reason': why.isEmpty ? '' : t('activity.taskFailedReason', args: {'reason': why}),
        };
        gate(FeedIcon.x, t('activity.taskFailed', args: args), FeedTone.danger);
      case 'task_blocked':
        gate(FeedIcon.clock, t('activity.taskBlocked'), FeedTone.warn);
      case 'stage':
        _event(k, time, FeedIcon.flag, t('activity.stage', args: {'stage': p['stage'] ?? ''}));
      case 'stale':
        gate(FeedIcon.clock, t('activity.stale', args: {'was': label(p['was'])}), FeedTone.warn);
      case 'killed':
        gate(FeedIcon.x, t('activity.killed'), FeedTone.danger);
      case 'sandbox':
        final runner = p['runner_name'] ?? p['runner'] ?? '';
        _event(k, time, FeedIcon.info, t('activity.sandboxOn', args: {'runner': runner}), FeedTone.muted);
      default:
        _event(k, time, FeedIcon.info, t('activity.statusChange', args: {'label': label(status)}));
    }
  }

  /// A sub-run as one block. Its inside is built separately, so its calls are
  /// joined among themselves.
  FeedSubRun _subRun(List<RecordingEvent> events, String time) {
    final inner = _Build(strings, nested: true).run(events);
    // A run cut off at its limit carries two result lines; only their sum is
    // what it cost, and one that failed is a failure.
    final results = [
      for (final e in events)
        if (e.payload['type'] == 'result') e.payload,
    ];
    final calls = inner.whereType<FeedTurn>().fold(0, (n, turn) => n + turn.rows.whereType<ToolCall>().length);
    final from = events.first.at;
    final to = events.last.at;
    final took = from == null || to == null ? Duration.zero : to.difference(from);
    final dir = '${_markOf(events.first)!['dir'] ?? ''}'.split('/').where((p) => p.isNotEmpty).toList();
    return FeedSubRun(
      'sub-${events.first.id}',
      time,
      // The last two segments: the whole path is too long for a heading and
      // says no more.
      dir: dir.skip(dir.length > 2 ? dir.length - 2 : 0).join('/'),
      task:
          [for (final e in events) _markOf(e)!['task']].whereType<String>().where((s) => s.isNotEmpty).firstOrNull ??
          '',
      meta: [
        if (calls > 0) strings.t('activity.subAgentTools', count: calls),
        if (took > Duration.zero) fmtDelta(took),
        ..._meta(
          cost: results.fold(0, (n, p) => n + _num(p['total_cost_usd'])),
          usage: results,
          turns: results.fold(0, (n, p) => n + _num(p['num_turns'])),
        ),
      ].join(' · '),
      running: results.isEmpty,
      failed: results.any((p) => p['is_error'] == true),
      items: _newestFirst(inner),
    );
  }
}

/// [s] to at most [n] characters.
String clip(String s, int n) => s.length > n ? '${s.substring(0, n)} …' : s;
