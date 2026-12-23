/// The organisation chart (web/src/pages/Org.tsx and its chart): people and
/// agents by department and reporting line, as a chart to move around or as a
/// list. A card opens what can be done with it; in edit mode cards are also
/// dragged onto a department or a member.
library;

import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../api.dart';
import '../chrome.dart';
import '../face.dart';
import '../i18n.dart';
import '../icons.dart';
import '../prefs.dart';
import '../screens/agent_panel.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'kit.dart';
import 'org_model.dart';
import 'org_pages.dart';

enum OrgView { chart, list }

const _zoomOut = AppIcon(Icons.remove_rounded, CupertinoIcons.minus);
const _fit = AppIcon(Icons.fit_screen_rounded, CupertinoIcons.viewfinder);

/// What the chart and the pages opened from it share: what was read, and every
/// change with the line that says how it went.
class OrgController extends ChangeNotifier {
  OrgController(this.admin);

  final Admin admin;
  OrgJson? chart;
  OrgJson? company;
  String error = '';
  String notice = '';
  bool busy = false;
  Map<String, bool> _open = {};
  bool _gone = false;

  bool get canManage => admin.me.role == 'org_admin' || admin.me.role == 'agent_owner';

  List<OrgJson> get departments => orgList(chart?['departments']);
  List<OrgMember> get members => chart == null ? const [] : allMembers(chart!);

  OrgMember? member(String? id) {
    for (final m in members) {
      if (m.id == id) return m;
    }
    return null;
  }

  OrgJson? department(String? id) {
    for (final d in departments) {
      if (d['id'] == id) return d;
    }
    return null;
  }

  void _changed() {
    if (!_gone) notifyListeners();
  }

  @override
  void dispose() {
    _gone = true;
    super.dispose();
  }

  Future<void> load() async {
    try {
      chart = orgMap(await admin.api.get('/org/chart'));
      error = '';
    } on ApiException catch (e) {
      error = e.message;
    }
    try {
      company = orgMap(await admin.api.get('/org'));
    } on ApiException {
      // The chart stands without the company's line.
    }
    try {
      final saved = await Prefs.instance.read('org.collapsed');
      if (saved != null) _open = (jsonDecode(saved) as Map).cast<String, bool>();
    } on FormatException {
      _open = {};
    }
    _changed();
  }

  bool isOpen(String id, int size) => _open[id] ?? size < autoCollapseAt;

  void toggle(String id, int size) {
    _open[id] = !isOpen(id, size);
    Prefs.instance.write('org.collapsed', jsonEncode(_open));
    _changed();
  }

  /// Does [act], reads again, and says [done]; a refusal stays said.
  Future<bool> change(Future<void> Function() act, String done, String Function(String) failed) async {
    if (busy) return false;
    busy = true;
    notice = '';
    error = '';
    _changed();
    var ok = false;
    try {
      await act();
      notice = done;
      ok = true;
    } on ApiException catch (e) {
      error = failed(e.message);
    }
    final refused = error;
    await load();
    if (refused.isNotEmpty) error = refused;
    busy = false;
    _changed();
    return ok;
  }

  /// Sets supervisor and department together, so a report lands in its
  /// supervisor's department.
  Future<bool> move(BuildContext context, OrgMember m, String? deptId, String? bossId) {
    final t = context.t;
    final done = bossId != null
        ? t('org.chart.noticeReports', args: {'name': m.name, 'supervisor': member(bossId)?.name ?? ''})
        : deptId != null
        ? t('org.chart.noticeMember', args: {'name': m.name, 'dept': department(deptId)?['name'] ?? ''})
        : t('org.chart.noticeUnassigned', args: {'name': m.name});
    final words = Strings.of(context);
    return change(
      () async {
        if (m.agent) {
          await admin.api.patch('/agents/${m.id}/supervisor', {'supervisor_id': bossId ?? ''});
          await admin.api.patch('/agents/${m.id}/department', {'department_id': deptId ?? ''});
        } else {
          await admin.api.patch('/org/humans/${m.id}/manager', {'manager_id': bossId ?? ''});
          await admin.api.patch('/org/humans/${m.id}/department', {'department_id': deptId ?? ''});
        }
      },
      done,
      (e) => words.t('org.chart.notSaved', args: {'error': e}),
    );
  }

  Future<bool> write(BuildContext context, Future<void> Function() act, String done) {
    final words = Strings.of(context);
    return change(act, done, (e) => words.t('org.chart.notSaved', args: {'error': e}));
  }

  /// Who [m] may report to: someone of its department, of a kind it may report
  /// to, and not itself or anyone below it.
  List<OrgMember> bosses(OrgMember m) {
    final below = descendantsOf(members, m.id);
    return [
      for (final o in members)
        if (o.id != m.id && !below.contains(o.id) && o.departmentId == m.departmentId && (m.agent || !o.agent)) o,
    ];
  }

  bool mayDropOn(OrgMember dragged, OrgMember target) =>
      target.id != dragged.id &&
      !descendantsOf(members, dragged.id).contains(target.id) &&
      (dragged.agent || !target.agent);
}

Color? toneColour(Object? hex) {
  final s = '${hex ?? ''}';
  if (!RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(s)) return null;
  return Color(0xFF000000 | int.parse(s.substring(1), radix: 16));
}

/// The mark of a member: an agent's bird, a person's photo or initial.
class OrgFace extends StatefulWidget {
  const OrgFace(this.api, this.member, {super.key, this.size = 30});

  final CoveyApi api;
  final OrgMember member;
  final double size;

  @override
  State<OrgFace> createState() => _OrgFaceState();
}

class _OrgFaceState extends State<OrgFace> {
  late Future<dynamic>? _photo = _load();

  Future<dynamic>? _load() {
    final id = '${widget.member.json['photo_id'] ?? ''}';
    return widget.member.agent || id.isEmpty ? null : widget.api.humanPhoto(widget.member.id, id);
  }

  @override
  void didUpdateWidget(OrgFace old) {
    super.didUpdateWidget(old);
    if (old.member.json['photo_id'] != widget.member.json['photo_id'] || old.member.id != widget.member.id) {
      _photo = _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.member;
    if (m.agent) {
      return Face(
        slug: '${m.json['slug'] ?? ''}',
        size: widget.size,
        state: m.json['killed'] == true
            ? FaceState.killed
            : m.json['status'] == 'sleeping'
            ? FaceState.sleeping
            : FaceState.working,
      );
    }
    final initial = CircleAvatar(
      radius: widget.size / 2,
      backgroundColor: context.colors.fill2,
      child: Text(m.name.isEmpty ? '?' : m.name.characters.first.toUpperCase(), style: context.type.labelMedium),
    );
    final photo = _photo;
    if (photo == null) return initial;
    return FutureBuilder(
      future: photo,
      builder: (context, shot) => shot.hasData
          ? ClipOval(
              child: Image.memory(
                shot.data!,
                width: widget.size,
                height: widget.size,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => initial,
              ),
            )
          : initial,
    );
  }
}

/// The line under a member's name.
String memberRole(BuildContext context, OrgMember m) {
  if (m.jobTitle.isNotEmpty) return m.jobTitle;
  return m.agent ? '${m.json['slug'] ?? ''}' : context.t('role.${m.json['role']}');
}

/// An agent's state in a word; null for a person.
(String, Color?)? memberState(BuildContext context, OrgMember m) {
  if (!m.agent) return null;
  final a = m.json;
  if (a['hired_at'] == null) return (context.t('dashboard.draftBadge'), null);
  final killed = a['killed'] == true;
  if (a['wake_trouble'] != null && !killed) return (context.t('status.wakeFailed'), context.colors.textDanger);
  final s = killed ? 'killed' : '${a['status'] ?? ''}';
  return (context.t('status.$s'), killed ? context.colors.textDanger : null);
}

/// The agent's panel, or a person's sheet.
void openProfile(BuildContext context, OrgController c, OrgMember m) {
  if (!m.agent) return;
  openAdminPage(
    context,
    AgentPanel(
      api: c.admin.api,
      me: c.admin.me,
      agentId: m.id,
      name: m.name,
      slug: '${m.json['slug'] ?? ''}',
      faceState: m.json['killed'] == true ? FaceState.killed : FaceState.sleeping,
      tab: ValueNotifier(AgentPanelTab.profile),
    ),
  );
}

class OrgPage extends StatefulWidget {
  const OrgPage(this.admin, {super.key});

  final Admin admin;

  @override
  State<OrgPage> createState() => _OrgPageState();
}

class _OrgPageState extends State<OrgPage> {
  late final _c = OrgController(widget.admin);
  final _view = TransformationController();
  final _draft = TextEditingController();
  OrgView? _chosen;
  bool _editing = false;
  bool _editingCompany = false;
  Size _viewport = Size.zero;
  Size _world = Size.zero;
  bool _fitted = false;

  @override
  void initState() {
    super.initState();
    _c.load();
  }

  @override
  void dispose() {
    _c.dispose();
    _view.dispose();
    _draft.dispose();
    super.dispose();
  }

  void _fitView({double atLeast = 0.25}) {
    if (_viewport.isEmpty || _world.isEmpty) return;
    final k = math.min(1.0, math.min(_viewport.width / (_world.width + 56), _viewport.height / (_world.height + 56)));
    final scale = math.max(atLeast, k);
    // Centred on the organisation, at the top: a wide chart is panned.
    final x = (_viewport.width - _world.width * scale) / 2;
    _view.value = Matrix4.identity()
      ..translateByDouble(x, 20, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
  }

  void _zoom(double factor) {
    final now = _view.value.getMaxScaleOnAxis();
    final f = (now * factor).clamp(0.25, 2.0) / now;
    final c = Offset(_viewport.width / 2, _viewport.height / 2);
    _view.value = Matrix4.identity()
      ..translateByDouble(c.dx, c.dy, 0, 1)
      ..scaleByDouble(f, f, 1, 1)
      ..translateByDouble(-c.dx, -c.dy, 0, 1)
      ..multiply(_view.value);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _c,
    builder: (context, _) {
      final t = context.t;
      return Scaffold(
        backgroundColor: context.colors.surface0,
        appBar: ChromeAppBar(
          title: Text(t('org.title'), maxLines: 1, overflow: TextOverflow.ellipsis),
          actions: [
            if (_c.canManage) ...[
              if (_editing)
                SheetIcon(
                  key: const ValueKey('org-new-dept'),
                  icon: AppIcons.add,
                  label: t('org.newDept'),
                  onTap: () => openAdminPage(context, OrgNewDepartmentPage(_c)),
                ),
              TextButton(
                key: const ValueKey('org-edit'),
                onPressed: () => setState(() => _editing = !_editing),
                child: Text(_editing ? t('org.chart.done') : t('org.chart.edit')),
              ),
            ],
            const SizedBox(width: 8),
          ],
        ),
        body: SafeArea(top: false, bottom: false, child: LayoutBuilder(builder: (context, box) => _body(context, box))),
      );
    },
  );

  Widget _body(BuildContext context, BoxConstraints box) {
    final t = context.t;
    final chart = _c.chart;
    if (chart == null) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: _c.error.isEmpty ? SheetHint(t('common.loading')) : SheetError(t('org.loadError')),
      );
    }
    final view = _chosen ?? (box.maxWidth < 600 ? OrgView.list : OrgView.chart);
    final model = buildOrg(chart, _c.isOpen);
    final tools = Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CapsuleTabs<OrgView>(
            name: 'org-view',
            small: true,
            selected: view,
            onSelect: (v) => setState(() {
              _chosen = v;
              _fitted = false;
            }),
            tabs: [(OrgView.chart, t('org.title')), (OrgView.list, t('team.ansichtListe'))],
          ),
          if (_editing) SheetHint(t('org.chart.hintEdit')),
          if (_c.notice.isNotEmpty) Semantics(liveRegion: true, child: SheetHint(_c.notice)),
          if (_c.error.isNotEmpty) SheetError(_c.error),
        ],
      ),
    );
    if (view == OrgView.list) {
      return ListView(
        padding: EdgeInsets.only(bottom: 28 + MediaQuery.paddingOf(context).bottom),
        children: [
          Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: _company(context)),
          tools,
          Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: _list(context, model)),
        ],
      );
    }
    final layout = layoutOrg(model.root);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The company's line never takes more than a third from the chart.
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: box.maxHeight / 3),
          child: SingleChildScrollView(padding: const EdgeInsets.symmetric(horizontal: 16), child: _company(context)),
        ),
        tools,
        Expanded(child: _chart(context, layout)),
      ],
    );
  }

  Widget _company(BuildContext context) {
    final t = context.t;
    final own = _c.company;
    if (own == null) return const SizedBox.shrink();
    final text = '${own['description'] ?? ''}';
    return SheetCard(
      title: '${own['name'] ?? ''}',
      action: _c.canManage && !_editingCompany
          ? SheetIcon(
              key: const ValueKey('org-company-edit'),
              icon: AppIcons.edit,
              label: text.isEmpty ? t('org.company.add') : t('org.company.edit'),
              onTap: () => setState(() {
                _draft.text = text;
                _editingCompany = true;
              }),
            )
          : null,
      children: [
        if (!_editingCompany) SheetMore(text.isEmpty ? t('org.company.empty') : text, lines: 2),
        if (_editingCompany) ...[
          TextField(
            key: const ValueKey('org-company'),
            controller: _draft,
            autofocus: true,
            minLines: 3,
            maxLines: 8,
            decoration: sheetField(context, t('org.company.placeholder')),
          ),
          SheetHint(t('org.company.hint')),
          SheetButtons(
            save: t('org.company.save'),
            onSave: _c.busy
                ? null
                : () async {
                    final ok = await _c.write(
                      context,
                      () => widget.admin.api.patch('/org/description', {'description': _draft.text}),
                      '',
                    );
                    if (ok && mounted) setState(() => _editingCompany = false);
                  },
            onCancel: () => setState(() => _editingCompany = false),
          ),
        ],
      ],
    );
  }

  /* ---------- the chart ---------- */

  Widget _chart(BuildContext context, OrgLayout layout) => LayoutBuilder(
    builder: (context, box) {
      _viewport = box.biggest;
      _world = layout.size;
      if (!_fitted) {
        _fitted = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _fitView(atLeast: 0.72);
        });
      }
      return Stack(
        children: [
          Positioned.fill(
            child: InteractiveViewer(
              key: const ValueKey('org-chart'),
              transformationController: _view,
              constrained: false,
              boundaryMargin: const EdgeInsets.all(800),
              minScale: 0.25,
              maxScale: 2,
              child: SizedBox(
                width: layout.size.width,
                height: layout.size.height,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned.fill(child: CustomPaint(painter: _Lines(layout.lines, context.colors.borderStrong))),
                    for (final (node, rect) in layout.nodes)
                      Positioned.fromRect(key: ValueKey(node.id), rect: rect, child: _card(context, node)),
                  ],
                ),
              ),
            ),
          ),
          PositionedDirectional(
            end: 8,
            bottom: 8 + MediaQuery.paddingOf(context).bottom,
            child: Material(
              color: context.colors.surface2,
              borderRadius: BorderRadius.circular(999),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SheetIcon(icon: _zoomOut, label: context.t('org.chart.zoomOut'), onTap: () => _zoom(1 / 1.2)),
                  SheetIcon(icon: AppIcons.add, label: context.t('org.chart.zoomIn'), onTap: () => _zoom(1.2)),
                  SheetIcon(icon: _fit, label: context.t('org.chart.zoomFit'), onTap: _fitView),
                ],
              ),
            ),
          ),
        ],
      );
    },
  );

  Widget _card(BuildContext context, OrgNode node) =>
      MediaQuery.withNoTextScaling(child: _droppable(context, node, _surface(context, node)));

  Widget _surface(BuildContext context, OrgNode node) {
    final t = context.t;
    final c = context.colors;
    final m = node.member;
    final dept = node.department;
    final title = switch (node.kind) {
      'org' => '${_c.company?['name'] ?? t('org.rootOrg')}',
      'dept' => '${dept!['name']}',
      'unassigned' => t('org.diagramUnassigned'),
      _ => m!.name,
    };
    final state = m == null ? null : memberState(context, m);
    final sub = switch (node.kind) {
      'org' =>
        _c.members.isEmpty
            ? t('org.noPersons')
            : [
                t('org.chart.humans', count: _c.members.where((x) => !x.agent).length),
                t('org.chart.agents', count: _c.members.where((x) => x.agent).length),
                t('org.chart.depts', count: _c.departments.length),
              ].join(' · '),
      'dept' => '${t('org.chart.membersCount', count: node.total)} · ${_leadLine(context, dept!)}',
      'unassigned' => '${t('org.chart.membersCount', count: node.total)} · ${t('org.chart.unassignedSub')}',
      _ => [if (node.lead) t('org.leadLabel'), memberRole(context, m!), if (state != null) state.$1].join(' · '),
    };
    final tone = toneColour(dept?['color']);
    final foldable = node.kind != 'org' && node.total > 0;
    return Material(
      color: c.surface2,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey('card:${node.id}'),
        onTap: node.kind == 'org' || node.kind == 'unassigned' ? null : () => _open(node),
        child: Row(
          children: [
            if (tone != null) Container(width: 4, color: tone),
            const SizedBox(width: 10),
            if (m != null) ...[OrgFace(widget.admin.api, m), const SizedBox(width: 8)],
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.type.labelLarge),
                  Text(
                    sub,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.type.labelSmall?.copyWith(color: state?.$2 ?? c.textSecondary),
                  ),
                ],
              ),
            ),
            if (foldable) _toggle(context, node),
            if (!foldable) const SizedBox(width: 10),
          ],
        ),
      ),
    );
  }

  String _leadLine(BuildContext context, OrgJson dept) {
    final names = [for (final id in leadIds(dept)) ?_c.member(id)?.name];
    return names.isEmpty
        ? context.t('org.chart.noLead')
        : context.t('org.chart.leadNames', args: {'names': names.join(', ')});
  }

  Widget _toggle(BuildContext context, OrgNode node) {
    final key = node.member?.id ?? node.departmentId ?? unassignedNode;
    return IconButton(
      key: ValueKey('toggle:${node.id}'),
      tooltip: node.open ? context.t('org.collapse') : context.t('org.expand', args: {'count': node.total}),
      constraints: const BoxConstraints(minWidth: 40, minHeight: 44),
      padding: EdgeInsets.zero,
      onPressed: () => _c.toggle(key, node.total),
      icon: node.open
          ? RotatedBox(quarterTurns: 1, child: Icon(AppIcons.chevron.of(context), size: 16))
          : Text('${node.total} ›', style: context.type.labelSmall),
    );
  }

  /// In edit mode a member is dragged, and cards take what is dropped on them.
  Widget _droppable(BuildContext context, OrgNode node, Widget child) {
    if (!_editing || !_c.canManage || node.kind == 'org') return child;
    final target = DragTarget<OrgMember>(
      onWillAcceptWithDetails: (d) => switch (node.kind) {
        'member' => _c.mayDropOn(d.data, node.member!),
        'unassigned' => d.data.departmentId != null,
        _ => true,
      },
      onAcceptWithDetails: (d) => switch (node.kind) {
        'member' => _c.move(context, d.data, node.departmentId, node.member!.id),
        'dept' => _c.move(context, d.data, node.departmentId, null),
        _ => _c.move(context, d.data, null, null),
      },
      builder: (context, over, _) => DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: over.isEmpty ? null : Border.all(color: context.colors.textPrimary, width: 2),
        ),
        child: child,
      ),
    );
    final m = node.member;
    if (m == null) return target;
    final feedback = Material(
      color: context.colors.surface1,
      borderRadius: BorderRadius.circular(12),
      child: Padding(padding: const EdgeInsets.all(12), child: Text(m.name)),
    );
    final apple = isApple(context) && Theme.of(context).platform == TargetPlatform.macOS;
    // A pointer drags at once; a finger holds first, so that it can still pan.
    return apple
        ? Draggable<OrgMember>(data: m, feedback: feedback, childWhenDragging: _faded(child), child: target)
        : LongPressDraggable<OrgMember>(data: m, feedback: feedback, childWhenDragging: _faded(child), child: target);
  }

  Widget _faded(Widget child) => Opacity(opacity: 0.4, child: child);

  void _open(OrgNode node) {
    if (node.kind == 'dept') {
      openAdminPage(context, OrgDepartmentPage(_c, node.departmentId!));
    } else {
      openAdminPage(context, OrgMemberPage(_c, node.member!.id));
    }
  }

  /* ---------- as a list ---------- */

  Widget _list(BuildContext context, OrgModel model) {
    final t = context.t;
    final rows = <Widget>[];
    Widget line(OrgNode n, int depth) {
      final m = n.member;
      final state = m == null ? null : memberState(context, m);
      final lines = SheetLine(
        key: ValueKey('card:${n.id}'),
        leading: m == null ? null : OrgFace(widget.admin.api, m),
        title: m?.name ?? (n.kind == 'dept' ? '${n.department!['name']}' : t('org.diagramUnassigned')),
        small: switch (n.kind) {
          'dept' => '${t('org.chart.membersCount', count: n.total)} · ${_leadLine(context, n.department!)}',
          'unassigned' => '${t('org.chart.membersCount', count: n.total)} · ${t('org.chart.unassignedSub')}',
          _ => [if (n.lead) t('org.leadLabel'), memberRole(context, m!), if (state != null) state.$1].join(' · '),
        },
        trailing: n.total > 0 ? _toggle(context, n) : null,
        onTap: n.kind == 'unassigned' ? null : () => _open(n),
      );
      return Padding(
        padding: EdgeInsetsDirectional.only(start: math.min(depth, 5) * 18.0),
        child: _droppable(context, n, Material(color: Colors.transparent, child: SheetRows([lines]))),
      );
    }

    void walk(OrgNode n, int depth, List<Widget> into) {
      into.add(line(n, depth));
      for (final k in n.children) {
        walk(k, depth + 1, into);
      }
    }

    for (final d in model.root.children) {
      final inside = <Widget>[];
      walk(d, 0, inside);
      final tone = toneColour(d.department?['color']);
      rows.add(
        SheetBox(
          margin: const EdgeInsets.only(top: 10),
          padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (tone != null) Container(height: 3, color: tone),
              ...inside,
            ],
          ),
        ),
      );
    }
    if (rows.isEmpty) rows.add(SheetHint(t('org.noPersons')));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows);
  }
}

class _Lines extends CustomPainter {
  _Lines(this.lines, this.colour);

  final List<(Offset, Offset)> lines;
  final Color colour;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = colour
      ..strokeWidth = 1.5;
    for (final (a, b) in lines) {
      canvas.drawLine(a, b, paint);
    }
  }

  @override
  bool shouldRepaint(_Lines old) => true;
}
