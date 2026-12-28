import 'package:flutter/material.dart';

import '../i18n.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'kit.dart';
import 'members_parts.dart';

/// The mail server covey creates the agents' addresses on (#984): the
/// organisation's, or the operator's for all personal workspaces. Stored keys
/// are never shown again; left empty they stay.
class MailServerCard extends StatefulWidget {
  const MailServerCard(this.admin, {super.key, required this.server, required this.reload, this.platform = false});

  final Admin admin;

  /// The answer of the route: {server: …}, null inside where none is connected.
  final Map<String, dynamic> server;
  final Future<void> Function() reload;
  final bool platform;

  static String path(bool platform) => platform ? '/platform/mail-server' : '/org/mail-server';

  @override
  State<MailServerCard> createState() => _MailServerCardState();
}

class _MailServerCardState extends State<MailServerCard> with Acting {
  bool _sure = false;

  Future<void> _edit(Map<String, dynamic> have) async {
    final stored = await showDialog<bool>(
      context: context,
      builder: (_) => _MailServerDialog(
        have: have,
        save: (v) async => widget.admin.api.put(MailServerCard.path(widget.platform), v),
      ),
    );
    if (stored ?? false) await widget.reload();
  }

  Future<void> _remove() async {
    if (!_sure) return setState(() => _sure = true);
    final ok = await act(() async => widget.admin.api.delete(MailServerCard.path(widget.platform)));
    if (mounted) setState(() => _sure = false);
    if (ok) await widget.reload();
  }

  @override
  Widget build(BuildContext context) {
    final s = object(widget.server['server']);
    final on = str(s['domain']).isNotEmpty;
    return SheetCard(
      title: context.t('mailbox.server.title'),
      children: [
        SheetHint(context.t(widget.platform ? 'mailbox.server.workspaces' : 'mailbox.server.hint')),
        SheetRows([
          SheetLine(
            leading: Dot(on ? context.colors.textSuccess : context.colors.textMuted),
            title: on ? (s['kind'] == 'microsoft' ? 'Microsoft 365' : 'mailcow') : context.t('mailbox.server.none'),
            small: on ? context.t('mailbox.server.connected', args: {'domain': str(s['domain'])}) : null,
          ),
        ]),
        failureLine,
        Row(
          children: [
            SheetLink(
              key: const ValueKey('mail-server-edit'),
              label: context.t(on ? 'mailbox.server.change' : 'mailbox.server.save'),
              onTap: () => _edit(s),
            ),
            if (on) ...[
              const SizedBox(width: 16),
              SheetLink(
                key: const ValueKey('mail-server-remove'),
                label: context.t(_sure ? 'team.profil.wirklich' : 'mailbox.server.remove'),
                danger: _sure,
                onTap: busy ? null : _remove,
              ),
            ],
          ],
        ),
      ],
    );
  }
}

class _MailServerDialog extends StatefulWidget {
  const _MailServerDialog({required this.have, required this.save});

  final Map<String, dynamic> have;
  final Future<void> Function(Map<String, dynamic>) save;

  @override
  State<_MailServerDialog> createState() => _MailServerDialogState();
}

class _MailServerDialogState extends State<_MailServerDialog> with Acting {
  static const _fields = ['domain', 'api', 'key', 'host', 'app', 'licence', 'country'];

  late String _kind = str(widget.have['kind']).isEmpty ? 'mailcow' : str(widget.have['kind']);
  late final _text = {for (final f in _fields) f: TextEditingController(text: str(widget.have[f]))};

  @override
  void dispose() {
    for (final c in _text.values) {
      c.dispose();
    }
    super.dispose();
  }

  bool get _kept => widget.have['kind'] == _kind;
  bool get _microsoft => _kind == 'microsoft';
  String _of(String f) => _text[f]!.text.trim();

  List<String> get _shown =>
      _microsoft ? const ['domain', 'key', 'app', 'licence', 'country'] : const ['domain', 'api', 'key', 'host'];

  bool get _ready => _shown.every((f) => f == 'host' || _of(f).isNotEmpty || (_kept && (f == 'key' || f == 'app')));

  Future<void> _save() async {
    final ok = await act(() => widget.save({'kind': _kind, for (final f in _shown) f: _of(f)}));
    if (ok && mounted) Navigator.pop(context, true);
  }

  Widget _field(String key, String label, {bool secret = false, String? hint}) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: TextField(
      key: ValueKey('mail-server-$key'),
      controller: _text[key],
      obscureText: secret,
      autocorrect: false,
      enableSuggestions: false,
      onChanged: (_) => setState(() {}),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        helperText: secret && _kept ? context.t('mailbox.server.kept') : null,
        helperMaxLines: 2,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.t('mailbox.server.title')),
    content: SizedBox(
      width: 400,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AdminSelect<String>(
              label: context.t('mailbox.server.kind'),
              value: _kind,
              items: const [('mailcow', 'mailcow'), ('microsoft', 'Microsoft 365')],
              onChanged: (v) => setState(() {
                _kind = v;
                // A key belongs to the server it was typed for.
                _text['key']!.clear();
                _text['app']!.clear();
              }),
            ),
            _field('domain', context.t('mailbox.server.domain'), hint: 'agents.example.org'),
            if (_microsoft) ...[
              _field(
                'key',
                context.t('mailbox.server.setupApp'),
                secret: true,
                hint: context.t('mailbox.server.appForm'),
              ),
              _field(
                'app',
                context.t('mailbox.server.mailApp'),
                secret: true,
                hint: context.t('mailbox.server.appForm'),
              ),
              _field('licence', context.t('mailbox.server.licence')),
              _field('country', context.t('mailbox.server.country'), hint: 'DE'),
              const SizedBox(height: 8),
              SheetHint(context.t('mailbox.server.msHint')),
            ] else ...[
              _field('api', context.t('mailbox.server.api'), hint: 'https://mail.example.org'),
              _field('key', context.t('mailbox.server.key'), secret: true),
              _field('host', context.t('mailbox.server.host')),
            ],
            failureLine,
          ],
        ),
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: Text(context.t('modal.cancel'))),
      TextButton(
        key: const ValueKey('mail-server-save'),
        onPressed: _ready && !busy ? _save : null,
        child: Text(context.t('mailbox.server.save')),
      ),
    ],
  );
}
