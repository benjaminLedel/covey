import 'dart:convert';

import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/pairing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('PairingCode.parse', () {
    test('reads what the web puts into the QR code', () {
      // The same string as pairingPayload() in web/src/components/MobilePairing.tsx.
      final p = PairingCode.parse('covey://pair?instance=https%3A%2F%2Fapp.covey.work&code=coveypair_abc-_');
      expect(p!.instance.toString(), 'https://app.covey.work');
      expect(p.code, 'coveypair_abc-_');
    });

    test('reads the https link of the QR code (#333), also under a path', () {
      final p = PairingCode.parse('https://app.covey.work/pair?code=coveypair_abc');
      expect(p!.instance.toString(), 'https://app.covey.work');
      expect(p.code, 'coveypair_abc');
      expect(
        PairingCode.parse('https://x.org:8443/covey/pair?code=coveypair_a')!.instance.toString(),
        'https://x.org:8443/covey',
      );
      expect(PairingCode.parse('https://app.covey.work/team/x?code=coveypair_abc'), isNull);
    });

    test('ignores QR codes that are not covey pairing codes', () {
      expect(PairingCode.parse('https://example.org'), isNull);
      expect(PairingCode.parse('WIFI:S:office;T:WPA;P:secret;;'), isNull);
      expect(PairingCode.parse('covey://pair?instance=https%3A%2F%2Fx.org&code=covey_akey'), isNull);
    });

    test('a QR code does not lift the HTTPS rule', () {
      expect(
        () => PairingCode.parse('covey://pair?instance=http%3A%2F%2Fevil.example&code=coveypair_x'),
        throwsFormatException,
      );
    });
  });

  test('redeeming posts the code and the device, without a badge, and returns the key', () async {
    late http.Request seen;
    final paired = await redeemPairing(
      PairingCode(Uri.parse('https://app.covey.work'), 'coveypair_x'),
      device: 'Adas iPhone (iOS)',
      client: MockClient((req) async {
        seen = req;
        // UTF-8 as the instance sends it — the key name carries a '·'.
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'token': 'covey_new',
              'name': 'Mobile app · Adas iPhone (iOS)',
              'others': [
                {'org_id': 'org-b', 'org_name': 'Globex', 'token': 'covey_b'},
              ],
            }),
          ),
          201,
        );
      }),
    );
    expect(paired.key, 'covey_new');
    // One connection per organisation of the person (#895).
    final other = paired.others.single;
    expect(
      (other.instance, other.key, other.orgId, other.label),
      ('https://app.covey.work', 'covey_b', 'org-b', 'Globex'),
    );
    expect(seen.url.toString(), 'https://app.covey.work/api/v1/auth/pair');
    expect(seen.headers.containsKey('Authorization'), isFalse);
    expect(jsonDecode(seen.body), {'code': 'coveypair_x', 'device': 'Adas iPhone (iOS)', 'all_orgs': true});
  });

  test('a refused code is an ApiException with its status', () async {
    await expectLater(
      redeemPairing(
        PairingCode(Uri.parse('https://c.example'), 'coveypair_x'),
        device: 'd',
        client: MockClient((_) async => http.Response('{"error":"pairing code invalid, used or expired"}', 401)),
      ),
      throwsA(isA<ApiException>().having((e) => e.status, 'status', 401)),
    );
  });

  test('a thread link names its agent, in both shapes', () {
    const id = '11111111-2222-3333-4444-555555555555';
    expect(threadLinkAgent(Uri.parse('https://app.covey.work/team/$id')), id);
    expect(threadLinkAgent(Uri.parse('covey://team/$id')), id);
    expect(threadLinkAgent(Uri.parse('https://app.covey.work/team/not-an-id')), isNull);
    expect(threadLinkAgent(Uri.parse('https://app.covey.work/agents/$id')), isNull);
  });

  group('signing in with a password (#912)', () {
    final at = Uri.parse('https://app.covey.work');
    http.Response json(int status, Object body, [Map<String, String> headers = const {}]) =>
        http.Response(jsonEncode(body), status, headers: headers);
    const cookie = {'set-cookie': 'other=1; Path=/, covey_session=s3ss10n; Path=/; HttpOnly; Secure; SameSite=Strict'};

    test('opens a session, takes a key through a pairing code, and ends the session', () async {
      final seen = <http.Request>[];
      final paired = await signInWithPassword(
        at,
        ' ada@example.org ',
        'geheim',
        device: 'Adas iPhone (iOS)',
        client: MockClient((req) async {
          seen.add(req);
          return switch (req.url.path) {
            '/api/v1/auth/login' => json(200, {'Email': 'ada@example.org'}, cookie),
            '/api/v1/auth/pairings' => json(201, {'code': 'coveypair_x'}),
            '/api/v1/auth/pair' => json(201, {'token': 'covey_new'}),
            '/api/v1/auth/logout' => json(200, {'ok': true}),
            _ => json(404, {}),
          };
        }),
      );
      expect(paired.key, 'covey_new');
      expect(seen.map((r) => r.url.pathSegments.last), ['login', 'pairings', 'pair', 'logout']);
      expect(jsonDecode(seen.first.body), {'email': 'ada@example.org', 'password': 'geheim'});
      expect(seen[1].headers['Cookie'], 'covey_session=s3ss10n');
      expect(seen[2].headers.containsKey('Cookie'), isFalse, reason: 'the code is the badge');
      expect(seen[3].headers['Cookie'], 'covey_session=s3ss10n');
      expect(seen.skip(1).any((r) => r.body.contains('geheim')), isFalse);
    });

    test('says what went wrong', () async {
      Future<SignInProblem> problem(int login, {int pairings = 201}) async {
        try {
          await signInWithPassword(
            at,
            'a',
            'b',
            client: MockClient(
              (req) async => req.url.path.endsWith('/login')
                  ? json(login, {}, login == 200 ? cookie : const {})
                  : json(req.url.path.endsWith('/pairings') ? pairings : 200, {}),
            ),
          );
        } on SignInException catch (e) {
          return e.problem;
        }
        fail('must not sign in');
      }

      expect(await problem(401), SignInProblem.credentials);
      expect(await problem(409), SignInProblem.singleSignOn);
      expect(await problem(429), SignInProblem.tooMany);
      expect(await problem(404), SignInProblem.notCovey);
      expect(await problem(200, pairings: 409), SignInProblem.noOrganisation);
      expect(await problem(200), SignInProblem.notCovey, reason: 'an answer without a code');
    });

    test('ends the session also when no key came of it', () async {
      var out = 0;
      await expectLater(
        signInWithPassword(
          at,
          'a',
          'b',
          client: MockClient((req) async {
            if (req.url.path.endsWith('/logout')) out++;
            return req.url.path.endsWith('/login') ? json(200, {}, cookie) : json(500, {});
          }),
        ),
        throwsA(isA<SignInException>()),
      );
      expect(out, 1);
    });
  });
}
