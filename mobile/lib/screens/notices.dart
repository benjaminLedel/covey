import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../api.dart';
import '../api_connections.dart';
import '../api_notices.dart';
import '../i18n.dart';
import '../icons.dart';
import '../theme.dart';
import 'account_dialog.dart';
import 'agent_parts.dart';

String _source(BuildContext context, String source) => switch (source) {
  'mail' => context.t('notices.mail'),
  'calendar' => context.t('notices.calendar'),
  'conversation' => context.t('notices.conversation'),
  _ => context.t('notices.work'),
};

String _kind(BuildContext context, String kind) => switch (kind) {
  'reply' => context.t('notices.kindReply'),
  'appointment' => context.t('notices.kindAppointment'),
  'unfinished' => context.t('notices.kindUnfinished'),
  _ => context.t('notices.kindOther'),
};

/// What an agent looks at by itself for the person signed in (#986): switched
/// on, changed, and what they do not want to hear about taken back.
class NoticesCard extends StatefulWidget {
  const NoticesCard({
    super.key,
    required this.api,
    required this.agentId,
    required this.name,
    required this.value,
    required this.onChanged,
  });

  final CoveyApi api;
  final String agentId, name;
  final AgentNotices value;
  final ValueChanged<AgentNotices> onChanged;

  @override
  State<NoticesCard> createState() => _NoticesCardState();
}

class _NoticesCardState extends State<NoticesCard> {
  List<String> _offered = const [];
  bool _busy = false;

  /// What is watched and cannot be seen without an account of the person.
  bool get _blind {
    final v = widget.value;
    return v.on && ((v.lookAt.contains('mail') && !v.mail) || (v.lookAt.contains('calendar') && !v.calendar));
  }

  @override
  void initState() {
    super.initState();
    connectionsChanged.addListener(_reload);
    if (_blind) _askOffered();
  }

  @override
  void didUpdateWidget(NoticesCard old) {
    super.didUpdateWidget(old);
    if (_blind && _offered.isEmpty) _askOffered();
  }

  @override
  void dispose() {
    connectionsChanged.removeListener(_reload);
    super.dispose();
  }

  Future<void> _askOffered() async {
    try {
      final c = await widget.api.myConnections();
      if (mounted) setState(() => _offered = c.offered);
    } on Exception catch (_) {
      // Then the card says nothing about accounts.
    }
  }

  void _reload() => _do(() => widget.api.notices(widget.agentId));

  Future<void> _do(Future<AgentNotices> Function() what) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final v = await what();
      if (mounted) widget.onChanged(v);
    } on ApiException catch (e) {
      if (mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(e.message)));
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _change() async {
    final v = await showDialog<AgentNotices>(
      context: context,
      builder: (_) => _NoticesDialog(api: widget.api, agentId: widget.agentId, name: widget.name, value: widget.value),
    );
    if (v != null && mounted) widget.onChanged(v);
  }

  void _off() {
    final v = widget.value;
    _do(
      () => widget.api.putNotices(
        widget.agentId,
        on: false,
        lookAt: v.lookAt,
        begins: v.begins,
        quietFrom: v.quietFrom,
        quietUntil: v.quietUntil,
        perDay: v.perDay,
      ),
    );
  }

  Future<void> _connect(String provider) async {
    final shared = await showAccountDialog(
      context,
      api: widget.api,
      provider: provider,
      agent: (id: widget.agentId, name: widget.name),
    );
    if (shared && mounted) _reload();
  }

  @override
  Widget build(BuildContext context) {
    final v = widget.value;
    final name = {'name': widget.name};
    final language = Strings.of(context).language;
    final why = switch (v.error) {
      'no_model' => context.t('notices.errNoModel', args: name),
      'budget' => context.t('notices.errBudget', args: name),
      'refused' => context.t('notices.errRefused', args: name),
      'failed' => context.t('notices.errFailed', args: name),
      _ => '',
    };
    Widget head(String text) => Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Text(
        text,
        style: context.type.bodyMedium?.copyWith(fontWeight: FontWeight.w600, color: context.colors.textPrimary),
      ),
    );
    return SheetCard(
      title: context.t('notices.title'),
      action: SheetIcon(
        key: const ValueKey('notices-change'),
        icon: v.on ? AppIcons.edit : AppIcons.add,
        label: v.on ? context.t('notices.change') : context.t('notices.turnOn'),
        onTap: _change,
      ),
      children: [
        if (!v.on)
          SheetHint(context.t('notices.off', args: name))
        else
          SheetRows([
            SheetLine(
              key: const ValueKey('notices'),
              title: context.t(
                'notices.sums',
                args: {
                  'list': [
                    for (final s in noticeSources)
                      if (v.lookAt.contains(s)) _source(context, s),
                  ].join(' · '),
                },
              ),
              small: [
                v.quietFrom == v.quietUntil
                    ? context.t('notices.sumNoQuiet', args: {'n': v.perDay})
                    : context.t('notices.sumQuiet', args: {'from': v.quietFrom, 'until': v.quietUntil, 'n': v.perDay}),
                if (why.isNotEmpty) why,
              ].join('\n'),
              onTap: _change,
              trailing: TextButton(
                key: const ValueKey('notices-off'),
                onPressed: _busy ? null : _off,
                child: Text(context.t('notices.turnOff')),
              ),
            ),
          ]),
        if (_blind) ...[
          const SizedBox(height: 8),
          SheetHint(context.t('notices.needAccount', args: name)),
          Wrap(
            spacing: 8,
            children: [
              for (final p in _offered)
                TextButton(
                  key: ValueKey('notices-connect-$p'),
                  onPressed: () => _connect(p),
                  child: Text(providerName(p)),
                ),
            ],
          ),
        ],
        if (v.lately.isNotEmpty) ...[
          head(context.t('notices.lately')),
          SheetRows([
            for (final n in v.lately.take(5))
              SheetLine(
                title: n.about,
                small: [
                  n.begun ? context.t('notices.begun') : context.t('notices.said'),
                  if (n.at case final at?) DateFormat.MMMd(language).format(at),
                ].join(' · '),
              ),
          ]),
        ],
        if (v.muted.isNotEmpty) ...[
          head(context.t('notices.muted')),
          SheetRows([
            for (final m in v.muted)
              SheetLine(
                title: m.about,
                trailing: TextButton(
                  key: ValueKey('unmute-${m.id}'),
                  onPressed: _busy ? null : () => _do(() => widget.api.unmuteNotice(widget.agentId, m.id)),
                  child: Text(context.t('notices.unmute')),
                ),
              ),
          ]),
        ],
      ],
    );
  }
}

class _NoticesDialog extends StatefulWidget {
  const _NoticesDialog({required this.api, required this.agentId, required this.name, required this.value});

  final CoveyApi api;
  final String agentId, name;
  final AgentNotices value;

  @override
  State<_NoticesDialog> createState() => _NoticesDialogState();
}

class _NoticesDialogState extends State<_NoticesDialog> {
  late final _lookAt = {...widget.value.lookAt};
  late final _begins = {...widget.value.begins};
  late int _from = widget.value.quietFrom, _until = widget.value.quietUntil, _perDay = widget.value.perDay;
  bool _busy = false;
  String? _error;

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final v = await widget.api.putNotices(
        widget.agentId,
        on: true,
        lookAt: noticeSources.where(_lookAt.contains),
        begins: noticeKinds.where(_begins.contains),
        quietFrom: _from,
        quietUntil: _until,
        perDay: _perDay,
      );
      if (mounted) Navigator.pop(context, v);
      return;
    } on ApiException catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _busy = false);
  }

  Widget _choice(String key, String label, Set<String> of, String value) => CheckboxListTile(
    key: ValueKey('notices-$key-$value'),
    value: of.contains(value),
    onChanged: (on) => setState(() => on ?? false ? of.add(value) : of.remove(value)),
    title: Text(label, style: context.type.bodyMedium),
    controlAffinity: ListTileControlAffinity.leading,
    contentPadding: EdgeInsets.zero,
    dense: true,
  );

  Widget _number(
    String key,
    String label,
    int value,
    Iterable<int> all,
    String Function(int) text,
    ValueChanged<int> set,
  ) => DropdownButtonFormField<int>(
    key: ValueKey('notices-$key'),
    initialValue: value,
    isExpanded: true,
    decoration: InputDecoration(labelText: label),
    items: [for (final n in all) DropdownMenuItem(value: n, child: Text(text(n)))],
    onChanged: (n) => n == null ? null : setState(() => set(n)),
  );

  @override
  Widget build(BuildContext context) {
    final small = context.type.bodySmall?.copyWith(color: context.colors.textSecondary);
    final strong = context.type.bodyMedium?.copyWith(fontWeight: FontWeight.w600);
    final name = {'name': widget.name};
    final hours = List.generate(24, (h) => h);
    String clock(int h) => '${'$h'.padLeft(2, '0')}:00';
    return AlertDialog(
      title: Text(context.t('notices.title')),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(context.t('notices.lookAt', args: name), style: strong),
              for (final s in noticeSources) _choice('look', _source(context, s), _lookAt, s),
              const SizedBox(height: 12),
              Text(context.t('notices.begins', args: name), style: strong),
              for (final k in noticeKinds) _choice('begin', _kind(context, k), _begins, k),
              Text(context.t('notices.beginsHint', args: name), style: small),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: _number('from', context.t('notices.quietFrom'), _from, hours, clock, (n) => _from = n),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _number('until', context.t('notices.quietUntil'), _until, hours, clock, (n) => _until = n),
                  ),
                ],
              ),
              if (_from == _until) ...[const SizedBox(height: 6), Text(context.t('notices.quietNone'), style: small)],
              const SizedBox(height: 12),
              _number(
                'per-day',
                context.t('notices.perDay'),
                _perDay,
                List.generate(10, (i) => i + 1),
                (n) => '$n',
                (n) => _perDay = n,
              ),
              const SizedBox(height: 8),
              Text(context.t('notices.together'), style: small),
              const SizedBox(height: 8),
              Text(context.t('notices.cost', args: name), style: small),
              if (_error case final e?) ...[
                const SizedBox(height: 8),
                Text(e, style: context.type.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(context.t('modal.cancel'))),
        TextButton(
          key: const ValueKey('notices-save'),
          onPressed: _busy || _lookAt.isEmpty ? null : _save,
          child: Text(widget.value.on ? context.t('team.profil.speichern') : context.t('notices.turnOn')),
        ),
      ],
    );
  }
}

/// Under a message the agent wrote unasked: nothing more about this.
class MuteNotices extends StatefulWidget {
  const MuteNotices({super.key, required this.api, required this.agentId, required this.name, required this.notices});

  final CoveyApi api;
  final String agentId, name;
  final List<NoticeRef> notices;

  @override
  State<MuteNotices> createState() => _MuteNoticesState();
}

class _MuteNoticesState extends State<MuteNotices> {
  final _gone = <String>{};
  bool _busy = false;

  Future<void> _mute(NoticeRef n) async {
    setState(() => _busy = true);
    try {
      await widget.api.muteNotice(widget.agentId, n.id);
      _gone.add(n.id);
    } on ApiException catch (e) {
      if (mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(e.message)));
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final style = context.type.bodySmall?.copyWith(color: context.colors.textSecondary);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final n in widget.notices)
          if (!_gone.contains(n.id))
            TextButton(
              key: ValueKey('mute-${n.id}'),
              onPressed: _busy ? null : () => _mute(n),
              style: TextButton.styleFrom(padding: EdgeInsets.zero, alignment: Alignment.centerLeft, textStyle: style),
              child: Text(
                widget.notices.length > 1
                    ? context.t('notices.muteAbout', args: {'about': n.about})
                    : context.t('notices.mute'),
                semanticsLabel: context.t('notices.muteAbout', args: {'about': n.about}),
              ),
            ),
        if (_gone.isNotEmpty) Text(context.t('notices.mutedNow', args: {'name': widget.name}), style: style),
      ],
    );
  }
}
