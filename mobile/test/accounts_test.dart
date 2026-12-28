import 'dart:async';
import 'dart:convert';

import 'package:covey_mobile/admin/targets_bits.dart';
import 'package:covey_mobile/computer.dart';
import 'package:covey_mobile/main.dart';
import 'package:covey_mobile/prefs.dart';
import 'package:covey_mobile/profile.dart';
import 'package:covey_mobile/screens/connect.dart';
import 'package:covey_mobile/screens/home.dart';
import 'package:covey_mobile/screens/thread.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// The whole app with several connections: switching, leaving one of them, and
// what a link from outside may and may not do.

const _kim = '11111111-2222-3333-4444-555555555555';

class _World {
  _World(this.tester);

  final WidgetTester tester;
  final links = StreamController<Uri>();
  final profiles = MemoryProfileStore();

  /// Every request as `key METHOD host/path`.
  final seen = <String>[];
  int pairing = 201;
  bool teamSurface = true;

  /// The instance does not answer at all.
  bool gone = false;
  Map<String, Object?> version = {'version': 'v1', 'connect_app': true};

  http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  late final server = MockClient((req) async {
    final key = (req.headers['Authorization'] ?? '').replaceFirst('Bearer ', '');
    final path = req.url.path.replaceFirst('/api/v1', '');
    seen.add('$key ${req.method} ${req.url.host}$path');
    if (gone) throw http.ClientException('no route to host');
    final org = key.split('_').last;
    return switch (path) {
      '/auth/pair' => _json(pairing == 201 ? {'token': 'covey_globex'} : {'error': 'used'}, pairing),
      '/version' => _json(version),
      '/auth/me' => _json({
        'ID': 'h-$org',
        'Email': 'ada@example.org',
        'DisplayName': 'Ada',
        'Role': 'org_admin',
        'TeamSurface': teamSurface,
        'OrgID': org,
        'AccountID': 'login-$org',
      }),
      '/auth/memberships' => _json([
        {'org_id': 'acme', 'org_name': 'Acme', 'role': 'org_admin'},
        {'org_id': 'globex', 'org_name': 'Globex', 'role': 'org_admin'},
      ]),
      '/inbox' => _json({'items': [], 'pending': 0}),
      '/agents' => _json([
        {'id': _kim, 'slug': 'kim', 'display_name': 'Kim', 'status': 'sleeping', 'hired_at': '2026-01-01T00:00:00Z'},
      ]),
      '/agents/$_kim/thread' => _json({'pending': false, 'tasks': [], 'entries': []}),
      '/departments' => _json([]),
      '/conversations' => _json({'conversations': []}),
      _ => _json({'error': 'not found'}, 404),
    };
  });

  Future<void> save(String org, {String host = 'c.example.org'}) =>
      profiles.write('https://$host', 'covey_$org', orgId: org, label: org, account: 'login-$org');

  Future<void> settle([int n = 12]) async {
    for (var i = 0; i < n; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Runs [act] in the app, started and past its splash unless [splash].
  Future<void> run(Future<void> Function() act, {bool splash = false}) async {
    tester.platformDispatcher.localeTestValue = const Locale('de');
    addTearDown(tester.platformDispatcher.clearLocaleTestValue);
    await http.runWithClient(() async {
      await tester.pumpWidget(CoveyApp(profiles: profiles, links: links.stream));
      if (!splash) await started();
      await act();
      await tester.pumpWidget(const SizedBox());
      // This computer keeps offering itself for as long as the app runs.
      await tester.runAsync(() => ThisComputer.instance.attach(null, profiles));
      await settle(2);
    }, () => server);
    unawaited(links.close());
  }

  Future<void> started() async {
    bool there(Type t) => find.byType(t).evaluate().isNotEmpty;
    for (var i = 0; i < 60 && !there(HomeScreen) && !there(ConnectScreen); i++) {
      await settle(1);
    }
    await settle();
  }

  /// The home screen, also with a page over it.
  HomeScreen get home => tester.widget<HomeScreen>(find.byType(HomeScreen, skipOffstage: false));
  Future<void> link(String uri) async {
    links.add(Uri.parse(uri));
    await settle();
  }
}

void main() {
  setUp(() => Prefs.instance.inMemory({'tour.team': '1', 'level': 'standard'}));

  testWidgets('switching closes what was open and speaks with the other key from then on', (tester) async {
    final w = _World(tester);
    await w.save('globex', host: 'globex.example.org');
    await w.save('acme');
    await w.run(() async {
      await w.link('covey://team/$_kim');
      expect(find.byType(ThreadScreen), findsOneWidget);

      final globex = (await w.profiles.all()).firstWhere((p) => p.orgId == 'globex');
      w.home.onSwitch!(globex);
      await w.settle();
      expect(find.byType(ThreadScreen), findsNothing, reason: 'a conversation of the organisation left');
      expect(w.home.active?.orgId, 'globex');

      w.seen.clear();
      await w.link('covey://team/$_kim');
      expect(w.seen, isNotEmpty);
      expect(w.seen.where((s) => !s.startsWith('covey_globex GET globex.example.org')), isEmpty);
      expect((await w.profiles.active())?.orgId, 'globex', reason: 'the next start opens there');
    });
  });

  testWidgets('leaving one login moves on to the other, and to signing in after the last', (tester) async {
    final w = _World(tester);
    await w.save('globex');
    await w.save('acme');
    await w.run(() async {
      w.home.onDisconnect();
      await w.settle();
      expect(find.byType(ConnectScreen), findsNothing);
      expect(w.home.active?.orgId, 'globex');
      expect([for (final p in await w.profiles.all()) p.key], ['covey_globex']);

      w.home.onDisconnect();
      await w.settle();
      expect(find.byType(ConnectScreen), findsOneWidget);
      expect(await w.profiles.all(), isEmpty);
    });
  });

  testWidgets('another organisation is added beside the one there is', (tester) async {
    final w = _World(tester);
    await w.save('acme');
    await w.run(() async {
      w.home.onAddOrganisation!();
      await w.settle();
      expect(find.byType(BackButton), findsOneWidget, reason: 'the way back into the app');
      await tester.runAsync(
        () => tester
            .widget<ConnectScreen>(find.byType(ConnectScreen))
            .onConnected(Uri.parse('https://c.example.org'), 'covey_globex'),
      );
      await w.settle();
      expect(find.byType(ConnectScreen), findsNothing);
      expect(w.home.active?.label, 'Globex');
      expect([for (final p in await w.profiles.all()) p.orgId], ['acme', 'globex']);
    });
  });

  testWidgets('a pairing link that was used already changes nothing and says so', (tester) async {
    final w = _World(tester)..pairing = 401;
    await w.save('acme');
    await w.run(() async {
      await w.link('https://other.example.org/pair?code=coveypair_x');
      expect(find.text('Mit other.example.org koppeln?'), findsOneWidget);
      expect(find.textContaining('Das ersetzt die Verbindung zu c.example.org.'), findsOneWidget);
      expect(w.seen.where((s) => s.contains('other.example.org')), isEmpty, reason: 'nothing is asked before the yes');

      await tester.tap(find.widgetWithText(FilledButton, 'Koppeln'));
      await w.settle();
      expect(find.textContaining('Dieser Code ist ungültig'), findsOneWidget);
      expect([for (final p in await w.profiles.all()) p.key], ['covey_acme']);
      expect(w.home.api.base.host, 'c.example.org');
    });
  });

  testWidgets('a confirmed pairing link connects, and one to plain http is refused at once', (tester) async {
    final w = _World(tester);
    await w.run(() async {
      expect(find.byType(ConnectScreen), findsOneWidget);
      await w.link('covey://pair?instance=http%3A%2F%2Fother.example.org&code=coveypair_x');
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Nur HTTPS-Adressen.'), findsOneWidget);
      expect(w.seen.where((s) => s.contains('other.example.org')), isEmpty);

      await w.link('https://other.example.org/pair?code=coveypair_x');
      await tester.tap(find.widgetWithText(FilledButton, 'Koppeln'));
      await w.settle();
      expect(w.home.api.base.host, 'other.example.org');
      expect((await w.profiles.active())?.key, 'covey_globex');
    });
  });

  testWidgets('a link opens a conversation of this instance only, and only where there are any', (tester) async {
    final w = _World(tester);
    await w.save('acme');
    await w.run(() async {
      w.seen.clear();
      await w.link('https://other.example.org/team/$_kim');
      expect(find.byType(ThreadScreen), findsNothing);
      expect(w.seen.where((s) => s.contains('other.example.org')), isEmpty);

      // An agent this seat does not see, and a conversation it is no member of.
      await w.link('https://c.example.org/team/99999999-2222-3333-4444-555555555555');
      await w.link('https://c.example.org/team/c/99999999-2222-3333-4444-555555555555');
      expect(find.byType(ThreadScreen), findsNothing);

      w.teamSurface = false;
      await w.link('https://c.example.org/team/$_kim');
      expect(find.byType(ThreadScreen), findsNothing);

      w.teamSurface = true;
      await w.link('https://c.example.org/team/$_kim');
      expect(find.byType(ThreadScreen), findsOneWidget);
    });
  });

  testWidgets('a link the app was started by waits for the app', (tester) async {
    final w = _World(tester);
    await w.save('acme');
    await w.run(splash: true, () async {
      w.links.add(Uri.parse('covey://team/$_kim'));
      await w.started();
      expect(find.byType(ThreadScreen), findsOneWidget);
    });
  });

  testWidgets('connecting all organisations says when the instance is too old or away', (tester) async {
    final opened = <Uri>[];
    final before = openBrowser;
    openBrowser = (uri) async {
      opened.add(uri);
      return true;
    };
    addTearDown(() => openBrowser = before);
    final w = _World(tester)..version = {'version': 'v0'};
    await w.save('acme');
    await w.run(() async {
      w.home.onConnectAll!();
      await w.settle();
      expect(find.textContaining('Dieser Server muss dafür erst aktualisiert werden.'), findsOneWidget);
      ScaffoldMessenger.of(tester.element(find.byType(HomeScreen))).clearSnackBars();

      w.gone = true;
      w.home.onConnectAll!();
      await w.settle();
      expect(find.text('Unter dieser Adresse antwortet nichts.'), findsOneWidget);
      expect(opened, isEmpty);
    });
  });
}
