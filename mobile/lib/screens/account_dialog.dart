import 'package:flutter/material.dart';

import '../admin/members_parts.dart';
import '../admin/targets_bits.dart' show openOrSay;
import '../api.dart';
import '../api_connections.dart';
import '../i18n.dart';
import '../theme.dart';

String rightsText(BuildContext context, List<String> caps) => [
  for (final MapEntry(:key, :value) in rightsOf(caps).entries)
    if (value != 'none') '${areaLabel(context, key)}: ${_right(context, value)}',
].join(' · ');

String areaLabel(BuildContext context, String area) => switch (area) {
  'mail' => context.t('connect.mail'),
  'calendar' => context.t('connect.calendar'),
  _ => context.t('connect.files'),
};

String _right(BuildContext context, String right) => switch (right) {
  'read' => context.t('connect.read'),
  'write' => context.t('connect.write'),
  _ => context.t('connect.none'),
};

/// Asks what agents may do in the person's account and goes on to the
/// provider (#985). With an agent it answers that agent: an account that is
/// connected already only has to be shared. true: it was shared here.
Future<bool> showAccountDialog(
  BuildContext context, {
  required CoveyApi api,
  required String provider,
  ({String id, String name})? agent,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (_) => _AccountDialog(api: api, provider: provider, agent: agent),
    ) ??
    false;

class _AccountDialog extends StatefulWidget {
  const _AccountDialog({required this.api, required this.provider, required this.agent});

  final CoveyApi api;
  final String provider;
  final ({String id, String name})? agent;

  @override
  State<_AccountDialog> createState() => _AccountDialogState();
}

class _AccountDialogState extends State<_AccountDialog> {
  Connection? _have;
  bool _loaded = false;
  bool _busy = true;
  bool _change = false;
  String? _error;
  Map<String, String> _rights = {'mail': 'read', 'calendar': 'read', 'files': 'none'};

  @override
  void initState() {
    super.initState();
    _act(() async {
      final mine = await widget.api.myConnections();
      _have = mine.connections.where((c) => c.provider == widget.provider).firstOrNull;
      if (_have case final h?) _rights = rightsOf(h.capabilities);
      _loaded = true;
    });
  }

  Future<void> _act(Future<void> Function() what) async {
    String? error;
    try {
      await what();
    } on ApiException catch (e) {
      error = e.message;
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
    });
  }

  Future<void> _go() async {
    setState(() => _busy = true);
    await _act(() async {
      final url = await widget.api.startConnection(widget.provider, _rights, agentId: widget.agent?.id);
      if (!mounted) return;
      await openOrSay(context, url);
      if (mounted) Navigator.pop(context, false);
    });
  }

  Future<void> _share() async {
    setState(() => _busy = true);
    await _act(() async {
      await widget.api.shareConnection(widget.provider, widget.agent!.id);
      connectionsChanged.value++;
      if (mounted) Navigator.pop(context, true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final small = context.type.bodySmall?.copyWith(color: context.colors.textSecondary);
    final name = providerName(widget.provider);
    final agent = widget.agent;
    final have = _have;
    final share = agent != null && have != null && !have.ended && !_change;
    final ready = !_busy && _loaded;
    return AlertDialog(
      title: Text(context.t('connect.connect', args: {'provider': name})),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (share) ...[
                Text(context.t('connect.shareHint', args: {'email': have.email, 'name': agent.name})),
                const SizedBox(height: 6),
                Text(rightsText(context, have.capabilities), style: small),
              ] else ...[
                for (final area in connectAreas)
                  AdminSelect<String>(
                    key: ValueKey('connect-$area'),
                    label: areaLabel(context, area),
                    value: _rights[area]!,
                    items: [
                      for (final r in ['none', 'read', 'write']) (r, _right(context, r)),
                    ],
                    onChanged: _busy ? null : (v) => setState(() => _rights = {..._rights, area: v}),
                  ),
                if (_rights['mail'] == 'write' || _rights['calendar'] == 'write') ...[
                  const SizedBox(height: 10),
                  Text(context.t('connect.writeHint'), style: small),
                ],
              ],
              const SizedBox(height: 10),
              Text(context.t('connect.rule'), style: small),
              const SizedBox(height: 10),
              Text(context.t('connect.seen'), style: small),
              if (_error case final e?) ...[
                const SizedBox(height: 10),
                Text(e, style: context.type.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(context.t('modal.cancel'))),
        if (share)
          TextButton(
            key: const ValueKey('connect-change'),
            onPressed: ready ? () => setState(() => _change = true) : null,
            child: Text(context.t('connect.change')),
          ),
        TextButton(
          key: const ValueKey('connect-go'),
          onPressed: !ready
              ? null
              : share
              ? _share
              : _rights.values.any((r) => r != 'none')
              ? _go
              : null,
          child: Text(
            share
                ? context.t('connect.share', args: {'name': agent.name})
                : context.t('connect.go', args: {'provider': name}),
          ),
        ),
      ],
    );
  }
}
