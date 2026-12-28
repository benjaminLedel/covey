import 'dart:convert';

import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/screens/delete_account.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';

import 'fake_instance.dart';

void main() {
  testWidgets('the account is deleted with the right password only (#1001)', (tester) async {
    final sent = <Object?>[];
    bool? gone;
    final api = CoveyApi(
      Uri.parse('https://covey.example.org'),
      'covey_k',
      client: MockClient((r) async {
        expect(r.url.path, '/api/v1/me/account/delete');
        sent.add(jsonDecode(r.body));
        return sent.length == 1
            ? FakeInstance.json({'error': 'the password is not correct'}, 403)
            : FakeInstance.json({'ok': true});
      }),
    );
    await show(
      tester,
      Builder(
        builder: (context) =>
            TextButton(onPressed: () async => gone = await showDeleteAccount(context, api), child: const Text('open')),
      ),
    );
    await tapOn(tester, find.text('open'));
    final go = find.byKey(const ValueKey('delete-go'));
    expect(tester.widget<TextButton>(go).onPressed, isNull);
    await tester.enterText(find.byKey(const ValueKey('delete-password')), 'wrong');
    await tester.pump();
    await tapOn(tester, go);
    expect(find.text('the password is not correct'), findsOneWidget);
    expect(gone, isNull);
    await tester.enterText(find.byKey(const ValueKey('delete-password')), 'right');
    await tester.pump();
    await tapOn(tester, go);
    expect(gone, isTrue);
    expect(sent, [
      {'password': 'wrong'},
      {'password': 'right'},
    ]);
  });
}
