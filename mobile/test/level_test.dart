import 'dart:convert';

import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/level.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/prefs.dart';
import 'package:covey_mobile/screens/settings.dart';
import 'package:covey_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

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
  setUp(() => LevelPref.level.value = Level.standard);
  tearDown(() {
    LevelPref.level.value = Level.standard;
    Prefs.instance.inMemory({'tour.team': '1', 'level': 'standard'});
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
