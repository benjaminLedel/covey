/// The settings of the chosen block, of a connection, or of the workflow
/// (web/src/pages/workflows/Inspector.tsx).
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../format.dart';
import '../i18n.dart';
import '../icons.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'workflows_editor.dart';
import 'workflows_model.dart';

String exitLabel(BuildContext context, String key) => switch (key) {
  exitLimit => context.t('workflows.exit.limit'),
  exitTimeout => context.t('workflows.exit.timeout'),
  exitElse => context.t('workflows.exit.else'),
  exitOut => '',
  _ => key,
};

String typeLabel(BuildContext context, String type) => context.t('workflows.type.$type');

String blockName(WfDoc doc, String id) {
  final t = doc.blocks[id]?.title ?? '';
  return t.isEmpty ? id : t;
}

/// The line under a block's title: what it does, in a few words.
String blockSummary(BuildContext context, WorkflowEditor e, WfBlock b) {
  final t = context.t;
  switch (b.type) {
    case 'trigger':
      final parts = [
        if (b.str('every').isNotEmpty) '${t('workflows.trigger.everyShort')} ${b.str('every')}',
        if (b.str('daily').isNotEmpty) '${t('workflows.trigger.dailyShort')} ${b.str('daily')}',
        if (b.str('onlyIf').isNotEmpty) b.str('onlyIf'),
        if (b.str('webhook').isNotEmpty) b.str('webhook'),
        if (b.flag('token')) 'token',
      ];
      return parts.isEmpty ? t('workflows.sumTrigger') : parts.join(' · ');
    case 'agent':
      final members = e.doc!.roles[b.str('role')] ?? const <String>[];
      return members.length > 1
          ? t(
              'workflows.sumPool',
              args: {'role': b.str('role'), 'free': members.where(e.available).length, 'all': members.length},
            )
          : t(
              'workflows.sumRole',
              args: {'role': b.str('role'), 'name': members.isEmpty ? t('workflows.unfilled') : members.first},
            );
    case 'ai':
      return t('workflows.sumAi');
    case 'condition':
      return t('workflows.sumCondition', args: {'field': b.str('field')});
    case 'action':
      return '${b.str('system')}: ${b.str('do')}';
    case 'approval':
      return t('workflows.sumApproval', args: {'who': b.str('who')});
    case 'wait':
      return t('workflows.sumWait', args: {'until': b.str('until')});
    case 'notify':
      return t('workflows.sumNotify', args: {'to': b.str('to'), 'via': b.str('via')});
    default:
      return t('workflows.sumEnd');
  }
}

/// A label, what stands under it, and what it means.
class WfField extends StatelessWidget {
  const WfField(this.label, this.child, {super.key, this.hint});

  final String label;
  final Widget child;
  final String? hint;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: context.type.labelMedium?.copyWith(color: context.colors.textSecondary)),
        const SizedBox(height: 4),
        child,
        if (hint != null) Padding(padding: const EdgeInsets.only(top: 4), child: SheetHint(hint!)),
      ],
    ),
  );
}

/// A text field that follows [value] when it changes from elsewhere, and
/// leaves what is being typed alone otherwise.
class WfInput extends StatefulWidget {
  const WfInput({
    super.key,
    required this.value,
    required this.onChanged,
    this.hint = '',
    this.lines = 1,
    this.enabled = true,
    this.mono = false,
    this.same,
    this.controller,
  });

  final String value;
  final ValueChanged<String> onChanged;
  final String hint;
  final int lines;
  final bool enabled, mono;

  /// Whether two texts say the same value: a list being typed is not yet what
  /// it parses to.
  final bool Function(String, String)? same;
  final TextEditingController? controller;

  @override
  State<WfInput> createState() => _WfInputState();
}

class _WfInputState extends State<WfInput> {
  late final TextEditingController _c = widget.controller ?? TextEditingController();

  @override
  void initState() {
    super.initState();
    _c.text = widget.value;
  }

  @override
  void didUpdateWidget(WfInput old) {
    super.didUpdateWidget(old);
    if (!(widget.same ?? (a, b) => a == b)(_c.text, widget.value)) _c.text = widget.value;
  }

  @override
  void dispose() {
    if (widget.controller == null) _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
    controller: _c,
    enabled: widget.enabled,
    autocorrect: false,
    minLines: widget.lines,
    maxLines: widget.lines == 1 ? 1 : widget.lines + 8,
    style: widget.mono ? context.type.bodySmall?.copyWith(fontFamily: 'Menlo') : context.type.bodyMedium,
    decoration: sheetField(context, widget.hint),
    onChanged: widget.onChanged,
  );
}

/// One of a few. A value that is not among them stays choosable as it is.
class WfChoice extends StatelessWidget {
  const WfChoice({super.key, required this.value, required this.options, required this.onChanged});

  final String value;
  final List<(String, String)> options;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) {
    final all = [...options, if (!options.any((o) => o.$1 == value)) (value, value)];
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(color: context.colors.fill, borderRadius: BorderRadius.circular(10)),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: value,
          isExpanded: true,
          borderRadius: BorderRadius.circular(12),
          style: context.type.bodyMedium?.copyWith(color: context.colors.textPrimary),
          items: [
            for (final (v, label) in all)
              DropdownMenuItem(
                value: v,
                child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: onChanged == null ? null : (v) => onChanged!(v ?? ''),
        ),
      ),
    );
  }
}

class _Check extends StatelessWidget {
  const _Check(this.label, this.value, this.onChanged);

  final String label;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => CheckboxListTile(
    value: value,
    onChanged: onChanged == null ? null : (v) => onChanged!(v ?? false),
    title: Text(label, style: context.type.bodyMedium),
    contentPadding: EdgeInsets.zero,
    controlAffinity: ListTileControlAffinity.leading,
    dense: true,
  );
}

/// Words the definition branches on: a condition's values, an approval's
/// options.
class _Words extends StatefulWidget {
  const _Words({required this.values, required this.onChanged, required this.hint, required this.enabled});

  final List<String> values;
  final ValueChanged<List<String>> onChanged;
  final String hint;
  final bool enabled;

  @override
  State<_Words> createState() => _WordsState();
}

class _WordsState extends State<_Words> {
  final _draft = TextEditingController();
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus) _add();
    });
  }

  @override
  void dispose() {
    _draft.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _add() {
    final w = _draft.text.trim();
    _draft.clear();
    if (w.isNotEmpty && !widget.values.contains(w)) widget.onChanged([...widget.values, w]);
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          for (final v in widget.values)
            InputChip(
              label: Text(v),
              deleteButtonTooltipMessage: context.t('workflows.removeWord', args: {'word': v}),
              onDeleted: widget.enabled ? () => widget.onChanged([...widget.values]..remove(v)) : null,
            ),
        ],
      ),
      if (widget.enabled)
        TextField(
          key: const ValueKey('wf-word'),
          controller: _draft,
          focusNode: _focus,
          autocorrect: false,
          decoration: sheetField(context, widget.hint),
          onSubmitted: (_) => _add(),
        ),
    ],
  );
}

/// The inspector: what [blockId] or [link] names, the workflow otherwise.
class WorkflowInspector extends StatefulWidget {
  const WorkflowInspector({super.key, required this.editor, this.blockId, this.link, this.onClosed, this.onSave});

  final WorkflowEditor editor;
  final String? blockId;
  final int? link;

  /// The thing shown was removed.
  final VoidCallback? onClosed;
  final VoidCallback? onSave;

  @override
  State<WorkflowInspector> createState() => _WorkflowInspectorState();
}

class _WorkflowInspectorState extends State<WorkflowInspector> {
  final _task = TextEditingController();
  final _role = TextEditingController();
  String _tokenUrl = '';
  String _tokenError = '';

  WorkflowEditor get e => widget.editor;

  @override
  void didUpdateWidget(WorkflowInspector old) {
    super.didUpdateWidget(old);
    if (old.blockId != widget.blockId) {
      _tokenUrl = '';
      _tokenError = '';
    }
  }

  @override
  void dispose() {
    _task.dispose();
    _role.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final doc = e.doc;
    if (doc == null) return const SizedBox.shrink();
    final at = widget.link;
    if (at != null && at >= 0 && at < doc.links.length) return _link(context, doc, at);
    final b = doc.blocks[widget.blockId];
    return b == null ? _overview(context, doc) : _block(context, doc, b);
  }

  Widget _link(BuildContext context, WfDoc doc, int at) {
    final l = doc.links[at];
    return SheetCard(
      title: '${blockName(doc, l.from)} → ${blockName(doc, l.to)}',
      children: [
        SheetHint(context.t('workflows.link.title')),
        if (l.port != exitOut)
          SheetHint(context.t('workflows.link.branch', args: {'label': exitLabel(context, l.port)})),
        if (e.manage)
          SheetLink(
            key: const ValueKey('wf-link-remove'),
            label: context.t('workflows.link.remove'),
            danger: true,
            quiet: true,
            onTap: () {
              e.edit((d) => d.links.remove(l));
              widget.onClosed?.call();
            },
          ),
      ],
    );
  }

  Widget _overview(BuildContext context, WfDoc doc) {
    final may = e.manage;
    final role = _role.text.trim();
    return Column(
      key: ValueKey('wf-overview-${e.generation}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetCard(
          title: doc.name,
          children: [
            SheetHint(
              '${context.t('workflows.workflow')} · ${context.t('workflows.versionN', args: {'n': e.version})}',
            ),
            WfField(
              context.t('workflows.name'),
              WfInput(
                key: const ValueKey('wf-name'),
                value: doc.name,
                enabled: may,
                onChanged: (v) => e.edit((d) => d.name = v),
              ),
            ),
            WfField(
              context.t('workflows.owner'),
              WfInput(
                key: const ValueKey('wf-owner'),
                value: doc.owner,
                enabled: may,
                onChanged: (v) => e.edit((d) => d.owner = v),
              ),
              hint: context.t('workflows.ownerHint'),
            ),
          ],
        ),
        SheetCard(
          title: context.t('workflows.roles'),
          children: [
            SheetRows([
              for (final r in doc.roles.entries)
                SheetLine(
                  title: r.key,
                  small: r.value.isEmpty ? context.t('workflows.unfilled') : r.value.join(', '),
                  below: may ? _members(context, doc, r.key) : null,
                ),
            ]),
            if (may) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('wf-new-role'),
                      controller: _role,
                      decoration: sheetField(context, context.t('workflows.newRole')),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  SheetLink(
                    label: context.t('workflows.addRole'),
                    onTap: role.isEmpty || doc.roles.containsKey(role)
                        ? null
                        : () {
                            e.edit((d) => d.roles[role] = []);
                            setState(_role.clear);
                          },
                  ),
                ],
              ),
            ],
          ],
        ),
        SheetCard(
          title: context.t('workflows.checks'),
          children: [
            if (e.problems.isEmpty) SheetHint(context.t('workflows.checksClean')),
            SheetRows([
              for (final p in e.problems)
                SheetLine(
                  title: '${p['text'] ?? ''}',
                  small: p['step'] == null || p['step'] == '' ? context.t('workflows.workflow') : '${p['step']}',
                ),
            ]),
          ],
        ),
        if (may && widget.onSave != null)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: FilledButton(
              onPressed: e.dirty && !e.saving && e.problems.isEmpty ? widget.onSave : null,
              child: Text(context.t('workflows.save', args: {'n': e.version + 1})),
            ),
          ),
        if (e.message.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: SheetHint(e.message)),
      ],
    );
  }

  /// Who holds a role: a role is part of the workflow, not of an agent.
  Widget _members(BuildContext context, WfDoc doc, String role) {
    final members = doc.roles[role] ?? const <String>[];
    final candidates = [
      for (final a in e.agents)
        if (!members.contains(a['slug'])) ('${a['slug']}', '${a['display_name']} (${a['slug']})'),
    ];
    void set(List<String> m) => e.edit((d) => d.roles[role] = m);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final m in members)
          Row(
            children: [
              Expanded(
                child: Text(
                  '${e.agent(m)?['display_name'] ?? m}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.type.bodyMedium,
                ),
              ),
              SheetBadge(
                _memberState(context, m),
                tone: e.agent(m) == null
                    ? context.colors.textDanger
                    : e.available(m)
                    ? context.colors.textSuccess
                    : context.colors.textWait,
              ),
              if (e.manage)
                SheetIcon(
                  icon: AppIcons.close,
                  label: context.t('workflows.removeWord', args: {'word': m}),
                  onTap: () => set([...members]..remove(m)),
                ),
            ],
          ),
        if (e.manage && candidates.isNotEmpty)
          WfChoice(
            key: ValueKey('wf-add-member-$role'),
            value: '',
            options: [('', context.t('workflows.agent.addMember')), ...candidates],
            onChanged: (v) {
              if (v.isNotEmpty) set([...members, v]);
            },
          ),
      ],
    );
  }

  String _memberState(BuildContext context, String slug) {
    final a = e.agent(slug);
    final state = a == null
        ? 'unknown'
        : a['hired_at'] == null
        ? 'draft'
        : a['killed'] == true
        ? 'stopped'
        : 'ok';
    return context.t('workflows.agent.state_$state');
  }

  Widget _block(BuildContext context, WfDoc doc, WfBlock b) {
    final may = e.manage;
    final t = context.t;
    void set(String k, Object v) => e.edit((d) => b.cfg[k] = v);
    Widget input(String k, {String hint = '', int lines = 1, TextEditingController? c, bool mono = false}) => WfInput(
      key: ValueKey('wf-$k'),
      value: b.str(k),
      hint: hint,
      lines: lines,
      controller: c,
      mono: mono,
      enabled: may,
      onChanged: (v) => set(k, v),
    );
    Widget choice(String k, List<(String, String)> options) =>
        WfChoice(key: ValueKey('wf-$k'), value: b.str(k), options: options, onChanged: may ? (v) => set(k, v) : null);
    Widget durations(String k, List<String> values) => choice(k, [
      for (final v in {...values, b.str(k)})
        (v, v.isEmpty ? t('workflows.none') : fmtDelta(Duration(seconds: durationSeconds(v)))),
    ]);
    Widget check(String k, String label) => _Check(label, b.flag(k), may ? (v) => set(k, v) : null);
    Widget fields(String k) {
      List<String> split(String s) => [
        for (final p in s.split(','))
          if (p.trim().isNotEmpty) p.trim(),
      ];
      return WfInput(
        key: ValueKey('wf-$k'),
        value: b.list(k).join(', '),
        enabled: may,
        same: (a, c) => split(a).join(',') == split(c).join(','),
        onChanged: (v) => set(k, split(v)),
      );
    }

    Widget colleagues(String k) => choice(k, [
      ('', '–'),
      for (final r in doc.roles.keys) (r, '${t('workflows.agent.role')}: $r'),
      for (final a in e.agents)
        if (a['hired_at'] != null && a['killed'] != true) ('${a['slug']}', '${a['display_name']} (${a['slug']})'),
    ]);
    final systems = [('', '–'), for (final s in e.systems) (s, s)];

    final body = <Widget>[];
    switch (b.type) {
      case 'trigger':
        final hook = b.str('webhook').isEmpty
            ? ''
            : '${e.api.base.origin}/api/webhooks/${b.str('webhook')}/workflows/${e.workflow?['id'] ?? ''}';
        body.addAll([
          SheetHint(t('workflows.trigger.reuse')),
          WfField(t('workflows.trigger.every'), durations('every', ['', '5m', '15m', '1h', '1d'])),
          WfField(t('workflows.trigger.daily'), input('daily', hint: '08:00'), hint: t('workflows.trigger.dailyHint')),
          WfField(
            t('workflows.trigger.onlyIf'),
            input('onlyIf', hint: 'gitlab:issues:assignee:<user>:<project>'),
            hint: t('workflows.trigger.onlyIfHint'),
          ),
          WfField(t('workflows.trigger.as'), colleagues('as'), hint: t('workflows.trigger.asHint')),
          WfField(
            t('workflows.trigger.webhook'),
            choice('webhook', systems),
            hint: hook.isEmpty ? null : t('workflows.trigger.webhookHint', args: {'url': hook}),
          ),
          check('token', t('workflows.trigger.token')),
          if (b.flag('token') && may) ..._token(context),
          SheetHint(t('workflows.trigger.manual')),
        ]);
      case 'agent':
        final role = b.str('role');
        final members = doc.roles[role] ?? const <String>[];
        final others = [
          for (final x in doc.blocks.values)
            if (x.type == 'agent' && x.id != b.id) x,
        ];
        final vars = [
          '{{case.title}}',
          '{{case.no}}',
          for (final other in doc.blocks.values)
            if (other.id != b.id && (other.type == 'agent' || other.type == 'ai'))
              for (final f in other.list('output')) '{{${other.id}.$f}}',
        ];
        body.addAll([
          if (!members.any(e.available))
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                '${t('workflows.agent.empty', args: {'role': role.isEmpty ? '–' : role})} '
                '${b.flag('optional') ? t('workflows.agent.emptySkip') : t('workflows.agent.emptyOwner')}',
                style: context.type.bodySmall?.copyWith(color: context.colors.textWait),
              ),
            ),
          WfField(
            t('workflows.agent.role'),
            choice('role', [('', '–'), for (final r in doc.roles.keys) (r, r)]),
            hint: t('workflows.agent.roleHint'),
          ),
          if (role.isNotEmpty) _members(context, doc, role),
          if (members.length > 1) ...[
            WfField(
              t('workflows.agent.pick'),
              choice('pick', [('load', t('workflows.agent.pick_load')), ('round', t('workflows.agent.pick_round'))]),
            ),
            WfField(
              t('workflows.agent.cap'),
              choice('cap', [('', t('workflows.agent.capNone')), ('1', '1'), ('2', '2'), ('3', '3')]),
            ),
          ],
          check('sticky', t('workflows.agent.sticky')),
          if (others.isNotEmpty)
            WfField(
              t('workflows.agent.notSame'),
              choice('notSame', [('', '–'), for (final x in others) (x.id, blockName(doc, x.id))]),
              hint: t('workflows.agent.notSameHint'),
            ),
          check('optional', t('workflows.agent.optional')),
          WfField(t('workflows.agent.task'), input('task', lines: 4, c: _task), hint: t('workflows.agent.taskHint')),
          if (may)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final v in vars)
                    ActionChip(
                      label: Text(v, style: context.type.labelSmall?.copyWith(fontFamily: 'Menlo')),
                      onPressed: () {
                        final sel = _task.selection;
                        final text = _task.text;
                        final from = sel.isValid ? sel.start : text.length;
                        set('task', text.replaceRange(from, sel.isValid ? sel.end : text.length, v));
                      },
                    ),
                ],
              ),
            ),
          WfField(t('workflows.agent.result'), fields('output'), hint: t('workflows.agent.resultHint')),
          WfField(
            t('workflows.agent.limit'),
            durations('limit', ['', '1h', '2h', '4h', '1d']),
            hint: t('workflows.agent.limitHint'),
          ),
        ]);
      case 'ai':
        body.addAll([
          SheetHint(t('workflows.ai.notYet')),
          WfField(t('workflows.ai.prompt'), input('task', lines: 4)),
          WfField(t('workflows.agent.result'), fields('output')),
        ]);
      case 'condition':
        body.addAll([
          WfField(
            t('workflows.condition.field'),
            input('field', hint: 'a.result'),
            hint: t('workflows.condition.fieldHint'),
          ),
          WfField(
            t('workflows.condition.values'),
            _Words(
              values: b.list('values'),
              enabled: may,
              hint: t('workflows.condition.addValue'),
              onChanged: (v) => set('values', v),
            ),
            hint: t('workflows.condition.valuesHint'),
          ),
          WfField(
            t('workflows.condition.rounds'),
            WfChoice(
              key: const ValueKey('wf-rounds'),
              value: '${b.number('rounds')}',
              options: const [('0', '–'), ('2', '2'), ('3', '3'), ('5', '5')],
              onChanged: may ? (v) => set('rounds', int.tryParse(v) ?? 0) : null,
            ),
            hint: t('workflows.condition.roundsHint'),
          ),
        ]);
      case 'action':
        body.addAll([
          SheetHint(t('workflows.action.reuse')),
          WfField(t('workflows.action.as'), colleagues('as'), hint: t('workflows.action.asHint')),
          WfField(t('workflows.action.system'), choice('system', systems)),
          WfField(t('workflows.action.op'), input('do', hint: 'set_state'), hint: t('workflows.action.opHint')),
          WfField(
            t('workflows.action.params'),
            WfInput(
              key: const ValueKey('wf-params'),
              value: b.list('params').join('\n'),
              hint: 'ticket_id: {{case.no}}\nstate: closed',
              lines: 3,
              mono: true,
              enabled: may,
              onChanged: (v) => set('params', v.split('\n')),
            ),
            hint: t('workflows.action.paramsHint'),
          ),
        ]);
      case 'approval':
        body.addAll([
          WfField(t('workflows.approval.who'), input('who'), hint: t('workflows.approval.whoHint')),
          WfField(t('workflows.approval.question'), input('ask', lines: 3), hint: t('workflows.approval.questionHint')),
          WfField(
            t('workflows.approval.options'),
            _Words(
              values: b.list('options'),
              enabled: may,
              hint: t('workflows.approval.addOption'),
              onChanged: (v) => set('options', v),
            ),
          ),
          WfField(t('workflows.approval.wait'), durations('wait', ['', '1d', '2d', '7d'])),
          DecisionPreview(
            recipient: b.str('who').isEmpty ? '–' : b.str('who'),
            kind: t('workflows.chat.kindApproval'),
            question: b.str('ask'),
            options: [
              for (final o in outsOf(b))
                if (o != exitTimeout) o,
            ],
          ),
        ]);
      case 'wait':
        body.addAll([
          WfField(
            t('workflows.wait.until'),
            input('until', hint: 'label:customer-ok'),
            hint: t('workflows.wait.untilHint'),
          ),
          WfField(t('workflows.wait.max'), durations('max', ['', '1d', '7d', '14d', '30d'])),
        ]);
      case 'notify':
        body.addAll([
          SheetHint(t('workflows.notify.notYet')),
          WfField(t('workflows.notify.to'), input('to')),
          WfField(t('workflows.notify.text'), input('text', lines: 3)),
        ]);
      default:
        body.add(SheetHint(t('workflows.end.text')));
    }

    return Column(
      key: ValueKey('wf-block-${b.id}-${e.generation}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetCard(
          title: blockName(doc, b.id),
          children: [
            SheetHint('${typeLabel(context, b.type)} · ${b.id}'),
            WfField(
              t('workflows.name'),
              WfInput(
                key: const ValueKey('wf-title'),
                value: b.title,
                enabled: may,
                onChanged: (v) => e.edit((d) => b.title = v),
              ),
            ),
            ...body,
            if (may)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: SheetLink(
                  key: const ValueKey('wf-remove-block'),
                  label: t('workflows.removeBlock'),
                  danger: true,
                  quiet: true,
                  onTap: () {
                    e.removeBlock(b.id);
                    widget.onClosed?.call();
                  },
                ),
              ),
          ],
        ),
      ],
    );
  }

  /// A fresh address for the token trigger, shown once: covey keeps only its
  /// hash, and the definition never carries it.
  List<Widget> _token(BuildContext context) => [
    SheetLink(
      key: const ValueKey('wf-token'),
      label: context.t('workflows.trigger.newToken'),
      quiet: true,
      onTap: () async {
        try {
          final url = await e.newToken();
          if (mounted) {
            setState(() {
              _tokenUrl = url;
              _tokenError = '';
            });
          }
        } on ApiException catch (x) {
          if (mounted) setState(() => _tokenError = x.message);
        }
      },
    ),
    if (_tokenUrl.isNotEmpty) ...[
      SheetCode(_tokenUrl),
      SheetLink(
        label: context.t('agent.webhook.copy'),
        quiet: true,
        onTap: () => Clipboard.setData(ClipboardData(text: _tokenUrl)),
      ),
      SheetHint(context.t('workflows.trigger.tokenShown')),
    ],
    if (_tokenError.isNotEmpty) SheetError(_tokenError),
  ];
}

/// The card as it lies in a person's chat.
class DecisionPreview extends StatelessWidget {
  const DecisionPreview({
    super.key,
    required this.recipient,
    required this.kind,
    required this.question,
    this.options = const [],
    this.note,
    this.onDecide,
  });

  final String recipient, kind, question;
  final List<String> options;
  final String? note;
  final ValueChanged<String>? onDecide;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SheetHint(context.t('workflows.chat.previewOf', args: {'name': recipient})),
        const SizedBox(height: 4),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: context.colors.bgWait, borderRadius: BorderRadius.circular(14)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(kind, style: context.type.labelSmall?.copyWith(color: context.colors.textWait)),
              const SizedBox(height: 4),
              Text(question, style: context.type.bodyMedium),
              if (note != null) SheetHint(note!),
              if (options.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final o in options)
                        OutlinedButton(
                          key: ValueKey('decide:$o'),
                          style: OutlinedButton.styleFrom(minimumSize: const Size(44, 44)),
                          onPressed: onDecide == null ? null : () => onDecide!(o),
                          child: Text(o),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    ),
  );
}
