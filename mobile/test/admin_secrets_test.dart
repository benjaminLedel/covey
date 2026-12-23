import 'package:covey_mobile/admin/secrets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'admin_targets_support.dart';

const _get = <String, Object?>{
  '/secrets': [
    {
      'key': 'a_very_long_key_name_for_a_narrow_window_token',
      'prefix': 'ab',
      'sensitive': false,
      'value': 'https://example.org/with/a/long/path/that/wraps',
      'agent_ids': ['a1'],
      'expires_at': '2020-01-01T00:00:00Z',
      'values': [
        {'slot': 0, 'prefix': 'ab', 'sensitive': false, 'value': 'one'},
        {'slot': 1, 'prefix': 'cd', 'sensitive': false, 'value': 'two'},
      ],
    },
    {
      'key': 'tok',
      'prefix': 'gh',
      'sensitive': true,
      'agent_ids': <String>[],
      'values': [
        {'slot': 0, 'sensitive': true},
      ],
    },
  ],
  '/agents': [
    {'id': 'a1', 'slug': 'bo', 'display_name': 'Bo'},
  ],
};

void main() {
  setUpAll(initializeDateFormatting);

  testWidgets('renders and fits every width', (tester) async {
    await atAllSizes(tester, () => SecretsPage(admin(get: _get)));
    await pumpPage(tester, SecretsPage(admin(get: _get)));
    expect(find.text('tok'), findsOneWidget);
    expect(find.text('gh••••••••'), findsOneWidget);
    expect(find.text('Bo'), findsOneWidget);
  });

  testWidgets('saving sends the value and clears the field', (tester) async {
    final sent = <(String, Object?)>[];
    await pumpPage(
      tester,
      SecretsPage(
        admin(
          get: _get,
          sent: sent,
          answer: {
            'PUT /secrets/new_token': {
              'ok': true,
              'check': {'checked': true, 'valid': false, 'hint': 'refused'},
            },
          },
        ),
      ),
    );
    await type(tester, 'secret-key', 'new_token');
    await type(tester, 'secret-value', 'hunter2');
    await tap(tester, 'secret-sensitive');
    await tap(tester, 'secret-save');
    expect(
      [sent.single.$1, sent.single.$2],
      [
        'PUT /secrets/new_token',
        {'value': 'hunter2', 'sensitive': true},
      ],
    );
    expect(find.text('hunter2'), findsNothing);
    expect(find.textContaining('refused'), findsOneWidget);
  });

  testWidgets('protect, delete, pool and expiry ask and send', (tester) async {
    const long = 'a_very_long_key_name_for_a_narrow_window_token';
    final sent = <(String, Object?)>[];
    await pumpPage(tester, SecretsPage(admin(get: _get, sent: sent)));
    await tap(tester, 'secret-protect:$long');
    await tap(tester, 'confirm-yes');
    await tap(tester, 'value-delete:$long:1');
    await tap(tester, 'confirm-yes');
    await tap(tester, 'value-add:$long');
    await type(tester, 'pool-value', 'three');
    await tap(tester, 'sheet-save');
    await tap(tester, 'secret-noexpiry:$long');
    await tap(tester, 'secret-expiry:tok');
    await tester.tap(find.text('OK'));
    await settle(tester);
    await tap(tester, 'secret-delete:tok');
    await tap(tester, 'confirm-yes');
    expect(sent.map((s) => s.$1), [
      'PATCH /secrets/$long',
      'DELETE /secrets/$long/values/1',
      'POST /secrets/$long/values',
      'PATCH /secrets/$long',
      'PATCH /secrets/tok',
      'DELETE /secrets/tok',
    ]);
    expect(sent[0].$2, {'sensitive': true});
    expect(sent[2].$2, {'value': 'three'});
    expect(sent[3].$2, {'expires_at': ''});
    expect((sent[4].$2 as Map)['expires_at'], matches(r'^\d{4}-\d\d-\d\d$'));
  });

  testWidgets('who has no access is told so and sees no form', (tester) async {
    await pumpPage(tester, SecretsPage(admin(get: _get, role: 'member', fail: {'GET /secrets': (403, 'forbidden')})));
    expect(there('secret-key'), isFalse);
    expect(find.textContaining('member'), findsOneWidget);
  });

  testWidgets('a server error is shown', (tester) async {
    await pumpPage(tester, SecretsPage(admin(get: _get, fail: {'GET /secrets': (500, 'store down')})));
    expect(find.text('store down'), findsOneWidget);
  });
}
