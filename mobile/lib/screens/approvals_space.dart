import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../i18n.dart';
import '../live.dart';
import '../models.dart';
import '../theme.dart';
import '../ui.dart';
import 'application_cards.dart';
import 'decision_cards.dart';

/// How many workflow approvals and applications wait for the person — the
/// badge on the space in the sidebar and the capsule (#748, #792).
final approvalsOpen = ValueNotifier<int>(0);

/// The workflows' approvals put to the person (#748), in a space of their
/// own: they used to stand in the team list among the agents' questions,
/// where a person with several of them scrolled past them to reach a
/// colleague, and one looking for them found them between conversations.
///
/// Grouped by workflow, oldest first within each — the server's order —, so
/// the run that has waited longest is decided first.
///
/// Above them, for a seat that may hire ([me]), the applications: drafts
/// waiting to be hired (#792), one by one or several at once.
class ApprovalsSpace extends StatefulWidget {
  const ApprovalsSpace({
    super.key,
    required this.api,
    this.me,
    this.actions = const [],
    this.bottomClearance = capsuleClearance,
    this.compact = false,
  });

  final CoveyApi api;

  /// The seat; without it, or with a role that may not hire, the
  /// applications stay out.
  final Me? me;
  final List<Widget> actions;
  final double bottomClearance;
  final bool compact;

  @override
  State<ApprovalsSpace> createState() => _ApprovalsSpaceState();
}

class _ApprovalsSpaceState extends State<ApprovalsSpace> {
  List<WorkflowDecision>? _open;
  Object? _error;

  /// The runs decided here, with the option chosen: the card says so for a
  /// moment before the next read takes it away.
  final Map<String, String> _decided = {};
  Timer? _reload;
  Timer? _poll;
  StreamSubscription<void>? _live;
  final _reads = Latest();

  /// The applications; null until read, and empty for a seat the server
  /// refused (403) — that seat sees none, not an error.
  List<Application>? _apps;
  bool _appsRefused = false;
  final Map<String, ApplicationOutcome> _outcomes = {};
  final Set<String> _busy = {};
  bool _selecting = false;
  final Set<String> _selected = {};
  bool _batchBusy = false;
  String? _batchSummary;

  bool get _hires => mayHire(widget.me) && !_appsRefused;

  @override
  void initState() {
    super.initState();
    _load();
    // The event stream has no kind of its own for workflow runs; a task or
    // an approval often comes with one, and a minute's read covers the rest.
    // A roster event is a draft created, hired or rejected — elsewhere too.
    _live = LiveEvents.instance.of({'approval', 'task', 'roster'}).listen((_) => unawaited(_load()));
    _poll = Timer.periodic(const Duration(minutes: 1), (_) => unawaited(_load()));
  }

  @override
  void dispose() {
    _reload?.cancel();
    _poll?.cancel();
    _live?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final ticket = _reads.begin();
    try {
      final apps = _hires ? _loadApps() : Future<List<Application>?>.value(null);
      final d = await widget.api.workflowDecisions();
      final a = await apps;
      if (!mounted || !_reads.isCurrent(ticket)) return;
      setState(() {
        _open = d;
        _error = null;
        _decided.removeWhere((run, _) => !d.any((x) => x.run == run));
        if (a != null) {
          _apps = a;
          _outcomes.removeWhere((id, _) => !a.any((x) => x.id == id));
          _selected.removeWhere((id) => !a.any((x) => x.id == id && x.ready));
        }
      });
      _count();
    } catch (e) {
      if (mounted && _reads.isCurrent(ticket)) setState(() => _error = e);
    }
  }

  /// The applications, or null when they could not be read this time —
  /// the last list stands. A 403 ends the offer for this seat.
  Future<List<Application>?> _loadApps() async {
    try {
      return await widget.api.applications();
    } on ApiException catch (e) {
      if (e.status == 403 || e.status == 404) {
        _appsRefused = true;
        return const [];
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  int get _appsOpen => (_apps ?? const <Application>[]).where((a) => !(_outcomes[a.id]?.ok ?? false)).length;

  void _count() {
    approvalsOpen.value = (_open ?? const []).where((x) => !_decided.containsKey(x.run)).length + _appsOpen;
  }

  void _reloadSoon() {
    _reload?.cancel();
    _reload = Timer(const Duration(seconds: 3), () => unawaited(_load()));
  }

  void _onDecided(WorkflowDecision d, String option) {
    setState(() => _decided[d.run] = option);
    _count();
    _reloadSoon();
  }

  /// What a refused decision says: a 403 is this seat, anything else the
  /// server's own words.
  String _failure(Object e) {
    final s = Strings.of(context);
    if (e is ApiException && e.status == 403) return s.t('mobile.darfNichtEntscheiden');
    return e is ApiException ? e.message : '$e';
  }

  Future<void> _run(
    List<String> ids,
    Future<List<ApplicationResult>> Function(List<String>) call, {
    bool reject = false,
  }) async {
    setState(() => _busy.addAll(ids));
    try {
      final results = await call(ids);
      if (!mounted) return;
      setState(() {
        for (final r in results) {
          _outcomes[r.id] = r.ok
              ? (reject ? const ApplicationOutcome.rejected() : const ApplicationOutcome.hired())
              : ApplicationOutcome.failed(r.error);
        }
      });
    } catch (e) {
      if (!mounted) return;
      final why = _failure(e);
      setState(() {
        for (final id in ids) {
          _outcomes[id] = ApplicationOutcome.failed(why);
        }
      });
      if (e is ApiException && e.status == 403) _appsRefused = true;
    } finally {
      if (mounted) setState(() => _busy.removeAll(ids));
    }
    _count();
    _reloadSoon();
  }

  Future<void> _hire(Application a) => _run([a.id], widget.api.hireApplications);

  Future<void> _reject(Application a) async {
    final t = Strings.of(context).t;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t('dashboard.rejectTitle', args: {'name': a.displayName})),
        content: Text(t('dashboard.rejectLead')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t('team.abbrechen'))),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(t('dashboard.reject'))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _run([a.id], widget.api.rejectApplications, reject: true);
  }

  Future<void> _hireSelected() async {
    final ids = [
      for (final a in _apps ?? const <Application>[])
        if (_selected.contains(a.id)) a.id,
    ];
    if (ids.isEmpty) return;
    setState(() {
      _batchBusy = true;
      _batchSummary = null;
    });
    await _run(ids, widget.api.hireApplications);
    if (!mounted) return;
    final ok = ids.where((id) => _outcomes[id]?.ok ?? false).length;
    setState(() {
      _batchBusy = false;
      _selected.clear();
      _selecting = false;
      _batchSummary = Strings.of(context).t('mobile.bewerbungErgebnis', args: {'ok': ok, 'failed': ids.length - ok});
    });
  }

  List<Widget> _applications(BuildContext context) {
    final apps = _apps ?? const <Application>[];
    if (!_hires || apps.isEmpty) return const [];
    final selectable = apps.where((a) => a.ready && !(_outcomes[a.id]?.ok ?? false)).length;
    return [
      SliverToBoxAdapter(
        child: SectionTitle(
          context.t('mobile.neueKollegen'),
          trailing: selectable == 0 && !_selecting
              ? Text('${apps.length}', style: context.type.labelLarge?.copyWith(color: context.colors.textMuted))
              : TextButton(
                  onPressed: _batchBusy
                      ? null
                      : () => setState(() {
                          _selecting = !_selecting;
                          _selected.clear();
                          _batchSummary = null;
                        }),
                  child: Text(context.t(_selecting ? 'team.abbrechen' : 'mobile.bewerbungAuswaehlen')),
                ),
        ),
      ),
      if (_selecting || _batchSummary != null)
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          sliver: SliverToBoxAdapter(
            child: _selecting
                ? FilledButton(
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                    onPressed: _selected.isEmpty || _batchBusy ? null : _hireSelected,
                    child: Text(context.t('mobile.bewerbungenEinstellen', args: {'count': _selected.length})),
                  )
                : Text(_batchSummary!, style: context.type.bodyMedium?.copyWith(color: context.colors.textSecondary)),
          ),
        ),
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        sliver: SliverList.separated(
          itemCount: apps.length,
          separatorBuilder: (_, _) => const SizedBox(height: 10),
          itemBuilder: (context, i) {
            final a = apps[i];
            return ApplicationCard(
              key: ValueKey('application:${a.id}'),
              application: a,
              selecting: _selecting,
              selected: _selected.contains(a.id),
              busy: _busy.contains(a.id) || _batchBusy,
              outcome: _outcomes[a.id],
              onSelected: (v) => setState(() => v ? _selected.add(a.id) : _selected.remove(a.id)),
              onHire: () => unawaited(_hire(a)),
              onReject: () => unawaited(_reject(a)),
            );
          },
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final open = _open;
    final waiting =
        (open ?? const <WorkflowDecision>[]).where((d) => !_decided.containsKey(d.run)).length +
        (_hires ? _appsOpen : 0);
    final apps = _hires ? (_apps ?? const <Application>[]) : const <Application>[];
    // By workflow, in the order the first of each appears.
    final groups = <String, List<WorkflowDecision>>{};
    for (final d in open ?? const <WorkflowDecision>[]) {
      groups.putIfAbsent(d.name.isEmpty ? d.workflow : d.name, () => []).add(d);
    }
    return SpaceScroll(
      title: context.t('mobile.freigaben'),
      subtitle: open == null || waiting == 0 ? null : context.t('mobile.freigabenOffen', count: waiting),
      actions: widget.actions,
      onRefresh: _load,
      bottomClearance: widget.bottomClearance,
      compact: widget.compact,
      slivers: [
        if (open == null && _error != null)
          SliverToBoxAdapter(child: EmptyNote(context.t('mobile.freigabenFehler')))
        else if (open != null && open.isEmpty && apps.isEmpty)
          SliverToBoxAdapter(child: _Empty())
        else ...[
          ..._applications(context),
          for (final g in groups.entries) ...[
            SliverToBoxAdapter(
              child: SectionTitle(
                g.key,
                trailing: Text(
                  '${g.value.length}',
                  style: context.type.labelLarge?.copyWith(color: context.colors.textMuted),
                ),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverList.separated(
                itemCount: g.value.length,
                separatorBuilder: (_, _) => const SizedBox(height: 10),
                itemBuilder: (context, i) {
                  final d = g.value[i];
                  return WorkflowDecisionCard(
                    key: ValueKey('workflow:${d.run}'),
                    api: widget.api,
                    decision: d,
                    decided: _decided[d.run],
                    onDecided: (option) => _onDecided(d, option),
                  );
                },
              ),
            ),
          ],
        ],
      ],
    );
  }
}

/// Nothing waits: said once, plainly, instead of an empty screen.
class _Empty extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 48, 24, 24),
      child: Column(
        children: [
          Icon(Icons.check_circle_outline_rounded, size: 44, color: c.textMuted),
          const SizedBox(height: 14),
          Text(context.t('mobile.freigabenLeer'), textAlign: TextAlign.center, style: context.type.titleMedium),
          const SizedBox(height: 6),
          Text(
            context.t('mobile.freigabenLeerHinweis'),
            textAlign: TextAlign.center,
            style: context.type.bodyMedium?.copyWith(color: c.textSecondary),
          ),
        ],
      ),
    );
  }
}
