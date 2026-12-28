import 'package:flutter/material.dart';

import '../i18n.dart';
import '../screens/agent_parts.dart';
import 'kit.dart';
import 'members_parts.dart';

/// The applications covey is registered as with Google and Microsoft, so that
/// people can connect their own accounts (#985).
class ConnectSettings extends StatelessWidget {
  const ConnectSettings(this.admin, {super.key, required this.settings, required this.reload});

  final Admin admin;
  final List<Map<String, dynamic>> settings;
  final Future<void> Function() reload;

  @override
  Widget build(BuildContext context) => SheetCard(
    title: context.t('connect.setupTitle'),
    children: [
      SheetHint(context.t('connect.setupHint')),
      const SizedBox(height: 10),
      Loaded<Object?>(
        read: () => optional(() => admin.api.get('/me/connections')),
        builder: (context, mine, _) {
          final callback = mine is Map ? str(mine['callback']) : '';
          if (callback.isEmpty) return SheetHint(context.t('connect.noAddress'));
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [SheetHint(context.t('connect.redirect')), CopyLine(callback)],
          );
        },
      ),
      _Provider(
        admin,
        name: 'Google',
        settings: settings,
        reload: reload,
        id: 'connect.google_client_id',
        secret: 'connect.google_client_secret',
        hint: context.t('connect.googleHint'),
      ),
      _Provider(
        admin,
        name: 'Microsoft',
        settings: settings,
        reload: reload,
        id: 'connect.microsoft_client_id',
        secret: 'connect.microsoft_client_secret',
        tenant: 'connect.microsoft_tenant',
        hint: context.t('connect.tenantHint'),
      ),
    ],
  );
}

class _Provider extends StatefulWidget {
  const _Provider(
    this.admin, {
    required this.name,
    required this.settings,
    required this.reload,
    required this.id,
    required this.secret,
    required this.hint,
    this.tenant,
  });

  final Admin admin;
  final String name, id, secret, hint;
  final String? tenant;
  final List<Map<String, dynamic>> settings;
  final Future<void> Function() reload;

  @override
  State<_Provider> createState() => _ProviderState();
}

class _ProviderState extends State<_Provider> with Acting {
  late final _text = {
    for (final k in [widget.id, widget.secret, ?widget.tenant])
      k: TextEditingController(text: k == widget.secret ? '' : _stored(k)),
  };

  Map<String, dynamic> _of(String key) => widget.settings.where((s) => s['key'] == key).firstOrNull ?? const {};
  String _stored(String key) => str(_of(key)['value']);

  Map<String, String> get _changed => {
    for (final MapEntry(:key, :value) in _text.entries)
      if (value.text.trim() != _stored(key)) key: value.text.trim(),
  };

  @override
  void dispose() {
    for (final c in _text.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final ok = await act(() async {
      final put = widget.admin.api.put;
      for (final MapEntry(:key, :value) in _changed.entries) {
        await put('/platform/settings/$key', {'value': value});
      }
      // Without an ID there is nothing the secret belongs to.
      if (_text[widget.id]!.text.trim().isEmpty && _of(widget.secret)['set'] == true) {
        await put('/platform/settings/${widget.secret}', {'value': ''});
      }
    });
    if (!ok || !mounted) return;
    _text[widget.secret]!.clear();
    await widget.reload();
  }

  Widget _field(String key, String label, {bool secret = false}) => AdminInput(
    key: ValueKey(key),
    label: label,
    controller: _text[key]!,
    obscure: secret,
    help: secret && _of(key)['set'] == true ? context.t('mailbox.server.kept') : null,
    onChanged: (_) => setState(() {}),
  );

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SizedBox(height: 16),
      Text(widget.name, style: Theme.of(context).textTheme.labelLarge),
      _field(widget.id, context.t('connect.clientId')),
      _field(widget.secret, context.t('connect.clientSecret'), secret: true),
      if (widget.tenant case final t?) _field(t, context.t('connect.tenant')),
      const SizedBox(height: 8),
      SheetHint(widget.hint),
      failureLine,
      MainButton(
        key: ValueKey('save:${widget.id}'),
        label: context.t('connect.save'),
        onPressed: busy || _changed.isEmpty ? null : _save,
      ),
    ],
  );
}
