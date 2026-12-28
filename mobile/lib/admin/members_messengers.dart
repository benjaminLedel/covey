import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../i18n.dart';
import '../screens/agent_parts.dart';
import 'kit.dart';
import 'members_parts.dart';
import 'targets_bits.dart' show openOrSay;

String messengerName(String channel) => channel == 'telegram' ? 'Telegram' : channel;

/// The person's own link to a messenger (#987): made in the browser, seen,
/// changed and ended here as well.
class MessengersCard extends StatefulWidget {
  const MessengersCard({super.key, required this.admin});

  final Admin admin;

  @override
  State<MessengersCard> createState() => _MessengersCardState();
}

class _MessengersCardState extends State<MessengersCard> with Acting {
  List<Map<String, dynamic>> _mine = const [];
  String? _sure;

  /// Linking happens in the browser: a messenger would outlive the app's key.
  /// Until it is done the card looks whether it is.
  Timer? _look;

  CoveyApi get _api => widget.admin.api;

  @override
  void initState() {
    super.initState();
    _read();
  }

  @override
  void dispose() {
    _look?.cancel();
    super.dispose();
  }

  void _take(Object? list) {
    if (!mounted || list is! List) return;
    setState(() {
      _mine = list.cast<Map<String, dynamic>>();
      if (_mine.every((m) => m['link'] != null)) _look?.cancel();
    });
  }

  Future<void> _read() async {
    try {
      _take(await _api.get('/me/messengers'));
    } on ApiException {
      // An instance from before them has no such page; the card stays away.
    }
  }

  Future<void> _begin() async {
    _look?.cancel();
    // The code is good for ten minutes, and so is waiting for it.
    _look = Timer.periodic(const Duration(seconds: 3), (t) => t.tick > 200 ? t.cancel() : _read());
    await openOrSay(context, _api.base.replace(path: '${_api.base.path}/profile'));
  }

  Future<void> _end(String channel) async {
    if (_sure != channel) return setState(() => _sure = channel);
    await act(() async => _take(await _api.delete('/me/messengers/$channel')));
    if (mounted) setState(() => _sure = null);
  }

  @override
  Widget build(BuildContext context) => _mine.isEmpty
      ? const SizedBox.shrink()
      : SheetCard(
          title: context.t('messenger.title'),
          children: [
            SheetHint(context.t('messenger.desc')),
            for (final m in _mine) ..._channel(context, m),
            failureLine,
          ],
        );

  List<Widget> _channel(BuildContext context, Map<String, dynamic> m) {
    final channel = str(m['channel']), name = messengerName(channel);
    final link = m['link'] as Map<String, dynamic>?;
    return [
      SheetRows([
        SheetLine(
          key: ValueKey('messenger:$channel'),
          title: link == null || str(link['name']).isEmpty ? name : '$name: ${str(link['name'])}',
          small: link != null && m['available'] != true
              ? context.t('messenger.off')
              : link == null
              ? context.t('messenger.inBrowser')
              : null,
        ),
      ]),
      if (link != null)
        AdminSwitch(
          key: ValueKey('everything:$channel'),
          title: context.t('messenger.everything'),
          value: link['everything'] == true,
          onChanged: busy
              ? null
              : (on) => act(() async => _take(await _api.patch('/me/messengers/$channel', {'everything': on}))),
        ),
      SheetLink(
        key: ValueKey('link:$channel'),
        label: link != null
            ? context.t(_sure == channel ? 'team.profil.wirklich' : 'messenger.end')
            : context.t('messenger.connect'),
        danger: _sure == channel,
        onTap: busy ? null : () => link != null ? _end(channel) : _begin(),
      ),
      const SizedBox(height: 8),
      SheetHint(context.t('messenger.stored', args: {'messenger': name})),
    ];
  }
}

/// Whether people of this organisation may write with its agents from a
/// messenger. Not shown while the operator has set none up.
class OrgMessengersCard extends StatefulWidget {
  const OrgMessengersCard({super.key, required this.admin});

  final Admin admin;

  @override
  State<OrgMessengersCard> createState() => _OrgMessengersCardState();
}

class _OrgMessengersCardState extends State<OrgMessengersCard> with Acting {
  Map<String, dynamic>? _org;

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    try {
      final j = await widget.admin.api.get('/org/messengers');
      if (mounted && j is Map<String, dynamic>) setState(() => _org = j);
    } on ApiException {
      // An instance from before them.
    }
  }

  Future<void> _save(List<String> channels, bool approvals) => act(() async {
    final j = await widget.admin.api.put('/org/messengers', {'channels': channels, 'approvals': approvals});
    if (mounted && j is Map<String, dynamic>) setState(() => _org = j);
  });

  @override
  Widget build(BuildContext context) {
    List<String> list(String key) => [...?(_org?[key] as List?)?.whereType<String>()];
    final channels = list('channels'), shown = {...list('offered'), ...channels};
    if (shown.isEmpty) return const SizedBox.shrink();
    final approvals = _org!['approvals'] == true;
    final may = const ['org_admin', 'security'].contains(widget.admin.me.role) && !busy;
    return SheetCard(
      title: context.t('messenger.title'),
      children: [
        SheetHint(context.t('messenger.orgDesc')),
        for (final c in shown)
          AdminSwitch(
            key: ValueKey('allow:$c'),
            title: context.t('messenger.allow', args: {'messenger': messengerName(c)}),
            value: channels.contains(c),
            onChanged: may
                ? (on) => _save(on ? [...channels, c] : [...channels.where((x) => x != c)], approvals)
                : null,
          ),
        AdminSwitch(
          key: const ValueKey('messenger:approvals'),
          title: context.t('messenger.approvals'),
          value: approvals,
          onChanged: may && channels.isNotEmpty ? (on) => _save(channels, on) : null,
        ),
        SheetHint(context.t('messenger.approvalsHint')),
        failureLine,
      ],
    );
  }
}
