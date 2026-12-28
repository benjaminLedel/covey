import 'package:flutter/material.dart';

import '../api.dart';
import '../api_mailbox.dart';
import '../i18n.dart';
import '../theme.dart';

/// Gives an agent a mail address (#984): a new one where covey can create it on
/// [domain], or an access somebody has. true: it has one now.
Future<bool> showMailboxDialog(
  BuildContext context, {
  required CoveyApi api,
  required String agentId,
  required String name,
  required String domain,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (_) => _MailboxDialog(api: api, agentId: agentId, name: name, domain: domain),
    ) ??
    false;

class _MailboxDialog extends StatefulWidget {
  const _MailboxDialog({required this.api, required this.agentId, required this.name, required this.domain});

  final CoveyApi api;
  final String agentId, name, domain;

  @override
  State<_MailboxDialog> createState() => _MailboxDialogState();
}

/// The three fields of one side.
class _Side {
  _Side(int port, this.security) : port = TextEditingController(text: '$port');

  final host = TextEditingController();
  final TextEditingController port;
  String security;

  void take(MailEndpoint? e) {
    if (e == null) return;
    host.text = e.host;
    port.text = '${e.port}';
    security = e.security;
  }

  MailEndpoint get value => (host: host.text.trim(), port: int.tryParse(port.text.trim()) ?? 0, security: security);
}

class _MailboxDialogState extends State<_MailboxDialog> {
  late bool _create = widget.domain.isNotEmpty;
  late final _local = TextEditingController(text: mailName(widget.name));
  final _address = TextEditingController(), _password = TextEditingController(), _user = TextEditingController();
  final _imap = _Side(993, 'tls'), _smtp = _Side(587, 'starttls');
  bool _checked = false, _busy = false;

  /// What the domain said; null until it was asked.
  MailFound? _found;
  String? _error;

  @override
  void dispose() {
    for (final c in [_local, _address, _password, _user, _imap.host, _imap.port, _smtp.host, _smtp.port]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _run(Future<void> Function() what) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await what();
    } on ApiException catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _find() => _run(() async {
    const MailFound none = (imap: null, smtp: null, user: '', microsoft: false);
    final address = _address.text.trim();
    var f = none;
    try {
      f = await widget.api.findMailServer(widget.agentId, address);
    } on ApiException catch (e) {
      // Not finding out is no reason to stop: the servers can be typed.
      if (e.status == 400) rethrow;
    }
    if (!mounted) return;
    _imap.take(f.imap);
    _smtp.take(f.smtp);
    _user.text = f.user == address.toLowerCase() ? '' : f.user;
    _found = f;
  });

  Future<void> _save() => _run(() async {
    if (_create) {
      await widget.api.giveMailbox(widget.agentId, _local.text.trim());
    } else {
      await widget.api.putMailbox(
        widget.agentId,
        address: _address.text.trim(),
        user: _user.text.trim(),
        password: _password.text,
        imap: _imap.value,
        smtp: _smtp.value,
        checked: _checked,
      );
    }
    if (mounted) Navigator.pop(context, true);
  });

  Widget _field(
    String key,
    String label,
    TextEditingController text, {
    bool hidden = false,
    String? suffix,
    TextInputType? keyboard,
    ValueChanged<String>? changed,
  }) => TextField(
    key: ValueKey('mail-$key'),
    controller: text,
    obscureText: hidden,
    autocorrect: false,
    enableSuggestions: false,
    keyboardType: keyboard,
    onChanged: (v) => setState(() => changed?.call(v)),
    decoration: InputDecoration(labelText: label, suffixText: suffix),
  );

  List<Widget> _side(String key, String label, _Side s) => [
    const SizedBox(height: 12),
    _field('$key-host', label, s.host, keyboard: TextInputType.url),
    const SizedBox(height: 8),
    Row(
      children: [
        SizedBox(
          width: 96,
          child: _field('$key-port', context.t('mailbox.port'), s.port, keyboard: TextInputType.number),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: DropdownButtonFormField<String>(
            key: ValueKey('mail-$key-security-${s.security}'),
            initialValue: s.security,
            isExpanded: true,
            decoration: InputDecoration(labelText: context.t('mailbox.security')),
            items: const [
              DropdownMenuItem(value: 'tls', child: Text('TLS')),
              DropdownMenuItem(value: 'starttls', child: Text('STARTTLS')),
            ],
            onChanged: (v) => setState(() => s.security = v ?? s.security),
          ),
        ),
      ],
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final small = context.type.bodySmall?.copyWith(color: context.colors.textSecondary);
    final danger = context.type.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error);
    final found = _found;
    final byHand = !_create && found != null && !found.microsoft;
    final ready = _create
        ? _local.text.trim().isNotEmpty
        : byHand && _password.text.isNotEmpty && _imap.host.text.trim().isNotEmpty && _smtp.host.text.trim().isNotEmpty;
    final mayFind = _address.text.contains('@') && found == null;
    return AlertDialog(
      title: Text(context.t('mailbox.set')),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(context.t('mailbox.hint', args: {'name': widget.name}), style: small),
              if (widget.domain.isNotEmpty) ...[
                const SizedBox(height: 12),
                SegmentedButton<bool>(
                  key: const ValueKey('mail-kind'),
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(value: true, label: Text(context.t('mailbox.create'))),
                    ButtonSegment(value: false, label: Text(context.t('mailbox.own'))),
                  ],
                  selected: {_create},
                  onSelectionChanged: (v) => setState(() {
                    _create = v.first;
                    _error = null;
                  }),
                ),
              ],
              const SizedBox(height: 12),
              if (_create)
                _field('name', context.t('mailbox.name'), _local, suffix: '@${widget.domain}')
              else ...[
                _field(
                  'address',
                  context.t('mailbox.address'),
                  _address,
                  keyboard: TextInputType.emailAddress,
                  changed: (_) => _found = null,
                ),
                if (found?.microsoft ?? false) ...[
                  const SizedBox(height: 8),
                  Text(context.t('mailbox.microsoft'), style: small),
                ],
                if (byHand) ...[
                  const SizedBox(height: 12),
                  _field('password', context.t('mailbox.password'), _password, hidden: true),
                  const SizedBox(height: 6),
                  Text(context.t('mailbox.passwordHint', args: {'name': widget.name}), style: small),
                  if (found.imap == null || found.smtp == null) ...[
                    const SizedBox(height: 8),
                    Text(context.t('mailbox.notFound'), style: small),
                  ],
                  ..._side('imap', context.t('mailbox.imap'), _imap),
                  ..._side('smtp', context.t('mailbox.smtp'), _smtp),
                  const SizedBox(height: 12),
                  _field('user', context.t('mailbox.user'), _user),
                  SwitchListTile.adaptive(
                    key: const ValueKey('mail-checked'),
                    contentPadding: EdgeInsets.zero,
                    title: Text(context.t('mailbox.checked'), style: context.type.bodyMedium),
                    subtitle: Text(context.t('mailbox.checkedHint'), style: small),
                    value: _checked,
                    onChanged: (v) => setState(() => _checked = v),
                  ),
                ],
              ],
              if (_error case final e?) ...[const SizedBox(height: 8), Text(e, style: danger)],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(context.t('modal.cancel'))),
        if (_create || byHand)
          TextButton(
            key: const ValueKey('mail-save'),
            onPressed: ready && !_busy ? _save : null,
            child: Text(context.t(_create ? 'mailbox.give' : 'mailbox.connect')),
          )
        else
          TextButton(
            key: const ValueKey('mail-find'),
            onPressed: mayFind && !_busy ? _find : null,
            child: Text(context.t(_busy ? 'mailbox.finding' : 'mailbox.find')),
          ),
      ],
    );
  }
}
