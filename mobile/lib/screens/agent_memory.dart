import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../agent_work.dart';
import '../api.dart';
import '../chat_text.dart';
import '../i18n.dart';
import '../icons.dart';
import '../prefs.dart';
import '../theme.dart';
import '../ui.dart';
import '../wiki.dart';
import 'agent_dreams.dart';
import 'agent_parts.dart';

enum _View { pages, graph, log, dreams }

enum _Sort { recent, relevance, title }

/// What the agent remembers (#873, the web's memory tab): its wiki as pages
/// that link each other, their graph, the log of what was written, and the
/// nights in which it tidies up.
class AgentMemory extends StatefulWidget {
  const AgentMemory({
    super.key,
    required this.api,
    required this.agentId,
    required this.mayWrite,
    this.page,
    this.showsBack = true,
    this.onLeave,
  });

  /// Opened on this page, from the library of everybody's pages (#886).
  final WikiPage? page;

  /// Whether the open page offers the way back to the list; beside the
  /// library's own list there is nothing to go back to.
  final bool showsBack;

  /// Told when the page that was opened from outside is left or forgotten.
  final VoidCallback? onLeave;

  final CoveyApi api;
  final String agentId;
  final bool mayWrite;

  @override
  State<AgentMemory> createState() => _AgentMemoryState();
}

class _AgentMemoryState extends State<AgentMemory> {
  static const _sortKey = 'wiki.sort';

  _View _view = _View.pages;
  _Sort _sort = _Sort.recent;
  List<WikiPage>? _pages;
  List<WikiPage>? _found;
  WikiHealth? _health;
  List<WikiLogEntry>? _log;
  String? _error;

  /// The open page, by slug.
  String? _slug;

  /// The kind of finding the list is narrowed to.
  String? _filter;
  String _query = '';
  Timer? _typing;

  bool _forgotten = false;
  bool _adding = false;
  bool _editing = false;
  bool _busy = false;
  String _type = '';
  final _title = TextEditingController();
  final _text = TextEditingController();

  @override
  void initState() {
    super.initState();
    for (final f in [_title, _text]) {
      f.addListener(() => setState(() {}));
    }
    Prefs.instance.read(_sortKey).then((v) {
      final sort = _Sort.values.where((s) => s.name == v).firstOrNull;
      if (mounted && sort != null) setState(() => _sort = sort);
    }, onError: (Object _) {});
    _slug = widget.page?.slug;
    _load();
  }

  @override
  void dispose() {
    _typing?.cancel();
    _title.dispose();
    _text.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final pages = await widget.api.memories(widget.agentId);
      if (!mounted) return;
      setState(() {
        _pages = pages;
        _error = null;
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
      return;
    }
    try {
      final health = await widget.api.wikiHealth(widget.agentId);
      if (mounted) setState(() => _health = health);
    } on ApiException {
      // The pages stand without their findings.
    }
    if (_view == _View.log) await _loadLog();
  }

  Future<void> _loadLog() async {
    try {
      final log = await widget.api.wikiLog(widget.agentId);
      if (mounted) setState(() => _log = log);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  /// Searches by meaning, on the server, once the typing pauses.
  void _search(String text) {
    _typing?.cancel();
    final q = text.trim();
    setState(() {
      _query = q;
      if (q.isEmpty) _found = null;
    });
    if (q.isEmpty) return;
    _typing = Timer(const Duration(milliseconds: 250), () async {
      try {
        final found = await widget.api.memories(widget.agentId, q: q);
        if (mounted && _query == q) setState(() => _found = found);
      } on ApiException catch (e) {
        if (mounted) setState(() => _error = e.message);
      }
    });
  }

  Future<void> _run(Future<void> Function() act, VoidCallback done) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await act();
      if (mounted) setState(done);
      await _load();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _open(String slug) => setState(() {
    _view = _View.pages;
    _editing = false;
    _slug = slug;
  });

  Future<void> _forget(WikiPage p) async {
    final yes = await confirmDanger(context, title: p.name, yes: context.t('agent.memory.forget'));
    if (!yes || !mounted) return;
    await _run(() => widget.api.deleteMemory(p.id), () {
      _slug = null;
      if (p.id == widget.page?.id) _forgotten = true;
    });
    if (mounted && _forgotten) widget.onLeave?.call();
  }

  String _typeName(BuildContext context, String type) => switch (type) {
    'kunde' => context.t('agent.memory.typeKunde'),
    'projekt' => context.t('agent.memory.typeProjekt'),
    'system' => context.t('agent.memory.typeSystem'),
    'person' => context.t('agent.memory.typePerson'),
    'problem' => context.t('agent.memory.typeProblem'),
    'thema' => context.t('agent.memory.typeThema'),
    '' => context.t('agent.memory.typeNone'),
    _ => type,
  };

  @override
  Widget build(BuildContext context) {
    // The page asked for may be older than the agent's newest fifty.
    final from = widget.page;
    final pages = [
      ...?_pages,
      if (from != null && !(_pages ?? const []).any((p) => p.id == from.id) && !_forgotten) from,
    ];
    final page = pages.where((p) => p.slug == _slug).firstOrNull;
    if (page != null && _view == _View.pages) return _pageView(context, page, pages);
    return ListView(
      key: ValueKey(_view),
      padding: sheetPadding(context, top: 4),
      children: [
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: CapsuleTabs(
            name: 'memory',
            small: true,
            selected: _view,
            onSelect: (v) {
              setState(() {
                _view = v;
                _slug = null;
              });
              if (v == _View.log) _loadLog();
            },
            tabs: [
              (
                _View.pages,
                pages.isEmpty
                    ? context.t('agent.memory.pages')
                    : '${context.t('agent.memory.pages')} (${pages.length})',
              ),
              (_View.graph, context.t('agent.memory.graph')),
              (_View.log, context.t('agent.memory.log')),
              (_View.dreams, context.t('agent.tabs.dreams')),
            ],
          ),
        ),
        const SizedBox(height: 6),
        if (_error != null) SheetError(_error!),
        ...switch (_view) {
          _View.pages => _list(context, pages),
          _View.graph => [
            if (pages.isEmpty)
              SheetHint(context.t('agent.memory.graphEmpty'))
            else ...[
              SheetHint(context.t('agent.memory.graphHint')),
              const SizedBox(height: 8),
              WikiGraphView(pages: pages, onOpen: _open),
            ],
          ],
          _View.log => _logView(context, pages),
          _View.dreams => [AgentDreams(api: widget.api, agentId: widget.agentId, mayWrite: widget.mayWrite)],
        },
      ],
    );
  }

  // --- The pages ---

  List<Widget> _list(BuildContext context, List<WikiPage> all) {
    final c = context.colors;
    if (_pages == null) {
      return [if (_error == null) SheetHint(context.t('common.loading'))];
    }
    final found = _found;
    final degree = wikiDegrees(all);
    final flagged = {
      for (final f in _health?.findings ?? const <({String kind, String slug})>[])
        if (f.kind == _filter) f.slug,
    };
    int recent(WikiPage a, WikiPage b) => (b.changed ?? DateTime(0)).compareTo(a.changed ?? DateTime(0));
    final shown =
        [
          for (final p in all)
            if (_filter == null || flagged.contains(p.slug)) p,
        ]..sort((a, b) {
          final by = switch (_sort) {
            _Sort.title => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
            _Sort.relevance => degree[b.slug]! - degree[a.slug]!,
            _Sort.recent => 0,
          };
          return by != 0 ? by : recent(a, b);
        });
    SheetLine line(WikiPage p) => SheetLine(
      key: ValueKey('page:${p.slug}'),
      title: p.name,
      small: wikiPreview(p.content),
      onTap: () => _open(p.slug),
      trailing: _sort == _Sort.relevance && (degree[p.slug] ?? 0) > 0
          ? Text(
              '${degree[p.slug]}',
              semanticsLabel: context.t('agent.memory.refs', args: {'count': degree[p.slug]}),
              style: context.type.labelSmall?.copyWith(color: c.textMuted),
            )
          : Icon(AppIcons.chevron.of(context), size: 14, color: c.textMuted),
    );
    return [
      SheetHint(context.t('agent.memory.hint')),
      const SizedBox(height: 10),
      SearchField(hint: context.t('agent.memory.searchPlaceholder'), onChanged: _search),
      if (widget.mayWrite) _add(context),
      if (_query.isNotEmpty) ...[
        if (found == null)
          Padding(padding: const EdgeInsets.only(top: 12), child: SheetHint(context.t('common.loading')))
        else
          SheetCard(
            title: context.t('agent.memory.searchResults'),
            children: [
              if (found.isEmpty)
                SheetHint(context.t('agent.memory.searchEmpty'))
              else
                SheetRows(found.map(line).toList()),
            ],
          ),
      ] else ...[
        if (all.isNotEmpty) _quality(context),
        if (all.isEmpty)
          Padding(padding: const EdgeInsets.only(top: 12), child: SheetHint(context.t('agent.memory.nothingLearned')))
        else
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Semantics(
              container: true,
              label: context.t('agent.memory.sortLabel'),
              child: CapsuleTabs(
                name: 'wiki-sort',
                small: true,
                selected: _sort,
                onSelect: (s) {
                  setState(() => _sort = s);
                  unawaited(Prefs.instance.write(_sortKey, s.name));
                },
                tabs: [
                  (_Sort.recent, context.t('agent.memory.sortRecent')),
                  (_Sort.relevance, context.t('agent.memory.sortRelevance')),
                  (_Sort.title, context.t('agent.memory.sortTitle')),
                ],
              ),
            ),
          ),
        for (final type in {...wikiTypes, for (final p in shown) p.type})
          if (shown.where((p) => p.type == type).toList() case final group when group.isNotEmpty)
            SheetCard(
              title: _typeName(context, type),
              action: Text('${group.length}', style: context.type.labelSmall?.copyWith(color: c.textMuted)),
              children: [SheetRows(group.map(line).toList())],
            ),
      ],
    ];
  }

  /// What is going stale in the wiki, as counts that narrow the list.
  Widget _quality(BuildContext context) {
    final c = context.colors;
    final health = _health;
    if (health == null) return const SizedBox.shrink();
    int n(String kind) => health.counts[kind] ?? 0;
    final found = [
      ('orphan', context.t('agent.memory.qOrphans', count: n('orphan')), context.t('agent.memory.qOrphansHelp')),
      (
        'dead_link',
        context.t('agent.memory.qDeadLinks', count: n('dead_link')),
        context.t('agent.memory.qDeadLinksHelp'),
      ),
      ('untyped', context.t('agent.memory.qUntyped', count: n('untyped')), context.t('agent.memory.qUntypedHelp')),
      ('episodic', context.t('agent.memory.qEpisodic', count: n('episodic')), context.t('agent.memory.qEpisodicHelp')),
      (
        'duplicate',
        context.t('agent.memory.qDuplicate', count: n('duplicate')),
        context.t('agent.memory.qDuplicateHelp'),
      ),
      ('stub', context.t('agent.memory.qStubs', count: n('stub')), context.t('agent.memory.qStubsHelp')),
    ].where((q) => n(q.$1) > 0).toList();
    final help = found.where((q) => q.$1 == _filter).firstOrNull?.$3;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(context.t('agent.memory.quality'), style: context.type.labelMedium?.copyWith(color: c.textSecondary)),
          const SizedBox(height: 4),
          if (found.isEmpty)
            SheetHint(context.t('agent.memory.qClean'))
          else
            Wrap(
              spacing: 6,
              children: [
                for (final (kind, label, _) in found)
                  FilterChip(
                    key: ValueKey('quality:$kind'),
                    label: Text(label),
                    selected: _filter == kind,
                    showCheckmark: false,
                    side: BorderSide.none,
                    backgroundColor: context.colors.fill,
                    onSelected: (on) => setState(() => _filter = on ? kind : null),
                  ),
              ],
            ),
          if (help != null) SheetHint(help),
        ],
      ),
    );
  }

  /// Knowledge handed over by a person.
  Widget _add(BuildContext context) {
    if (!_adding) {
      return Align(
        alignment: AlignmentDirectional.centerStart,
        child: SheetLink(
          key: const ValueKey('memory-add'),
          label: context.t('agent.memory.remember'),
          quiet: true,
          onTap: () => setState(() {
            _title.clear();
            _text.clear();
            _type = '';
            _adding = true;
          }),
        ),
      );
    }
    return SheetCard(
      title: context.t('agent.memory.remember'),
      children: [
        _field(context, _title, context.t('agent.memory.titlePlaceholder'), key: 'memory-title'),
        const SizedBox(height: 8),
        _field(context, _text, context.t('agent.memory.addPlaceholder'), key: 'memory-text', lines: 4),
        const SizedBox(height: 8),
        DropdownButtonFormField<String>(
          initialValue: _type,
          decoration: InputDecoration(labelText: context.t('agent.memory.typeLabel'), isDense: true),
          items: [
            for (final t in ['', ...wikiTypes.where((t) => t.isNotEmpty)])
              DropdownMenuItem(
                value: t,
                child: Text(t.isEmpty ? context.t('agent.memory.noType') : _typeName(context, t)),
              ),
          ],
          onChanged: (t) => setState(() => _type = t ?? ''),
        ),
        SheetButtons(
          save: context.t('agent.memory.remember'),
          onSave: _busy || _text.text.trim().isEmpty
              ? null
              : () => _run(
                  () =>
                      widget.api.addMemory(widget.agentId, title: _title.text.trim(), content: _text.text, type: _type),
                  () => _adding = false,
                ),
          onCancel: _busy ? null : () => setState(() => _adding = false),
        ),
      ],
    );
  }

  Widget _field(BuildContext context, TextEditingController at, String hint, {required String key, int lines = 1}) =>
      TextField(
        key: ValueKey(key),
        controller: at,
        minLines: lines,
        maxLines: lines == 1 ? 1 : 18,
        textCapitalization: TextCapitalization.sentences,
        style: context.type.bodyMedium?.copyWith(color: context.colors.textPrimary),
        decoration: sheetField(context, hint),
      );

  // --- One page ---

  Widget _pageView(BuildContext context, WikiPage page, List<WikiPage> all) {
    final c = context.colors;
    final bySlug = {for (final p in all) p.slug: p};
    final from = [
      for (final p in all)
        if (p.id != page.id && p.links.contains(page.slug)) p,
    ];
    final to = page.links.toSet().where((l) => l != page.slug).toList();
    final near = {
      page.slug,
      for (final l in to)
        if (bySlug.containsKey(l)) l,
      for (final p in from) p.slug,
    };
    final changed = page.changed;
    return ListView(
      key: ValueKey('page-view:${page.slug}'),
      padding: sheetPadding(context, top: 4),
      children: [
        SheetBack(
          shown: widget.showsBack || page.id != widget.page?.id,
          label: context.t('agent.memory.allPages'),
          onBack: () => setState(() {
            // From a linked page back to the one that was opened.
            _slug = widget.showsBack ? null : widget.page?.slug;
            _editing = false;
          }),
          actions: [
            if (widget.mayWrite && !_editing) ...[
              SheetLink(
                key: const ValueKey('page-edit'),
                label: context.t('agent.memory.change'),
                onTap: () => setState(() {
                  _title.text = page.title;
                  _text.text = page.content;
                  _editing = true;
                }),
              ),
              SheetLink(
                key: const ValueKey('page-forget'),
                label: context.t('agent.memory.forget'),
                danger: true,
                onTap: _busy ? null : () => _forget(page),
              ),
            ],
          ],
        ),
        if (_error != null) SheetError(_error!),
        if (_editing) ...[
          _field(context, _title, context.t('agent.memory.titlePlaceholder'), key: 'memory-title'),
          const SizedBox(height: 8),
          _field(context, _text, '', key: 'memory-text', lines: 10),
          SheetButtons(
            save: context.t('agent.memory.save'),
            onSave: _busy || _text.text.trim().isEmpty
                ? null
                : () => _run(
                    () => widget.api.updateMemory(page.id, title: _title.text.trim(), content: _text.text),
                    () => _editing = false,
                  ),
            onCancel: _busy ? null : () => setState(() => _editing = false),
          ),
        ] else ...[
          Text(page.name, style: context.type.titleLarge),
          const SizedBox(height: 2),
          SheetHint(
            [
              _typeName(context, page.type),
              if (page.source.isNotEmpty)
                page.source == 'manual'
                    ? context.t('agent.memory.sourceManual')
                    : context.t('agent.memory.sourceAgent'),
              if (changed != null) DateFormat.yMMMd(Strings.of(context).language).format(changed),
            ].join(' · '),
          ),
          const SizedBox(height: 12),
          SelectionArea(
            child: ChatText(
              page.content,
              color: c.textPrimary,
              style: context.type.bodyMedium!.copyWith(color: c.textPrimary),
              wiki: (slug) => bySlug.containsKey(slug) ? () => _open(slug) : null,
            ),
          ),
          if (to.isNotEmpty)
            SheetCard(
              title: context.t('agent.memory.outgoing'),
              children: [
                SheetRows([
                  for (final l in to)
                    SheetLine(
                      title: bySlug[l]?.name ?? l,
                      small: bySlug.containsKey(l) ? null : context.t('agent.memory.missing'),
                      onTap: bySlug.containsKey(l) ? () => _open(l) : null,
                    ),
                ]),
              ],
            ),
          SheetCard(
            title: context.t('agent.memory.backlinks'),
            children: [
              if (from.isEmpty)
                SheetHint(context.t('agent.memory.noBacklinks'))
              else
                SheetRows([
                  for (final p in from)
                    SheetLine(title: p.name, small: linkContext(p.content, page.slug), onTap: () => _open(p.slug)),
                ]),
            ],
          ),
          if (near.length > 1)
            SheetCard(
              title: context.t('agent.memory.localGraph'),
              children: [
                WikiGraphView(
                  pages: [
                    for (final p in all)
                      if (near.contains(p.slug)) p,
                  ],
                  current: page.slug,
                  onOpen: _open,
                ),
              ],
            ),
        ],
      ],
    );
  }

  // --- The log ---

  List<Widget> _logView(BuildContext context, List<WikiPage> pages) {
    final log = _log;
    if (log == null) return [if (_error == null) SheetHint(context.t('common.loading'))];
    if (log.isEmpty) return [SheetHint(context.t('agent.memory.logEmpty'))];
    final lang = Strings.of(context).language;
    final bySlug = {for (final p in pages) p.slug: p};
    final clock = DateFormat.Hm(lang);
    final days = <DateTime, List<WikiLogEntry>>{};
    for (final l in log) {
      final at = l.at;
      if (at != null) (days[DateUtils.dateOnly(at)] ??= []).add(l);
    }
    final today = DateUtils.dateOnly(DateTime.now());
    String day(DateTime d) => d == today
        ? context.t('agent.memory.today')
        : d == DateUtils.addDaysToDate(today, -1)
        ? context.t('agent.memory.yesterday')
        : DateFormat.yMMMMd(lang).format(d);
    SheetLine line(WikiLogEntry l) {
      final page = bySlug[l.slug];
      final name = page?.name ?? l.slug;
      final extra = logDetail(l.summary, name);
      // The slug of a page that is gone says less than the log's sentence.
      final title = page != null || extra.isEmpty ? name : extra;
      return SheetLine(
        title: title,
        small: [
          clock.format(l.at!),
          switch (l.op) {
            'ingest' => context.t('agent.memory.opIngest'),
            'write' || 'append' => context.t('agent.memory.opWrite'),
            'merge' => context.t('agent.memory.opMerge'),
            'delete' => context.t('agent.memory.opDelete'),
            _ => l.op,
          },
          if (page != null && extra.isNotEmpty) extra,
        ].join(' · '),
        onTap: page == null ? null : () => _open(page.slug),
      );
    }

    return [
      for (final e in days.entries) SheetCard(title: day(e.key), children: [SheetRows(e.value.map(line).toList())]),
    ];
  }
}

/// The pages and what links them, drawn. A tap opens the page nearest to it.
class WikiGraphView extends StatefulWidget {
  const WikiGraphView({super.key, required this.pages, required this.onOpen, this.current});

  final List<WikiPage> pages;
  final ValueChanged<String> onOpen;
  final String? current;

  @override
  State<WikiGraphView> createState() => _WikiGraphViewState();
}

class _WikiGraphViewState extends State<WikiGraphView> {
  static const _aspect = 1.1;
  late var _graph = wikiGraph(widget.pages, aspect: _aspect);

  @override
  void didUpdateWidget(WikiGraphView old) {
    super.didUpdateWidget(old);
    // The layout is worked out again only for other pages or other links.
    String shape(List<WikiPage> pages) => [for (final p in pages) '${p.slug}>${p.links.join(',')}'].join(';');
    if (shape(old.pages) != shape(widget.pages)) _graph = wikiGraph(widget.pages, aspect: _aspect);
  }

  void _tap(Offset at, Size size) {
    WikiNode? best;
    var near = 32.0;
    for (final n in _graph.nodes) {
      final d = (Offset(n.at.x * size.width, n.at.y * size.height) - at).distance;
      if (d < near) {
        near = d;
        best = n;
      }
    }
    if (best != null && best.page.slug != widget.current) widget.onOpen(best.page.slug);
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: '${context.t('agent.memory.graph')}: ${widget.pages.length}',
    child: AspectRatio(
      aspectRatio: _aspect,
      child: LayoutBuilder(
        builder: (context, box) => InteractiveViewer(
          maxScale: 4,
          child: GestureDetector(
            onTapUp: (d) => _tap(d.localPosition, box.biggest),
            child: CustomPaint(
              size: box.biggest,
              painter: _GraphPainter(
                _graph,
                colors: context.colors,
                label: context.type.labelSmall!,
                current: widget.current,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _GraphPainter extends CustomPainter {
  _GraphPainter(this.graph, {required this.colors, required this.label, this.current});

  final ({List<WikiNode> nodes, List<(int, int)> edges}) graph;
  final CoveyColors colors;
  final TextStyle label;
  final String? current;

  @override
  void paint(Canvas canvas, Size size) {
    Offset at(int i) => Offset(graph.nodes[i].at.x * size.width, graph.nodes[i].at.y * size.height);
    final edge = Paint()
      ..color = colors.borderStrong
      ..strokeWidth = 1;
    for (final (a, b) in graph.edges) {
      canvas.drawLine(at(a), at(b), edge);
    }
    // The names of the hubs, as far as they do not run into each other.
    final order = List.generate(graph.nodes.length, (i) => i)
      ..sort((a, b) => graph.nodes[b].links - graph.nodes[a].links);
    final taken = <Rect>[];
    for (final i in order) {
      final n = graph.nodes[i];
      final own = n.page.slug == current;
      final r = 4 + min<double>(sqrt(n.links) * 1.6, 7);
      canvas.drawCircle(
        at(i),
        r,
        Paint()..color = own ? colors.signal : (n.links == 0 ? colors.textMuted : colors.textPrimary),
      );
      final text = TextPainter(
        text: TextSpan(
          text: n.page.name.length > 26 ? '${n.page.name.substring(0, 25)}…' : n.page.name,
          style: label.copyWith(color: colors.textSecondary),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final x = (at(i).dx - text.width / 2).clamp(0.0, max(0.0, size.width - text.width)).toDouble();
      final place = Offset(x, at(i).dy + r + 2) & text.size;
      if (taken.every((t) => !t.overlaps(place)) && place.bottom <= size.height) {
        taken.add(place);
        text.paint(canvas, place.topLeft);
      }
      text.dispose();
    }
  }

  @override
  bool shouldRepaint(_GraphPainter old) => old.graph != graph || old.current != current || old.colors != colors;
}
