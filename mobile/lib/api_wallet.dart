import 'package:intl/intl.dart';

import 'api.dart';

/// What an agent may spend (#983); amounts in cents.
typedef Wallet = ({String currency, int perPurchase, int perMonth, bool ask, List<String> merchants});

typedef Purchase = ({
  String id,
  String site,
  int amount,
  String currency,
  String purpose,
  String status,
  String last4,
  DateTime? at,
});

class AgentWallet {
  AgentWallet.fromJson(Map<String, dynamic> j)
    : provider = j['provider'] as String? ?? '',
      trial = j['trial'] as bool? ?? false,
      mayChange = j['may_change'] as bool? ?? false,
      used = (j['used'] as num?)?.toInt() ?? 0,
      wallet = switch (j['wallet']) {
        final Map<String, dynamic> w => (
          currency: w['currency'] as String? ?? 'EUR',
          perPurchase: (w['per_purchase'] as num?)?.toInt() ?? 0,
          perMonth: (w['per_month'] as num?)?.toInt() ?? 0,
          ask: w['ask'] as bool? ?? true,
          merchants: (w['merchants'] as List? ?? const []).cast<String>(),
        ),
        _ => null,
      },
      purchases = [
        for (final p in (j['purchases'] as List? ?? const []).cast<Map<String, dynamic>>())
          (
            id: p['id'] as String? ?? '',
            site: p['site'] as String? ?? '',
            amount: (p['amount'] as num?)?.toInt() ?? 0,
            currency: p['currency'] as String? ?? 'EUR',
            purpose: p['purpose'] as String? ?? '',
            status: p['status'] as String? ?? '',
            last4: p['last4'] as String? ?? '',
            at: DateTime.tryParse(p['at'] as String? ?? '')?.toLocal(),
          ),
      ];

  /// Who issues the cards; empty: nothing can be bought on this server.
  final String provider;
  final bool trial;
  final bool mayChange;
  final int used;
  final Wallet? wallet;
  final List<Purchase> purchases;

  bool get shown => provider.isNotEmpty || wallet != null || purchases.isNotEmpty;
}

extension WalletApi on CoveyApi {
  Future<AgentWallet> wallet(String agentId) async =>
      AgentWallet.fromJson(await get('/agents/$agentId/wallet') as Map<String, dynamic>);

  Future<void> putWallet(String agentId, Wallet w) => put('/agents/$agentId/wallet', {
    'currency': w.currency,
    'per_purchase': w.perPurchase,
    'per_month': w.perMonth,
    'ask': w.ask,
    'merchants': w.merchants,
  });

  Future<void> deleteWallet(String agentId) => delete('/agents/$agentId/wallet');
}

String money(int cents, String currency, String language) =>
    NumberFormat.simpleCurrency(name: currency, locale: language).format(cents / 100);

/// "49,90" and "49.90" as 4990; null where it is no amount.
int? parseCents(String s) {
  final m = RegExp(r'^(\d{1,7})(?:[.,](\d{1,2}))?$').firstMatch(s.trim());
  if (m == null) return null;
  final n = int.parse(m[1]!) * 100 + int.parse((m[2] ?? '').padRight(2, '0'));
  return n > 0 ? n : null;
}

/// The purchase an approval is about, or null where it is something else.
({String site, String amount, String currency, String purpose})? purchaseOf(String action, Object? params) {
  if (action != 'browser:pay' || params is! Map) return null;
  String of(String k) => params[k] is String ? params[k] as String : '';
  final p = (site: of('site'), amount: of('amount'), currency: of('currency'), purpose: of('purpose'));
  return p.site.isEmpty || p.amount.isEmpty || p.currency.isEmpty ? null : p;
}

String purchaseAmount(({String site, String amount, String currency, String purpose}) p, String language) =>
    switch (parseCents(p.amount)) {
      final c? => money(c, p.currency, language),
      null => '${p.amount} ${p.currency}',
    };
