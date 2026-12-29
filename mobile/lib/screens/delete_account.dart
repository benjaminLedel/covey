import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../i18n.dart';
import '../theme.dart';

/// Deletes the person's own account (#1001): names what goes with it and asks
/// for the password. An account that came through Apple or Google has none; a
/// sign-in just now stands for it, which the server checks (#1019). true: it is
/// gone.
Future<bool> showDeleteAccount(BuildContext context, CoveyApi api) async =>
    await showDialog<bool>(context: context, builder: (_) => _DeleteAccount(api)) ?? false;

class _DeleteAccount extends StatefulWidget {
  const _DeleteAccount(this.api);

  final CoveyApi api;

  @override
  State<_DeleteAccount> createState() => _DeleteAccountState();
}

class _DeleteAccountState extends State<_DeleteAccount> {
  final _password = TextEditingController();
  bool _without = false;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_askPassword());
  }

  Future<void> _askPassword() async {
    try {
      final said = await widget.api.get('/me/signins') as Map<String, dynamic>;
      if (mounted) setState(() => _without = said['password'] == false);
    } on ApiException catch (_) {
      // An older instance: every account there has a password.
    }
  }

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _go() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.api.post('/me/account/delete', {'password': _password.text});
      if (mounted) Navigator.pop(context, true);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.t('account.deleteTitle')),
    content: SizedBox(
      width: 400,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(context.t('account.deleteText')),
            const SizedBox(height: 14),
            if (_without)
              Text(context.t('signin.deleteNoPassword'))
            else
              TextField(
                key: const ValueKey('delete-password'),
                controller: _password,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                autofillHints: const [AutofillHints.password],
                decoration: InputDecoration(labelText: context.t('account.deletePassword')),
                onChanged: (_) => setState(() {}),
              ),
            if (_error case final e?) ...[
              const SizedBox(height: 10),
              Semantics(
                liveRegion: true,
                child: Text(e, style: context.type.bodySmall?.copyWith(color: context.colors.textDanger)),
              ),
            ],
          ],
        ),
      ),
    ),
    actions: [
      TextButton(onPressed: _busy ? null : () => Navigator.pop(context, false), child: Text(context.t('modal.cancel'))),
      TextButton(
        key: const ValueKey('delete-go'),
        style: TextButton.styleFrom(foregroundColor: context.colors.textDanger),
        onPressed: _busy || (_password.text.isEmpty && !_without) ? null : _go,
        child: Text(context.t('account.deleteGo')),
      ),
    ],
  );
}
