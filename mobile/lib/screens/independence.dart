import 'package:flutter/material.dart';

import '../api.dart';
import '../i18n.dart';
import '../models.dart';
import '../theme.dart';
import 'agent_parts.dart';

/// How much the agent decides by itself before it asks (#1060).
class IndependenceCard extends StatefulWidget {
  const IndependenceCard({
    super.key,
    required this.api,
    required this.agent,
    required this.may,
    required this.onChanged,
  });

  final CoveyApi api;
  final AgentDetail agent;
  final bool may;
  final Future<void> Function() onChanged;

  @override
  State<IndependenceCard> createState() => _IndependenceCardState();
}

class _IndependenceCardState extends State<IndependenceCard> {
  late int _at = _stored;
  bool _saving = false;
  String? _error;

  int get _stored => independenceLevels.indexOf(widget.agent.independence ?? '').clamp(0, 3);

  @override
  void didUpdateWidget(IndependenceCard old) {
    super.didUpdateWidget(old);
    if (old.agent.id != widget.agent.id || old.agent.independence != widget.agent.independence) _at = _stored;
  }

  Future<void> _save(int to) async {
    if (to == _stored) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.api.patch('/agents/${widget.agent.id}/independence', {'independence': independenceLevels[to]});
      await widget.onChanged();
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _at = _stored;
        });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final names = [
      context.t('team.profil.selbstStufe0'),
      context.t('team.profil.selbstStufe1'),
      context.t('team.profil.selbstStufe2'),
      context.t('team.profil.selbstStufe3'),
    ];
    final name = {'name': widget.agent.displayName};
    final texts = [
      context.t('team.profil.selbstText0', args: name),
      context.t('team.profil.selbstText1', args: name),
      context.t('team.profil.selbstText2', args: name),
      context.t('team.profil.selbstText3', args: name),
    ];
    final asked = widget.agent.asked;
    return SheetCard(
      title: context.t('team.profil.selbst'),
      children: [
        Text(names[_at], style: context.type.labelLarge?.copyWith(color: c.textPrimary)),
        Slider(
          key: const ValueKey('independence'),
          value: _at.toDouble(),
          max: 3,
          divisions: 3,
          label: names[_at],
          semanticFormatterCallback: (v) => names[v.round()],
          onChanged: widget.may && !_saving ? (v) => setState(() => _at = v.round()) : null,
          onChangeEnd: (v) => _save(v.round()),
        ),
        SheetHint(texts[_at]),
        const SizedBox(height: 6),
        SheetHint(
          [
            context.t('team.profil.selbstGrenzen'),
            if (asked != null) context.t('team.profil.selbstGefragt', args: {'n': asked}),
          ].join(' '),
        ),
        if (_error case final why?) SheetError(why),
      ],
    );
  }
}
