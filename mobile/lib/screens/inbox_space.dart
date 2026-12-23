import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../api.dart';
import '../face.dart';
import '../i18n.dart';
import '../icons.dart';
import '../live.dart';
import '../models.dart';
import '../theme.dart';
import '../ui.dart';
import 'application_cards.dart';
import 'decision_cards.dart';

/// How many things wait for the person in the inbox — the badge on its
/// entry in the capsule and the sidebar (#794).
final inboxOpen = ValueNotifier<int>(0);

/// How many of them are an agent's question or approval: they stand in its
/// conversation too, and count there (#886).
final inboxTalks = ValueNotifier<int>(0);

/// The agents that ask: live they stand beside what they ask, not a second
/// time among those at work.
final inboxAsking = ValueNotifier<Set<String>>(const {});

/// What waits and stands with the team alone: applications, workflow steps,
/// the points of reviews.
final teamCount = DerivedCount([inboxOpen, inboxTalks], () => inboxOpen.value - inboxTalks.value, () => true);

/// The conversations' count: the agents that wait for an answer or a
/// decision; with none of them, what is unread.
final talksCount = DerivedCount(
  [inboxTalks, unreadTotal],
  () => inboxTalks.value > 0 ? inboxTalks.value : unreadTotal.value,
  () => inboxTalks.value > 0,
);

/// The kinds the inbox groups by, in the order it shows them.
enum InboxGroup { questions, agents, workflows, applications, improvements }

/// Which group an entry of GET /inbox belongs to: an agent's question (#797)
/// and its approval hold that agent still; everything else is an open point
/// of a review.
InboxGroup groupOf(InboxEntry e) => switch (e.type) {
  'question' => InboxGroup.questions,
  'approval' => InboxGroup.agents,
  _ => InboxGroup.improvements,
};

/// The entries of one group, oldest first. The server sorts approvals before
/// the rest; within a group the one that has waited longest comes first, and
/// entries without a time keep the server's order.
List<InboxEntry> oldestFirst(Iterable<InboxEntry> entries) {
  final indexed = entries.indexed.toList()
    ..sort((a, b) {
      final x = a.$2.createdAt, y = b.$2.createdAt;
      final byTime = x == null || y == null ? 0 : x.compareTo(y);
      return byTime != 0 ? byTime : a.$1.compareTo(b.$1);
    });
  return [for (final e in indexed) e.$2];
}

/// The Inbox (#794): everything that waits for the person, and nothing else.
/// It used to be spread over the Team space (the agents' approvals and open
/// points, between the conversations) and the Approvals space (workflow
/// approvals #748, applications #792), where something that waited was easy
/// to overlook.
///
/// Grouped by kind, each with its count, oldest first within a group:
///
///  * the agents' questions (#797) — the question in full, answered in place;
///    the agent's line above it opens the thread with the context;
///  * the agents' approvals — decided in place with the cards the
///    conversation shows; the agent's line above a card opens its thread,
///    where an answer is written;
///  * the workflows' approval steps that name the person;
///  * new colleagues — applications, for a seat that may hire, one by one or
///    several at once;
///  * the open points of reviews (proposals, findings, issues, tool
///    requests), for a seat that sees them.
class InboxSpace extends StatefulWidget {
  const InboxSpace({
    super.key,
    required this.api,
    required this.me,
    this.onOpen,
    this.onRead,
    this.actions = const [],
    this.bottomClearance = capsuleClearance,
    this.compact = false,
    this.below,
  });

  /// What stands under the waiting things (#886): the team at work. With it,
  /// nothing waiting is no page of its own.
  final List<Widget>? below;

  final CoveyApi api;

  /// The seat: what it may decide and whether it may hire.
  final Me me;

  /// Opens an agent's thread, where a question is answered.
  final void Function(String agentId, String name, String slug, FaceState state)? onOpen;

  /// Told after every read with how many things wait — the home screen opens
  /// on the inbox when the first read finds something.
  final ValueChanged<int>? onRead;
  final List<Widget> actions;
  final double bottomClearance;
  final bool compact;

  @override
  State<InboxSpace> createState() => _InboxSpaceState();
}

class _InboxSpaceState extends State<InboxSpace> {
  /// What GET /inbox holds open for the person; null until read.
  List<InboxEntry>? _entries;

  /// The entries decided here: gone at once, before the next read confirms.
  final Set<String> _gone = {};

  List<WorkflowDecision>? _workflows;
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
    // An approval or a task moves what the agents wait for; the event stream
    // has no kind of its own for workflow runs, but a task or an approval
    // often comes with one, and a minute's read covers the rest. A roster
    // event is a draft created, hired or rejected — elsewhere too.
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

  /// Reads the three sources side by side. One that fails keeps what it
  /// showed; only when nothing could be read at all does the space say so.
  Future<void> _load() async {
    final ticket = _reads.begin();
    final entries = _readEntries();
    final workflows = _readWorkflows();
    final apps = _hires ? _loadApps() : Future<List<Application>?>.value(null);
    final e = await entries;
    final w = await workflows;
    final a = await apps;
    if (!mounted || !_reads.isCurrent(ticket)) return;
    setState(() {
      if (e != null) {
        _entries = e;
        _gone.removeWhere((id) => !e.any((x) => x.id == id));
      }
      if (w != null) {
        _workflows = w;
        _decided.removeWhere((run, _) => !w.any((x) => x.run == run));
      }
      if (a != null) {
        _apps = a;
        _outcomes.removeWhere((id, _) => !a.any((x) => x.id == id));
        _selected.removeWhere((id) => !a.any((x) => x.id == id && x.ready));
      }
      _error = e == null && w == null && _entries == null && _workflows == null ? _lastError : null;
    });
    _count();
    widget.onRead?.call(_open);
  }

  Object? _lastError;

  Future<List<InboxEntry>?> _readEntries() async {
    try {
      final page = await widget.api.waiting();
      return page.items.where((e) => e.pending && showsEntry(widget.me, e)).toList();
    } catch (e) {
      _lastError = e;
      return null;
    }
  }

  Future<List<WorkflowDecision>?> _readWorkflows() async {
    try {
      return await widget.api.workflowDecisions();
    } catch (e) {
      _lastError = e;
      return null;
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

  List<InboxEntry> get _shownEntries => (_entries ?? const <InboxEntry>[]).where((e) => !_gone.contains(e.id)).toList();

  int get _workflowsOpen =>
      (_workflows ?? const <WorkflowDecision>[]).where((x) => !_decided.containsKey(x.run)).length;

  int get _appsOpen =>
      _hires ? (_apps ?? const <Application>[]).where((a) => !(_outcomes[a.id]?.ok ?? false)).length : 0;

  /// Everything that still waits: what the badge and the subtitle say.
  int get _open => _shownEntries.length + _workflowsOpen + _appsOpen;

  void _count() {
    final asking = _shownEntries.where((e) => groupOf(e) != InboxGroup.improvements);
    inboxTalks.value = asking.length;
    final who = {for (final e in asking) e.agentId};
    if (!setEquals(who, inboxAsking.value)) inboxAsking.value = who;
    inboxOpen.value = _open;
  }

  void _reloadSoon() {
    _reload?.cancel();
    _reload = Timer(const Duration(seconds: 3), () => unawaited(_load()));
  }

  void _onEntryDecided(InboxEntry e) {
    setState(() => _gone.add(e.id));
    _count();
    _reloadSoon();
  }

  void _onWorkflowDecided(WorkflowDecision d, String option) {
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

  /// A group's head: its name and how many wait in it, and an action where
  /// the group has one.
  Widget _head(BuildContext context, InboxGroup group, String title, int count, {Widget? action}) => SectionTitle(
    title,
    key: ValueKey('inbox-group:${group.name}'),
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ?action,
        if (action != null) const SizedBox(width: 6),
        Semantics(
          label: context.t('mobile.freigabenOffen', count: count),
          excludeSemantics: true,
          child: Text(
            '$count',
            key: ValueKey('inbox-count:${group.name}'),
            style: context.type.labelLarge?.copyWith(color: context.colors.textMuted),
          ),
        ),
      ],
    ),
  );

  List<Widget> _agentEntries(BuildContext context, InboxGroup group, String title, List<InboxEntry> entries) {
    if (entries.isEmpty) return const [];
    return [
      SliverToBoxAdapter(child: _head(context, group, title, entries.length)),
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        sliver: SliverList.separated(
          itemCount: entries.length,
          separatorBuilder: (_, _) => const SizedBox(height: 14),
          itemBuilder: (context, i) => _entry(context, entries[i]),
        ),
      ),
    ];
  }

  /// One entry: the agent it is about — one tap to its thread, where a
  /// question is answered — and the card that decides it, as the
  /// conversation shows it.
  Widget _entry(BuildContext context, InboxEntry e) {
    final card = _card(e);
    final toThread = _toThread(e);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (e.agentName.isNotEmpty) _AgentLine(entry: e, onTap: toThread),
        card,
      ],
    );
  }

  VoidCallback? _toThread(InboxEntry e) {
    final open = widget.onOpen;
    return e.agentId.isEmpty || open == null || !widget.me.canChat
        ? null
        : () => open(e.agentId, e.agentName, e.agentSlug, FaceState.working);
  }

  Widget _card(InboxEntry e) => e.type == 'question' && e.question != null
      ? QuestionCard(
          key: ValueKey('question:${e.id}'),
          api: widget.api,
          entry: e,
          canDiscard: e.canDecide ?? mayDecide(widget.me),
          onAnswered: () => _onEntryDecided(e),
        )
      : e.type == 'approval' && e.approval != null
      ? ApprovalCard(
          key: ValueKey('approval:${e.id}'),
          api: widget.api,
          me: widget.me,
          entry: e,
          onDecided: () => _onEntryDecided(e),
        )
      : e.item != null
      ? ReviewPointCard(
          key: ValueKey('item:${e.id}'),
          api: widget.api,
          me: widget.me,
          entry: e,
          onDecided: () => _onEntryDecided(e),
        )
      : PlainEntryCard(key: ValueKey('entry:${e.id}'), entry: e);

  /// What the agents wait for, live (#886): each agent once, its cards beside
  /// its bird (#891),
  /// two in a row where the window has the room.
  Widget _asking(BuildContext context, List<InboxEntry> entries) => SliverToBoxAdapter(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionTitle(context.t('team.wartet')),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: LayoutBuilder(
            builder: (context, box) {
              final byAgent = <String, List<InboxEntry>>{};
              for (final e in entries) {
                (byAgent[e.agentName.isEmpty ? e.id : e.agentId] ??= []).add(e);
              }
              final two = box.maxWidth >= 860 && byAgent.length > 1;
              final width = two ? (box.maxWidth - 24) / 2 : math.min(box.maxWidth, 640.0);
              return Wrap(
                spacing: 24,
                runSpacing: 10,
                // Keyed: a card that leaves takes no half-written answer of
                // another one with it.
                children: [
                  for (final MapEntry(:key, value: own) in byAgent.entries)
                    SizedBox(
                      key: ValueKey('asking:$key'),
                      width: width,
                      child: own.first.agentName.isEmpty
                          ? _entry(context, own.first)
                          : _Asking(
                              entry: own.first,
                              onOpen: _toThread(own.first),
                              cards: [for (final e in own) (id: e.id, card: _card(e))],
                            ),
                    ),
                ],
              );
            },
          ),
        ),
      ],
    ),
  );

  List<Widget> _workflowSection(BuildContext context) {
    final open = _workflows ?? const <WorkflowDecision>[];
    if (open.isEmpty) return const [];
    return [
      SliverToBoxAdapter(
        child: _head(context, InboxGroup.workflows, context.t('mobile.eingangAblaeufe'), _workflowsOpen),
      ),
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        sliver: SliverList.separated(
          itemCount: open.length,
          separatorBuilder: (_, _) => const SizedBox(height: 10),
          itemBuilder: (context, i) {
            final d = open[i];
            return WorkflowDecisionCard(
              key: ValueKey('workflow:${d.run}'),
              api: widget.api,
              decision: d,
              decided: _decided[d.run],
              showWorkflow: true,
              onDecided: (option) => _onWorkflowDecided(d, option),
            );
          },
        ),
      ),
    ];
  }

  List<Widget> _applications(BuildContext context) {
    final apps = _apps ?? const <Application>[];
    if (!_hires || apps.isEmpty) return const [];
    final selectableIds = [
      for (final a in apps)
        if (a.ready && !(_outcomes[a.id]?.ok ?? false)) a.id,
    ];
    final selectable = selectableIds.length;
    final allSelected = selectableIds.isNotEmpty && selectableIds.every(_selected.contains);
    return [
      SliverToBoxAdapter(
        child: _head(
          context,
          InboxGroup.applications,
          context.t('mobile.neueKollegen'),
          _appsOpen,
          action: selectable == 0 && !_selecting
              ? null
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
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Select all (#805): a team drafted at once is hired at
                      // once. The hire button below still names the count.
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton(
                          key: const ValueKey('applications:select-all'),
                          onPressed: _batchBusy || selectableIds.isEmpty
                              ? null
                              : () => setState(() {
                                  if (allSelected) {
                                    _selected.clear();
                                  } else {
                                    _selected.addAll(selectableIds);
                                  }
                                }),
                          child: Text(
                            context.t(
                              allSelected ? 'dashboard.deselectAllApplications' : 'dashboard.selectAllApplications',
                            ),
                          ),
                        ),
                      ),
                      FilledButton(
                        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                        onPressed: _selected.isEmpty || _batchBusy ? null : _hireSelected,
                        child: Text(context.t('mobile.bewerbungenEinstellen', args: {'count': _selected.length})),
                      ),
                    ],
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
    final loaded = _entries != null || _workflows != null;
    final entries = _shownEntries;
    final questions = oldestFirst(entries.where((e) => groupOf(e) == InboxGroup.questions));
    final agents = oldestFirst(entries.where((e) => groupOf(e) == InboxGroup.agents));
    final improvements = oldestFirst(entries.where((e) => groupOf(e) == InboxGroup.improvements));
    final apps = _hires ? (_apps ?? const <Application>[]) : const <Application>[];
    final nothing = entries.isEmpty && (_workflows ?? const []).isEmpty && apps.isEmpty;
    final waiting = _open;
    return SpaceScroll(
      title: context.t('mobile.eingang'),
      subtitle: !loaded || (waiting == 0 && (widget.below == null || _error != null))
          ? null
          : waiting == 0
          ? context.t('mobile.eingangLeer')
          : context.t('mobile.freigabenOffen', count: waiting),
      actions: widget.actions,
      onRefresh: _load,
      bottomClearance: widget.bottomClearance,
      compact: widget.compact,
      slivers: [
        if (!loaded && _error != null)
          SliverToBoxAdapter(child: EmptyNote(context.t('mobile.eingangFehler')))
        else if (!loaded)
          SliverToBoxAdapter(child: EmptyNote(context.t('common.loading')))
        else if (nothing && widget.below == null)
          SliverToBoxAdapter(child: _Empty())
        else ...[
          if (widget.below != null) ...[
            if (questions.isNotEmpty || agents.isNotEmpty) _asking(context, [...questions, ...agents]),
          ] else ...[
            ..._agentEntries(context, InboxGroup.questions, context.t('mobile.eingangRueckfragen'), questions),
            ..._agentEntries(context, InboxGroup.agents, context.t('mobile.eingangKollegen'), agents),
          ],
          ..._workflowSection(context),
          ..._applications(context),
          ..._agentEntries(context, InboxGroup.improvements, context.t('mobile.eingangVorschlaege'), improvements),
        ],
        ...?widget.below,
      ],
    );
  }
}

/// An agent asking the person something (#886): the bird beside the card where
/// there is room for it; the card says who waits and leads to the thread.
class _Asking extends StatelessWidget {
  const _Asking({required this.entry, required this.cards, this.onOpen});

  final InboxEntry entry;
  final VoidCallback? onOpen;
  final List<({String id, Widget card})> cards;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final card = WaitingOn(
        name: entry.agentName,
        onOpen: onOpen,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (i, c) in cards.indexed)
              Padding(
                key: ValueKey(c.id),
                padding: EdgeInsets.only(top: i == 0 ? 0 : 10),
                child: c.card,
              ),
          ],
        ),
      );
      if (box.maxWidth < 440 || entry.agentSlug.isEmpty) return card;
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: onOpen,
            borderRadius: BorderRadius.circular(18),
            child: SizedBox(
              width: 96,
              child: Column(
                children: [
                  Face(slug: entry.agentSlug, state: FaceState.waiting, size: 72),
                  const SizedBox(height: 2),
                  Text(
                    entry.agentName,
                    maxLines: 2,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    style: context.type.titleSmall,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(child: card),
        ],
      );
    },
  );
}

/// The agent an entry is about, above its card: the face, the name, and the
/// way into its thread.
class _AgentLine extends StatelessWidget {
  const _AgentLine({required this.entry, this.onTap});

  final InboxEntry entry;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      button: onTap != null,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
            child: Row(
              children: [
                if (entry.agentSlug.isNotEmpty) ...[
                  // It is asking the person: the bird waves.
                  Face(slug: entry.agentSlug, state: FaceState.waiting, size: 28),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: Text(
                    entry.agentName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.type.titleSmall,
                  ),
                ),
                if (onTap != null) Icon(AppIcons.chevron.of(context), color: c.textMuted),
              ],
            ),
          ),
        ),
      ),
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
          Text(context.t('mobile.eingangLeer'), textAlign: TextAlign.center, style: context.type.titleMedium),
          const SizedBox(height: 6),
          Text(
            context.t('mobile.eingangLeerHinweis'),
            textAlign: TextAlign.center,
            style: context.type.bodyMedium?.copyWith(color: c.textSecondary),
          ),
        ],
      ),
    );
  }
}
