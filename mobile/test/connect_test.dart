import 'dart:async';

import 'package:covey_mobile/admin/targets_bits.dart';
import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/pairing.dart';
import 'package:covey_mobile/profile.dart';
import 'package:covey_mobile/screens/connect.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fake_instance.dart';

// The ways into the app that do not work at once, and what the person is told
// at each: an API key, a password, a code. test/screens_test.dart has the
// ways that do.

void main() {
  late List<String> connected;
  setUp(() => connected = []);

  Future<void> open(
    WidgetTester tester, {
    bool desktop = false,
    Future<http.Response> Function(http.Request)? server,
    Future<Paired> Function(Uri, String, String)? signIn,
    Future<Paired> Function(PairingCode)? redeem,
    PairingCode? code,
  }) => show(
    tester,
    ConnectScreen(
      desktop: desktop,
      onConnected: (i, k) async => connected.add('$i $k'),
      makeApi: (base, key) => CoveyApi(base, key, client: MockClient(server ?? (_) async => fail('not asked'))),
      signIn: signIn ?? (_, _, _) async => fail('not signed in'),
      redeem: redeem ?? (_) async => fail('not redeemed'),
      scan: (_) async => code,
    ),
    size: const Size(430, 1000),
  );

  Finder field(String key) => find.byKey(ValueKey('signin-$key'));

  Future<void> withKey(WidgetTester tester, Future<http.Response> Function(http.Request) server) async {
    await open(tester, server: server);
    await tapOn(tester, find.text('Mit API-Schlüssel verbinden'));
    await tester.enterText(field('address'), 'covey.example.org');
    await tester.enterText(field('key'), ' covey_k ');
    await tapOn(tester, find.text('Verbinden'));
  }

  testWidgets('a key that works connects to the address typed', (tester) async {
    await withKey(tester, (req) async {
      expect(req.headers['Authorization'], req.url.path == '/healthz' ? isNull : 'Bearer covey_k');
      return switch (req.url.path) {
        '/healthz' => http.Response('ok', 200),
        '/api/v1/auth/me' => FakeInstance.json({'Email': 'ada@example.org'}),
        _ => FakeInstance.json({'version': 'v1'}),
      };
    });
    expect(connected, ['https://covey.example.org covey_k']);
  });

  for (final (what, server, words) in <(String, http.Response? Function(String), String)>[
    ('no answer', (_) => null, 'Unter dieser Adresse antwortet nichts.'),
    (
      'a key that was revoked',
      (p) => p == '/healthz' ? http.Response('ok', 200) : FakeInstance.json({'error': 'unauthorized'}, 401),
      'Die Installation hat diesen Schlüssel nicht angenommen.',
    ),
    (
      'some other web server',
      (_) => http.Response('<html>Willkommen</html>', 200),
      'Dort antwortet etwas, aber es ist kein covey.',
    ),
  ]) {
    testWidgets('an API key with $what is said, and can be tried again', (tester) async {
      await withKey(tester, (req) async => server(req.url.path) ?? (throw http.ClientException('no route')));
      expect(find.text(words), findsOneWidget);
      expect(connected, isEmpty);
      expect(canPress(tester, 'Verbinden'), isTrue);
    });
  }

  testWidgets('a password goes to the address of one\'s own, once however often it is pressed', (tester) async {
    final asked = <String>[];
    final answer = Completer<Paired>();
    await open(
      tester,
      signIn: (at, email, password) {
        asked.add('$at $email $password');
        return answer.future;
      },
    );
    await tapOn(tester, find.text('Anmelden'));
    expect(asked, isEmpty, reason: 'nothing is filled in yet');

    await tapOn(tester, find.text('Eigene Installation? Adresse eingeben'));
    await tester.enterText(field('address'), 'covey.example.org/');
    await tester.enterText(field('email'), 'ada@example.org');
    await tester.enterText(field('password'), 'geheim');
    await tapOn(tester, find.text('Anmelden'));
    expect(canPress(tester, 'Anmelden…'), isFalse);
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await settle(tester);
    expect(asked, ['https://covey.example.org ada@example.org geheim']);
    answer.complete((key: 'covey_new', others: const <Profile>[]));
    await settle(tester);
    expect(connected, ['https://covey.example.org covey_new']);
    expect(find.text('geheim'), findsNothing);
  });

  testWidgets('each refusal has its own words, and an account without an organisation a way on', (tester) async {
    final opened = <Uri>[];
    final before = openBrowser;
    openBrowser = (uri) async {
      opened.add(uri);
      return true;
    };
    addTearDown(() => openBrowser = before);
    var problem = SignInProblem.tooMany;
    await open(tester, signIn: (_, _, _) async => throw SignInException(problem));
    await tester.enterText(field('email'), 'ada@example.org');
    await tester.enterText(field('password'), 'geheim');
    for (final (p, words) in [
      (SignInProblem.tooMany, 'Zu viele Fehlversuche.'),
      (SignInProblem.notCovey, 'es ist kein covey.'),
      (SignInProblem.unreachable, 'antwortet nichts.'),
    ]) {
      problem = p;
      await tapOn(tester, find.text('Anmelden'));
      expect(find.textContaining(words), findsOneWidget, reason: p.name);
      expect(find.text('Im Browser öffnen'), findsNothing);
    }
    problem = SignInProblem.noOrganisation;
    await tapOn(tester, find.text('Anmelden'));
    expect(find.textContaining('gehört noch zu keiner Organisation'), findsOneWidget);
    await tapOn(tester, find.text('Im Browser öffnen'));
    expect(opened.single.toString(), 'https://app.covey.work');
    expect(connected, isEmpty);
  });

  testWidgets('a code nobody scanned does nothing; one that cannot be redeemed says why', (tester) async {
    await open(tester);
    await tapOn(tester, find.text('QR-Code scannen'));
    expect(canPress(tester, 'Anmelden'), isTrue);
    await tester.pumpWidget(const SizedBox());

    await open(
      tester,
      code: PairingCode.parse('https://covey.example.org/pair?code=coveypair_x'),
      redeem: (_) async => throw ApiException(0, 'no route'),
    );
    await tapOn(tester, find.text('QR-Code scannen'));
    expect(find.text('Unter dieser Adresse antwortet nichts.'), findsOneWidget);
    expect(canPress(tester, 'QR-Code scannen'), isTrue);
    expect(connected, isEmpty);
  });

  testWidgets('a desktop has no code to scan', (tester) async {
    await open(tester, desktop: true);
    expect(find.text('QR-Code scannen'), findsNothing);
  });
}
