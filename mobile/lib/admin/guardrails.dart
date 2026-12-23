import 'package:flutter/material.dart';

import '../api.dart';
import '../format.dart';
import '../i18n.dart';
import '../icons.dart';
import '../models.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'costs_common.dart';
import 'kit.dart';

/// The rules that apply outside the runtime (web/src/pages/Guardrails.tsx).
class GuardrailsPage extends StatefulWidget {
  const GuardrailsPage(this.admin, {super.key});

  final Admin admin;

  @override
  State<GuardrailsPage> createState() => _GuardrailsPageState();
}

/// Suggestions, not a list: the pattern is free.
const _suggestions = [
  'zammad:reply_external',
  'zammad:*',
  'gitlab:comment_external',
  'gitlab:*',
  'github:comment',
  'github:*',
  'mail:*',
  'covey:set_agent_config',
  'covey:read_recording',
  'covey:*',
  'hr*',
  '*',
];

const _ruleTypes = ['require_approval', 'deny_action', 'deny_system', 'budget_limit', 'style_gate'];

const _pause = AppIcon(Icons.pause_rounded, Icons.pause_rounded);
const _play = AppIcon(Icons.play_arrow_rounded, Icons.play_arrow_rounded);

String _ruleTypeName(BuildContext context, String type) =>
    _ruleTypes.contains(type) ? context.t('guardrails.ruleTypes.$type') : type;

class _GuardrailsPageState extends State<GuardrailsPage> with AdminReads, AdminPolls {
  List<Map<String, dynamic>> _rules = const [];
  List<Map<String, dynamic>> _events = const [];
  List<Agent> _agents = const [];

  CoveyApi get _api => widget.admin.api;

  @override
  Duration get every => const Duration(seconds: 15);

  @override
  Future<void> read() async {
    final rules = jsonList(await _api.get('/guardrails'));
    final agents = await _api.agents();
    final events = jsonList(await _api.get('/guardrails/events?limit=20'));
    if (!mounted) return;
    setState(() {
      _rules = rules;
      _agents = agents;
      _events = events;
    });
  }

  String _agent(Object? id) {
    for (final a in _agents) {
      if (a.id == id) return agentName(a);
    }
    return '?';
  }

  Future<void> _remove(Map<String, dynamic> rule) async {
    final ok = await confirmDanger(
      context,
      title: context.t('guardrails.remove'),
      text: '${_ruleTypeName(context, rule['rule_type'] as String? ?? '')} · ${_what(rule)}',
      yes: context.t('guardrails.remove'),
    );
    if (ok) await run(() => _api.delete('/guardrails/${rule['id']}'));
  }

  String _what(Map<String, dynamic> r) {
    final params = jsonMap(r['params']);
    final pattern = r['pattern'] as String? ?? '';
    final lang = Strings.of(context).language;
    final usd = params['usd'];
    if (r['rule_type'] == 'budget_limit' && usd is num && usd > 0) {
      final period = context.t(
        params['period'] == 'month' ? 'guardrails.periods.month' : 'guardrails.periods.lifetime',
      );
      return '≤ ${fmtUsd(usd.toDouble(), lang)} · $period';
    }
    if (r['rule_type'] == 'style_gate') {
      final mode = params['mode'] as String? ?? 'warn';
      final name = switch (mode) {
        'deny' => context.t('guardrails.styleModes.deny'),
        'approval' => context.t('guardrails.styleModes.approval'),
        _ => context.t('guardrails.styleModes.warn'),
      };
      return '$pattern · $name';
    }
    return pattern;
  }

  @override
  Widget build(BuildContext context) {
    final edit = widget.admin.me.isSecurity;
    final lang = Strings.of(context).language;
    final c = context.colors;
    return AdminPage(
      title: context.t('place.guardrails'),
      intro: context.t('guardrails.desc'),
      error: error,
      loading: loading,
      onRefresh: reload,
      children: [
        if (edit) _CreateRule(api: _api, agents: _agents, onCreated: reload),
        if (!loading)
          SheetCard(
            title: context.t('place.guardrails'),
            children: [
              if (_rules.isEmpty) Quiet(context.t('guardrails.noneByDefault')),
              SheetRows([
                for (final r in _rules)
                  SheetLine(
                    key: ValueKey('rule:${r['id']}'),
                    title: _what(r),
                    small: [
                      _ruleTypeName(context, r['rule_type'] as String? ?? ''),
                      r['scope_level'] == 'agent'
                          ? context.t('guardrails.scopeAgent', args: {'name': _agent(r['agent_id'])})
                          : r['scope_level'] as String? ?? '',
                      if (r['enabled'] != true) context.t('guardrails.paused'),
                    ].join(' · '),
                    leading: _Dot(
                      r['enabled'] != true
                          ? c.fill2
                          : (r['rule_type'] as String? ?? '').startsWith('deny')
                          ? c.textDanger
                          : c.textWait,
                    ),
                    trailing: !edit
                        ? null
                        : Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SheetIcon(
                                key: ValueKey('toggle:${r['id']}'),
                                icon: r['enabled'] == true ? _pause : _play,
                                label: context.t(r['enabled'] == true ? 'guardrails.pause' : 'guardrails.activate'),
                                onTap: busy
                                    ? null
                                    : () => run(
                                        () => _api.patch('/guardrails/${r['id']}', {'enabled': r['enabled'] != true}),
                                      ),
                              ),
                              SheetIcon(
                                key: ValueKey('remove:${r['id']}'),
                                icon: AppIcons.delete,
                                label: context.t('guardrails.remove'),
                                onTap: busy ? null : () => _remove(r),
                              ),
                            ],
                          ),
                  ),
              ]),
            ],
          ),
        _Tester(api: _api, agents: _agents),
        if (!loading)
          SheetCard(
            title: context.t('guardrails.recentHits.title'),
            children: [
              SheetHint(context.t('guardrails.recentHits.desc')),
              if (_events.isEmpty) Quiet(context.t('guardrails.recentHits.none')),
              SheetRows([
                for (final e in _events)
                  SheetLine(
                    title: () {
                      final p = jsonMap(e['payload']);
                      return '${p['action'] ?? p['system'] ?? p['pattern'] ?? ''}';
                    }(),
                    small:
                        '${jsonMap(e['payload'])['rule'] ?? 'guardrail'} · ${_agent(e['agent_id'])} · '
                        '${fmtWhen(e['created_at'], lang)}',
                  ),
              ]),
            ],
          ),
      ],
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot(this.color);

  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: 8,
    height: 8,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}

class _CreateRule extends StatefulWidget {
  const _CreateRule({required this.api, required this.agents, required this.onCreated});

  final CoveyApi api;
  final List<Agent> agents;
  final Future<void> Function() onCreated;

  @override
  State<_CreateRule> createState() => _CreateRuleState();
}

class _CreateRuleState extends State<_CreateRule> {
  final _pattern = TextEditingController();
  final _cap = TextEditingController();
  final _words = TextEditingController(text: '60');
  String _type = 'require_approval';
  String _period = 'lifetime';
  String _mode = 'warn';
  String _agent = '';
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _pattern.dispose();
    _cap.dispose();
    _words.dispose();
    super.dispose();
  }

  /// A comma is how half the languages here write the decimal.
  double? get _usd => double.tryParse(_cap.text.trim().replaceAll(',', '.'));

  bool get _ready => _type == 'budget_limit' ? (_usd ?? 0) >= 0.01 : _pattern.text.trim().isNotEmpty;

  Future<void> _create() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final budget = _type == 'budget_limit';
      await widget.api.post('/guardrails', {
        'rule_type': _type,
        'pattern': budget ? '*' : _pattern.text.trim(),
        'scope_level': _agent.isEmpty ? 'global' : 'agent',
        if (_agent.isNotEmpty) 'agent_id': _agent,
        if (budget) 'params': {'usd': _usd, 'period': _period},
        if (_type == 'style_gate') 'params': {'mode': _mode, 'min_words': int.tryParse(_words.text.trim()) ?? 60},
      });
      _pattern.clear();
      _cap.clear();
      await widget.onCreated();
    } on ApiException catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _busy = false);
  }

  Widget _field(String label, Widget child) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: context.type.labelSmall),
        const SizedBox(height: 4),
        child,
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final budget = _type == 'budget_limit';
    final hint = switch (_type) {
      'require_approval' => context.t('guardrails.ruleHints.require_approval'),
      'deny_action' => context.t('guardrails.ruleHints.deny_action'),
      'deny_system' => context.t('guardrails.ruleHints.deny_system'),
      'budget_limit' => context.t('guardrails.ruleHints.budget_limit'),
      _ => context.t('guardrails.ruleHints.style_gate'),
    };
    return SheetCard(
      title: context.t('guardrails.createRule'),
      children: [
        _field(
          context.t('guardrails.ruleType'),
          PickButton(
            menuKey: 'rule-type',
            label: context.t('guardrails.ruleType'),
            value: _type,
            options: [for (final t in _ruleTypes) (t, _ruleTypeName(context, t))],
            onPick: (v) => setState(() => _type = v),
          ),
        ),
        if (budget) ...[
          _field(
            context.t('guardrails.cap'),
            TextField(
              key: const ValueKey('rule-cap'),
              controller: _cap,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              onChanged: (_) => setState(() {}),
              decoration: sheetField(context, '25.00'),
            ),
          ),
          _field(
            context.t('guardrails.period'),
            PickButton(
              menuKey: 'rule-period',
              label: context.t('guardrails.period'),
              value: _period,
              options: [
                ('lifetime', context.t('guardrails.periods.lifetime')),
                ('month', context.t('guardrails.periods.month')),
              ],
              onPick: (v) => setState(() => _period = v),
            ),
          ),
        ] else ...[
          _field(
            context.t('guardrails.pattern'),
            TextField(
              key: const ValueKey('rule-pattern'),
              controller: _pattern,
              autocorrect: false,
              onChanged: (_) => setState(() {}),
              decoration: sheetField(context, 'zammad:reply_external'),
            ),
          ),
          const SizedBox(height: 8),
          SheetHint(context.t('guardrails.suggestions')),
          Wrap(
            spacing: 6,
            children: [
              for (final p in _suggestions)
                ActionChip(
                  label: Text(p, style: const TextStyle(fontFamily: 'Menlo', fontSize: 12)),
                  side: BorderSide.none,
                  backgroundColor: context.colors.fill,
                  onPressed: () => setState(() => _pattern.text = p),
                ),
            ],
          ),
        ],
        if (_type == 'style_gate') ...[
          _field(
            context.t('guardrails.styleMode'),
            PickButton(
              menuKey: 'rule-mode',
              label: context.t('guardrails.styleMode'),
              value: _mode,
              options: [
                ('warn', context.t('guardrails.styleModes.warn')),
                ('deny', context.t('guardrails.styleModes.deny')),
                ('approval', context.t('guardrails.styleModes.approval')),
              ],
              onPick: (v) => setState(() => _mode = v),
            ),
          ),
          _field(
            context.t('guardrails.styleMinWords'),
            TextField(
              key: const ValueKey('rule-words'),
              controller: _words,
              keyboardType: TextInputType.number,
              decoration: sheetField(context, '60'),
            ),
          ),
        ],
        _field(
          context.t('guardrails.scope'),
          PickButton(
            menuKey: 'rule-scope',
            label: context.t('guardrails.scope'),
            value: _agent,
            options: [
              ('', context.t('guardrails.allAgents')),
              for (final a in widget.agents) (a.id, context.t('guardrails.onlyAgent', args: {'name': agentName(a)})),
            ],
            onPick: (v) => setState(() => _agent = v),
          ),
        ),
        const SizedBox(height: 8),
        SheetHint(hint),
        if (_error != null) SheetError(_error!),
        const SizedBox(height: 10),
        FilledButton(
          key: const ValueKey('rule-create'),
          style: FilledButton.styleFrom(minimumSize: const Size(44, 44)),
          onPressed: _busy || !_ready ? null : _create,
          child: Text(context.t('guardrails.createRule')),
        ),
      ],
    );
  }
}

/// Asks how the policy would decide, without running anything.
class _Tester extends StatefulWidget {
  const _Tester({required this.api, required this.agents});

  final CoveyApi api;
  final List<Agent> agents;

  @override
  State<_Tester> createState() => _TesterState();
}

class _TesterState extends State<_Tester> {
  final _subject = TextEditingController();
  String _agent = '';
  Map<String, dynamic>? _verdict;
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _subject.dispose();
    super.dispose();
  }

  Future<void> _test() async {
    if (_busy || _subject.text.trim().isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
      _verdict = null;
    });
    try {
      _verdict = jsonMap(
        await widget.api.post('/guardrails/test', {
          'subject': _subject.text.trim(),
          if (_agent.isNotEmpty) 'agent_id': _agent,
        }),
      );
    } on ApiException catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final v = _verdict;
    final rule = jsonMap(v?['rule']);
    final cap = v?['budget_limit_usd'];
    final decision = v?['decision'] as String? ?? '';
    return SheetCard(
      title: context.t('guardrails.tester.title'),
      children: [
        SheetHint(context.t('guardrails.tester.desc')),
        const SizedBox(height: 8),
        Text(context.t('guardrails.tester.subject'), style: context.type.labelSmall),
        const SizedBox(height: 4),
        TextField(
          key: const ValueKey('test-subject'),
          controller: _subject,
          autocorrect: false,
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _test(),
          decoration: sheetField(context, 'zammad:reply_external'),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            PickButton(
              menuKey: 'test-agent',
              label: context.t('guardrails.tester.asAgent'),
              value: _agent,
              options: [
                ('', context.t('guardrails.tester.noAgentContext')),
                for (final a in widget.agents) (a.id, agentName(a)),
              ],
              onPick: (x) => setState(() => _agent = x),
            ),
            SheetLink(
              key: const ValueKey('test-run'),
              label: context.t('guardrails.tester.test'),
              onTap: _busy || _subject.text.trim().isEmpty ? null : _test,
            ),
          ],
        ),
        if (_error != null) SheetError(_error!),
        if (v != null) ...[
          StatusDot(
            switch (decision) {
              'allow' => context.t('guardrails.decisionLabels.allow'),
              'deny' => context.t('guardrails.decisionLabels.deny'),
              'require_approval' => context.t('guardrails.decisionLabels.require_approval'),
              _ => decision,
            },
            color: decision == 'allow'
                ? c.textSuccess
                : decision == 'deny'
                ? c.textDanger
                : c.textWait,
          ),
          Text('${v['subject'] ?? ''}', style: const TextStyle(fontFamily: 'Menlo', fontSize: 13)),
          SheetHint(
            rule.isEmpty
                ? context.t('guardrails.tester.noRule')
                : context.t(
                    'guardrails.tester.triggeredBy',
                    args: {
                      'type': _ruleTypeName(context, rule['rule_type'] as String? ?? ''),
                      'pattern': rule['pattern'],
                      'scope': rule['scope_level'],
                    },
                  ),
          ),
          if (cap is num && cap > 0)
            SheetHint(context.t('guardrails.tester.budgetCap', args: {'usd': cap.toStringAsFixed(2)})),
        ],
      ],
    );
  }
}
