import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../chat_files.dart';
import '../i18n.dart';
import '../icons.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import '../ui.dart';
import 'costs_common.dart';
import 'kit.dart';

/// What people did on the platform, and every conversation of the
/// organisation (web/src/pages/Audit.tsx, AuditGespraeche.tsx).
class AuditPage extends StatefulWidget {
  const AuditPage(this.admin, {super.key});

  final Admin admin;

  @override
  State<AuditPage> createState() => _AuditPageState();
}

enum AuditView { actions, conversations }

/// One conversation or shared thread, as the audit reads it.
typedef _Talk = ({String path, String id, String name, String kind, int messages, Object? last});

class _AuditPageState extends State<AuditPage> with AdminReads, AdminPolls {
  AuditView _view = AuditView.actions;
  String _search = '';
  bool _rejected = false;
  List<Map<String, dynamic>> _entries = const [];

  /// Null while the server has not said that this person may read them.
  List<_Talk>? _talks;

  CoveyApi get _api => widget.admin.api;

  @override
  Duration get every => const Duration(seconds: 15);

  @override
  Future<void> read() async {
    final entries = jsonList(await _api.get('/audit?limit=300'));
    // Org admin and auditor only; for security there is no second tab.
    List<_Talk>? talks;
    if (const {'org_admin', 'auditor'}.contains(widget.admin.me.role)) {
      try {
        talks = _parse(jsonMap(await _api.get('/audit/conversations')));
      } on ApiException catch (e) {
        if (e.status != 403 && e.status != 404) rethrow;
      }
    }
    if (!mounted) return;
    setState(() {
      _entries = entries;
      _talks = talks;
    });
  }

  List<_Talk> _parse(Map<String, dynamic> data) => [
    for (final c in jsonList(data['conversations']))
      (
        path: '/audit/conversations/${c['id']}',
        id: '${c['id']}',
        name: c['kind'] == 'group'
            ? c['title'] as String? ?? '…'
            : jsonList(c['members']).map((m) => '${m['name'] ?? ''}').join(' · '),
        kind: c['kind'] == 'group' ? 'group' : 'direct',
        messages: jsonInt(c['messages']),
        last: c['last_message_at'],
      ),
    for (final l in jsonList(data['legacy']))
      (
        path: '/audit/legacy-threads/${l['agent_id']}',
        id: '${l['agent_id']}',
        name: (l['agent_name'] as String? ?? '').isEmpty ? '${l['agent_id']}' : l['agent_name'] as String,
        kind: 'legacy',
        messages: jsonInt(l['messages']),
        last: l['last_at'],
      ),
  ];

  List<Map<String, dynamic>> get _shown {
    final q = _search.trim().toLowerCase();
    return [
      for (final e in _entries)
        if (!_rejected || jsonInt(e['status']) >= 400)
          if (q.isEmpty || '${e['path']} ${e['actor_email']} ${e['method']}'.toLowerCase().contains(q)) e,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final talks = _talks;
    final view = talks == null ? AuditView.actions : _view;
    return AdminPage(
      title: context.t('audit.title'),
      intro: context.t(view == AuditView.actions ? 'audit.lead' : 'audit.convLead'),
      width: 860,
      error: error,
      loading: loading,
      onRefresh: reload,
      children: [
        if (talks != null)
          CapsuleTabs<AuditView>(
            name: 'audit-view',
            selected: view,
            onSelect: (v) => setState(() => _view = v),
            tabs: [
              (AuditView.actions, context.t('audit.tabActions')),
              (AuditView.conversations, context.t('audit.tabConversations')),
            ],
          ),
        // Nothing is counted before the answer: "0 entries" would read as
        // "nothing happened".
        if (!loading)
          if (view == AuditView.actions) ..._actions(context) else _conversations(context, talks!),
      ],
    );
  }

  List<Widget> _actions(BuildContext context) {
    final shown = _shown;
    final lang = Strings.of(context).language;
    final c = context.colors;
    return [
      const SizedBox(height: 8),
      SearchField(hint: context.t('audit.searchPlaceholder'), onChanged: (v) => setState(() => _search = v)),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: SwitchLine(
          key: const ValueKey('audit-rejected'),
          label: context.t('audit.onlyRejected'),
          value: _rejected,
          onChanged: (v) => setState(() => _rejected = v),
        ),
      ),
      SheetCard(
        title: context.t('audit.count', count: shown.length),
        children: [
          if (shown.isEmpty && error == null) Quiet(context.t('audit.empty')),
          SheetRows([
            for (final e in shown)
              SheetLine(
                title: '${e['method'] ?? ''} ${(e['path'] as String? ?? '').replaceFirst('/api/v1', '')}',
                small:
                    '${fmtWhen(e['created_at'], lang, seconds: true)} · ${e['actor_email'] ?? ''} · '
                    '${e['actor_role'] ?? ''}',
                trailing: StatusDot(
                  '${e['status'] ?? ''}',
                  color: jsonInt(e['status']) >= 400 ? c.textDanger : c.fill2,
                ),
              ),
          ]),
        ],
      ),
    ];
  }

  Widget _conversations(BuildContext context, List<_Talk> talks) {
    final lang = Strings.of(context).language;
    return SheetCard(
      title: context.t('audit.tabConversations'),
      children: [
        if (talks.isEmpty) Quiet(context.t('audit.convEmpty')),
        SheetRows([
          for (final t in talks)
            SheetLine(
              key: ValueKey('talk:${t.id}'),
              title: t.name,
              small: [
                switch (t.kind) {
                  'group' => context.t('audit.group'),
                  'direct' => context.t('audit.direct'),
                  _ => context.t('audit.legacy'),
                },
                '${context.t('audit.colMessages')}: ${t.messages}',
                fmtWhen(t.last, lang),
              ].join(' · '),
              trailing: _Export(api: _api, talk: t),
              onTap: () => openAdminPage<void>(context, _ReadPage(_api, t)),
            ),
        ]),
      ],
    );
  }
}

/// The server's file of a conversation, handed to the system's save dialog.
class _Export extends StatelessWidget {
  const _Export({required this.api, required this.talk});

  final CoveyApi api;
  final _Talk talk;

  Future<void> _save(BuildContext context, String format) async {
    final messenger = ScaffoldMessenger.of(context);
    final t = Strings.of(context).t;
    try {
      final bytes = await api.largeBytes('${talk.path}?format=$format');
      final where = await saveFile(
        fileName: '${talk.kind == 'legacy' ? 'shared-thread' : 'conversation'}-${talk.id}.$format',
        bytes: bytes,
        mimeType: format == 'csv' ? 'text/csv' : 'application/json',
      );
      if (where != null) messenger.showSnackBar(SnackBar(content: Text(t('mobile.gespeichert'))));
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(t('mobile.fehler', args: {'error': e.message}))));
    } on PlatformException {
      messenger.showSnackBar(SnackBar(content: Text(t('mobile.nichtGespeichert'))));
    }
  }

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
    key: ValueKey('export:${talk.id}'),
    tooltip: '${context.t('audit.exportCsv')} / ${context.t('audit.exportJson')}',
    icon: Icon(AppIcons.save.of(context), size: 19, color: context.colors.textMuted),
    onSelected: (f) => _save(context, f),
    itemBuilder: (_) => [
      PopupMenuItem(value: 'csv', child: Text(context.t('audit.exportCsv'))),
      PopupMenuItem(value: 'json', child: Text(context.t('audit.exportJson'))),
    ],
  );
}

class _ReadPage extends StatefulWidget {
  const _ReadPage(this.api, this.talk);

  final CoveyApi api;
  final _Talk talk;

  @override
  State<_ReadPage> createState() => _ReadPageState();
}

class _ReadPageState extends State<_ReadPage> with AdminReads {
  List<Map<String, dynamic>> _messages = const [];

  @override
  Future<void> read() async {
    final body = jsonMap(await widget.api.get(widget.talk.path));
    if (mounted) setState(() => _messages = jsonList(body['messages']));
  }

  String _who(Map<String, dynamic> m) {
    if (m.containsKey('author_kind')) {
      final name = m['author_name'] as String? ?? '';
      return name.isEmpty ? '${m['author_kind']}' : name;
    }
    return (m['author'] as String? ?? '').replaceFirst(RegExp('^chat:'), '');
  }

  @override
  Widget build(BuildContext context) {
    final lang = Strings.of(context).language;
    return AdminPage(
      title: widget.talk.name.isEmpty ? '…' : widget.talk.name,
      error: error,
      loading: loading,
      onRefresh: reload,
      actions: [_Export(api: widget.api, talk: widget.talk)],
      children: [
        for (final m in _messages)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${_who(m)} · ${fmtWhen(m['created_at'], lang)}', style: context.type.labelSmall),
                SelectableText(m['text'] as String? ?? '', style: context.type.bodyMedium),
              ],
            ),
          ),
      ],
    );
  }
}
