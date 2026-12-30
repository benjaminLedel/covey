import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../api.dart';
import '../live.dart';
import '../face.dart';
import '../i18n.dart';
import '../icons.dart';
import '../models.dart';
import '../photo.dart';
import '../push.dart';
import '../theme.dart';
import '../ui.dart';
import 'agent_computer.dart';
import 'agent_parts.dart';
import 'new_conversation.dart';

/// The conversations (#338, #440, #886): every agent, the groups and the
/// colleagues in one list, whoever waits for the person on top and then by
/// the newest exchange. Filters narrow it to those who wait or work. Who
/// works in which department stands in the team's list, not here.
class TeamSpace extends StatefulWidget {
  const TeamSpace({
    super.key,
    required this.api,
    required this.me,
    required this.onOpen,
    this.onOpenConversation,
    this.onReady,
    this.open,
    this.actions = const [],
    this.bottomClearance = capsuleClearance,
    this.compact = false,
    this.onSearch,
  });

  final CoveyApi api;
  final Me me;
  final void Function(String agentId, String name, String slug, FaceState state) onOpen;

  /// Opens a conversation that is not an agent's thread.
  final void Function(Conversation c)? onOpenConversation;

  /// Told once when the list is in its order: [TeamSpaceState.openFirst] has
  /// something to open from then on.
  final VoidCallback? onReady;

  /// The key of the conversation that stands beside the list (`thread:<agent>`
  /// or `conversation:<id>`); null where none does.
  final Key? open;
  final List<Widget> actions;
  final double bottomClearance;

  /// The list pane of a wide window: no bar row above the title.
  final bool compact;

  /// The search over everything (#936), its magnifier at the head of the
  /// list; null where the window has it elsewhere.
  final VoidCallback? onSearch;

  @override
  State<TeamSpace> createState() => TeamSpaceState();
}

/// Which conversations are shown.
enum TalksShown { all, waiting, active }

class TeamSpaceState extends State<TeamSpace> {
  TalksShown _shown = TalksShown.all;
  ({InboxPage waiting, List<Agent> agents, List<Department> departments})? _data;
  Object? _error;

  /// What the person has not read, per agent (#378). Empty on an instance
  /// that does not keep it.
  Map<String, ThreadState> _threads = const {};

  /// The person's conversations (#440); null until read, and on an
  /// instance that has none (older than #440).
  List<Conversation>? _conversations;

  /// Whether the threads were asked for and answered, or failed: without them
  /// the list is not in its order yet.
  bool _threadsRead = false;
  bool _ready = false;
  VoidCallback? _first;

  /// Opens the conversation on top of the list; false while there is none.
  bool openFirst() {
    final open = _ready ? _first : null;
    open?.call();
    return open != null;
  }

  void _readyNow() {
    if (_ready || !_threadsRead || _data == null || !mounted) return;
    // After the frame that puts the rows in their order.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _ready) return;
      _ready = true;
      widget.onReady?.call();
    });
  }

  Timer? _poll;
  StreamSubscription<void>? _live;
  StreamSubscription<void>? _roster;

  /// The reads of the roster (agents, departments), of who waits, and of
  /// the threads: each lands only while no later one of its kind has
  /// started (#619).
  final _rosterReads = Latest();
  final _waitingReads = Latest();
  final _threadReads = Latest();

  @override
  void initState() {
    super.initState();
    _load();
    // New answers turn up without a pull; a thread just read drops its badge.
    // Live from the instance's event stream (#419): a message, a task or an
    // approval moves the threads and who waits.
    _live = LiveEvents.instance
        .of({'chat', 'task', 'approval'}, withResync: false)
        .listen((_) => unawaited(_loadActivity()));
    // The roster changed (#619) or an agent's status did — or the stream was
    // down, or the app away, and nobody knows what moved (#536, #447):
    // everything once.
    _roster = LiveEvents.instance.of({'roster', 'agent_status'}).listen((_) => unawaited(_load()));
    // The net under the stream: it asks only while the stream is down.
    _poll = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!LiveEvents.instance.connected) unawaited(_load());
    });
    threadsRead.addListener(_loadThreads);
  }

  @override
  void dispose() {
    _poll?.cancel();
    _live?.cancel();
    _roster?.cancel();
    threadsRead.removeListener(_loadThreads);
    super.dispose();
  }

  /// The threads' unread markers and the conversations. [full] reads the
  /// whole list of conversations; otherwise only what changed since the
  /// last read (#447).
  Future<void> _loadThreads({bool full = false}) async {
    final ticket = _threadReads.begin();
    final asked = DateTime.now();
    List<Conversation>? convs;
    try {
      convs = await widget.api.conversations(delta: !full);
    } catch (_) {
      // The list stays as it was; the next look asks again.
      convs = _conversations;
    }
    try {
      final t = await widget.api.threads();
      if (!_threadReads.isCurrent(ticket)) return;
      // The app icon carries the same number as the list (#379): the agents'
      // threads, and the conversations that are not one.
      final total =
          t.values.fold<int>(0, (n, e) => n + e.unread) +
          _others(convs ?? const []).fold<int>(0, (n, c) => n + c.unread);
      unreadTotal.value = total;
      unawaited(PushNotices.instance.badge(total));
      // What was read elsewhere needs no notification any more (#930).
      unawaited(
        PushNotices.instance.settle([
          for (final e in t.values)
            if (e.unread == 0) e.agentId,
          for (final c in _others(convs ?? const []))
            if (c.unread == 0) 'conversation:${c.id}',
        ], asked),
      );
      if (mounted) {
        setState(() {
          _threads = t;
          _conversations = convs;
          _threadsRead = true;
        });
        _readyNow();
      }
    } catch (_) {
      // No badges rather than an error: the list itself is what matters.
      if (mounted && _threadReads.isCurrent(ticket)) {
        setState(() {
          _conversations = convs;
          _threadsRead = true;
        });
        _readyNow();
      }
    }
  }

  /// What a message, a task or an approval moves: the threads and how many
  /// wait (the subtitle). The roster stays as it is; the waiting items
  /// themselves are in the inbox (#794).
  Future<void> _loadActivity() async {
    unawaited(_loadThreads());
    final ticket = _waitingReads.begin();
    try {
      final waiting = await widget.api.waiting();
      final data = _data;
      if (!mounted || data == null || !_waitingReads.isCurrent(ticket)) return;
      setState(() => _data = (waiting: waiting, agents: data.agents, departments: data.departments));
    } catch (_) {
      // The list stays as it was; the next event or the net asks again.
    }
  }

  /// The conversations that are not an agent's thread: groups, and direct
  /// ones with a colleague — latest first.
  List<Conversation> _others(List<Conversation> all) =>
      all.where((c) => c.directAgent == null).toList()..sort((a, b) => b.latest.compareTo(a.latest));

  /// Starts a conversation (#440): one pick opens the direct one, several
  /// make a group. A direct conversation with an agent opens as its thread.
  Future<void> start() async {
    final agents = _data?.agents ?? const <Agent>[];
    final c = await Navigator.of(context).push<Conversation>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => NewConversationScreen(api: widget.api, me: widget.me),
      ),
    );
    if (c == null || !mounted) return;
    unawaited(_loadThreads());
    final agent = c.directAgent;
    if (agent != null) {
      final a = agents.where((x) => x.id == agent.id).firstOrNull;
      widget.onOpen(
        agent.id,
        agent.name,
        agent.slug,
        a == null ? FaceState.working : faceStateOf(killed: a.killed, status: a.status),
      );
      return;
    }
    widget.onOpenConversation?.call(c);
  }

  /// Everything: the threads, who waits, the agents and the departments.
  Future<void> _load() async {
    unawaited(_loadThreads(full: true));
    final roster = _rosterReads.begin();
    final waiting = _waitingReads.begin();
    try {
      final r = await Future.wait([widget.api.waiting(), widget.api.agents(), widget.api.departments()]);
      if (!mounted) return;
      final old = _data;
      // A part a later read has already replaced, or is about to, stays as
      // that read leaves it.
      final freshRoster = old == null || _rosterReads.isCurrent(roster);
      final freshWaiting = old == null || _waitingReads.isCurrent(waiting);
      setState(() {
        _data = (
          waiting: freshWaiting ? r[0] as InboxPage : old.waiting,
          agents: freshRoster ? r[1] as List<Agent> : old.agents,
          departments: freshRoster ? r[2] as List<Department> : old.departments,
        );
        if (freshRoster) _error = null;
      });
      _readyNow();
    } catch (e) {
      if (mounted && _rosterReads.isCurrent(roster)) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    return SpaceScroll(
      title: context.t('conversation.title'),
      actions: widget.actions,
      bottomClearance: widget.bottomClearance,
      compact: widget.compact,
      onRefresh: _load,
      slivers: [
        if (_error != null)
          SliverToBoxAdapter(child: EmptyNote(context.t('mobile.fehler', args: {'error': '$_error'}))),
        if (data == null && _error == null) SliverToBoxAdapter(child: EmptyNote(context.t('common.loading'))),
        if (data != null) ..._content(context, data),
      ],
    );
  }

  List<Widget> _content(
    BuildContext context,
    ({InboxPage waiting, List<Agent> agents, List<Department> departments}) data,
  ) {
    // A seat that may not chat sees who waits and who works, and opens
    // nothing: a conversation it cannot write in is a dead end (#339). Since
    // #440 every seat may chat; an older instance says so with CanWrite.
    final open = widget.me.canChat;
    int unread(Agent a) => _threads[a.id]?.unread ?? 0;
    final waits = {
      for (final e in data.waiting.items)
        if (e.pending) e.agentId,
    };
    bool works(Agent a) => !a.killed && !const {'sleeping', 'killed'}.contains(a.status);
    final visible = [
      for (final a in data.agents)
        if (a.isColleague &&
            switch (_shown) {
              TalksShown.all => true,
              TalksShown.waiting => waits.contains(a.id) || unread(a) > 0,
              TalksShown.active => works(a),
            })
          a,
    ];
    // The conversations with colleagues and the groups (#440).
    final meId = widget.me.id;
    final convs = widget.onOpenConversation == null || _conversations == null
        ? const <Conversation>[]
        : [
            for (final c in _others(_conversations!))
              if (_shown == TalksShown.all || (_shown == TalksShown.waiting && c.unread > 0)) c,
          ];
    // One list (#886), as a messenger keeps it: whoever waits for the person
    // on top, then by the newest exchange, then those nobody has written to
    // yet, by name.
    final rows =
        <({bool waits, DateTime? at, String name, VoidCallback? tap, Widget row})>[
          for (final a in visible)
            (
              tap: !open
                  ? null
                  : () => widget.onOpen(a.id, a.displayName, a.slug, faceStateOf(killed: a.killed, status: a.status)),
              waits: waits.contains(a.id),
              at: _threads[a.id]?.lastAt,
              name: a.displayName.toLowerCase(),
              row: _OpenRow(
                key: ValueKey('talk:${a.id}'),
                open: widget.open == ValueKey('thread:${a.id}'),
                tint: faceTone(a.slug),
                child: _AgentRow(
                  agent: a,
                  thread: _threads[a.id],
                  waits: waits.contains(a.id),
                  onTap: !open
                      ? null
                      : () =>
                            widget.onOpen(a.id, a.displayName, a.slug, faceStateOf(killed: a.killed, status: a.status)),
                ),
              ),
            ),
          for (final c in convs)
            (
              tap: !open ? null : () => widget.onOpenConversation!(c),
              waits: false,
              at: c.latest,
              name: c.name(meId).toLowerCase(),
              row: _OpenRow(
                key: ValueKey('talk:${c.id}'),
                open: widget.open == ValueKey('conversation:${c.id}'),
                child: _ConversationRow(
                  api: widget.api,
                  conversation: c,
                  meId: meId,
                  onTap: !open ? null : () => widget.onOpenConversation!(c),
                ),
              ),
            ),
        ]..sort((a, b) {
          if (a.waits != b.waits) return a.waits ? -1 : 1;
          final x = a.at, y = b.at;
          if (x == null || y == null) return x == y ? a.name.compareTo(b.name) : (x == null ? 1 : -1);
          return y.compareTo(x);
        });
    _first = rows.firstOrNull?.tap;
    return [
      if (widget.onSearch != null)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 10, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    context.t('conversation.title'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.type.labelLarge?.copyWith(color: context.colors.textSecondary),
                  ),
                ),
                IconButton(
                  key: const ValueKey('search'),
                  tooltip: context.t('team.suche'),
                  icon: Icon(AppIcons.search.of(context), size: 20, color: context.colors.textSecondary),
                  onPressed: widget.onSearch,
                ),
              ],
            ),
          ),
        ),
      SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.fromLTRB(InSidebar.of(context) ? 8 : 14, widget.onSearch == null ? 6 : 0, 8, 4),
          child: CapsuleTabs<TalksShown>(
            name: 'talks',
            small: true,
            selected: _shown,
            onSelect: (s) => setState(() => _shown = s),
            tabs: [
              (TalksShown.all, context.t('place.all')),
              (TalksShown.waiting, context.t('place.waiting')),
              (TalksShown.active, context.t('place.active')),
            ],
          ),
        ),
      ),
      if (rows.isEmpty)
        SliverToBoxAdapter(
          child: EmptyNote(
            context.t(
              _shown == TalksShown.waiting
                  ? 'mobile.eingangLeer'
                  : _shown == TalksShown.active
                  ? 'place.noTasks'
                  : 'chat.noAgents',
            ),
          ),
        )
      else
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          sliver: SliverList.builder(itemCount: rows.length, itemBuilder: (_, i) => rows[i].row),
        ),
    ];
  }
}

/// A row whose conversation stands beside the list: filled in the plumage of
/// its agent, as the web's is, or quietly where it belongs to no agent.
class _OpenRow extends StatelessWidget {
  const _OpenRow({super.key, required this.open, this.tint, required this.child});

  final bool open;
  final Color? tint;
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
    selected: open,
    child: Material(
      color: open ? tint?.withValues(alpha: 0.3) ?? context.colors.fill2 : Colors.transparent,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: child,
    ),
  );
}

/// A colleague in the list. With unread entries (#378) the row says so three
/// ways — the name in bold, the newest line as its subtitle with its time,
/// and a count — so that it does not rest on colour alone (spec/27).
class _AgentRow extends StatelessWidget {
  const _AgentRow({required this.agent, required this.thread, required this.waits, required this.onTap});

  final Agent agent;
  final ThreadState? thread;

  /// It is asking the person something: the orange point, said in words for
  /// who does not see it.
  final bool waits;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final a = agent;
    final c = context.colors;
    final n = thread?.unread ?? 0;
    final state = waits ? FaceState.waiting : faceStateOf(killed: a.killed, status: a.status);
    final role = a.jobTitle.isEmpty ? a.slug : a.jobTitle;
    final line = thread?.lastText ?? '';
    final at = thread?.lastAt;
    final point = waits
        ? Semantics(
            label: context.t('place.waiting'),
            child: Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(color: c.signal, shape: BoxShape.circle),
            ),
          )
        : null;
    if (n > 0) {
      return _UnreadRow(
        leading: PlacedFace(agent: a, state: state, size: 40),
        title: a.displayName,
        line: line.isEmpty ? role : line,
        at: at,
        unread: n,
        below: point,
        onTap: onTap,
      );
    }
    return GroupRow(
      leading: PlacedFace(agent: a, state: state, size: 40),
      title: a.displayName,
      subtitle: line.isEmpty ? role : line,
      trailing: at == null && point == null
          // Nobody has written yet: whether it is there to be written to.
          ? Text(context.t('status.${a.killed ? 'killed' : a.status}'), style: context.type.labelSmall)
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (at != null)
                  Text(
                    _when(context, at),
                    style: context.type.labelSmall?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                  ),
                if (at != null && point != null) const SizedBox(height: 6),
                ?point,
              ],
            ),
      onTap: onTap,
    );
  }
}

/// A conversation with colleagues or a group (#440): the group's mark or the
/// colleague's monogram, the name, the newest line — in a group with who
/// said it —, and what is unread, as a colleague's row says it.
class _ConversationRow extends StatelessWidget {
  const _ConversationRow({required this.api, required this.conversation, required this.meId, required this.onTap});

  final CoveyApi api;
  final Conversation conversation;
  final String meId;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = conversation;
    final other = c.other(meId);
    final leading = c.group || other == null
        ? const GroupMark(size: 36)
        : PersonPhoto(api: api, humanId: other.id, photoId: null, name: other.name, size: 36);
    final last = c.last;
    final line = last == null
        ? context.t('conversation.emptyThread')
        : '${c.group && last.authorName.isNotEmpty ? '${last.authorName}: ' : ''}${last.blocked ? context.t('report.hidden') : last.text}';
    if (c.unread == 0) {
      return GroupRow(
        leading: leading,
        title: c.name(meId),
        subtitle: line,
        trailing: last?.createdAt == null
            ? null
            : Text(
                _when(context, last!.createdAt!),
                style: context.type.labelSmall?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
              ),
        onTap: onTap,
      );
    }
    return _UnreadRow(
      leading: leading,
      title: c.name(meId),
      line: line,
      at: last?.createdAt ?? c.lastMessageAt,
      unread: c.unread,
      onTap: onTap,
    );
  }
}

/// Today the time, this week the day, before that the date.
String _when(BuildContext context, DateTime at) {
  final lang = Strings.of(context).language;
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  if (!at.isBefore(today)) return DateFormat.Hm(lang).format(at);
  if (!at.isBefore(today.subtract(const Duration(days: 6)))) return DateFormat.E(lang).format(at);
  return DateFormat.MMMd(lang).format(at);
}

/// A row with something unread: the name in bold, the newest line with its
/// time, and the count.
class _UnreadRow extends StatelessWidget {
  const _UnreadRow({
    required this.leading,
    required this.title,
    required this.line,
    required this.at,
    required this.unread,
    this.below,
    this.onTap,
  });

  final Widget leading;
  final String title;
  final String line;
  final DateTime? at;
  final int unread;

  /// Under the count: an agent's state in words.
  final Widget? below;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final n = unread;
    return Semantics(
      label: context.t('team.ungelesen', count: n),
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 62),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                SizedBox(width: 36, child: Center(child: leading)),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: context.type.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                            ),
                          ),
                          if (at != null)
                            Text(
                              _when(context, at!),
                              style: context.type.labelSmall?.copyWith(
                                color: c.textAccent,
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Text(
                              line,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: context.type.bodyMedium?.copyWith(color: c.textPrimary),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Container(
                                constraints: const BoxConstraints(minWidth: 22),
                                height: 22,
                                padding: const EdgeInsets.symmetric(horizontal: 7),
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: c.textPrimary,
                                  borderRadius: BorderRadius.circular(11),
                                ),
                                child: Text(
                                  n > 99 ? '99+' : '$n',
                                  style: context.type.labelMedium?.copyWith(
                                    color: c.onAccent,
                                    fontFeatures: const [FontFeature.tabularFigures()],
                                  ),
                                ),
                              ),
                              if (below != null) ...[const SizedBox(height: 4), below!],
                            ],
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
