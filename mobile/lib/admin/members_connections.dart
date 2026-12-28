import 'package:flutter/material.dart';

import '../api.dart';
import '../api_connections.dart';
import '../i18n.dart';
import '../models.dart';
import '../screens/account_dialog.dart';
import '../screens/agent_parts.dart';
import 'kit.dart';
import 'members_parts.dart';
import 'targets_bits.dart' show openOrSay;

/// The person's own Google and Microsoft accounts, and which agents work in
/// them (#985).
class ConnectionsCard extends StatefulWidget {
  const ConnectionsCard({super.key, required this.admin});

  final Admin admin;

  @override
  State<ConnectionsCard> createState() => _ConnectionsCardState();
}

class _ConnectionsCardState extends State<ConnectionsCard> with Acting {
  MyConnections? _mine;
  List<Agent> _agents = const [];
  String? _sure;

  /// Disconnected here, still listed at the provider.
  ({String provider, String email, bool ended})? _gone;

  CoveyApi get _api => widget.admin.api;

  @override
  void initState() {
    super.initState();
    connectionsChanged.addListener(_read);
    _read();
  }

  @override
  void dispose() {
    connectionsChanged.removeListener(_read);
    super.dispose();
  }

  Future<void> _read() async {
    try {
      final mine = await _api.myConnections();
      final agents = mine.connections.isEmpty ? const <Agent>[] : await _api.agents();
      if (!mounted) return;
      setState(() {
        _mine = mine;
        _agents = agents;
      });
    } on ApiException {
      // An instance from before them has no such page; the card stays away.
    }
  }

  Future<void> _set(String provider, String agent, bool on) async {
    await act(() => on ? _api.shareConnection(provider, agent) : _api.unshareConnection(provider, agent));
    await _read();
  }

  Future<void> _end(Connection c) async {
    if (_sure != c.provider) return setState(() => _sure = c.provider);
    final ok = await act(() async {
      _gone = (provider: c.provider, email: c.email, ended: await _api.endConnection(c.provider));
    });
    if (mounted) setState(() => _sure = null);
    if (ok) await _read();
  }

  @override
  Widget build(BuildContext context) {
    final mine = _mine;
    if (mine == null || (mine.offered.isEmpty && mine.connections.isEmpty)) return const SizedBox.shrink();
    final providers = {for (final c in mine.connections) c.provider, ...mine.offered}.toList()..sort();
    return SheetCard(
      title: context.t('connect.title'),
      children: [
        SheetHint(context.t('connect.desc')),
        for (final p in providers)
          ..._provider(
            context,
            p,
            mine.offered.contains(p),
            mine.connections.where((c) => c.provider == p).firstOrNull,
          ),
        failureLine,
        if (mine.connections.isNotEmpty) ...[
          const SizedBox(height: 10),
          SheetHint(context.t('connect.rule')),
          const SizedBox(height: 6),
          SheetHint(context.t('connect.seen')),
        ],
      ],
    );
  }

  List<Widget> _provider(BuildContext context, String p, bool offered, Connection? c) {
    final name = providerName(p);
    final here = {for (final a in _agents) a.id};
    final gone = _gone;
    return [
      SheetRows([
        SheetLine(
          key: ValueKey('connection:$p'),
          title: c == null ? name : '$name · ${c.email}',
          small: c == null
              ? null
              : c.ended
              ? context.t('connect.ended')
              : rightsText(context, c.capabilities),
        ),
      ]),
      Wrap(
        spacing: 16,
        runSpacing: 8,
        children: [
          if (offered)
            SheetLink(
              key: ValueKey('connect:$p'),
              label: c == null
                  ? context.t('connect.button')
                  : c.ended
                  ? context.t('connect.again')
                  : context.t('connect.change'),
              onTap: () => showAccountDialog(context, api: _api, provider: p),
            ),
          if (c != null)
            SheetLink(
              key: ValueKey('disconnect:$p'),
              label: _sure == p ? context.t('team.profil.wirklich') : context.t('connect.end'),
              danger: _sure == p,
              onTap: busy ? null : () => _end(c),
            ),
        ],
      ),
      if (c != null) ...[
        const SizedBox(height: 10),
        SheetHint(c.agents.isEmpty ? context.t('connect.noAgents') : context.t('connect.agents')),
        for (final (id, label) in [
          for (final a in _agents) (a.id, a.displayName),
          for (final a in c.agents)
            if (!here.contains(a.id)) (a.id, '${a.name} (${a.org})'),
        ])
          AdminSwitch(
            key: ValueKey('share:$p:$id'),
            title: label,
            value: c.agents.any((a) => a.id == id),
            onChanged: busy ? null : (on) => _set(p, id, on),
          ),
      ] else if (gone != null && gone.provider == p) ...[
        const SizedBox(height: 8),
        SheetHint(
          gone.ended
              ? context.t('connect.gone', args: {'provider': name})
              : context.t('connect.goneHere', args: {'provider': name}),
        ),
        if (!gone.ended)
          SheetLink(label: context.t('connect.goneLink'), onTap: () => openOrSay(context, providerApps(p, gone.email))),
      ],
    ];
  }
}
