import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/level.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/prefs.dart';
import 'package:covey_mobile/screens/settings.dart';
import 'package:covey_mobile/theme.dart';
import 'package:covey_mobile/ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'system_font.dart';

// The three levels of detail (#869): a preference of the device, chosen in
// the settings.

Future<Widget> _app(Widget home) async {
  final strings = await Strings.load(const Locale('de'));
  return MaterialApp(
    theme: coveyTheme(Brightness.light),
    builder: (context, child) => StringsScope(strings: strings, child: child!),
    home: home,
  );
}

http.Response _json(Object body) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

final _me = Me(email: 'a@b.c', displayName: 'Ada', role: 'org_admin', teamSurface: true);

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    if (Platform.environment['SHOTS_DIR'] != null) await loadFontsForPictures();
  });
  setUp(() => LevelPref.level.value = Level.standard);
  tearDown(() {
    LevelPref.level.value = Level.standard;
    Prefs.instance.inMemory({'tour.team': '1', 'level': 'standard'});
  });

  test('the account keeps the level, and the device follows it (#931)', () async {
    final sent = <String>[];
    var online = true;
    final api = CoveyApi(
      Uri.parse('http://instance.test'),
      'key',
      client: MockClient((r) async {
        if (!online) throw http.ClientException('offline');
        sent.add('${r.method} ${r.url.path} ${r.body}');
        return http.Response('', 204);
      }),
    );
    Me me(String? level) => Me.fromJson({'Role': 'member', 'Level': ?level});
    Future<void> settled() => Future<void>.delayed(Duration.zero);

    // Chosen elsewhere: it applies here, and nobody is asked.
    Prefs.instance.inMemory();
    await LevelPref.sync(api, me('tech'));
    expect(LevelPref.level.value, Level.tech);
    expect(await LevelPref.chosen(), isTrue);
    expect(sent, isEmpty);

    // Nobody chose anywhere: the question is still open.
    Prefs.instance.inMemory();
    await LevelPref.sync(api, me(''));
    expect(await LevelPref.chosen(), isFalse);

    // Chosen on this device before the account kept it: handed over.
    Prefs.instance.inMemory({'level': 'simple'});
    LevelPref.level.value = Level.standard;
    await LevelPref.sync(api, me(''));
    expect(sent.single, 'PUT /api/v1/auth/me/level {"level":"simple"}');

    // Changed without a connection: not overwritten, and sent with the next.
    sent.clear();
    online = false;
    await LevelPref.set(Level.tech);
    await settled();
    online = true;
    await LevelPref.sync(api, me('simple'));
    expect(LevelPref.level.value, Level.tech);
    expect(sent.single, contains('"tech"'));
    await LevelPref.sync(api, me('standard'));
    expect(LevelPref.level.value, Level.standard, reason: 'the account has it now, and what it says applies again');

    // An instance that does not know the level leaves it with the device.
    sent.clear();
    await LevelPref.sync(api, me(null));
    await LevelPref.set(Level.simple);
    await settled();
    expect(sent, isEmpty);
  });

  test('the conversations have a choice of their own on the technical level (#960)', () async {
    final sent = <String>[];
    final api = CoveyApi(
      Uri.parse('http://instance.test'),
      'key',
      client: MockClient((r) async {
        sent.add(r.body);
        return http.Response('', 204);
      }),
    );
    Me me(String level, String? chat) => Me.fromJson({'Role': 'member', 'Level': level, 'ChatLevel': ?chat});
    Future<void> settled() => Future<void>.delayed(Duration.zero);
    addTearDown(() => LevelPref.chat.value = null);

    Prefs.instance.inMemory();
    await LevelPref.sync(api, me('tech', ''));
    expect(LevelPref.inChat, Level.tech);
    await LevelPref.setChat(Level.simple);
    await settled();
    expect(sent.single, '{"level":"tech","chat":"simple"}');
    expect(LevelPref.inChat, Level.simple);
    LevelPref.level.value = Level.standard;
    expect(LevelPref.inChat, Level.standard, reason: 'only the technical level has it');
    await LevelPref.sync(api, me('tech', 'standard'));
    expect(LevelPref.inChat, Level.standard);

    // An instance from before it is sent the level alone.
    sent.clear();
    await LevelPref.sync(api, me('tech', null));
    await LevelPref.setChat(Level.simple);
    await settled();
    expect(sent.single, '{"level":"tech"}');
  });

  test('the level is standard until chosen, is kept on the device and tells its listeners', () async {
    Prefs.instance.inMemory();
    await LevelPref.load();
    expect(LevelPref.level.value, Level.standard);

    final heard = <Level>[];
    void listen() => heard.add(LevelPref.level.value);
    LevelPref.level.addListener(listen);
    await LevelPref.set(Level.tech);
    LevelPref.level.removeListener(listen);
    expect(heard, [Level.tech]);
    expect(await Prefs.instance.read('level'), 'tech');

    // A new start reads what was chosen; something unreadable is the default.
    LevelPref.level.value = Level.standard;
    await LevelPref.load();
    expect(LevelPref.level.value, Level.tech);
    await Prefs.instance.write('level', 'expert');
    await LevelPref.load();
    expect(LevelPref.level.value, Level.standard);
  });

  test('a level reaches the ones below it', () {
    expect(Level.simple.atLeast(Level.standard), isFalse);
    expect(Level.standard.atLeast(Level.standard), isTrue);
    expect(Level.tech.atLeast(Level.standard), isTrue);
    expect(Level.standard.atLeast(Level.tech), isFalse);
  });

  testWidgets('the settings keep clear of a status bar at the side, and to a column', (tester) async {
    addTearDown(tester.view.reset);
    final api = CoveyApi(Uri.parse('https://c.example'), 'k', client: MockClient((_) async => _json({})));
    // The iPhone Duo's displays: outer, inner on its side, inner upright.
    for (final (size, right) in const [(Size(466, 678), 84.0), (Size(951, 669), 84.0), (Size(669, 951), 0.0)]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.view.padding = FakeViewPadding(right: right, bottom: 34);
      await tester.pumpWidget(
        await tester.runAsync(() => _app(SettingsScreen(api: api, me: _me, onDisconnect: () {}))) as Widget,
      );
      await _settle(tester);
      expect(tester.takeException(), isNull, reason: '$size');
      final group = tester.getRect(find.byType(InsetGroup).first);
      expect(group.right, lessThanOrEqualTo(size.width - right), reason: '$size');
      expect(group.width, lessThanOrEqualTo(640), reason: '$size');
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('on a wide window the areas stand beside the chosen one (#899)', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    // The size of the log is read from a folder.
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(paths, (_) async => Directory.systemTemp.path);
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(paths, null));
    final api = CoveyApi(Uri.parse('https://c.example'), 'k', client: MockClient((_) async => _json({})));
    for (final size in const [Size(1440, 900), Size(1024, 768)]) {
      tester.view.physicalSize = size;
      final shot = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: shot,
          child:
              await tester.runAsync(() => _app(SettingsScreen(api: api, me: _me, onDisconnect: () {}, onTour: () {})))
                  as Widget,
        ),
      );
      await _settle(tester);
      Future<void> picture(String name) async {
        final dir = Platform.environment['SHOTS_DIR'];
        if (dir == null) return;
        await tester.runAsync(() async {
          final box = shot.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final data = await (await box.toImage()).toByteData(format: ui.ImageByteFormat.png);
          File('$dir/set-$name-${size.width.round()}.png').writeAsBytesSync(data!.buffer.asUint8List());
        });
      }

      expect(find.byKey(const ValueKey('level:tech')), findsNothing, reason: 'another area');
      await picture('account');
      for (final area in ['speech', 'diagnostics', 'view']) {
        await tester.tap(find.byKey(ValueKey('settings:$area')));
        await _settle(tester);
        expect(tester.takeException(), isNull, reason: '$area at $size');
        await picture(area);
      }
      expect(find.byKey(const ValueKey('level:tech')), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('the settings offer the three levels, and a tap chooses one', (tester) async {
    final api = CoveyApi(Uri.parse('https://c.example'), 'k', client: MockClient((_) async => _json({})));
    await tester.pumpWidget(
      await tester.runAsync(() => _app(SettingsScreen(api: api, me: _me, onDisconnect: () {}))) as Widget,
    );
    await _settle(tester);
    await tester.scrollUntilVisible(find.text('Technisch'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.text('Einfach'), findsOneWidget);
    expect(find.text('Standard'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('level:tech')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('level:tech')));
    await _settle(tester);
    expect(LevelPref.level.value, Level.tech);
    expect(await Prefs.instance.read('level'), 'tech');
    await tester.pumpWidget(const SizedBox());
  });
}
