/// One workflow (web/src/pages/workflows/WorkflowPage.tsx): change it on the
/// canvas — on a phone as the list of its blocks —, watch it live, follow its
/// runs, read and write it as text.
library;

import 'package:flutter/material.dart';

import '../chrome.dart';
import '../i18n.dart';
import '../icons.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'kit.dart';
import 'workflows_canvas.dart';
import 'workflows_editor.dart';
import 'workflows_inspector.dart';
import 'workflows_model.dart';
import 'workflows_runs.dart';

enum WorkflowTab { edit, live, run, file }

enum WorkflowModeChoice { off, watch, steer }

/// Below this the canvas gives way to the list of blocks.
const _phone = 600.0;

/// From here the details stand beside the canvas instead of under it.
const _beside = 820.0;

class WorkflowPage extends StatefulWidget {
  const WorkflowPage(this.admin, {super.key, required this.ref, this.runId});

  final Admin admin;
  final String ref;
  final String? runId;

  @override
  State<WorkflowPage> createState() => _WorkflowPageState();
}

class _WorkflowPageState extends State<WorkflowPage> {
  late final _e = WorkflowEditor(widget.admin, widget.ref, runId: widget.runId);
  final _canvas = GlobalKey<WorkflowCanvasState>();
  late WorkflowTab _tab = widget.runId == null ? WorkflowTab.edit : WorkflowTab.run;
  String? _selected;
  int? _link;
  String? _runStep;
  RunFilter _filter = RunFilter.attention;
  bool _details = false;
  String? _draft;
  final _source = TextEditingController();

  @override
  void initState() {
    super.initState();
    _e.start();
  }

  @override
  void dispose() {
    _e.dispose();
    _source.dispose();
    super.dispose();
  }

  String _saved(int n) => context.t('workflows.saved', args: {'n': n});

  Future<void> _save([String? text]) async {
    final ok = await _e.save(text: text, saved: _saved);
    // Typed on while it was being saved, the text stays.
    if (ok && mounted && _draft == text) setState(() => _draft = null);
  }

  Future<void> _delete() async {
    final yes = await confirmDanger(
      context,
      title: context.t('workflows.deleteTitle', args: {'name': _e.doc!.name}),
      text: context.t('workflows.deleteText'),
      yes: context.t('workflows.delete'),
    );
    if (!yes) return;
    final failed = await _e.delete();
    if (!mounted) return;
    if (failed == null) {
      Navigator.of(context).pop();
    } else {
      _e.message = failed;
      _e.changed();
    }
  }

  Future<void> _leave() async {
    final yes = await confirmDanger(context, title: context.t('workflows.unsaved'), yes: context.t('modal.ok'));
    if (yes && mounted) {
      _e.dirty = false;
      setState(() {});
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).pop();
      });
    }
  }

  void _switch(WorkflowTab tab) => setState(() {
    if (tab == WorkflowTab.file) _draft = null;
    _tab = tab;
    _selected = null;
    _link = null;
    _details = tab == WorkflowTab.live || tab == WorkflowTab.run;
  });

  /// The inspector as a page of its own, where there is no room beside.
  void _inspect({String? blockId}) => openAdminPage(
    context,
    ListenableBuilder(
      listenable: _e,
      builder: (context, _) => AdminPage(
        title: blockId == null || _e.doc?.blocks[blockId] == null
            ? context.t('workflows.workflow')
            : blockName(_e.doc!, blockId),
        children: [
          WorkflowInspector(
            editor: _e,
            blockId: blockId,
            onSave: () => _save(),
            onClosed: () => Navigator.of(context).maybePop(),
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _e,
    builder: (context, _) {
      final doc = _e.doc;
      return PopScope(
        canPop: !_e.dirty,
        onPopInvokedWithResult: (left, _) {
          if (!left) _leave();
        },
        child: Scaffold(
          backgroundColor: context.colors.surface0,
          appBar: ChromeAppBar(
            title: Text(doc?.name ?? context.t('place.flows'), maxLines: 1, overflow: TextOverflow.ellipsis),
            actions: [
              if (_e.dirty && _e.manage)
                TextButton(
                  key: const ValueKey('wf-save'),
                  onPressed: _e.saving || _e.problems.isNotEmpty ? null : () => _save(),
                  child: Text(context.t('org.company.save')),
                ),
              if (doc != null && _e.manage && !_e.dirty && _e.workflow?['mode'] == 'off')
                SheetIcon(icon: AppIcons.delete, label: context.t('workflows.delete'), onTap: _delete),
              const SizedBox(width: 8),
            ],
          ),
          body: SafeArea(
            top: false,
            bottom: false,
            child: doc == null
                ? Padding(
                    padding: const EdgeInsets.all(16),
                    child: _e.error.isEmpty ? SheetHint(context.t('common.loading')) : SheetError(_e.error),
                  )
                : LayoutBuilder(builder: (context, box) => _page(context, doc, box.maxWidth)),
          ),
        ),
      );
    },
  );

  Widget _page(BuildContext context, WfDoc doc, double width) {
    final head = Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 16,
            children: [
              CapsuleTabs<WorkflowModeChoice>(
                name: 'wf-mode',
                small: true,
                selected: WorkflowModeChoice.values.asNameMap()[doc.mode] ?? WorkflowModeChoice.off,
                onSelect: (m) {
                  if (_e.manage && m.name != doc.mode) _e.edit((d) => d.mode = m.name);
                },
                tabs: [for (final m in WorkflowModeChoice.values) (m, context.t('workflows.modeButton.${m.name}'))],
              ),
              CapsuleTabs<WorkflowTab>(
                name: 'wf-tab',
                small: true,
                selected: _tab,
                onSelect: _switch,
                tabs: [
                  for (final t in WorkflowTab.values)
                    (
                      t,
                      '${context.t('workflows.tab.${t.name}')}'
                          '${t == WorkflowTab.live && _e.stuckCount > 0 && doc.mode != 'off' ? ' ${_e.stuckCount}' : ''}',
                    ),
                ],
              ),
            ],
          ),
          SheetHint(
            '${context.t('workflows.versionN', args: {'n': _e.version})} · '
            '${_e.dirty ? (_e.problems.isNotEmpty ? context.t('workflows.unsavedProblems', count: _e.problems.length) : context.t('workflows.unsaved')) : context.t('workflows.modeText.${doc.mode}')}',
          ),
          if (_e.message.isNotEmpty) Text(_e.message, style: context.type.bodySmall),
          if (_e.error.isNotEmpty) SheetError(_e.error),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        head,
        Expanded(
          child: _tab == WorkflowTab.file
              ? _file(context, doc)
              : width < _phone
              ? _narrow(context, doc)
              : _wide(context, doc, width),
        ),
      ],
    );
  }

  /* ---- with a canvas ---- */

  Widget _wide(BuildContext context, WfDoc doc, double width) {
    final beside = width >= _beside;
    final open = beside || _details || _selected != null || _link != null;
    final rail = _tab == WorkflowTab.edit && _e.manage;
    final canvas = Stack(
      children: [
        Positioned.fill(child: _canvasView(context, doc, rail ? 60 : 12)),
        if (rail)
          PositionedDirectional(
            start: 8,
            top: 8,
            bottom: 8,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Material(
                color: context.colors.surface2,
                borderRadius: BorderRadius.circular(16),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final type in blockTypes)
                        SheetIcon(
                          key: ValueKey('add:$type'),
                          icon: workflowIcons[type]!,
                          label: '${typeLabel(context, type)}: ${context.t('workflows.typeDesc.$type')}',
                          onTap: () => _add(type),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        if (!open)
          PositionedDirectional(
            end: 8,
            top: 4,
            child: TextButton(
              key: const ValueKey('wf-details'),
              onPressed: () => setState(() => _details = true),
              child: Text(context.t('workflows.details')),
            ),
          ),
      ],
    );
    if (!open) return canvas;
    final panel = ListView(
      key: ValueKey('panel:${_tab.name}:$_selected:$_link:${_e.runId}'),
      padding: sheetPadding(context, top: 0),
      children: [
        if (!beside)
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: SheetIcon(
              icon: AppIcons.close,
              label: context.t('workflows.closeDetails'),
              onTap: () => setState(() {
                _details = false;
                _selected = null;
                _link = null;
              }),
            ),
          ),
        _side(context),
      ],
    );
    return beside
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: canvas),
              SizedBox(width: 360, child: panel),
            ],
          )
        : Column(
            children: [
              Expanded(child: canvas),
              Divider(height: 1, color: context.colors.hairline),
              Expanded(child: panel),
            ],
          );
  }

  void _add(String type) {
    final at = _canvas.currentState?.centre ?? const Offset(200, 200);
    final id = _e.addBlock(type, typeLabel(context, type), at - const Offset(nodeWidth / 2, headHeight / 2));
    setState(() {
      _selected = id;
      _link = null;
    });
  }

  Widget _side(BuildContext context) => switch (_tab) {
    WorkflowTab.edit => WorkflowInspector(
      editor: _e,
      blockId: _selected,
      link: _link,
      onSave: () => _save(),
      onClosed: () => setState(() {
        _selected = null;
        _link = null;
      }),
    ),
    WorkflowTab.live => LivePanel(editor: _e, block: _selected, onOpen: _openRun, onList: _list),
    _ =>
      _e.runId != null
          ? RunPanel(
              key: ValueKey('run:${_e.runId}'),
              editor: _e,
              selected: _selected,
              onStep: (s) => setState(() => _selected = s),
            )
          : RunListPanel(
              editor: _e,
              filter: _filter,
              step: _runStep,
              onFilter: (f) => setState(() => _filter = f),
              onStep: (s) => setState(() => _runStep = s),
            ),
  };

  void _openRun(String id) {
    setState(() {
      _tab = WorkflowTab.run;
      _selected = null;
      _details = true;
    });
    _e.openRun(id);
  }

  void _list(RunFilter f, String? step) {
    _e.openRun(null);
    setState(() {
      _filter = f;
      _runStep = step;
    });
    _switch(WorkflowTab.run);
  }

  Widget _canvasView(BuildContext context, WfDoc doc, double leftInset) {
    final walked = _tab == WorkflowTab.run && _e.runId != null ? runPath(_e.run) : null;
    return WorkflowCanvas(
      key: _canvas,
      doc: doc,
      leftInset: leftInset,
      editable: _tab == WorkflowTab.edit && _e.manage,
      fitKey: (_tab, _e.generation > 0),
      linkSelected: _tab == WorkflowTab.edit ? _link : null,
      linkOn: walked == null ? null : (l) => walked.links.contains('${l.from}>${l.to}'),
      exitLabel: (k) => exitLabel(context, k),
      look: (b) => _look(context, b),
      onNode: (id) => setState(() {
        if (_tab == WorkflowTab.run && _e.runId == null) {
          _runStep = id;
        } else {
          _selected = id;
          _link = null;
        }
        _details = true;
      }),
      onLink: (i) {
        if (_tab != WorkflowTab.edit) return;
        setState(() {
          _link = i;
          _selected = null;
        });
      },
      onBackground: () => setState(() {
        _selected = null;
        _link = null;
        if (_tab == WorkflowTab.edit) _details = false;
      }),
      onMoved: (id, at) => _e.edit((d) => d.positions[id] = at),
      onConnect: _e.connect,
    );
  }

  NodeLook _look(BuildContext context, WfBlock b) {
    final t = context.t;
    final c = context.colors;
    final doc = _e.doc!;
    final empty = _e.unstaffed(b);
    final badges = <(String, Color?)>[];
    Color? tone;
    var dimmed = false;
    var selected = _selected == b.id;
    final walked = _tab == WorkflowTab.run && _e.runId != null ? runPath(_e.run) : null;
    final counts = (_tab == WorkflowTab.live || (_tab == WorkflowTab.run && _e.runId == null)) && doc.mode != 'off';
    if (_tab == WorkflowTab.edit && empty) {
      badges.add((b.flag('optional') ? t('workflows.unfilledSkipped') : t('workflows.unfilled'), c.textWait));
    }
    if (counts) {
      final cases = _e.cases().where((x) => x.block == b.id).toList();
      if (cases.isNotEmpty) {
        final bad = cases.where((x) => x.level == 0).length;
        final warn = cases.where((x) => x.level == 1).length;
        tone = bad > 0
            ? c.textDanger
            : warn > 0
            ? c.textWait
            : null;
        for (final (state, key, colour) in [
          ('working', 'workflows.live.working', null),
          ('queued', 'workflows.live.queued', c.textWait),
          ('waiting', 'workflows.live.waiting', null),
        ]) {
          final n = cases.where((x) => x.state == state).length;
          if (n > 0) badges.add((t(key, count: n), colour));
        }
        if (bad > 0) badges.add((t('workflows.live.stuckBadge', count: bad), c.textDanger));
      } else if (empty) {
        badges.add((t('workflows.live.skipped'), c.textWait));
      }
    }
    if (walked != null) {
      dimmed = !walked.blocks.contains(b.id);
      if (walked.current == b.id) selected = true;
      final n = walked.count[b.id] ?? 0;
      if (n > 1) badges.add((t('workflows.run.times', args: {'n': n}), null));
      if (walked.current == b.id) badges.add((t('workflows.run.here'), null));
    }
    return NodeLook(
      kind: b.type == 'agent' && b.flag('optional')
          ? '${typeLabel(context, b.type)} · ${t('workflows.optionalShort')}'
          : typeLabel(context, b.type),
      title: b.title,
      summary: blockSummary(context, _e, b),
      badges: badges,
      selected: selected,
      dimmed: dimmed,
      dashed: empty,
      tone: tone,
    );
  }

  /* ---- on a phone ---- */

  Widget _narrow(BuildContext context, WfDoc doc) => ListView(
    key: ValueKey('narrow:${_tab.name}'),
    padding: sheetPadding(context, top: 0),
    children: [
      if (_tab == WorkflowTab.edit) ..._blocks(context, doc) else _side(context),
      if (_tab == WorkflowTab.live && doc.mode != 'off') ...[
        // Without a canvas the steps are how one looks into a single one.
        SheetCard(
          title: context.t('workflows.blocks'),
          children: [
            SheetRows([
              for (final id in doc.ids)
                SheetLine(
                  key: ValueKey('live-step:$id'),
                  title: blockName(doc, id),
                  trailing: SheetBadge('${_e.cases().where((c) => c.block == id).length}'),
                  onTap: () => setState(() => _selected = _selected == id ? null : id),
                ),
            ]),
          ],
        ),
      ],
    ],
  );

  List<Widget> _blocks(BuildContext context, WfDoc doc) => [
    SheetCard(
      title: context.t('workflows.workflow'),
      children: [
        SheetRows([
          SheetLine(
            key: const ValueKey('wf-overview'),
            title: doc.name,
            small: [
              doc.owner,
              doc.roles.keys.join(', '),
              if (_e.problems.isNotEmpty) context.t('workflows.unsavedProblems', count: _e.problems.length),
            ].where((s) => s.isNotEmpty).join(' · '),
            trailing: Icon(AppIcons.chevron.of(context), size: 16, color: context.colors.textMuted),
            onTap: () => _inspect(),
          ),
        ]),
      ],
    ),
    SheetCard(
      title: context.t('workflows.blocks'),
      action: _e.manage
          ? PopupMenuButton<String>(
              key: const ValueKey('wf-add'),
              tooltip: context.t('workflows.blocks'),
              icon: Icon(AppIcons.add.of(context), size: 20),
              onSelected: (type) {
                final below = doc.positions.values.fold(80.0, (y, p) => p.dy > y ? p.dy : y);
                final id = _e.addBlock(type, typeLabel(context, type), Offset(40, below + 170));
                _inspect(blockId: id);
              },
              itemBuilder: (context) => [
                for (final type in blockTypes)
                  PopupMenuItem(
                    key: ValueKey('add:$type'),
                    value: type,
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(workflowIcons[type]!.of(context), size: 20),
                      title: Text(typeLabel(context, type)),
                      subtitle: Text(context.t('workflows.typeDesc.$type'), style: context.type.bodySmall),
                    ),
                  ),
              ],
            )
          : null,
      children: [
        SheetRows([for (final id in doc.ids) _blockLine(context, doc, doc.blocks[id]!)]),
      ],
    ),
  ];

  SheetLine _blockLine(BuildContext context, WfDoc doc, WfBlock b) {
    final ways = [
      for (final o in outsOf(b))
        '${o == exitOut ? '' : '${exitLabel(context, o)} '}→ '
            '${_target(doc, b.id, o) == null ? '–' : blockName(doc, _target(doc, b.id, o)!)}',
    ];
    return SheetLine(
      key: ValueKey('block:${b.id}'),
      leading: Icon(workflowIcons[b.type]?.of(context), size: 20, color: context.colors.textMuted),
      title: blockName(doc, b.id),
      small: [
        '${typeLabel(context, b.type)} · ${blockSummary(context, _e, b)}',
        if (_e.unstaffed(b)) context.t('workflows.unfilled'),
        ...ways,
      ].join('\n'),
      trailing: _e.manage ? _menu(context, doc, b) : null,
      onTap: () => _inspect(blockId: b.id),
    );
  }

  String? _target(WfDoc doc, String from, String port) {
    for (final l in doc.links) {
      if (l.from == from && l.port == port) return l.to;
    }
    return null;
  }

  Widget _menu(BuildContext context, WfDoc doc, WfBlock b) => PopupMenuButton<(String, String?)>(
    key: ValueKey('menu:${b.id}'),
    tooltip: context.t('workflows.link.title'),
    icon: Icon(AppIcons.more.of(context), size: 20, color: context.colors.textMuted),
    onSelected: (v) {
      if (v.$1.isEmpty) {
        _e.removeBlock(b.id);
      } else {
        _connectSheet(b.id, v.$1);
      }
    },
    itemBuilder: (context) => [
      for (final o in outsOf(b))
        PopupMenuItem(
          key: ValueKey('connect:$o'),
          value: (o, null),
          child: Text('${context.t('workflows.link.title')}${o == exitOut ? '' : ': ${exitLabel(context, o)}'}'),
        ),
      PopupMenuItem(
        key: const ValueKey('menu-remove'),
        value: ('', null),
        child: Text(context.t('workflows.removeBlock'), style: TextStyle(color: context.colors.textDanger)),
      ),
    ],
  );

  Future<void> _connectSheet(String from, String port) async {
    final doc = _e.doc!;
    final now = _target(doc, from, port);
    final picked = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (context) => ListView(
        shrinkWrap: true,
        children: [
          for (final id in doc.ids)
            if (id != from && doc.blocks[id]!.type != 'trigger')
              ListTile(
                key: ValueKey('to:$id'),
                title: Text(blockName(doc, id)),
                trailing: id == now ? Icon(AppIcons.done.of(context), size: 18) : null,
                onTap: () => Navigator.pop(context, id),
              ),
          if (now != null)
            ListTile(
              key: const ValueKey('to:none'),
              title: Text(context.t('workflows.link.remove'), style: TextStyle(color: context.colors.textDanger)),
              onTap: () => Navigator.pop(context, ''),
            ),
        ],
      ),
    );
    if (picked != null) _e.connect(from, port, picked.isEmpty ? null : picked);
  }

  /* ---- as text ---- */

  Widget _file(BuildContext context, WfDoc doc) {
    final text = _draft ?? _e.source;
    if (_source.text != text) _source.text = text;
    return ListView(
      padding: sheetPadding(context, top: 0),
      children: [
        SheetCard(
          title: '${_e.workflow?['slug'] ?? widget.ref}.workflow',
          children: [
            SheetHint(context.t('workflows.file.head')),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('wf-source'),
              controller: _source,
              readOnly: !_e.manage,
              autocorrect: false,
              enableSuggestions: false,
              minLines: 12,
              maxLines: null,
              style: context.type.bodySmall?.copyWith(fontFamily: 'Menlo', fontSize: 12, height: 1.45),
              decoration: sheetField(context, ''),
              onChanged: (v) {
                setState(() => _draft = v);
                _e.check(v);
              },
            ),
            SheetRows([
              for (final p in _e.problems)
                SheetLine(
                  title: '${p['text'] ?? ''}',
                  small: p['step'] == null || p['step'] == '' ? context.t('workflows.workflow') : '${p['step']}',
                ),
            ]),
            if (_e.manage)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: FilledButton(
                  key: const ValueKey('wf-file-save'),
                  onPressed: _e.saving || _draft == null || _e.problems.isNotEmpty ? null : () => _save(_draft),
                  child: Text(context.t('workflows.file.save')),
                ),
              ),
          ],
        ),
        SheetCard(
          title: context.t('workflows.file.title'),
          children: [
            for (final k in const ['one', 'two', 'three'])
              Padding(padding: const EdgeInsets.only(top: 6), child: SheetHint(context.t('workflows.file.$k'))),
          ],
        ),
      ],
    );
  }
}
