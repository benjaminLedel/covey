import 'package:flutter/material.dart';

import '../api.dart';
import '../api_logins.dart';
import '../i18n.dart';
import '../theme.dart';

/// The form for one login of an agent (#961): the answer to an agent that
/// asks for it, or one entered beforehand. With a [site] it is for that one
/// only. A password goes in here and does not come back; true: it is stored.
Future<bool> showLoginDialog(
  BuildContext context, {
  required CoveyApi api,
  required String agentId,
  required String name,
  String site = '',
  String user = '',
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (_) => _LoginDialog(api: api, agentId: agentId, name: name, site: site, user: user),
    ) ??
    false;

class _LoginDialog extends StatefulWidget {
  const _LoginDialog({
    required this.api,
    required this.agentId,
    required this.name,
    required this.site,
    required this.user,
  });

  final CoveyApi api;
  final String agentId;
  final String name;
  final String site;
  final String user;

  @override
  State<_LoginDialog> createState() => _LoginDialogState();
}

class _LoginDialogState extends State<_LoginDialog> {
  late final _site = TextEditingController(text: widget.site);
  late final _user = TextEditingController(text: widget.user);
  final _password = TextEditingController();
  final _code = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    for (final c in [_site, _user, _password, _code]) {
      c.dispose();
    }
    super.dispose();
  }

  bool get _ready =>
      !_saving && _site.text.trim().isNotEmpty && _user.text.trim().isNotEmpty && _password.text.isNotEmpty;

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.api.putLogin(
        widget.agentId,
        site: _site.text.trim(),
        username: _user.text.trim(),
        password: _password.text,
        codeKey: _code.text.trim(),
      );
      if (mounted) Navigator.pop(context, true);
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = e.message;
        });
      }
    }
  }

  /// The person's own password manager stays out: this is not their login to
  /// covey.
  Widget _field(String key, String label, TextEditingController text, {bool hidden = false, bool focus = false}) =>
      Padding(
        padding: const EdgeInsets.only(top: 12),
        child: TextField(
          key: ValueKey('login-$key'),
          controller: text,
          autofocus: focus,
          obscureText: hidden,
          autocorrect: false,
          enableSuggestions: false,
          autofillHints: null,
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) {
            if (_ready) _save();
          },
          decoration: InputDecoration(labelText: label),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final small = context.type.bodySmall?.copyWith(color: c.textSecondary);
    final fixed = widget.site.isNotEmpty;
    return AlertDialog(
      title: Text(fixed ? context.t('logins.forSite', args: {'site': widget.site}) : context.t('logins.new')),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(context.t('logins.hint', args: {'name': widget.name}), style: small),
              if (!fixed) _field('site', context.t('logins.site'), _site, focus: true),
              _field('user', context.t('logins.username'), _user, focus: fixed),
              _field('password', context.t('logins.password'), _password, hidden: true),
              _field('code', context.t('logins.codeKey'), _code, hidden: true),
              const SizedBox(height: 6),
              Text(context.t('logins.codeHint'), style: small),
              if (_error case final e?) ...[
                const SizedBox(height: 10),
                Text(e, style: context.type.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(context.t('modal.cancel'))),
        TextButton(
          key: const ValueKey('login-save'),
          onPressed: _ready ? _save : null,
          child: Text(context.t('logins.save')),
        ),
      ],
    );
  }
}
