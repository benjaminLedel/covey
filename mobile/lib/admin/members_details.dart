import 'package:flutter/material.dart';

import '../api_details.dart';
import '../i18n.dart';
import '../icons.dart';
import '../screens/agent_parts.dart';
import '../screens/details_dialog.dart';
import 'kit.dart';
import 'members_parts.dart';

/// The person's own details, which agents fill into forms for them, and what
/// was allowed for good (#962).
class DetailsCard extends StatefulWidget {
  const DetailsCard({super.key, required this.admin, required this.mine, required this.reload});

  final Admin admin;
  final MyDetails mine;
  final Future<void> Function() reload;

  @override
  State<DetailsCard> createState() => _DetailsCardState();
}

class _DetailsCardState extends State<DetailsCard> with Acting {
  late final _text = {for (final f in widget.mine.fields) f: TextEditingController(text: widget.mine.details[f] ?? '')};
  late Map<String, String> _stored = _now;
  bool _saved = false;

  Map<String, String> get _now => {
    for (final MapEntry(:key, :value) in _text.entries)
      if (value.text.trim().isNotEmpty) key: value.text.trim(),
  };

  bool get _changed {
    final now = _now;
    return now.length != _stored.length || now.entries.any((e) => _stored[e.key] != e.value);
  }

  @override
  void dispose() {
    for (final c in _text.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final now = _now;
    final ok = await act(() => widget.admin.api.putMyDetails(now));
    if (ok && mounted) {
      setState(() {
        _stored = now;
        _saved = true;
      });
    }
  }

  Future<void> _withdraw(String id) async {
    if (await act(() => widget.admin.api.withdrawDetails(id))) await widget.reload();
  }

  @override
  Widget build(BuildContext context) => SheetCard(
    title: context.t('details.title'),
    children: [
      SheetHint(context.t('details.desc')),
      for (final MapEntry(:key, :value) in _text.entries)
        DetailInput(field: key, controller: value, onChanged: () => setState(() => _saved = false)),
      if (_saved) Padding(padding: const EdgeInsets.only(top: 8), child: SheetHint(context.t('details.saved'))),
      failureLine,
      MainButton(label: context.t('details.save'), onPressed: busy || !_changed ? null : _save),
      if (widget.mine.consents.isNotEmpty) ...[
        const SizedBox(height: 16),
        Text(context.t('details.allowed'), style: Theme.of(context).textTheme.labelLarge),
        for (final c in widget.mine.consents)
          Row(
            key: ValueKey('consent:${c.id}'),
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(context.t('details.allowedHint', args: {'name': c.agent, 'site': c.site})),
                    SheetHint([for (final f in c.fields) detailLabel(context, f)].join(', ')),
                  ],
                ),
              ),
              SheetIcon(
                icon: AppIcons.delete,
                label: context.t('details.withdraw'),
                onTap: busy ? null : () => _withdraw(c.id),
              ),
            ],
          ),
      ],
    ],
  );
}
