import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../api.dart';
import '../face.dart';
import '../i18n.dart';
import '../icons.dart';
import '../live.dart';
import '../models.dart';
import '../photo.dart';
import '../roster.dart';
import '../theme.dart';
import '../ui.dart';

/// What was picked: a colleague, a line of the conversation with them, or a
/// conversation between people.
typedef Found = ({Agent? agent, ThreadEntry? line, Conversation? conversation});

/// A conversation between people, and what is searched of it.
typedef Within = ({Conversation talk, List<ThreadEntry> lines});

/// The search over everything (#927), as the web has it: colleagues by name,
/// role and department, whoever waits first; and with a colleague marked, the
/// conversation with them. Groups and conversations between people are found
/// too, by name and by member (#936). It opens with a colleague [marked], or
/// [within] a conversation between people, from the head of that conversation
/// (#939). Over the window where it is wide, the whole screen
/// on a phone.
Future<Found?> openSearch(
  BuildContext context, {
  required CoveyApi api,
  required Roster roster,
  required String meId,
  Agent? marked,
  Within? within,
}) => showGeneralDialog<Found>(
  context: context,
  barrierDismissible: true,
  barrierLabel: context.t('modal.cancel'),
  barrierColor: Colors.black38,
  transitionDuration: (MediaQuery.maybeDisableAnimationsOf(context) ?? false)
      ? Duration.zero
      : const Duration(milliseconds: 140),
  // What is behind it steps back, as in the web.
  transitionBuilder: (context, a, _, child) => BackdropFilter(
    filter: ImageFilter.blur(sigmaX: 2 * a.value, sigmaY: 2 * a.value),
    child: FadeTransition(opacity: a, child: child),
  ),
  pageBuilder: (context, _, _) => LayoutBuilder(
    builder: (context, box) {
      final search = _Search(
        api: api,
        roster: roster,
        meId: meId,
        marked: marked,
        within: within,
        whole: box.maxWidth < 600,
      );
      if (box.maxWidth < 600) {
        return Material(
          color: context.colors.surface0,
          child: SafeArea(
            child: Padding(padding: MediaQuery.viewInsetsOf(context), child: search),
          ),
        );
      }
      return SafeArea(
        minimum: const EdgeInsets.all(16),
        child: Align(
          alignment: const Alignment(0, -0.6),
          child: Material(
            color: context.colors.surface0,
            elevation: 12,
            shadowColor: context.colors.shadow,
            borderRadius: BorderRadius.circular(20),
            clipBehavior: Clip.antiAlias,
            child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 620, maxHeight: 520), child: search),
          ),
        ),
      );
    },
  ),
);

class _Search extends StatefulWidget {
  const _Search({
    required this.api,
    required this.roster,
    required this.meId,
    required this.marked,
    required this.within,
    required this.whole,
  });

  final CoveyApi api;
  final Roster roster;
  final String meId;
  final Agent? marked;
  final Within? within;

  /// Over the whole screen, where a button has to close it.
  final bool whole;

  @override
  State<_Search> createState() => _SearchState();
}

class _SearchState extends State<_Search> {
  final _text = TextEditingController();
  late final _focus = FocusNode(onKeyEvent: _key);
  final _reads = Latest();
  final _rowKeys = <int, GlobalKey>{};
  Timer? _typing;

  /// The marked colleague: the field then searches their conversation.
  late Agent? _marked = widget.marked;

  /// Or the conversation between people that is searched.
  late Within? _within = widget.within;
  bool get _inside => _marked != null || _within != null;
  List<ThreadEntry>? _lines;
  String? _error;
  int _chosen = 0;

  /// Those that are not an agent's thread.
  List<Conversation> _talks = const [];

  String get _query => _text.text.trim();

  @override
  void initState() {
    super.initState();
    unawaited(_readTalks());
  }

  Future<void> _readTalks() async {
    try {
      final all = await widget.api.conversations(delta: true) ?? const <Conversation>[];
      if (mounted) setState(() => _talks = [...all.where((c) => c.directAgent == null)]);
    } catch (_) {
      // The colleagues are found without them.
    }
  }

  /// Below the colleagues, and only once something is typed.
  List<Conversation> get _found {
    final q = _query.toLowerCase();
    if (q.isEmpty) return const [];
    return [
      for (final c in _talks)
        if ([c.name(widget.meId), ...c.active.map((m) => m.name)].any((n) => n.toLowerCase().contains(q))) c,
    ];
  }

  @override
  void dispose() {
    _typing?.cancel();
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  Set<String> get _waiting => {
    for (final t in widget.roster.tasks ?? const <AgentTask>[])
      if (t.state == 'blocked') t.agentId,
  };

  List<Agent> get _agents {
    final q = _query.toLowerCase();
    final waiting = _waiting;
    final hits = [
      for (final a in widget.roster.agents ?? const <Agent>[])
        if (q.isEmpty ||
            [a.displayName, a.jobTitle, a.slug, widget.roster.department(a)].any((s) => s.toLowerCase().contains(q)))
          a,
    ];
    return [...hits.where((a) => waiting.contains(a.id)), ...hits.where((a) => !waiting.contains(a.id))];
  }

  void _changed(String _) {
    setState(() => _chosen = 0);
    if (_inside) _read();
  }

  /// A short wait: a search that asks faster than somebody types asks for
  /// halves of words.
  void _read() {
    _typing?.cancel();
    final agent = _marked;
    final q = _query;
    final ticket = _reads.begin();
    if (q.isEmpty) return setState(() => _lines = null);
    if (agent == null) {
      final low = q.toLowerCase();
      return setState(
        () => _lines = [
          for (final e in _within!.lines.reversed)
            if (e.text.toLowerCase().contains(low)) e,
        ].take(40).toList(),
      );
    }
    _typing = Timer(const Duration(milliseconds: 200), () async {
      try {
        final found = await widget.api.searchThread(agent.id, q);
        if (!mounted || !_reads.isCurrent(ticket)) return;
        // Newest first: in a list of finds one looks for the last one first.
        setState(() {
          _lines = found.reversed.take(40).toList();
          _error = null;
        });
      } on ApiException catch (e) {
        if (mounted && _reads.isCurrent(ticket)) setState(() => _error = e.message);
      }
    });
  }

  void _mark(Agent? a) {
    _typing?.cancel();
    _reads.begin();
    setState(() {
      _marked = a;
      _within = null;
      _text.clear();
      _lines = null;
      _error = null;
      _chosen = 0;
    });
    _focus.requestFocus();
  }

  int get _count => !_inside ? _agents.length + _found.length : (_lines?.length ?? 0);

  void _pick(int i) {
    if (i < 0 || i >= _count) return;
    final marked = _marked;
    final agents = _agents;
    Navigator.pop<Found>(
      context,
      _inside
          ? (agent: marked, line: _lines![i], conversation: _within?.talk)
          : i < agents.length
          ? (agent: agents[i], line: null, conversation: null)
          : (agent: null, line: null, conversation: _found[i - agents.length]),
    );
  }

  void _move(int by) {
    if (_count == 0) return;
    setState(() => _chosen = (_chosen + by) % _count);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final row = _rowKeys[_chosen]?.currentContext;
      if (row != null) unawaited(Scrollable.ensureVisible(row, alignment: 0.5));
    });
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final key = e.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown) {
      _move(1);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      _move(-1);
    } else if (key == LogicalKeyboardKey.tab && !_inside && _chosen < _agents.length) {
      _mark(_agents[_chosen]);
    } else if (key == LogicalKeyboardKey.backspace && _inside && _text.text.isEmpty) {
      _mark(null);
    } else if (key == LogicalKeyboardKey.escape) {
      _inside ? _mark(null) : Navigator.pop(context);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.roster,
    builder: (context, _) {
      final c = context.colors;
      final marked = _marked;
      final inside = _inside;
      final name = marked?.displayName ?? _within?.talk.name(widget.meId) ?? '';
      final hint = inside ? context.t('team.imGespraechSuchen', args: {'name': name}) : context.t('team.suche');
      final empty = inside && _query.isEmpty
          ? context.t('team.imGespraechLead')
          : inside && _lines == null
          ? ''
          : _count == 0
          ? context.t('team.nichtsGefunden')
          : '';
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
            child: Row(
              children: [
                Icon(AppIcons.search.of(context), size: 20, color: c.textMuted),
                const SizedBox(width: 10),
                if (inside) ...[
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: widget.whole ? 150 : 240),
                    child: InputChip(
                      shape: const StadiumBorder(),
                      side: BorderSide.none,
                      backgroundColor: c.fill,
                      key: const ValueKey('search-marked'),
                      avatar: marked == null
                          ? const GroupMark(size: 22)
                          : Face(slug: marked.slug, state: _face(marked), size: 22),
                      label: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
                      onDeleted: () => _mark(null),
                      deleteButtonTooltipMessage: context.t('team.abbrechen'),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: TextField(
                    key: const ValueKey('search-field'),
                    controller: _text,
                    focusNode: _focus,
                    autofocus: true,
                    onChanged: _changed,
                    onSubmitted: (_) => _pick(_chosen),
                    textInputAction: TextInputAction.search,
                    style: context.type.bodyLarge,
                    decoration: InputDecoration(
                      hintText: hint,
                      hintMaxLines: 1,
                      filled: false,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                    ),
                  ),
                ),
                if (widget.whole)
                  TextButton(onPressed: () => Navigator.pop(context), child: Text(context.t('team.abbrechen')))
                else
                  const Padding(padding: EdgeInsets.only(left: 8, right: 8), child: _Key('esc')),
              ],
            ),
          ),
          Divider(height: 0.6, color: c.hairline),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(_error!, style: context.type.bodyMedium?.copyWith(color: c.textDanger)),
            )
          else if (empty.isNotEmpty)
            EmptyNote(empty),
          Flexible(
            fit: widget.whole ? FlexFit.tight : FlexFit.loose,
            child: ListView.builder(
              shrinkWrap: !widget.whole,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: const EdgeInsets.all(8),
              itemCount: _count,
              itemBuilder: (context, i) => Material(
                key: _rowKeys[i] ??= GlobalKey(),
                color: i == _chosen ? c.fill2 : Colors.transparent,
                borderRadius: BorderRadius.circular(12),
                child: inside
                    ? _line(context, _lines![i], i)
                    : i < _agents.length
                    ? _colleague(context, _agents[i], i)
                    : _talk(context, _found[i - _agents.length], i),
              ),
            ),
          ),
          // The keys, where there is a keyboard to press them on.
          if (!widget.whole) ...[
            Divider(height: 0.6, color: c.hairline),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Wrap(
                  spacing: 18,
                  runSpacing: 6,
                  children: [
                    _KeyHint(const ['↑', '↓'], context.t('team.sucheBlaettern')),
                    _KeyHint(const ['↵'], context.t('team.sucheOeffnen')),
                    if (!inside) _KeyHint(const ['⇥'], context.t('team.sucheMarkieren')),
                  ],
                ),
              ),
            ),
          ],
        ],
      );
    },
  );

  static FaceState _face(Agent a) => faceStateOf(killed: a.killed, status: a.status);

  Widget _colleague(BuildContext context, Agent a, int i) {
    final c = context.colors;
    final department = widget.roster.department(a);
    return InkWell(
      key: ValueKey('found:${a.id}'),
      borderRadius: BorderRadius.circular(12),
      onTap: () => _pick(i),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
        child: Row(
          children: [
            Face(slug: a.slug, state: _face(a), size: 34),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(a.displayName, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.type.titleSmall),
                  Text(
                    [
                      if (_waiting.contains(a.id)) context.t('team.wartet'),
                      a.jobTitle.isEmpty ? a.slug : a.jobTitle,
                      if (department.isNotEmpty) department,
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.type.bodySmall?.copyWith(color: c.textSecondary),
                  ),
                ],
              ),
            ),
            IconButton(
              key: ValueKey('mark:${a.id}'),
              tooltip: context.t('team.imGespraechSuchen', args: {'name': a.displayName}),
              icon: Icon(AppIcons.search.of(context), size: 18, color: c.textMuted),
              onPressed: () => _mark(a),
            ),
          ],
        ),
      ),
    );
  }

  Widget _talk(BuildContext context, Conversation t, int i) {
    final c = context.colors;
    final other = t.other(widget.meId);
    return InkWell(
      key: ValueKey('found:${t.id}'),
      borderRadius: BorderRadius.circular(12),
      onTap: () => _pick(i),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 12, 6),
        child: Row(
          children: [
            t.group || other == null
                ? const GroupMark(size: 34)
                : PersonPhoto(api: widget.api, humanId: other.id, photoId: null, name: other.name, size: 34),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    t.name(widget.meId),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.type.titleSmall,
                  ),
                  Text(
                    t.group ? t.active.map((m) => m.name).join(', ') : context.t('conversation.title'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.type.bodySmall?.copyWith(color: c.textSecondary),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  static const _kinds = {'answer', 'note', 'question', 'result', 'error'};

  Widget _line(BuildContext context, ThreadEntry e, int i) {
    final c = context.colors;
    final at = e.at;
    return InkWell(
      key: ValueKey('line:$i'),
      borderRadius: BorderRadius.circular(12),
      onTap: () => _pick(i),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              margin: const EdgeInsets.only(right: 12),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(color: c.fill, borderRadius: BorderRadius.circular(999)),
              child: Text(
                context.t(_kinds.contains(e.kind) ? 'chat.kind.${e.kind}' : 'team.auftrag'),
                style: context.type.labelSmall?.copyWith(color: c.textSecondary),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    e.said.isEmpty ? e.text : e.said,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.type.bodyMedium?.copyWith(color: c.textPrimary),
                  ),
                  if (e.taskTitle.isNotEmpty)
                    Text(
                      e.taskTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.type.bodySmall?.copyWith(color: c.textSecondary),
                    ),
                ],
              ),
            ),
            if (at != null) ...[
              const SizedBox(width: 12),
              Text(
                DateFormat.yMMMd(Strings.of(context).language).format(at),
                style: context.type.bodySmall?.copyWith(color: c.textMuted),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// A key as it is drawn on a keyboard.
class _Key extends StatelessWidget {
  const _Key(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(minWidth: 20),
    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
    decoration: BoxDecoration(color: context.colors.fill, borderRadius: BorderRadius.circular(5)),
    child: Text(
      label,
      textAlign: TextAlign.center,
      style: context.type.labelSmall?.copyWith(color: context.colors.textSecondary),
    ),
  );
}

class _KeyHint extends StatelessWidget {
  const _KeyHint(this.keys, this.label);

  final List<String> keys;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      for (final k in keys) Padding(padding: const EdgeInsets.only(right: 3), child: _Key(k)),
      const SizedBox(width: 3),
      Text(label, style: context.type.labelSmall?.copyWith(color: context.colors.textMuted)),
    ],
  );
}
