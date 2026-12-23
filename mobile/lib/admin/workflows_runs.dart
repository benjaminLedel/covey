/// What runs: where the open cases stand, the list of runs, and one run step
/// by step (web/src/pages/workflows/Sides.tsx).
library;

import 'package:flutter/material.dart';

import '../format.dart';
import '../i18n.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'workflows_editor.dart';
import 'workflows_inspector.dart';
import 'workflows_model.dart';

enum RunFilter { all, attention, mine, queued }

bool _passes(RunFilter f, WorkflowCase c) => switch (f) {
  RunFilter.all => true,
  RunFilter.attention => c.level != 2 || c.mine,
  RunFilter.mine => c.mine,
  RunFilter.queued => c.state == 'queued',
};

Color? _tone(BuildContext context, int level) => switch (level) {
  0 => context.colors.textDanger,
  1 => context.colors.textWait,
  _ => null,
};

SheetLine _caseLine(
  BuildContext context,
  WorkflowEditor e,
  WorkflowCase c,
  ValueChanged<String> onOpen, {
  bool showStep = false,
}) {
  final detail = [
    if (showStep) blockName(e.doc!, c.block),
    if (c.state != 'queued' && !c.mine && c.by.isNotEmpty) c.by,
    if (c.why != null) context.t(c.why!, args: {'name': c.asked}),
  ].join(' · ');
  return SheetLine(
    key: ValueKey('case:${c.id}'),
    title: '${c.no} · ${c.title}',
    small: detail.isEmpty ? null : detail,
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (c.mine) ...[
          SheetBadge(context.t('workflows.runs.mineTag'), tone: context.colors.textWait),
          const SizedBox(width: 6),
        ],
        SheetBadge(fmtDelta(c.age), tone: _tone(context, c.level)),
      ],
    ),
    onTap: () => onOpen(c.id),
  );
}

/// What stands where now. With [block], the cases at that step.
class LivePanel extends StatelessWidget {
  const LivePanel({super.key, required this.editor, this.block, required this.onOpen, required this.onList});

  final WorkflowEditor editor;
  final String? block;
  final ValueChanged<String> onOpen;
  final void Function(RunFilter, String? step) onList;

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final doc = editor.doc!;
    if (doc.mode == 'off') {
      return SheetCard(title: t('workflows.live.offTitle'), children: [SheetHint(t('workflows.live.offText'))]);
    }
    final all = editor.cases();
    final b = doc.blocks[block];
    if (b != null) {
      final here = all.where((c) => c.block == b.id).toList();
      return SheetCard(
        title: blockName(doc, b.id),
        children: [
          SheetHint(t('workflows.live.nowAt', args: {'type': typeLabel(context, b.type)})),
          if (here.isEmpty) SheetHint(t('workflows.live.nothingHere')),
          for (final (state, label) in const [
            ('working', 'workflows.live.groupWorking'),
            ('queued', 'workflows.live.groupQueued'),
            ('waiting', 'workflows.live.groupWaiting'),
          ])
            ..._group(context, here, state, t(label), b.id),
        ],
      );
    }
    final attention = all.where((c) => _passes(RunFilter.attention, c)).toList()..sort(byAttention);
    Widget stat(String label, int n, RunFilter f, Color? tone) => Expanded(
      child: InkWell(
        key: ValueKey('stat:${f.name}'),
        borderRadius: BorderRadius.circular(10),
        onTap: () => onList(f, null),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            children: [
              Text('$n', style: context.type.titleLarge?.copyWith(color: n > 0 ? tone : null)),
              Text(label, textAlign: TextAlign.center, style: context.type.labelSmall),
            ],
          ),
        ),
      ),
    );
    final queued = <String, int>{};
    for (final c in all.where((c) => c.state == 'queued')) {
      queued[c.block] = (queued[c.block] ?? 0) + 1;
    }
    final top = queued.entries.toList()..sort((a, c) => c.value - a.value);
    final mine = all.where((c) => c.mine).length;
    final stuck = all.where((c) => c.level == 0).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetCard(
          title: t('workflows.live.title'),
          children: [
            if (doc.mode == 'watch') SheetHint(t('workflows.live.watchNote')),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                stat(
                  t('workflows.live.statWorking'),
                  all.where((c) => c.state == 'working').length,
                  RunFilter.all,
                  null,
                ),
                stat(
                  t('workflows.live.statQueued'),
                  all.where((c) => c.state == 'queued').length,
                  RunFilter.queued,
                  context.colors.textWait,
                ),
                stat(t('workflows.live.stuck'), stuck, RunFilter.attention, context.colors.textDanger),
              ],
            ),
          ],
        ),
        SheetCard(
          title: t('workflows.live.attention'),
          children: [
            if (attention.isEmpty) SheetHint(t('workflows.live.nothing')),
            SheetRows([for (final c in attention.take(5)) _caseLine(context, editor, c, onOpen, showStep: true)]),
            if (attention.length > 5)
              SheetLink(
                label: t('workflows.live.allInList', count: attention.length),
                quiet: true,
                onTap: () => onList(RunFilter.attention, null),
              ),
            SheetHint(t('workflows.live.hint')),
          ],
        ),
        if (doc.owner.isNotEmpty)
          DecisionPreview(
            recipient: doc.owner,
            kind: t('workflows.chat.digestKind'),
            question: [
              if (stuck > 0) t('workflows.chat.digestStuck', count: stuck),
              if (top.isNotEmpty)
                t(
                  'workflows.chat.digestQueue',
                  count: top.first.value,
                  args: {
                    'role': doc.blocks[top.first.key]?.str('role').isNotEmpty == true
                        ? doc.blocks[top.first.key]!.str('role')
                        : blockName(doc, top.first.key),
                  },
                ),
              if (mine > 0) t('workflows.chat.digestMine', count: mine),
            ].join('\n'),
            note: t('workflows.chat.digestNote'),
          ),
      ],
    );
  }

  List<Widget> _group(BuildContext context, List<WorkflowCase> here, String state, String label, String step) {
    final xs = here.where((c) => c.state == state).toList()..sort((a, b) => b.age.compareTo(a.age));
    if (xs.isEmpty) return const [];
    return [
      Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Text('$label · ${xs.length}', style: context.type.labelMedium),
      ),
      SheetRows([for (final c in xs.take(6)) _caseLine(context, editor, c, onOpen)]),
      if (xs.length > 6)
        SheetLink(
          label: context.t('workflows.live.allInList', count: xs.length),
          quiet: true,
          onTap: () => onList(state == 'queued' ? RunFilter.queued : RunFilter.all, step),
        ),
    ];
  }
}

class RunListPanel extends StatefulWidget {
  const RunListPanel({
    super.key,
    required this.editor,
    required this.filter,
    required this.step,
    required this.onFilter,
    required this.onStep,
  });

  final WorkflowEditor editor;
  final RunFilter filter;
  final String? step;
  final ValueChanged<RunFilter> onFilter;
  final ValueChanged<String?> onStep;

  @override
  State<RunListPanel> createState() => _RunListPanelState();
}

class _RunListPanelState extends State<RunListPanel> {
  final _query = TextEditingController();
  final _case = TextEditingController();
  final _title = TextEditingController();
  bool _starting = false;
  bool _busy = false;
  String _error = '';
  int _shown = 30;
  int _finished = 10;

  @override
  void dispose() {
    _query.dispose();
    _case.dispose();
    _title.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    setState(() {
      _busy = true;
      _error = '';
    });
    final failed = await widget.editor.startRun(_case.text.trim(), _title.text.trim());
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = failed ?? '';
      if (failed == null) {
        _starting = false;
        _case.clear();
        _title.clear();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final e = widget.editor;
    final doc = e.doc!;
    final all = e.cases();
    final step = widget.step;
    final q = _query.text.trim().toLowerCase();
    final inStep = all.where((c) => step == null || c.block == step).toList();
    final shown =
        inStep
            .where((c) => _passes(widget.filter, c))
            .where((c) => q.isEmpty || c.no.toLowerCase().contains(q) || c.title.toLowerCase().contains(q))
            .toList()
          ..sort(byAttention);
    final finished = e.runs.where((r) => !isOpenRun(r)).toList();
    final steps = [
      for (final b in doc.blocks.values)
        if (all.any((c) => c.block == b.id)) (b.id, blockName(doc, b.id)),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetCard(
          title: t('workflows.runs.result', count: shown.length),
          action: e.manage && doc.mode != 'off' && !_starting
              ? SheetLink(
                  key: const ValueKey('wf-start'),
                  label: t('workflows.runs.start'),
                  onTap: () => setState(() => _starting = true),
                )
              : null,
          children: [
            if (_starting) ...[
              TextField(
                key: const ValueKey('wf-start-case'),
                controller: _case,
                autocorrect: false,
                decoration: sheetField(context, t('workflows.runs.startCase')),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 6),
              TextField(
                key: const ValueKey('wf-start-title'),
                controller: _title,
                decoration: sheetField(context, t('workflows.runs.startTitle')),
              ),
              SheetButtons(
                save: t('workflows.runs.startGo'),
                onSave: _busy || _case.text.trim().isEmpty ? null : _start,
                onCancel: () => setState(() => _starting = false),
              ),
              if (_error.isNotEmpty) SheetError(_error),
              const SizedBox(height: 8),
            ],
            TextField(
              key: const ValueKey('wf-run-search'),
              controller: _query,
              decoration: sheetField(context, t('workflows.runs.search')),
              onChanged: (_) => setState(() {}),
            ),
            CapsuleTabs<RunFilter>(
              name: 'run-filter',
              small: true,
              selected: widget.filter,
              onSelect: widget.onFilter,
              tabs: [
                for (final f in RunFilter.values)
                  (f, '${t('workflows.runs.filter_${f.name}')} ${inStep.where((c) => _passes(f, c)).length}'),
              ],
            ),
            WfChoice(
              key: const ValueKey('wf-run-step'),
              value: step ?? '',
              options: [('', t('workflows.runs.allSteps')), ...steps],
              onChanged: (v) => widget.onStep(v.isEmpty ? null : v),
            ),
            if (shown.isEmpty)
              Padding(padding: const EdgeInsets.only(top: 8), child: SheetHint(t('workflows.runs.none'))),
            SheetRows([
              for (final c in shown.take(_shown)) _caseLine(context, e, c, e.openRun, showStep: step == null),
            ]),
            if (shown.length > _shown)
              SheetLink(
                label: t('workflows.live.allInList', count: shown.length),
                quiet: true,
                onTap: () => setState(() => _shown = shown.length),
              ),
          ],
        ),
        if (finished.isNotEmpty)
          SheetCard(
            title: t('workflows.runs.finished'),
            children: [
              SheetRows([
                for (final r in finished.take(_finished))
                  SheetLine(
                    key: ValueKey('case:${r['id']}'),
                    title: '${r['case']} · ${r['title'] ?? r['case']}',
                    trailing: SheetBadge(
                      t('workflows.runs.state_${r['state']}'),
                      tone: r['state'] == 'failed' ? context.colors.textDanger : null,
                    ),
                    onTap: () => e.openRun('${r['id']}'),
                  ),
              ]),
              if (finished.length > _finished)
                SheetLink(
                  label: t('workflows.live.allInList', count: finished.length),
                  quiet: true,
                  onTap: () => setState(() => _finished = finished.length),
                ),
            ],
          ),
      ],
    );
  }
}

/// One run: its log, the question it waits on, what was reported, and ending it.
class RunPanel extends StatefulWidget {
  const RunPanel({super.key, required this.editor, this.selected, this.onStep});

  final WorkflowEditor editor;
  final String? selected;
  final ValueChanged<String>? onStep;

  @override
  State<RunPanel> createState() => _RunPanelState();
}

class _RunPanelState extends State<RunPanel> {
  final _reason = TextEditingController();
  bool _ending = false;
  bool _busy = false;
  String _error = '';

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  Future<void> _act(Future<String?> Function() act) async {
    setState(() {
      _busy = true;
      _error = '';
    });
    final failed = await act();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = failed ?? '';
      if (failed == null) _ending = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final e = widget.editor;
    final doc = e.doc!;
    final back = Align(
      alignment: AlignmentDirectional.centerStart,
      child: SheetLink(
        key: const ValueKey('wf-run-back'),
        label: '← ${t('workflows.runs.back')}',
        quiet: true,
        onTap: () => e.openRun(null),
      ),
    );
    final run = e.run;
    if (run == null) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [back, SheetHint(t('common.loading'))]);
    }
    final id = '${run['id']}';
    final log = jsonList(run['log']);
    final open = isOpenRun(run);
    final language = Localizations.localeOf(context).toLanguageTag();
    final vars = jsonMap(run['vars']);
    final reported = [
      for (final v in vars.entries)
        if (v.key != 'case' && doc.blocks[v.key]?.type != 'trigger')
          for (final f in jsonMap(v.value).entries) ('${v.key}.${f.key}', '${f.value}'),
    ];
    final at = doc.blocks[run['step']];
    final parked = run['parked'] == null ? null : jsonMap(run['parked']);
    final ask = (at?.str('ask') ?? '').replaceAllMapped(
      RegExp(r'\{\{\s*([A-Za-z0-9_-]+)\.([A-Za-z0-9_-]+)\s*\}\}'),
      (m) => '${jsonMap(vars[m[1]])[m[2]] ?? m[0]}',
    );
    Widget? waiting;
    if (at != null && at.type == 'approval' && run['state'] == 'waiting') {
      final may = e.manage || namesMe(at.cfg['who'], e.admin);
      waiting = DecisionPreview(
        recipient: at.str('who').isEmpty ? doc.owner : at.str('who'),
        kind: '${t('workflows.chat.kindApproval')} · ${run['case']}',
        question: ask,
        options: [
          for (final o in outsOf(at))
            if (o != exitTimeout) o,
        ],
        onDecide: may && !_busy ? (o) => _act(() => e.decide(id, o)) : null,
      );
    } else if (parked != null) {
      final who = '${e.agent('${run['assignee']}')?['display_name'] ?? run['assignee'] ?? ''}';
      final asked = '${parked['asked'] ?? ''}';
      waiting = DecisionPreview(
        recipient: asked.isEmpty ? '–' : asked,
        kind: '${t('workflows.chat.kindQuestion', args: {'name': who})} · ${run['case']}',
        question: '${parked['question'] ?? ''}',
        note: asked.isEmpty ? t('workflows.live.whyAskedNobody') : null,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        back,
        SheetCard(
          title: '${run['title'] ?? run['case']}',
          children: [
            SheetHint(
              '${t('workflows.run.title', args: {'no': run['case']})} · ${t('workflows.runs.state_${run['state']}')}'
              '${'${run['assignee'] ?? ''}'.isEmpty ? '' : ' · ${run['assignee']}'}',
            ),
            SheetRows([
              for (var i = 0; i < log.length; i++)
                SheetLine(
                  title: blockName(doc, '${log[i]['step']}'),
                  small: '${_when(context, '${log[i]['at']}', language)} · ${log[i]['text'] ?? ''}',
                  trailing: i == log.length - 1 && open
                      ? SheetBadge(t('workflows.run.here'))
                      : widget.selected == log[i]['step']
                      ? Icon(Icons.circle, size: 8, color: context.colors.textPrimary)
                      : null,
                  onTap: widget.onStep == null ? null : () => widget.onStep!('${log[i]['step']}'),
                ),
            ]),
          ],
        ),
        ?waiting,
        if (reported.isNotEmpty)
          SheetCard(
            title: t('workflows.run.reported'),
            children: [
              SheetRows([for (final (k, v) in reported) SheetLine(title: v, small: k)]),
            ],
          ),
        if (e.manage && open)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: _ending
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SheetHint(t('workflows.runs.endHint')),
                      const SizedBox(height: 6),
                      TextField(
                        key: const ValueKey('wf-end-reason'),
                        controller: _reason,
                        decoration: sheetField(context, t('workflows.runs.endReason')),
                      ),
                      SheetButtons(
                        save: t('workflows.runs.endConfirm'),
                        onSave: _busy ? null : () => _act(() => e.cancelRun(id, _reason.text.trim())),
                        onCancel: () => setState(() => _ending = false),
                      ),
                    ],
                  )
                : Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: SheetLink(
                      key: const ValueKey('wf-end'),
                      label: t('workflows.runs.end'),
                      danger: true,
                      quiet: true,
                      onTap: () => setState(() => _ending = true),
                    ),
                  ),
          ),
        if (_error.isNotEmpty) SheetError(_error),
      ],
    );
  }

  String _when(BuildContext context, String at, String language) {
    final d = DateTime.tryParse(at)?.toLocal();
    if (d == null) return at;
    final l = MaterialLocalizations.of(context);
    return '${l.formatShortMonthDay(d)} ${l.formatTimeOfDay(TimeOfDay.fromDateTime(d))}';
  }
}
