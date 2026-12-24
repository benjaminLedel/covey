import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/chrome.dart';
import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/photo.dart';
import 'package:covey_mobile/prefs.dart';
import 'package:covey_mobile/profile.dart';
import 'package:covey_mobile/screens/help.dart';
import 'package:covey_mobile/screens/home.dart';
import 'package:covey_mobile/screens/popover.dart';
import 'package:covey_mobile/screens/settings.dart';
import 'package:covey_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'system_font.dart';

// Several organisations (#417): a key belongs to one seat, so the app keeps a
// connection per organisation and switches between them.

http.Response _json(Object body) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    if (Platform.environment['SHOTS_DIR'] != null) await loadFontsForPictures();
  });

  test('a connection saved before #417 is taken over', () async {
    final store = MemoryProfileStore({'instance': 'https://c.example', 'api_key': 'covey_alt'});
    final all = await store.all();
    expect(all.single.key, 'covey_alt');
    expect((await store.read())?.key, 'covey_alt');
    // Written anew, the old single entries go.
    await store.write('https://c.example', 'covey_alt', orgId: 'org-a', label: 'Acme');
    expect(store.values.containsKey('api_key'), isFalse);
    expect((await store.all()).single.orgId, 'org-a', reason: 'the old connection learnt its organisation');
  });

  test('a second organisation is added, the same one replaced, and leaving one switches to the next', () async {
    final store = MemoryProfileStore();
    await store.write('https://c.example', 'k-a', orgId: 'org-a', label: 'Acme');
    await store.write('https://c.example', 'k-b', orgId: 'org-b', label: 'Globex');
    expect((await store.all()).map((p) => p.label), ['Acme', 'Globex']);
    expect((await store.active())?.label, 'Globex', reason: 'the one just paired is active');

    await store.write('https://c.example', 'k-a2', orgId: 'org-a', label: 'Acme');
    expect((await store.all()).length, 2, reason: 'a new pairing to the same organisation replaces its key');
    expect((await store.active())?.key, 'k-a2');

    await store.activate((await store.all()).last);
    expect((await store.active())?.label, 'Globex');
    await store.clear();
    expect((await store.all()).single.label, 'Acme', reason: 'only the active connection goes');
    expect((await store.active())?.label, 'Acme');
    await store.clear();
    expect(await store.all(), isEmpty);
    expect(await store.read(), isNull);
  });

  test('leaving takes the login with all its organisations, and nobody else (#895)', () async {
    final store = MemoryProfileStore();
    await store.write('https://c.example', 'k-x', orgId: 'org-x', label: 'Umbrella', account: 'other');
    await store.write('https://d.example', 'k-d', orgId: 'org-a', label: 'Acme', account: 'ada');
    await store.write('https://c.example', 'k-a', orgId: 'org-a', label: 'Acme', account: 'ada');
    await store.write('https://c.example', 'k-b', orgId: 'org-b', label: 'Globex', account: 'ada');
    await store.clear();
    expect((await store.all()).map((p) => p.key), ['k-x', 'k-d']);
  });

  for (final (name, size) in [('phone', const Size(402, 874)), ('wide', const Size(1280, 860))]) {
    testWidgets('the person switches the organisation in the menu, on a $name (#895)', (tester) async {
      Prefs.instance.inMemory({'tour.team': '1', 'level': 'standard'});
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final api = CoveyApi(
        Uri.parse('https://c.example'),
        'k-a',
        client: MockClient((req) async {
          final p = req.url.path;
          if (p.endsWith('/auth/me')) {
            return _json({
              'ID': 'h1',
              'DisplayName': 'Ada',
              'Role': 'org_admin',
              'TeamSurface': true,
              'OrgID': 'org-a',
            });
          }
          if (p.endsWith('/auth/memberships')) {
            return _json([
              for (final (id, n) in [('org-a', 'Acme'), ('org-b', 'Globex'), ('org-c', 'Initech')])
                {'org_id': id, 'org_name': n, 'role': 'org_admin'},
            ]);
          }
          if (p.endsWith('/inbox')) return _json({'items': [], 'pending': 0});
          if (p.endsWith('/me/threads')) return _json({'threads': []});
          if (p.endsWith('/conversations')) return _json({'conversations': []});
          if (p.endsWith('/agents') || p.endsWith('/departments')) return _json([]);
          return http.Response('', 404);
        }),
      );
      const a = Profile(instance: 'https://c.example', key: 'k-a', orgId: 'org-a', label: 'Acme');
      const b = Profile(instance: 'https://c.example', key: 'k-b', orgId: 'org-b', label: 'Globex');
      Profile? to;
      var all = 0;
      final strings = await tester.runAsync(() => Strings.load(const Locale('de')));
      final shot = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: shot,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: coveyThemeFor(Brightness.light, size.width).copyWith(platform: TargetPlatform.iOS),
            builder: (context, child) => StringsScope(strings: strings!, child: child!),
            home: HomeScreen(
              api: api,
              onDisconnect: () {},
              profiles: const [a, b],
              active: a,
              onSwitch: (p) => to = p,
              onAddOrganisation: () {},
              onConnectAll: () => all++,
            ),
          ),
        ),
      );
      Future<void> settle() async {
        for (var i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 60));
        }
      }

      Future<void> open() async {
        await tester.tap(find.byType(PersonPhoto).first);
        await settle();
      }

      await settle();
      await open();
      expect(find.byType(BottomSheet), name == 'phone' ? findsOneWidget : findsNothing);
      final here = tester.widget<MenuRow>(find.byKey(const ValueKey('org:https://c.example|org-a')));
      expect(here.selected, isTrue);
      final dir = Platform.environment['SHOTS_DIR'];
      if (dir != null) {
        await tester.runAsync(() async {
          final box = shot.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final data = await (await box.toImage(pixelRatio: 1.5)).toByteData(format: ui.ImageByteFormat.png);
          File('$dir/person-$name.png').writeAsBytesSync(data!.buffer.asUint8List());
        });
      }
      await tester.tap(find.byKey(const ValueKey('org:https://c.example|org-b')));
      await settle();
      expect(to?.key, 'k-b');

      // What is missing is one line, however many there are (#897).
      await open();
      await tester.tap(find.byKey(const ValueKey('seat:org-c')));
      await settle();
      expect(all, 1);

      // The introduction stands in the help, not in the menu (#951).
      await open();
      await tester.tap(find.byKey(const ValueKey('person-help')));
      await settle();
      expect(find.byType(HelpScreen), findsOneWidget);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('help-tour')),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      if (dir != null) {
        await tester.runAsync(() async {
          final box = shot.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final data = await (await box.toImage(pixelRatio: 1.5)).toByteData(format: ui.ImageByteFormat.png);
          File('$dir/help-$name.png').writeAsBytesSync(data!.buffer.asUint8List());
        });
      }
      tester.state<NavigatorState>(find.byType(Navigator).first).pop();
      await settle();

      await open();
      await tester.tap(find.byKey(const ValueKey('person-settings')));
      await settle();
      expect(find.byType(SettingsScreen), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('a menu stands at its button in a window drawn smaller (#895)', (tester) async {
    tester.view.physicalSize = const Size(1280, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    WindowZoom.scale.value = 0.85;
    addTearDown(() => WindowZoom.scale.value = 1);
    final strings = await tester.runAsync(() => Strings.load(const Locale('de')));
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => WindowZoom(
          child: StringsScope(strings: strings!, child: child!),
        ),
        theme: coveyTheme(Brightness.light),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomLeft,
            child: Builder(
              builder: (button) => TextButton(
                onPressed: () => showMenuAt<void>(button, at: menuAnchor(button), menu: const Text('menu')),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final gap = tester.getTopLeft(find.byType(TextButton)).dy - tester.getBottomLeft(find.text('menu')).dy;
    expect(gap, inInclusiveRange(10, 30), reason: 'just over the button');
  });

  testWidgets('the settings list the organisations and switch between them', (tester) async {
    final api = CoveyApi(
      Uri.parse('https://c.example'),
      'k-a',
      client: MockClient((req) async {
        if (req.url.path.endsWith('/auth/memberships')) {
          return _json([
            {'org_id': 'org-a', 'org_name': 'Acme', 'role': 'org_admin'},
            {'org_id': 'org-b', 'org_name': 'Globex', 'role': 'agent_owner'},
            {'org_id': 'org-c', 'org_name': 'Initech', 'role': 'auditor'},
          ]);
        }
        return _json({});
      }),
    );
    const a = Profile(instance: 'https://c.example', key: 'k-a', orgId: 'org-a', label: 'Acme');
    const b = Profile(instance: 'https://c.example', key: 'k-b', orgId: 'org-b', label: 'Globex');
    Profile? gewechselt;
    var hinzu = 0;
    var alle = 0;
    final strings = await tester.runAsync(() => Strings.load(const Locale('de')));
    await tester.pumpWidget(
      MaterialApp(
        theme: coveyTheme(Brightness.light),
        builder: (context, child) => StringsScope(strings: strings!, child: child!),
        home: SettingsScreen(
          api: api,
          me: Me(email: 'a@b.c', displayName: 'Ada', role: 'org_admin', teamSurface: true, orgId: 'org-a'),
          onDisconnect: () {},
          profiles: const [a, b],
          active: a,
          onSwitch: (p) => gewechselt = p,
          onAddOrganisation: () => hinzu++,
          onConnectAll: () => alle++,
        ),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.text('Acme'), findsOneWidget);
    expect(find.text('Globex'), findsOneWidget);
    // Initech is a seat without a connection here: named in the line that
    // connects all of them (#897).
    expect(find.text('Initech'), findsOneWidget);
    await tester.tap(find.text('Alle verbinden'));
    expect(alle, 1);
    await tester.tap(find.text('Globex'));
    expect(gewechselt?.label, 'Globex');
    await tester.ensureVisible(find.text('Weitere Organisation koppeln'));
    await tester.pump();
    await tester.tap(find.text('Weitere Organisation koppeln'));
    expect(hinzu, 1);
  });
}
