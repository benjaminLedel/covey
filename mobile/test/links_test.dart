import 'dart:async';
import 'dart:convert';

import 'package:covey_mobile/admin/targets_bits.dart';
import 'package:covey_mobile/computer.dart';
import 'package:covey_mobile/main.dart';
import 'package:covey_mobile/profile.dart';
import 'package:covey_mobile/screens/home.dart';
import 'package:covey_mobile/splash.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// The Keychain without a platform.
class _MemoryProfiles extends ProfileStore {
  ({String instance, String key})? saved;

  @override
  Future<({String instance, String key})?> read() async => saved;

  @override
  Future<void> write(
    String instance,
    String key, {
    String orgId = '',
    String label = '',
    String account = '',
    bool personal = false,
  }) async => saved = (instance: instance, key: key);

  @override
  Future<void> clear() async => saved = null;
}

void main() {
  testWidgets('a pairing link from outside is confirmed first, naming the host (#333)', (tester) async {
    final links = StreamController<Uri>();
    final profiles = _MemoryProfiles();
    await tester.runAsync(() async {
      await tester.pumpWidget(CoveyApp(profiles: profiles, links: links.stream));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    // Through the splash: the loading needs real time, the animation fake.
    for (var i = 0; i < 30 && find.byType(Splash).evaluate().isNotEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.byType(Splash), findsNothing);
    links.add(Uri.parse('https://evil.example/pair?code=coveypair_x'));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('evil.example'), findsWidgets, reason: 'the dialog names where the app would connect');

    await tester.tap(find.byType(TextButton).last);
    await tester.pump(const Duration(milliseconds: 300));
    expect(profiles.saved, isNull, reason: 'cancelled — nothing is connected');
    await links.close();
  });

  testWidgets('all organisations are connected in one step, and only by the answer to it (#897)', (tester) async {
    final links = StreamController<Uri>();
    final profiles = MemoryProfileStore();
    await profiles.write('https://c.example', 'covey_a', orgId: 'org-a', label: 'Acme');
    final opened = <Uri>[];
    final before = openBrowser;
    openBrowser = (uri) async {
      opened.add(uri);
      return true;
    };
    addTearDown(() => openBrowser = before);
    var redeemed = 0;
    final finished = <Object?>[];
    http.Response json(Object body, [int status = 200]) => http.Response(jsonEncode(body), status);
    final server = MockClient((req) async {
      final path = req.url.path.replaceFirst('/api/v1', '');
      if (path == '/me/connections/finish') {
        finished.add(jsonDecode(req.body));
        return json({
          'connection': {'provider': 'google', 'email': 'ada@example.org'},
        });
      }
      // The browser stands in the other organisation: its key comes first.
      if (path == '/auth/pair') {
        redeemed++;
        return json({
          'token': 'covey_b2',
          'others': [
            {'org_id': 'org-a', 'org_name': 'Acme', 'token': 'covey_a2'},
          ],
        }, 201);
      }
      final org = (req.headers['Authorization'] ?? '').contains('covey_a') ? 'org-a' : 'org-b';
      return switch (path) {
        '/version' => json({'version': 'v1', 'connect_app': true}),
        '/auth/me' => json({
          'ID': 'h-$org',
          'DisplayName': 'Ada',
          'Role': 'org_admin',
          'TeamSurface': true,
          'OrgID': org,
          'AccountID': 'ada',
        }),
        '/auth/memberships' => json([
          {'org_id': 'org-a', 'org_name': 'Acme', 'role': 'org_admin'},
          {'org_id': 'org-b', 'org_name': 'Globex', 'role': 'org_admin'},
        ]),
        '/inbox' => json({'items': [], 'pending': 0}),
        '/agents' || '/departments' => json([]),
        '/conversations' => json({'conversations': []}),
        _ => http.Response('', 404),
      };
    });
    await http.runWithClient(() async {
      Future<void> settle([int n = 12]) async {
        for (var i = 0; i < n; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      await tester.pumpWidget(CoveyApp(profiles: profiles, links: links.stream));
      for (var i = 0; i < 40 && find.byType(HomeScreen).evaluate().isEmpty; i++) {
        await settle(1);
      }
      await settle();
      tester.widget<HomeScreen>(find.byType(HomeScreen)).onConnectAll!();
      await settle();
      expect(opened.single.path, '/profile/app');
      final state = opened.single.queryParameters['state']!;
      expect(state.length, 32);

      Uri link(String host, String state) =>
          Uri.parse('covey://pair?instance=${Uri.encodeComponent('https://$host')}&code=coveypair_x&state=$state');

      // A stranger's link meanwhile is asked about, as any other.
      links.add(link('c.example', 'guessed'));
      await settle();
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextButton)));
      await settle();
      expect(redeemed, 0);

      links.add(link('c.example', state));
      await settle(20);
      expect(find.byType(AlertDialog), findsNothing);
      expect(redeemed, 1);
      expect({for (final p in await profiles.all()) p.orgId: p.key}, {'org-a': 'covey_a2', 'org-b': 'covey_b2'});
      expect((await profiles.active())?.orgId, 'org-a', reason: 'the app stays where it was');

      // A provider's sign-in coming back is finished with this login (#985).
      links.add(Uri.parse('covey://connect?state=app.s1&code=c1'));
      await settle();
      expect(finished, [
        {'state': 'app.s1', 'code': 'c1'},
      ]);
      expect(find.textContaining('ada@example.org'), findsOneWidget);
      links.add(Uri.parse('covey://connect?state=app.s1&error=access_denied'));
      await settle();
      expect(finished, hasLength(1));

      // The value is good for one use.
      links.add(link('c.example', state));
      await settle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(redeemed, 1);
      await tester.pumpWidget(const SizedBox());
      // This computer keeps offering itself for as long as the app runs.
      await tester.runAsync(() => ThisComputer.instance.attach(null, profiles));
      await settle(2);
    }, () => server);
    // Not awaited: its listener is gone, and the test's clock with it.
    unawaited(links.close());
  });
}
