import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../i18n.dart';
import '../icons.dart';
import '../models.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import '../ui.dart';
import 'costs_common.dart';
import 'kit.dart';

/// What went over the wire (web/src/pages/Requests.tsx).
class RequestsPage extends StatefulWidget {
  const RequestsPage(this.admin, {super.key});

  final Admin admin;

  @override
  State<RequestsPage> createState() => _RequestsPageState();
}

/// Error and server failure red, a refusal orange, the rest quiet green.
Color _tone(BuildContext context, Map<String, dynamic> e) {
  final status = jsonInt(e['status']);
  if (status == 0 || status >= 500) return context.colors.textDanger;
  if (status >= 400) return context.colors.textWait;
  return context.colors.textSuccess;
}

String _status(BuildContext context, Map<String, dynamic> e) =>
    jsonInt(e['status']) == 0 ? context.t('requests.noStatus') : '${e['status']}';

/// The path where it is the interesting part; the whole address is in the
/// detail.
String _short(String url) {
  final u = Uri.tryParse(url);
  if (u == null || !u.hasScheme) return url;
  return u.hasQuery ? '${u.path}?${u.query}' : u.path;
}

class _RequestsPageState extends State<RequestsPage> with AdminReads, AdminPolls {
  String _direction = '';
  String _system = '';
  String _agent = '';
  String _query = '';
  bool _errors = false;
  int _asked = 0;
  Timer? _typing;

  Map<String, dynamic> _page = const {};
  List<Agent> _agents = const [];

  CoveyApi get _api => widget.admin.api;

  @override
  Duration get every => const Duration(seconds: 10);

  @override
  void dispose() {
    _typing?.cancel();
    super.dispose();
  }

  @override
  Future<void> read() async {
    final asked = ++_asked;
    final params = Uri(
      queryParameters: {
        'limit': '150',
        if (_direction.isNotEmpty) 'direction': _direction,
        if (_system.isNotEmpty) 'system': _system,
        if (_agent.isNotEmpty) 'agent_id': _agent,
        if (_errors) 'only_errors': 'true',
        if (_query.trim().isNotEmpty) 'q': _query.trim(),
      },
    ).query;
    final page = jsonMap(await _api.get('/platform/requests?$params'));
    final agents = await _api.agents();
    if (asked != _asked || !mounted) return;
    setState(() {
      _page = page;
      _agents = agents;
    });
  }

  void _filter(VoidCallback change) {
    setState(change);
    reload();
  }

  Future<void> _clear() async {
    final ok = await confirmDanger(
      context,
      title: context.t('requests.clearTitle'),
      text: context.t('requests.clearBody'),
      yes: context.t('requests.clear'),
    );
    if (ok) await run(() => _api.delete('/platform/requests'));
  }

  @override
  Widget build(BuildContext context) {
    final enabled = _page['enabled'] == true;
    final known = _page.containsKey('enabled');
    final rows = jsonList(_page['entries']);
    final lang = Strings.of(context).language;
    final systems = [
      if (_page['systems'] case final List s)
        for (final v in s) '$v',
    ];
    final dropped = jsonInt(_page['dropped']);
    return AdminPage(
      title: context.t('requests.title'),
      intro: context.t('requests.intro'),
      width: 860,
      error: error,
      loading: loading,
      onRefresh: reload,
      actions: [
        if (enabled && widget.admin.me.isSecurity)
          SheetIcon(
            key: const ValueKey('requests-clear'),
            icon: AppIcons.delete,
            label: context.t('requests.clear'),
            onTap: busy ? null : _clear,
          ),
      ],
      children: [
        if (known && !enabled)
          SheetCard(title: context.t('requests.disabled'), children: [SheetHint(context.t('requests.disabledHint'))]),
        if (enabled) ...[
          const SizedBox(height: 8),
          SearchField(
            hint: context.t('requests.searchPlaceholder'),
            onChanged: (v) {
              _query = v;
              _typing?.cancel();
              _typing = Timer(const Duration(milliseconds: 350), reload);
            },
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              PickButton(
                menuKey: 'req-direction',
                label: context.t('requests.filterDirection'),
                value: _direction,
                options: [
                  ('', context.t('requests.allDirections')),
                  ('in', context.t('requests.dirIn')),
                  ('out', context.t('requests.dirOut')),
                ],
                onPick: (v) => _filter(() => _direction = v),
              ),
              PickButton(
                menuKey: 'req-system',
                label: context.t('requests.filterSystem'),
                value: _system,
                options: [('', context.t('requests.allSystems')), for (final s in systems) (s, s)],
                onPick: (v) => _filter(() => _system = v),
              ),
              PickButton(
                menuKey: 'req-agent',
                label: context.t('requests.filterAgent'),
                value: _agent,
                options: [('', context.t('requests.allAgents')), for (final a in _agents) (a.id, agentName(a))],
                onPick: (v) => _filter(() => _agent = v),
              ),
              SwitchLine(
                key: const ValueKey('req-errors'),
                label: context.t('requests.onlyErrors'),
                value: _errors,
                onChanged: (v) => _filter(() => _errors = v),
              ),
            ],
          ),
          SheetHint(
            [
              context.t('requests.count', count: rows.length),
              context.t('requests.retention', args: {'hours': _page['retention_hours']}),
              if (_page['bodies'] != true) context.t('requests.bodiesOff'),
              if (dropped > 0) context.t('requests.dropped', count: dropped),
            ].join(' · '),
          ),
          SheetCard(
            title: context.t('requests.colRequest'),
            children: [
              if (rows.isEmpty) Quiet(context.t('requests.empty')),
              SheetRows([
                for (final e in rows)
                  SheetLine(
                    key: ValueKey('request:${e['id']}'),
                    title: '${e['method'] ?? ''} ${_short(e['url'] as String? ?? '')}',
                    small: [
                      '${e['direction'] == 'in' ? '⇢' : '⇠'} '
                          '${context.t(e['direction'] == 'in' ? 'requests.dirInShort' : 'requests.dirOutShort')}',
                      (e['system'] as String? ?? '').isEmpty ? '—' : e['system'] as String,
                      (e['agent_slug'] as String? ?? '').isEmpty ? '—' : e['agent_slug'] as String,
                      fmtWhen(e['created_at'], lang, seconds: true),
                      '${jsonInt(e['duration_ms'])} ms',
                    ].join(' · '),
                    trailing: StatusDot(_status(context, e), color: _tone(context, e)),
                    onTap: () => openAdminPage<void>(context, _DetailPage(_api, jsonInt(e['id']))),
                  ),
              ]),
            ],
          ),
        ],
      ],
    );
  }
}

/// One entry with its bodies, which are only fetched here.
class _DetailPage extends StatefulWidget {
  const _DetailPage(this.api, this.id);

  final CoveyApi api;
  final int id;

  @override
  State<_DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<_DetailPage> with AdminReads {
  Map<String, dynamic>? _entry;

  @override
  Future<void> read() async {
    final e = jsonMap(await widget.api.get('/platform/requests/${widget.id}'));
    if (mounted) setState(() => _entry = e);
  }

  @override
  Widget build(BuildContext context) {
    final e = _entry;
    final lang = Strings.of(context).language;
    Widget field(String label, String value, {bool danger = false}) => Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: context.type.labelSmall),
          SelectableText(
            value,
            style: context.type.bodySmall?.copyWith(
              fontFamily: 'Menlo',
              color: danger ? context.colors.textDanger : context.colors.textPrimary,
            ),
          ),
        ],
      ),
    );
    Widget body(String label, Object? text) => Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: context.type.labelSmall),
          SheetCode(
            text is String && text.isNotEmpty
                ? text
                : context.t(e?['bodies_shown'] == false ? 'requests.bodiesOff' : 'requests.noBody'),
          ),
        ],
      ),
    );
    return AdminPage(
      title: context.t('requests.detailTitle'),
      error: error,
      loading: loading,
      onRefresh: reload,
      children: [
        if (e != null) ...[
          field(context.t('requests.colTime'), fmtWhen(e['created_at'], lang, seconds: true)),
          field(context.t('requests.colRequest'), '${e['method'] ?? ''} ${e['url'] ?? ''}'),
          field(
            context.t('requests.colStatus'),
            '${_status(context, e)} · ${jsonInt(e['duration_ms'])} ms · ${jsonInt(e['resp_bytes'])} B',
          ),
          if ((e['agent_slug'] as String? ?? '').isNotEmpty)
            field(context.t('requests.colAgent'), e['agent_slug'] as String),
          if ((e['remote'] as String? ?? '').isNotEmpty) field(context.t('requests.remote'), e['remote'] as String),
          if ((e['error'] as String? ?? '').isNotEmpty)
            field(context.t('requests.error'), e['error'] as String, danger: true),
          body(context.t('requests.reqBody'), e['req_body']),
          body(context.t('requests.respBody'), e['resp_body']),
          const SizedBox(height: 8),
          SheetHint(context.t('requests.redactHint')),
        ],
      ],
    );
  }
}
