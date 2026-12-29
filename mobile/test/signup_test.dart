import 'dart:convert';

import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/screens/connect.dart';
import 'package:covey_mobile/screens/sign_up.dart';
import 'package:covey_mobile/signup.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fake_instance.dart';

// Registering in the app (#1000): offered where the instance says so, and
// nowhere else.

void main() {
  final offer = find.byKey(const ValueKey('signin-signup'));

  Future<void> open(WidgetTester tester, Future<Offer> Function(Uri) ask) => show(
    tester,
    ConnectScreen(desktop: false, onConnected: (_, _) async {}, askOffer: ask),
    size: const Size(430, 1000),
  );

  testWidgets('an instance that takes nobody offers nothing', (tester) async {
    await open(tester, (_) async => nothingOffered);
    await tester.pumpAndSettle();
    expect(offer, findsNothing);
  });

  testWidgets('another address is asked again', (tester) async {
    final asked = <String>[];
    await open(tester, (i) async {
      asked.add(i.host);
      return (mode: i.host == 'app.covey.work' ? SignupMode.open : SignupMode.off, providers: const <String>[]);
    });
    await tester.pumpAndSettle();
    expect(offer, findsOneWidget);
    await tapOn(tester, find.text('Eigene Installation? Adresse eingeben'));
    await tester.enterText(find.byKey(const ValueKey('signin-address')), 'covey.example.org');
    await tester.pump();
    expect(offer, findsNothing, reason: 'not offered before the new one has answered');
    await tester.pump(const Duration(seconds: 1));
    expect(asked, ['app.covey.work', 'covey.example.org']);
    expect(offer, findsNothing);
  });

  testWidgets('registers and says where the mail went', (tester) async {
    final sent = <List<String>>[];
    var refuse = true;
    await show(
      tester,
      SignUpScreen(
        instance: Uri.parse('https://covey.example.org'),
        mode: SignupMode.waitlist,
        send: (i, {required name, required email, required password, required lang, code = ''}) async {
          sent.add([i.host, name, email, password, lang, code]);
          if (refuse) throw ApiException(400, 'this code is unknown');
        },
      ),
      size: const Size(430, 1000),
    );
    Finder field(String k) => find.byKey(ValueKey('signup-$k'));
    final go = find.widgetWithText(FilledButton, 'Konto anlegen');
    await tester.enterText(field('name'), 'Ada');
    await tester.enterText(field('email'), 'ada@example.org');
    await tester.enterText(field('password'), 'long enough');
    await tester.pump();
    expect(tester.widget<FilledButton>(go).onPressed, isNull, reason: 'the code is missing');
    await tester.enterText(field('code'), 'COVEY-1');
    await tester.pump();
    await tapOn(tester, go);
    expect(find.text('this code is unknown'), findsOneWidget);
    refuse = false;
    await tapOn(tester, go);
    expect(find.textContaining('ada@example.org'), findsOneWidget);
    expect(sent.last, ['covey.example.org', 'Ada', 'ada@example.org', 'long enough', 'de', 'COVEY-1']);
  });

  test('what the instance answers', () async {
    final base = Uri.parse('https://covey.example.org');
    Future<SignupMode> mode(http.Response r) async =>
        (await instanceOffer(base, client: MockClient((_) async => r))).mode;
    expect(await mode(http.Response('{"mode":"open"}', 200)), SignupMode.open);
    expect(await mode(http.Response('{"mode":"sometimes"}', 200)), SignupMode.off);
    expect(await mode(http.Response('<html>', 200)), SignupMode.off);
    expect(await mode(http.Response('', 404)), SignupMode.off);

    late http.Request asked;
    await signUp(
      base,
      name: ' Ada ',
      email: 'ada@example.org ',
      password: ' p w ',
      lang: 'de',
      client: MockClient((r) async {
        asked = r;
        return http.Response('{}', 201);
      }),
    );
    expect(asked.url.path, '/api/v1/public/signup');
    expect(jsonDecode(asked.body), {
      'code': '',
      'email': 'ada@example.org',
      'display_name': 'Ada',
      'password': ' p w ',
      'lang': 'de',
    });
  });
}
