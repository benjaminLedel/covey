import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../agent_work.dart';
import '../api.dart';
import '../i18n.dart';
import '../theme.dart';
import 'agent_parts.dart';

/// The nights in which an agent tidies its memory (#873, the web's Dreams):
/// what it merged and renamed, and why. A renaming can be taken back - a dream
/// writes while nobody is watching.
class AgentDreams extends StatefulWidget {
  const AgentDreams({super.key, required this.api, required this.agentId, required this.mayWrite});

  final CoveyApi api;
  final String agentId;
  final bool mayWrite;

  @override
  State<AgentDreams> createState() => _AgentDreamsState();
}

class _AgentDreamsState extends State<AgentDreams> {
  List<Dream>? _dreams;
  String? _error;
  bool _busy = false;
  final _open = <String>{};
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  bool get _running => _dreams?.any((d) => d.running) ?? false;

  Future<void> _load() async {
    try {
      final dreams = await widget.api.dreams(widget.agentId);
      if (!mounted) return;
      setState(() => _dreams = dreams);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
      return;
    }
    // While one runs: a clock that visibly moves, and a look every other
    // second.
    _tick?.cancel();
    if (_running) {
      _tick = Timer.periodic(const Duration(seconds: 1), (t) {
        t.tick.isEven ? _load() : setState(() {});
      });
    }
  }

  Future<void> _run(Future<void> Function() act) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await act();
      await _load();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dreams = _dreams;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetHint(context.t('agent.dreams.hint')),
        if (widget.mayWrite)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: SheetLink(
              key: const ValueKey('dream-start'),
              quiet: true,
              label: context.t('agent.dreams.start'),
              onTap: _busy || _running ? null : () => _run(() => widget.api.startDream(widget.agentId)),
            ),
          ),
        if (_error != null) SheetError(_error!),
        if (dreams == null && _error == null) SheetHint(context.t('common.loading')),
        if (dreams != null && dreams.isEmpty)
          Padding(padding: const EdgeInsets.only(top: 8), child: SheetHint(context.t('agent.dreams.empty'))),
        for (final d in dreams ?? const <Dream>[]) _dream(context, d),
      ],
    );
  }

  Widget _dream(BuildContext context, Dream d) {
    final c = context.colors;
    final lang = Strings.of(context).language;
    final started = d.started;
    final day = started == null ? null : DateUtils.dateOnly(started);
    final today = DateUtils.dateOnly(DateTime.now());
    final title = day == null
        ? ''
        : day == today
        ? context.t('agent.dreams.today')
        : day == DateUtils.addDaysToDate(today, -1)
        ? context.t('agent.dreams.yesterday')
        : DateFormat.yMMMMd(lang).format(day);
    // A merged page is gone with its reason; a renaming is listed, because it
    // can be taken back.
    final renamings = d.actions.where((a) => a.kind == 'retitle').toList();
    final renamed = renamings.length;
    final merged = d.actions.where((a) => a.kind == 'merge').length;
    final end = d.finished ?? DateTime.now();
    final seconds = started == null ? 0 : end.difference(started).inSeconds;
    final open = _open.contains(d.id);
    return SheetCard(
      title: title,
      action: renamings.isEmpty
          ? null
          : SheetLink(
              key: ValueKey('dream:${d.id}'),
              label: open ? context.t('agent.dreams.collapse') : context.t('agent.dreams.expand'),
              onTap: () => setState(() => open ? _open.remove(d.id) : _open.add(d.id)),
            ),
      children: [
        SheetHint(
          [
            if (started != null) DateFormat.Hm(lang).format(started),
            d.nightly ? context.t('agent.dreams.nightly') : context.t('agent.dreams.manual'),
            context.t('agent.dreams.took', args: {'s': seconds < 0 ? 0 : seconds}),
          ].join(' · '),
        ),
        if (d.running) ...[
          const SizedBox(height: 6),
          Text(
            d.phase == 'titles'
                ? context.t('agent.dreams.phaseTitles', count: d.lookedAt)
                : context.t('agent.dreams.phaseMerge'),
            style: context.type.bodyMedium?.copyWith(color: c.textPrimary),
          ),
        ] else ...[
          const SizedBox(height: 4),
          Text(
            [
              if (renamed > 0) context.t('agent.dreams.renamed', count: renamed),
              if (merged > 0) context.t('agent.dreams.merged', count: merged),
              if (d.skipped > 0) context.t('agent.dreams.skipped', count: d.skipped),
              if (renamed + merged + d.skipped == 0 && d.error.isEmpty) context.t('agent.dreams.quiet'),
            ].join(' · '),
            style: context.type.bodyMedium?.copyWith(color: c.textPrimary),
          ),
          if (d.error.isNotEmpty) SheetError(d.error),
          if (d.story.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                d.story,
                style: context.type.bodyMedium?.copyWith(color: c.textSecondary, fontStyle: FontStyle.italic),
              ),
            ),
        ],
        if (open)
          SheetRows([
            for (final a in renamings)
              SheetLine(
                title: '${a.before} → ${a.after}',
                small: a.reason.isEmpty ? null : a.reason,
                trailing: a.undone
                    ? SheetBadge(context.t('agent.dreams.undone'), tone: c.textSecondary)
                    : widget.mayWrite
                    ? SheetLink(
                        key: ValueKey('dream-undo:${a.id}'),
                        label: context.t('agent.dreams.undo'),
                        onTap: _busy ? null : () => _run(() => widget.api.undoDreamAction(a.id)),
                      )
                    : null,
              ),
          ]),
      ],
    );
  }
}
