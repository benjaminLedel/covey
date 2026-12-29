import 'dart:convert';

import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/host.dart';
import 'package:covey_mobile/pairing.dart';
import 'package:covey_mobile/profile.dart';
import 'package:covey_mobile/provider_signin.dart';
import 'package:covey_mobile/screens/connect.dart';
import 'package:covey_mobile/signup.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fake_instance.dart';

// Signing in with Apple and Google (#1019).

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final at = Uri.parse('https://covey.example.org');
  const channel = MethodChannel('covey/signin');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    Host.debugOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
  });

  /// The instance: gives out a key for the secret behind the challenge only.
  MockClient instance(Uri Function() started) => MockClient((r) async {
    final sent = jsonDecode(r.body) as Map<String, dynamic>;
    final shown = base64Url.encode(sha256.convert(ascii.encode(sent['verifier'] as String)).bytes).replaceAll('=', '');
    return shown == started().queryParameters['app'] && sent['code'] == 'coveypair_x'
        ? FakeInstance.json({'token': 'covey_new'}, 201)
        : FakeInstance.json({'error': 'pairing code invalid, used or expired'}, 401);
  });

  group('in the window of the system', () {
    late Uri opened;
    setUp(() => Host.debugOverride = TargetPlatform.iOS);
    void ends(String? address) => messenger.setMockMethodCallHandler(channel, (call) async {
      opened = Uri.parse(call.arguments as String);
      return address;
    });

    test('a code becomes a key, with the secret of the challenge', () async {
      ends('covey://signin?code=coveypair_x');
      final paired = await ProviderSignIn.start(at, 'apple', lang: 'de', client: instance(() => opened));
      expect(paired!.key, 'covey_new');
      expect(opened.path, '/api/signin/apple/start');
      expect(opened.queryParameters['window'], '1');
      expect(opened.queryParameters['lang'], 'de');
      expect(opened.queryParameters['app'], hasLength(43));
    });

    test('closing the window or refusing at the provider is no error', () async {
      ends(null);
      expect(await ProviderSignIn.start(at, 'apple'), isNull);
      ends('covey://signin?error=cancelled');
      expect(await ProviderSignIn.start(at, 'apple'), isNull);
    });

    test('a refusal carries the word of the instance', () async {
      ends('covey://signin?error=signin_no_account');
      await expectLater(
        ProviderSignIn.start(at, 'google'),
        throwsA(isA<ProviderSignInException>().having((e) => e.code, 'code', 'signin_no_account')),
      );
    });
  });

  test('in the browser, the link of this instance is the answer and no other', () async {
    Host.debugOverride = TargetPlatform.windows;
    late Uri opened;
    final done = ProviderSignIn.start(at, 'google', client: instance(() => opened), browser: (u) async => opened = u);
    await pumpEventQueue();
    expect(opened.queryParameters.containsKey('window'), isFalse);
    expect(ProviderSignIn.answer(PairingCode(Uri.parse('https://evil.example'), 'coveypair_y')), isFalse);
    expect(ProviderSignIn.answer(PairingCode(at, 'coveypair_x')), isTrue);
    expect((await done)!.key, 'covey_new');
    expect(ProviderSignIn.answer(PairingCode(at, 'coveypair_x')), isFalse, reason: 'nobody waits any more');
  });

  test('the instance names its providers; unknown ones are left out', () async {
    final offer = await instanceOffer(
      at,
      client: MockClient((_) async => http.Response('{"mode":"off","signin":["apple","myspace"]}', 200)),
    );
    expect(offer.providers, ['apple']);
    expect(offer.mode, SignupMode.off);
  });

  Future<List<String>> open(WidgetTester tester, Future<Paired?> Function() answer, {List<String>? offered}) async {
    final connected = <String>[];
    await show(
      tester,
      ConnectScreen(
        desktop: false,
        onConnected: (i, k) async => connected.add('$i $k'),
        askOffer: (_) async => (mode: SignupMode.off, providers: offered ?? ['apple', 'google']),
        signInWith: (_, p, {lang = ''}) => answer(),
      ),
      size: const Size(430, 1100),
    );
    await settle(tester);
    return connected;
  }

  testWidgets('the first screen offers what the instance has, and connects', (tester) async {
    final connected = await open(tester, () async => (key: 'covey_new', others: const <Profile>[]));
    expect(find.text('Weiter mit Google'), findsOneWidget);
    await tapOn(tester, find.text('Weiter mit Apple'));
    expect(connected, ['https://app.covey.work covey_new']);
  });

  testWidgets('nothing offered, nothing shown', (tester) async {
    await open(tester, () async => null, offered: []);
    expect(find.byType(ProviderMark), findsNothing);
  });

  testWidgets('a refusal is said in words, and it can be tried again', (tester) async {
    Object error = const ProviderSignInException('signin_connect_first');
    final connected = await open(tester, () async => throw error);
    await tapOn(tester, find.text('Weiter mit Google'));
    expect(find.textContaining('Zu dieser Adresse gibt es schon ein Konto.'), findsOneWidget);
    error = const ProviderSignInException('something_new');
    await tapOn(tester, find.text('Weiter mit Google'));
    expect(find.textContaining('Die Anmeldung hat nicht geklappt.'), findsOneWidget);
    error = ApiException(0, '');
    await tapOn(tester, find.text('Weiter mit Google'));
    expect(find.text('Unter dieser Adresse antwortet nichts.'), findsOneWidget);
    expect(connected, isEmpty);
  });
}
