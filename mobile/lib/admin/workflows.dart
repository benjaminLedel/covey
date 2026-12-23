/// The organisation's workflows (web/src/pages/workflows/Workflows.tsx): how
/// things stand across all of them, what waits on the person looking, then the
/// workflows themselves, sorted by what needs somebody.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../format.dart';
import '../i18n.dart';
import '../icons.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'kit.dart';
import 'workflows_editor.dart';
import 'workflows_model.dart';
import 'workflows_page.dart';

enum WorkflowFilter { all, steer, watch, off }

class WorkflowsPage extends StatefulWidget {
  const WorkflowsPage(this.admin, {super.key});

  final Admin admin;

  @override
  State<WorkflowsPage> createState() => _WorkflowsPageState();
}

class _WorkflowsPageState extends State<WorkflowsPage> with AdminReads {
  List<Json> _all = const [];
  List<Json> _mine = const [];
  WorkflowFilter _filter = WorkflowFilter.all;
  String _query = '';
  final _name = TextEditingController();
  bool _creating = false;
  Timer? _poll;

  Admin get admin => widget.admin;

  @override
  void initState() {
    super.initState();
    _poll = Timer.periodic(const Duration(seconds: 15), (_) => reload());
  }

  @override
  void dispose() {
    _poll?.cancel();
    _name.dispose();
    super.dispose();
  }

  @override
  Future<void> read() async {
    final all = jsonList(await admin.api.get('/workflows'));
    var mine = const <Json>[];
    try {
      mine = jsonList(await admin.api.get('/workflows/mine'));
    } on ApiException {
      // The list stands without what waits on the person.
    }
    if (mounted) {
      setState(() {
        _all = all;
        _mine = mine;
      });
    }
  }

  Future<void> _open(String ref, {String? run}) async {
    await openAdminPage(context, WorkflowPage(admin, ref: ref, runId: run));
    if (mounted) await reload();
  }

  /// A new workflow starts as a trigger and an end, or as the example. It is
  /// saved at once: the editor works on stored versions.
  Future<void> _create(String name, {bool example = false}) async {
    final owner = admin.me.email.split('@').first;
    final WfDoc doc;
    if (example) {
      doc = exampleWorkflow(Localizations.localeOf(context).languageCode);
      doc.owner = owner;
      doc.blocks['h']?.cfg['who'] = owner;
    } else {
      doc = WfDoc(
        name: name,
        owner: owner,
        order: ['t', 'e'],
        blocks: {
          't': WfBlock(id: 't', type: 'trigger', title: context.t('workflows.type.trigger')),
          'e': WfBlock(id: 'e', type: 'end', title: context.t('workflows.type.end')),
        },
        links: [WfLink('t', exitOut, 'e')],
        positions: {'t': const Offset(40, 80), 'e': const Offset(330, 80)},
      );
    }
    final slug = slugOf(example ? doc.name : name);
    final source = toSource(doc);
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    String? id;
    try {
      final res = jsonMap(
        await admin.api.post('/workflows', {'slug': slug.isEmpty ? 'workflow' : slug, 'source': source}),
      );
      id = res['id'] as String? ?? res['slug'] as String?;
    } on ApiException catch (e) {
      var why = e.message;
      if (e.status == 422) {
        try {
          final p = jsonList(jsonMap(await admin.api.post('/workflows/check', {'source': source}))['problems']);
          if (p.isNotEmpty) why = '${p.first['text']}';
        } on ApiException {
          // The refusal itself is what there is to say.
        }
      }
      if (mounted) setState(() => error = why);
    } finally {
      if (mounted) setState(() => busy = false);
    }
    if (id == null || !mounted) return;
    setState(() {
      _creating = false;
      _name.clear();
    });
    await _open(id);
  }

  int _count(Json w, String k) => (jsonMap(w['runs'])[k] as num?)?.toInt() ?? 0;

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final manage = canManageWorkflows(admin);
    final live = _all.where((w) => w['mode'] != 'off').toList();
    int sum(String k) => live.fold(0, (n, w) => n + _count(w, k));
    final q = _query.trim().toLowerCase();
    final shown = _all
        .where((w) => _filter == WorkflowFilter.all || w['mode'] == _filter.name)
        .where(
          (w) =>
              q.isEmpty ||
              [
                w['name'],
                w['slug'],
                w['scope'],
                ...jsonMap(w['roles']).keys,
              ].any((x) => '${x ?? ''}'.toLowerCase().contains(q)),
        )
        .toList();
    shown.sort((a, b) {
      final off = (a['mode'] == 'off' ? 1 : 0) - (b['mode'] == 'off' ? 1 : 0);
      if (off != 0) return off;
      final stuck = _count(b, 'stuck') - _count(a, 'stuck');
      return stuck != 0 ? stuck : _count(b, 'open') - _count(a, 'open');
    });
    Widget kpi(String n, String label, {Color? tone}) => SizedBox(
      width: 120,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(n, style: context.type.headlineSmall?.copyWith(color: tone)),
          SheetHint(label),
        ],
      ),
    );
    return AdminPage(
      title: t('workflows.title'),
      intro: t('workflows.lead'),
      width: 900,
      error: error,
      loading: loading,
      onRefresh: reload,
      actions: [
        if (manage)
          IconButton(
            key: const ValueKey('wf-new'),
            tooltip: t('workflows.overview.new'),
            icon: Icon(AppIcons.add.of(context)),
            onPressed: () => setState(() => _creating = !_creating),
          ),
      ],
      children: [
        if (_creating)
          SheetCard(
            title: t('workflows.overview.new'),
            children: [
              TextField(
                key: const ValueKey('wf-new-name'),
                controller: _name,
                autofocus: true,
                decoration: sheetField(context, t('workflows.overview.newName')),
                onChanged: (_) => setState(() {}),
              ),
              SheetButtons(
                save: t('workflows.overview.create'),
                onSave: busy || _name.text.trim().isEmpty ? null : () => _create(_name.text.trim()),
                onCancel: () => setState(() => _creating = false),
              ),
            ],
          ),
        if (!loading && _all.isEmpty && error == null)
          SheetCard(
            title: t('workflows.overview.emptyTitle'),
            children: [
              SheetHint(t('workflows.overview.emptyText')),
              if (manage)
                SheetLink(
                  key: const ValueKey('wf-example'),
                  label: t('workflows.overview.createExample'),
                  quiet: true,
                  onTap: busy ? null : () => _create('', example: true),
                ),
            ],
          ),
        if (_all.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Wrap(
              spacing: 16,
              runSpacing: 12,
              children: [
                kpi('${sum('open')}', t('workflows.overview.kpiRunning')),
                kpi('${sum('queued')}', t('workflows.overview.kpiQueued')),
                kpi(
                  '${sum('stuck')}',
                  t('workflows.overview.kpiStuck'),
                  tone: sum('stuck') > 0 ? context.colors.textDanger : null,
                ),
                kpi('${live.length} / ${_all.length}', t('workflows.overview.kpiActive')),
              ],
            ),
          ),
          if (_mine.isNotEmpty)
            SheetCard(
              title: '${t('workflows.overview.needsYou')} ${_mine.length}',
              children: [
                SheetRows([
                  for (final x in _mine)
                    SheetLine(
                      key: ValueKey('mine:${x['run']}'),
                      title: '${x['question'] ?? x['title'] ?? x['case']}',
                      small: '${x['name']} · ${x['case']} · ${x['step']}',
                      trailing: SheetHint(_since(x['since'])),
                      onTap: () => _open('${x['workflow_id']}', run: '${x['run']}'),
                    ),
                ]),
              ],
            ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('wf-search'),
            decoration: sheetField(context, t('workflows.overview.search')),
            onChanged: (v) => setState(() => _query = v),
          ),
          CapsuleTabs<WorkflowFilter>(
            name: 'wf-filter',
            small: true,
            selected: _filter,
            onSelect: (f) => setState(() => _filter = f),
            tabs: [
              for (final f in WorkflowFilter.values)
                (
                  f,
                  '${f == WorkflowFilter.all ? t('workflows.runs.filter_all') : t('workflows.mode.${f.name}')} '
                      '${f == WorkflowFilter.all ? _all.length : _all.where((w) => w['mode'] == f.name).length}',
                ),
            ],
          ),
          if (shown.isNotEmpty)
            SheetCard(
              title: t('workflows.col.name'),
              children: [
                SheetRows([for (final w in shown) _line(context, w)]),
              ],
            )
          else
            SheetHint(t('workflows.overview.none')),
        ],
        Material(
          color: Colors.transparent,
          child: ExpansionTile(
            title: Text(t('workflows.overview.explain'), style: context.type.titleSmall),
            tilePadding: EdgeInsets.zero,
            shape: const Border(),
            collapsedShape: const Border(),
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final m in workflowModes) ...[
                Text(t('workflows.mode.$m'), style: context.type.labelLarge),
                SheetHint(t('workflows.modeText.$m')),
                const SizedBox(height: 8),
              ],
              Text(t('workflows.without.title'), style: context.type.labelLarge),
              SheetHint(t('workflows.without.text')),
            ],
          ),
        ),
      ],
    );
  }

  String _since(Object? at) {
    final d = DateTime.tryParse('${at ?? ''}');
    return d == null ? '' : fmtDelta(DateTime.now().difference(d));
  }

  SheetLine _line(BuildContext context, Json w) {
    final t = context.t;
    final mode = '${w['mode'] ?? 'off'}';
    final off = mode == 'off';
    final updated = DateTime.tryParse('${w['updated_at'] ?? ''}');
    final counts = [
      if (!off) '${t('workflows.col.cases')} ${_count(w, 'open')}',
      if (!off && _count(w, 'queued') > 0) '${t('workflows.overview.colQueued')} ${_count(w, 'queued')}',
    ];
    return SheetLine(
      key: ValueKey('workflow:${w['id']}'),
      title: '${w['name'] ?? ''}',
      small: [
        '${w['slug']} · ${t('workflows.versionN', args: {'n': w['version']})}'
            '${'${w['scope'] ?? ''}'.isEmpty ? '' : ' · ${w['scope']}'}',
        if (jsonMap(w['roles']).isNotEmpty) jsonMap(w['roles']).keys.join(' · '),
        [
          t('workflows.mode.$mode'),
          ...counts,
          if ('${w['owner'] ?? ''}'.isNotEmpty) '${w['owner']}',
          if (updated != null) MaterialLocalizations.of(context).formatShortDate(updated.toLocal()),
        ].join(' · '),
      ].join('\n'),
      trailing: !off && _count(w, 'stuck') > 0
          ? SheetBadge('${t('workflows.col.stuck')} ${_count(w, 'stuck')}', tone: context.colors.textDanger)
          : null,
      onTap: () => _open('${w['id'] ?? w['slug']}'),
    );
  }
}
