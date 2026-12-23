/// What a card of the org chart opens: a member, a department, a new
/// department, and a department's voices.
library;

import 'package:flutter/material.dart';

import '../api.dart';
import '../i18n.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'kit.dart';
import 'org.dart';
import 'org_model.dart';
import 'voices_model.dart';
import 'workflows_inspector.dart' show WfChoice, WfField;

/// A page that follows the controller.
class _OrgSheet extends StatelessWidget {
  const _OrgSheet(this.controller, {required this.title, required this.children});

  final OrgController controller;
  final String Function(BuildContext) title;
  final List<Widget> Function(BuildContext) children;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => AdminPage(
      title: title(context),
      error: controller.error.isEmpty ? null : controller.error,
      children: [if (controller.notice.isNotEmpty) SheetHint(controller.notice), ...children(context)],
    ),
  );
}

class OrgMemberPage extends StatelessWidget {
  const OrgMemberPage(this.controller, this.id, {super.key});

  final OrgController controller;
  final String id;

  @override
  Widget build(BuildContext context) => _OrgSheet(
    controller,
    title: (context) => controller.member(id)?.name ?? context.t('org.title'),
    children: (context) {
      final t = context.t;
      final m = controller.member(id);
      if (m == null) return const [];
      final may = controller.canManage && !controller.busy;
      final dept = controller.department(m.departmentId);
      final lead = dept != null && leadIds(dept).contains(m.id);
      final bosses = controller.bosses(m);
      final boss = bosses.any((b) => b.id == m.bossId) ? m.bossId! : '';
      final state = memberState(context, m);
      return [
        SheetCard(
          title: t(m.agent ? 'org.legendAgent' : 'org.legendHuman'),
          children: [
            Row(
              children: [
                OrgFace(controller.admin.api, m, size: 40),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(memberRole(context, m), style: context.type.bodyMedium),
                      if (!m.agent && '${m.json['email'] ?? ''}'.isNotEmpty) SheetHint('${m.json['email']}'),
                      if (state != null) Text(state.$1, style: context.type.bodySmall?.copyWith(color: state.$2)),
                    ],
                  ),
                ),
              ],
            ),
            if (m.agent)
              SheetLink(
                key: const ValueKey('org-profile'),
                label: t('org.openProfile'),
                quiet: true,
                onTap: () => openProfile(context, controller, m),
              ),
            WfField(
              t('org.chart.department'),
              WfChoice(
                key: const ValueKey('org-dept'),
                value: m.departmentId ?? '',
                options: [
                  ('', t('org.chart.noDepartment')),
                  for (final d in controller.departments) ('${d['id']}', '${d['name']}'),
                ],
                onChanged: may ? (v) => controller.move(context, m, v.isEmpty ? null : v, null) : null,
              ),
            ),
            WfField(
              t('org.chart.reportsTo'),
              WfChoice(
                key: const ValueKey('org-boss'),
                value: boss,
                options: [('', t('org.chart.nobody')), for (final b in bosses) (b.id, b.name)],
                onChanged: may ? (v) => controller.move(context, m, m.departmentId, v.isEmpty ? null : v) : null,
              ),
            ),
            if (dept != null && controller.canManage)
              SheetLink(
                key: const ValueKey('org-lead'),
                label: lead ? t('org.removeLead') : t('org.chart.makeLead'),
                quiet: true,
                onTap: may ? () => _lead(context, m, dept, !lead) : null,
              ),
            if (dept != null && !controller.canManage && lead) SheetHint(t('org.leadLabel')),
          ],
        ),
      ];
    },
  );

  Future<void> _lead(BuildContext context, OrgMember m, OrgJson dept, bool add) async {
    final args = {'name': m.name, 'dept': dept['name']};
    final yes = await confirmDanger(
      context,
      title: context.t('org.chart.leadTitle'),
      text: context.t(add ? 'org.chart.leadConfirmAdd' : 'org.chart.leadConfirmRemove', args: args),
      yes: context.t(add ? 'org.chart.leadSet' : 'org.chart.leadRemove'),
    );
    if (!yes || !context.mounted) return;
    final api = controller.admin.api;
    await controller.write(
      context,
      () => add
          ? api.post('/departments/${dept['id']}/leads', {'kind': m.kind, 'member_id': m.id})
          : api.delete('/departments/${dept['id']}/leads/${m.id}'),
      context.t(add ? 'org.chart.noticeLeadSet' : 'org.chart.noticeLeadRemoved', args: args),
    );
  }
}

/// The colours a department may wear.
class _Tones extends StatelessWidget {
  const _Tones(this.value, this.onChanged);

  final String value;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) => Wrap(
    children: [
      for (final (i, tone) in ['', ...departmentTones].indexed)
        IconButton(
          key: ValueKey('tone:$i'),
          tooltip: i == 0 ? context.t('org.colorDefault') : context.t('org.chart.tone', args: {'n': i}),
          onPressed: onChanged == null ? null : () => onChanged!(tone),
          icon: Container(
            width: 24,
            height: 24,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: toneColour(tone) ?? context.colors.fill,
              border: value == tone ? Border.all(color: context.colors.textPrimary, width: 2) : null,
            ),
          ),
        ),
    ],
  );
}

class OrgDepartmentPage extends StatefulWidget {
  const OrgDepartmentPage(this.controller, this.id, {super.key});

  final OrgController controller;
  final String id;

  @override
  State<OrgDepartmentPage> createState() => _OrgDepartmentPageState();
}

class _OrgDepartmentPageState extends State<OrgDepartmentPage> {
  late final _name = TextEditingController(text: '${widget.controller.department(widget.id)?['name'] ?? ''}');

  OrgController get c => widget.controller;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _OrgSheet(
    c,
    title: (context) => '${c.department(widget.id)?['name'] ?? context.t('org.title')}',
    children: (context) {
      final t = context.t;
      final d = c.department(widget.id);
      if (d == null) return const [];
      final may = c.canManage && !c.busy;
      final name = _name.text.trim();
      final path = '/departments/${widget.id}';
      final inside = c.members.where((m) => m.departmentId == widget.id).toList();
      return [
        SheetCard(
          title: t('org.deptNameLabel'),
          children: [
            if ('${d['description'] ?? ''}'.isNotEmpty) SheetHint('${d['description']}'),
            TextField(
              key: const ValueKey('org-dept-name'),
              controller: _name,
              enabled: c.canManage,
              decoration: sheetField(context, t('org.deptNamePlaceholder')),
              onChanged: (_) => setState(() {}),
            ),
            if (c.canManage)
              SheetLink(
                key: const ValueKey('org-rename'),
                label: t('org.company.save'),
                quiet: true,
                onTap: may && name.isNotEmpty && name != d['name']
                    ? () => c.write(
                        context,
                        () => c.admin.api.patch('$path/name', {'name': name}),
                        t('org.chart.noticeRenamed', args: {'from': d['name'], 'to': name}),
                      )
                    : null,
              ),
            if (c.canManage)
              WfField(
                t('org.deptColor'),
                _Tones(
                  '${d['color'] ?? ''}',
                  may ? (tone) => c.write(context, () => c.admin.api.patch('$path/color', {'color': tone}), '') : null,
                ),
              ),
          ],
        ),
        SheetCard(
          title: t('org.chart.membersCount', count: inside.length),
          children: [
            SheetRows([
              for (final m in inside)
                SheetLine(
                  leading: OrgFace(c.admin.api, m),
                  title: m.name,
                  small: [if (leadIds(d).contains(m.id)) t('org.leadLabel'), memberRole(context, m)].join(' · '),
                  onTap: () => openAdminPage(context, OrgMemberPage(c, m.id)),
                ),
            ]),
          ],
        ),
        SheetCard(
          title: t('voices.occ.deptOpen'),
          children: [
            if ('${d['audience_note'] ?? ''}'.isNotEmpty) SheetHint('${d['audience_note']}'),
            SheetLink(
              key: const ValueKey('org-dept-voices'),
              label: t(c.canManage ? 'org.chart.edit' : 'voices.occ.deptOpen'),
              quiet: true,
              onTap: () => openAdminPage(context, OrgDepartmentVoicesPage(c, widget.id)),
            ),
          ],
        ),
        if (c.canManage)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: SheetLink(
              key: const ValueKey('org-delete'),
              label: t('org.deleteDept'),
              danger: true,
              quiet: true,
              onTap: may ? () => _delete(d) : null,
            ),
          ),
      ];
    },
  );

  Future<void> _delete(OrgJson d) async {
    final yes = await confirmDanger(
      context,
      title: context.t('org.deleteDept'),
      text: context.t('org.deleteDeptConfirm', args: {'name': d['name']}),
      yes: context.t('org.deleteDept'),
    );
    if (!yes || !mounted) return;
    final done = context.t('org.chart.noticeDeleted', args: {'dept': d['name']});
    final ok = await c.write(context, () => c.admin.api.delete('/departments/${widget.id}'), done);
    if (ok && mounted) Navigator.of(context).pop();
  }
}

class OrgNewDepartmentPage extends StatefulWidget {
  const OrgNewDepartmentPage(this.controller, {super.key});

  final OrgController controller;

  @override
  State<OrgNewDepartmentPage> createState() => _OrgNewDepartmentPageState();
}

class _OrgNewDepartmentPageState extends State<OrgNewDepartmentPage> {
  final _name = TextEditingController();
  final _description = TextEditingController();
  String _colour = '';

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    final c = widget.controller;
    final name = _name.text.trim();
    final ok = await c.write(
      context,
      () => c.admin.api.post('/departments', {'name': name, 'description': _description.text.trim(), 'color': _colour}),
      context.t('org.chart.noticeCreated', args: {'dept': name}),
    );
    if (ok && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) => _OrgSheet(
    widget.controller,
    title: (context) => context.t('org.newDept'),
    children: (context) => [
      SheetCard(
        title: context.t('org.newDept'),
        children: [
          TextField(
            key: const ValueKey('org-new-name'),
            controller: _name,
            autofocus: true,
            decoration: sheetField(context, context.t('org.deptNamePlaceholder')),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 6),
          TextField(
            key: const ValueKey('org-new-description'),
            controller: _description,
            decoration: sheetField(context, context.t('org.deptDescPlaceholder')),
          ),
          WfField(context.t('org.deptColor'), _Tones(_colour, (v) => setState(() => _colour = v))),
          SheetButtons(
            save: context.t('org.createDept'),
            onSave: widget.controller.busy || _name.text.trim().isEmpty ? null : _create,
            onCancel: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    ],
  );
}

/// A department's audience note and its voices (#471).
class OrgDepartmentVoicesPage extends StatefulWidget {
  const OrgDepartmentVoicesPage(this.controller, this.id, {super.key});

  final OrgController controller;
  final String id;

  @override
  State<OrgDepartmentVoicesPage> createState() => _OrgDepartmentVoicesPageState();
}

class _OrgDepartmentVoicesPageState extends State<OrgDepartmentVoicesPage> {
  late final _dept = widget.controller.department(widget.id) ?? <String, Object?>{};
  late final String _saved = '${_dept['audience_note'] ?? ''}';
  late final _note = TextEditingController(text: _saved);
  late final _initial = {for (final o in occasions) o: '${orgMap(_dept['voices'])[o] ?? ''}'};
  late var _slots = {..._initial};

  /// Null where the instance has no voices.
  List<VoiceJson>? _voices;

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    try {
      final v = voiceList(await widget.controller.admin.api.get('/voices'));
      if (mounted) setState(() => _voices = v);
    } on ApiException {
      // The note alone can still be set.
    }
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final c = widget.controller;
    final noteChanged = _note.text.trim() != _saved.trim();
    final slotsChanged = occasions.any((o) => _slots[o] != _initial[o]);
    final ok = await c.write(context, () async {
      if (noteChanged) await c.admin.api.patch('/departments/${widget.id}/audience', {'audience_note': _note.text});
      if (slotsChanged) await c.admin.api.put('/departments/${widget.id}/voices', slotsBody(_slots));
    }, '');
    if (ok && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) => _OrgSheet(
    widget.controller,
    title: (context) => context.t('voices.occ.deptTitle', args: {'name': _dept['name']}),
    children: (context) {
      final t = context.t;
      final may = widget.controller.canManage;
      final length = _note.text.runes.length;
      final changed = _note.text.trim() != _saved.trim() || occasions.any((o) => _slots[o] != _initial[o]);
      return [
        SheetCard(
          title: t('voices.occ.audienceLabel'),
          children: [
            SheetHint(t('voices.occ.audienceHint')),
            const SizedBox(height: 6),
            TextField(
              key: const ValueKey('org-audience'),
              controller: _note,
              enabled: may,
              minLines: 3,
              maxLines: 6,
              decoration: sheetField(context, t('voices.occ.audiencePlaceholder')),
              onChanged: (_) => setState(() {}),
            ),
            Text(
              t('voices.occ.counter', args: {'n': length, 'max': audienceNoteMax}),
              style: context.type.bodySmall?.copyWith(
                color: length > audienceNoteMax ? context.colors.textDanger : context.colors.textSecondary,
              ),
            ),
          ],
        ),
        if (_voices != null)
          SheetCard(
            title: t('voices.occ.deptVoices'),
            children: [
              SheetHint(t('voices.occ.deptVoicesHint')),
              for (final o in occasions)
                WfField(
                  t('voices.occ.occasion.$o'),
                  WfChoice(
                    key: ValueKey('slot:$o'),
                    value: _slots[o]!,
                    options: slotOptions(_voices!, _slots[o]!, t('voices.occ.notSet')),
                    onChanged: may ? (v) => setState(() => _slots = {..._slots, o: v}) : null,
                  ),
                ),
            ],
          ),
        if (may)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: FilledButton(
              key: const ValueKey('org-voices-save'),
              onPressed: widget.controller.busy || length > audienceNoteMax || !changed ? null : _save,
              child: Text(t('voices.occ.save')),
            ),
          ),
      ];
    },
  );
}
