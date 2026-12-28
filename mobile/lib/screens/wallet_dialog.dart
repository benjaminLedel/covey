import 'package:flutter/material.dart';

import '../api.dart';
import '../api_wallet.dart';
import '../i18n.dart';
import '../theme.dart';

/// How much an agent may spend and where (#983). true: it is stored.
Future<bool> showWalletDialog(
  BuildContext context, {
  required CoveyApi api,
  required String agentId,
  required String name,
  Wallet? wallet,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (_) => _WalletDialog(api: api, agentId: agentId, name: name, wallet: wallet),
    ) ??
    false;

class _WalletDialog extends StatefulWidget {
  const _WalletDialog({required this.api, required this.agentId, required this.name, this.wallet});

  final CoveyApi api;
  final String agentId;
  final String name;
  final Wallet? wallet;

  @override
  State<_WalletDialog> createState() => _WalletDialogState();
}

class _WalletDialogState extends State<_WalletDialog> {
  final _purchase = TextEditingController();
  final _month = TextEditingController();
  late final _shops = TextEditingController(text: widget.wallet?.merchants.join('\n') ?? '');
  late String _currency = widget.wallet?.currency ?? 'EUR';
  late bool _ask = widget.wallet?.ask ?? true;
  bool _filled = false;
  bool _saving = false;
  String? _error;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_filled) return;
    _filled = true;
    final comma = !const {'en', 'ja', 'zh'}.contains(Strings.of(context).language);
    String plain(int cents) {
      final s = cents % 100 == 0 ? '${cents ~/ 100}' : (cents / 100).toStringAsFixed(2);
      return comma ? s.replaceAll('.', ',') : s;
    }

    if (widget.wallet case final w?) {
      _purchase.text = plain(w.perPurchase);
      _month.text = plain(w.perMonth);
    }
  }

  @override
  void dispose() {
    for (final c in [_purchase, _month, _shops]) {
      c.dispose();
    }
    super.dispose();
  }

  List<String> get _merchants => [
    for (final l in _shops.text.split('\n'))
      if (l.trim().isNotEmpty) l.trim(),
  ];

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    final shops = _merchants;
    try {
      await widget.api.putWallet(widget.agentId, (
        currency: _currency,
        perPurchase: parseCents(_purchase.text)!,
        perMonth: parseCents(_month.text)!,
        ask: _ask || shops.isEmpty,
        merchants: shops,
      ));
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

  Widget _field(String key, String label, TextEditingController text, {bool lines = false, String? hint}) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: TextField(
      key: ValueKey('wallet-$key'),
      controller: text,
      minLines: lines ? 2 : 1,
      maxLines: lines ? 6 : 1,
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: lines ? TextInputType.multiline : const TextInputType.numberWithOptions(decimal: true),
      onChanged: (_) => setState(() {}),
      decoration: InputDecoration(labelText: label, hintText: hint),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final small = context.type.bodySmall?.copyWith(color: context.colors.textSecondary);
    final danger = context.type.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error);
    final a = parseCents(_purchase.text), b = parseCents(_month.text);
    final wrong = (_purchase.text.isNotEmpty && a == null) || (_month.text.isNotEmpty && b == null);
    final anywhere = _merchants.isEmpty;
    return AlertDialog(
      title: Text(context.t('wallet.title')),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(context.t('wallet.hint', args: {'name': widget.name}), style: small),
              _field('purchase', context.t('wallet.perPurchase'), _purchase),
              _field('month', context.t('wallet.perMonth'), _month),
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: DropdownButtonFormField<String>(
                  key: const ValueKey('wallet-currency'),
                  initialValue: _currency,
                  decoration: InputDecoration(labelText: context.t('wallet.currency')),
                  items: [
                    for (final c in const ['EUR', 'USD', 'GBP', 'CHF']) DropdownMenuItem(value: c, child: Text(c)),
                  ],
                  onChanged: (v) => setState(() => _currency = v ?? _currency),
                ),
              ),
              _field('shops', context.t('wallet.merchants'), _shops, lines: true, hint: 'shop.example.org'),
              const SizedBox(height: 6),
              Text(context.t('wallet.merchantsHint'), style: small),
              const SizedBox(height: 6),
              SwitchListTile.adaptive(
                key: const ValueKey('wallet-ask'),
                contentPadding: EdgeInsets.zero,
                title: Text(context.t('wallet.ask'), style: context.type.bodyMedium),
                value: _ask || anywhere,
                onChanged: anywhere ? null : (v) => setState(() => _ask = v),
              ),
              if (wrong) Text(context.t('wallet.invalid'), style: danger),
              if (_error case final e?) Text(e, style: danger),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(context.t('modal.cancel'))),
        TextButton(
          key: const ValueKey('wallet-save'),
          onPressed: a != null && b != null && !_saving ? _save : null,
          child: Text(context.t('logins.save')),
        ),
      ],
    );
  }
}
