import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../agent_work.dart';
import '../api.dart';
import '../chrome.dart';
import '../face.dart';
import '../i18n.dart';
import '../live.dart';
import '../models.dart';
import '../roster.dart';
import '../theme.dart';
import '../ui.dart';
import 'agent_memory.dart';

/// What the agents know, as one library (#886): every page this seat may
/// read, newest first, and the open one beside the list where there is room.
class PagesPlace extends StatefulWidget {
  const PagesPlace({
    super.key,
    required this.api,
    required this.me,
    required this.roster,
    this.bottomClearance = capsuleClearance,
  });

  final CoveyApi api;
  final Me me;
  final Roster roster;
  final double bottomClearance;

  @override
  State<PagesPlace> createState() => _PagesPlaceState();
}

class _PagesPlaceState extends State<PagesPlace> {
  List<WikiPage>? _pages;
  Object? _error;
  String _query = '';
  WikiPage? _open;
  Timer? _typing;
  StreamSubscription<void>? _live;
  final _reads = Latest();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    // A finished task is when an agent writes down what it learned.
    _live = LiveEvents.instance.of({'task'}).listen((_) {
      _typing?.cancel();
      _typing = Timer(const Duration(seconds: 2), () => unawaited(_load()));
    });
  }

  @override
  void dispose() {
    _typing?.cancel();
    _live?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final ticket = _reads.begin();
    try {
      final pages = await widget.api.allPages(q: _query);
      if (!mounted || !_reads.isCurrent(ticket)) return;
      setState(() {
        _pages = pages;
        _error = null;
      });
    } catch (e) {
      if (mounted && _reads.isCurrent(ticket)) setState(() => _error = e);
    }
  }

  void _search(String text) {
    _query = text.trim();
    _typing?.cancel();
    _typing = Timer(const Duration(milliseconds: 250), () => unawaited(_load()));
  }

  /// One page with everything its agent's own memory offers on it: the links,
  /// changing it, forgetting it.
  Widget _reader(WikiPage p, {required VoidCallback onBack, required bool back}) {
    final a = widget.roster.agent(p.agentId);
    return AgentMemory(
      key: ValueKey('reader:${p.id}'),
      api: widget.api,
      agentId: p.agentId,
      mayWrite: a != null && AgentAccess.canManage(widget.me.role, a.access),
      page: p,
      showsBack: back,
      onLeave: () {
        onBack();
        unawaited(_load());
      },
    );
  }

  Future<void> _push(WikiPage p) => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (route) => Scaffold(
        backgroundColor: route.colors.surface0,
        appBar: ChromeAppBar(title: Text(widget.roster.agent(p.agentId)?.displayName ?? '')),
        body: PageColumn(child: _reader(p, back: false, onBack: () => Navigator.of(route).maybePop())),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.roster,
    builder: (context, _) => LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= 680;
        final list = _list(context, wide);
        if (!wide) return list;
        final open = _open;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(width: (box.maxWidth * 0.34).clamp(270, 380), child: list),
            Expanded(
              child: open == null
                  ? Center(
                      child: Text(
                        context.t('place.pickPage'),
                        style: context.type.bodyLarge?.copyWith(color: context.colors.textMuted),
                      ),
                    )
                  : Align(
                      alignment: AlignmentDirectional.topStart,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 760),
                        child: _reader(open, back: false, onBack: () => setState(() => _open = null)),
                      ),
                    ),
            ),
          ],
        );
      },
    ),
  );

  Widget _list(BuildContext context, bool wide) {
    final pages = _pages;
    final lang = Strings.of(context).language;
    return SpaceScroll(
      title: context.t('place.pages'),
      compact: true,
      bottomClearance: widget.bottomClearance,
      onRefresh: _load,
      search: SearchField(hint: context.t('place.searchPages'), onChanged: _search),
      slivers: [
        if (_error != null && pages == null)
          SliverToBoxAdapter(child: EmptyNote(context.t('mobile.fehler', args: {'error': '$_error'})))
        else if (pages == null)
          SliverToBoxAdapter(child: EmptyNote(context.t('common.loading')))
        else if (pages.isEmpty)
          SliverToBoxAdapter(child: EmptyNote(context.t(_query.isEmpty ? 'place.noPages' : 'team.nichtsGefunden'))),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(8, 10, 8, 0),
          sliver: SliverList.builder(
            itemCount: pages?.length ?? 0,
            itemBuilder: (context, i) {
              final p = pages![i];
              final a = widget.roster.agent(p.agentId);
              final on = wide && p.id == _open?.id;
              return Semantics(
                button: true,
                selected: on,
                child: Material(
                  color: on ? context.colors.fill2 : Colors.transparent,
                  borderRadius: BorderRadius.circular(12),
                  child: InkWell(
                    key: ValueKey('wiki:${p.id}'),
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => wide ? setState(() => _open = p) : _push(p),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                      child: Row(
                        children: [
                          if (a != null) ...[
                            Face(
                              slug: a.slug,
                              state: faceStateOf(killed: a.killed, status: a.status),
                              size: 30,
                            ),
                            const SizedBox(width: 10),
                          ],
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  p.name,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: context.type.titleSmall,
                                ),
                                Text(
                                  [
                                    if (a != null) context.t('place.by', args: {'name': a.displayName}),
                                    if (p.changed != null) DateFormat.MMMd(lang).format(p.changed!),
                                  ].join(' · '),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: context.type.bodySmall?.copyWith(color: context.colors.textSecondary),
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
            },
          ),
        ),
      ],
    );
  }
}
