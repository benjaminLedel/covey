import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../agent_work.dart';
import '../api.dart';
import '../chat_text.dart';
import '../format.dart';
import '../i18n.dart';
import '../theme.dart';
import 'agent_parts.dart';

/// The work record (#873, spec/21): what the platform itself wrote down about
/// an agent's work over a period, each section with the source it is counted
/// from. The reviews stand first - they are the statement, the numbers the
/// proof.
class AgentRecord extends StatefulWidget {
  const AgentRecord({super.key, required this.api, required this.agentId});

  final CoveyApi api;
  final String agentId;

  @override
  State<AgentRecord> createState() => _AgentRecordState();
}

enum _Period {
  week(7),
  month(30),
  quarter(90);

  const _Period(this.days);
  final int days;
}

class _AgentRecordState extends State<AgentRecord> {
  _Period _period = _Period.month;
  WorkRecord? _record;
  List<AgentReview> _reviews = const [];
  bool _allReviews = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
    widget.api.agentReviews(widget.agentId).then(
      (r) {
        if (mounted) setState(() => _reviews = r);
      },
      // The record stands without them.
      onError: (Object _) {},
    );
  }

  Future<void> _load() async {
    final period = _period;
    try {
      final r = await widget.api.workRecord(widget.agentId, period.days);
      if (!mounted || period != _period) return;
      setState(() {
        _record = r;
        _error = null;
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  String _state(BuildContext context, String state) {
    final key = 'status.$state';
    final text = context.t(key);
    return text == key ? state : text;
  }

  String _abort(BuildContext context, String kind) {
    final key = 'agent.record.abort.$kind';
    final text = context.t(key);
    return text == key ? kind : text;
  }

  @override
  Widget build(BuildContext context) {
    final r = _record;
    return ListView(
      padding: sheetPadding(context, top: 4),
      children: [
        SheetHint(context.t('agent.record.hint')),
        const SizedBox(height: 6),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: CapsuleTabs(
            name: 'period',
            small: true,
            selected: _period,
            onSelect: (p) {
              setState(() => _period = p);
              _load();
            },
            tabs: [
              for (final p in _Period.values) (p, context.t('agent.record.days', args: {'count': p.days})),
            ],
          ),
        ),
        if (_error != null) SheetError(_error!),
        if (r == null && _error == null)
          Padding(padding: const EdgeInsets.symmetric(vertical: 16), child: SheetHint(context.t('common.loading'))),
        ..._reviewCards(context),
        if (r != null) ..._sections(context, r),
      ],
    );
  }

  List<Widget> _reviewCards(BuildContext context) {
    if (_reviews.isEmpty) return const [];
    final c = context.colors;
    final date = DateFormat.yMMMd(Strings.of(context).language);
    String day(DateTime? d) => d == null ? '' : date.format(d);
    return [
      for (final v in _allReviews ? _reviews : _reviews.take(1))
        SheetCard(
          title: '${context.t('agent.record.reviews')} · ${day(v.at)}',
          children: [
            SheetHint(context.t('agent.record.reviewPeriod', args: {'from': day(v.from), 'to': day(v.to)})),
            const SizedBox(height: 6),
            SelectionArea(
              child: ChatText(
                flowed(v.summary),
                color: c.textPrimary,
                style: context.type.bodyMedium!.copyWith(color: c.textPrimary),
              ),
            ),
          ],
        ),
      if (_reviews.length > 1)
        SheetLink(
          quiet: true,
          label: _allReviews
              ? context.t('agent.record.reviewsFewer')
              : context.t('agent.record.reviewsMore', args: {'count': _reviews.length - 1}),
          onTap: () => setState(() => _allReviews = !_allReviews),
        ),
    ];
  }

  List<Widget> _sections(BuildContext context, WorkRecord r) {
    final t = Strings.of(context).t;
    final lang = Strings.of(context).language;
    final date = DateFormat.yMMMd(lang);
    final number = NumberFormat.decimalPattern(lang);
    List<Widget> counts(List<Count> list, String Function(String) name) => [
      for (final e in list) _Pair(name(e.key), number.format(e.count)),
    ];
    String origin(String key) => key.isEmpty ? '—' : key;
    return [
      _Section(
        title: t('agent.record.throughput'),
        source: 'backlog_tasks',
        children: [
          _Pair(t('agent.record.tasksTotal'), number.format(r.byState.fold(0, (n, e) => n + e.count)), strong: true),
          ...counts(r.byState, (k) => _state(context, k)),
          if (r.byOrigin.isNotEmpty) _Sub(t('agent.record.byOrigin')),
          ...counts(r.byOrigin, origin),
        ],
      ),
      _Section(
        title: t('agent.record.aborts'),
        source: t('agent.record.srcLifecycle'),
        children: [
          if (r.aborts.isEmpty) SheetHint(t('agent.record.noAborts')),
          ...counts(r.aborts, (k) => _abort(context, k)),
        ],
      ),
      _Section(
        title: t('agent.record.cost'),
        source: 'cost_entries',
        children: [
          _Pair(t('agent.record.total'), fmtUsd(r.costTotal, lang), strong: true),
          _Pair(t('agent.record.perTask'), fmtUsd(r.costPerTask, lang)),
          _Pair(t('agent.record.costTasks'), number.format(r.costTasks)),
        ],
      ),
      _Section(
        title: t('agent.record.work'),
        source: 'recording_events',
        children: [
          if (r.work.isEmpty) SheetHint(t('agent.record.noWork')),
          for (final w in r.work)
            _Pair(w.action, number.format(w.ok), mono: true, failed: w.failed > 0 ? number.format(w.failed) : null),
        ],
      ),
      _Section(
        title: t('agent.record.indicators'),
        source: 'KPIS.md',
        children: [
          if (r.indicators.isEmpty) SheetHint(t('agent.record.noIndicators')),
          for (final i in r.indicators)
            _Pair(
              i.title,
              [
                i.goal > 0 ? '${number.format(i.count)} / ${number.format(i.goal)}' : number.format(i.count),
                if (i.unit != null) fmtUsd(i.unit!, lang),
              ].join(' · '),
            ),
        ],
      ),
      _Section(
        title: t('agent.record.friction'),
        source: 'approvals, guardrails',
        children: [
          if (r.approvals.isEmpty && r.denied.isEmpty && r.proposals.isEmpty) SheetHint(t('agent.record.noFriction')),
          for (final (label, list) in [
            (t('agent.record.approvals'), r.approvals),
            (t('agent.record.denied'), r.denied),
            (t('agent.record.ownProposals'), r.proposals),
          ])
            if (list.isNotEmpty) ...[_Sub(label), ...counts(list, (k) => _state(context, k))],
        ],
      ),
      if (r.stuck.isNotEmpty)
        SheetCard(
          title: t('agent.record.stuck', args: {'count': r.stuck.length}),
          children: [
            SheetHint(t('agent.record.stuckHint')),
            SheetRows([
              for (final s in r.stuck)
                SheetLine(title: s.title, small: s.since == null ? null : date.format(s.since!), mono: s.key),
            ]),
          ],
        ),
      if (r.findings.isNotEmpty)
        SheetCard(
          title: t('agent.record.findings', args: {'count': r.findings.length}),
          children: [
            SheetRows([for (final f in r.findings) SheetLine(title: f.message, mono: f.rule)]),
          ],
        ),
      SheetCard(
        title: t('agent.record.tasks'),
        children: [
          for (final n in r.notes) SheetHint(n),
          if (r.tasks.isEmpty) SheetHint(t('agent.record.noTasks')),
          SheetRows([
            for (final k in r.tasks)
              SheetLine(
                title: k.title,
                small: [
                  _state(context, k.state),
                  if (k.origin.isNotEmpty) k.origin.split(':').first,
                  if (k.created != null) date.format(k.created!),
                  if (k.cost > 0) fmtUsd(k.cost, lang),
                ].join(' · '),
              ),
          ]),
        ],
      ),
    ];
  }
}

/// A section with where its numbers come from: a number of unknown origin is
/// either believed or ignored, and both are wrong.
class _Section extends StatelessWidget {
  const _Section({required this.title, required this.source, required this.children});

  final String title;
  final String source;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SheetCard(
    title: title,
    action: Text(
      source,
      style: context.type.labelSmall?.copyWith(fontFamily: 'Menlo', color: context.colors.textMuted),
    ),
    children: children,
  );
}

class _Sub extends StatelessWidget {
  const _Sub(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 10, bottom: 2),
    child: Text(text, style: context.type.labelMedium?.copyWith(color: context.colors.textSecondary)),
  );
}

class _Pair extends StatelessWidget {
  const _Pair(this.label, this.value, {this.strong = false, this.mono = false, this.failed});

  final String label;
  final String value;
  final bool strong;
  final bool mono;

  /// How many of them failed, beside the ones that did not.
  final String? failed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final figures = context.type.bodyMedium?.copyWith(
      color: failed == null ? c.textPrimary : c.textSuccess,
      fontWeight: strong ? FontWeight.w600 : null,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: context.type.bodyMedium?.copyWith(
                color: strong ? c.textPrimary : c.textSecondary,
                fontWeight: strong ? FontWeight.w600 : null,
                fontFamily: mono ? 'Menlo' : null,
                fontSize: mono ? 12.5 : null,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Text(value, style: figures),
          if (failed != null) ...[
            const SizedBox(width: 10),
            Text(failed!, style: figures?.copyWith(color: c.textDanger)),
          ],
        ],
      ),
    );
  }
}
