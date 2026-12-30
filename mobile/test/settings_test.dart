import 'package:covey_mobile/activity.dart';
import 'package:covey_mobile/host.dart';
import 'package:covey_mobile/level.dart';
import 'package:covey_mobile/prefs.dart';
import 'package:covey_mobile/profile.dart';
import 'package:covey_mobile/screens/settings.dart';
import 'package:covey_mobile/speech_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'fake_instance.dart';

// The settings (#349): the ways out and between organisations, what each
// device and seat is shown, and the switches that reach the instance.

void main() {
  setUpAll(initializeDateFormatting);
  setUp(() {
    Prefs.instance.inMemory({'tour.team': '1', 'level': 'standard'});
    Host.debugOverride = TargetPlatform.iOS;
  });
  tearDown(() {
    Host.debugOverride = null;
    LevelPref.level.value = Level.standard;
  });

  FakeInstance instance() => FakeInstance({
    '/auth/memberships': [
      {'org_id': 'o1', 'org_name': 'Acme', 'role': 'org_admin'},
      {'org_id': 'o2', 'org_name': 'Globex', 'role': 'member'},
    ],
    '/speech/model': {'enabled': false},
    '/setup/state': {'engine_done': true, 'org_done': true, 'people_done': false},
    '/me/activity': {'sessions': []},
  });

  testWidgets('signing out is confirmed first', (tester) async {
    var out = 0;
    final on = instance();
    await show(
      tester,
      SettingsScreen(api: on.api, me: seat(), onDisconnect: () => out++),
      size: const Size(430, 4000),
    );
    await tapOn(tester, find.text('Abmelden'));
    await tapOn(tester, find.widgetWithText(TextButton, 'Abbrechen'));
    expect(out, 0);
    expect(find.byType(SettingsScreen), findsOneWidget);
    await tapOn(tester, find.text('Abmelden'));
    await tapOn(tester, find.widgetWithText(FilledButton, 'Abmelden'));
    expect(out, 1);
    expect(find.byType(SettingsScreen), findsNothing);
  });

  testWidgets('organisations without a connection here are offered together, connected ones to switch to', (
    tester,
  ) async {
    const acme = Profile(instance: 'https://c.example.org', key: 'covey_a', orgId: 'o1', label: 'Acme');
    const other = Profile(instance: 'https://other.example.org', key: 'covey_x', orgId: 'o9', label: 'Initech');
    final switched = <Profile>[];
    var all = 0;
    await show(
      tester,
      SettingsScreen(
        api: instance().api,
        me: seat(),
        onDisconnect: () {},
        profiles: const [acme, other],
        active: acme,
        onSwitch: switched.add,
        onConnectAll: () => all++,
      ),
      size: const Size(430, 4000),
    );
    expect(find.text('other.example.org'), findsOneWidget);
    await tapOn(tester, find.text('Initech'));
    expect(switched, [other]);
    expect(find.text('Globex'), findsOneWidget, reason: 'the seat without a connection is named');
    await tapOn(tester, find.text('Alle verbinden'));
    expect(all, 1);
  });

  testWidgets('the open setup is offered to who may do it, and nobody else', (tester) async {
    for (final (me, offered) in [
      (seat(), true),
      (seat(role: 'member'), false),
      (seat(personal: true), false),
      (seat(teamSurface: false), false),
    ]) {
      final on = instance();
      await show(
        tester,
        SettingsScreen(api: on.api, me: me, onDisconnect: () {}, onTour: () {}, onSetup: (_) {}),
        size: const Size(430, 4000),
      );
      expect(find.text('2 von 3 erledigt'), offered ? findsOneWidget : findsNothing, reason: me.role);
      expect(on.asked.contains('/setup/state'), offered);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('a personal workspace shows its usage as a share, and leads there', (tester) async {
    var went = 0;
    for (final personal in [false, true]) {
      final on = FakeInstance({
        '/speech/model': {'enabled': false},
        '/me/activity': {'sessions': []},
        '/me/workspace': {
          'connected': true,
          'open': true,
          'limit_usd': 20,
          'spent_usd': 5,
          'renews_at': '2027-01-01T12:00:00Z',
        },
      });
      await show(
        tester,
        SettingsScreen(
          api: on.api,
          me: seat(personal: personal),
          onDisconnect: () {},
          onUsage: () => went++,
        ),
        size: const Size(430, 4000),
      );
      expect(find.textContaining('25 % verbraucht'), personal ? findsOneWidget : findsNothing);
      expect(find.textContaining(r'$'), findsNothing);
      if (personal) await tapOn(tester, find.byKey(const ValueKey('settings-usage')));
      await tester.pumpWidget(const SizedBox());
    }
    expect(went, 1);
  });

  testWidgets('the level is chosen here; the one of the conversations only on the technical level', (tester) async {
    await show(
      tester,
      SettingsScreen(api: instance().api, me: seat(), onDisconnect: () {}),
      size: const Size(430, 4000),
    );
    expect(find.byKey(const ValueKey('chat-level:simple')), findsNothing);
    await tapOn(tester, find.byKey(const ValueKey('level:tech')));
    expect(LevelPref.level.value, Level.tech);
    await tapOn(tester, find.byKey(const ValueKey('chat-level:simple')));
    expect(LevelPref.inChat, Level.simple);
    expect(LevelPref.level.value, Level.tech);
    await tapOn(tester, find.byKey(const ValueKey('level:simple')));
    expect(find.byKey(const ValueKey('chat-level:simple')), findsNothing);
  });

  testWidgets('switching notifications off takes the device back at the instance', (tester) async {
    Prefs.instance.inMemory({'push.token': 'token-1'});
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('covey/push'),
      (_) async => null,
    );
    await show(
      tester,
      SettingsScreen(api: instance().api, me: seat(), onDisconnect: () {}),
      size: const Size(430, 4000),
    );
    final row = find.widgetWithText(Row, 'Mitteilungen erhalten').last;
    await tapOn(tester, find.descendant(of: row, matching: find.byWidgetPredicate((w) => w is Switch)));
    expect(await Prefs.instance.read('push.off'), 'true');
    expect(await Prefs.instance.read('push.token'), isNull);
  });

  testWidgets('a wide window shows one area at a time, with the way out at the account', (tester) async {
    await show(
      tester,
      SettingsScreen(api: instance().api, me: seat(), onDisconnect: () {}),
      size: wide,
    );
    expect(find.text('Abmelden'), findsOneWidget);
    expect(find.byKey(const ValueKey('level:tech')), findsNothing);
    await tapOn(tester, find.byKey(const ValueKey('settings:view')));
    expect(find.byKey(const ValueKey('level:tech')), findsOneWidget);
    expect(find.text('Abmelden'), findsNothing);
    expect(find.byKey(const ValueKey('settings:activity')), findsNothing, reason: 'the activity log is the Mac\'s');
  });

  testWidgets('without the team surface there is no level, no notification, and the reason', (tester) async {
    await show(
      tester,
      SettingsScreen(
        api: instance().api,
        me: seat(teamSurface: false, role: 'auditor'),
        onDisconnect: () {},
      ),
      size: const Size(430, 4000),
    );
    expect(find.textContaining('Kollegen und Gespräche sind in dieser Organisation nicht'), findsOneWidget);
    expect(find.text('Auditor'), findsOneWidget);
    expect(find.byKey(const ValueKey('level:tech')), findsNothing);
    expect(find.text('Mitteilungen erhalten'), findsNothing);
  });

  testWidgets('speech switched off on the instance is said, and nothing offered to load', (tester) async {
    await show(
      tester,
      SettingsScreen(api: instance().api, me: seat(), onDisconnect: () {}),
      size: const Size(430, 4000),
    );
    await SpeechModel.instance.refresh(instance().api);
    await settle(tester);
    expect(find.text('Auf dieser covey-Instanz ist die Spracherkennung ausgeschaltet.'), findsOneWidget);
    expect(find.text('Laden'), findsNothing);
  });

  testWidgets('the activity log on the Mac is deleted only after a yes, and a refusal is said', (tester) async {
    Host.debugOverride = TargetPlatform.macOS;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('covey/flow'),
      (call) async => call.method == 'timeZone' ? 'Europe/Berlin' : null,
    );
    final on = instance()..fail['DELETE /me/activity'] = (500, 'Die Datenbank antwortet nicht');
    await ActivityRecorder.instance.attach(on.api);
    addTearDown(ActivityRecorder.instance.detach);
    await show(
      tester,
      SettingsScreen(api: on.api, me: seat(), onDisconnect: () {}, area: 'activity'),
      size: wide,
    );
    await tapOn(tester, find.text('Alle Aktivitäten löschen'));
    await tapOn(tester, find.widgetWithText(TextButton, 'Abbrechen'));
    expect(on.writes, isEmpty);

    await tapOn(tester, find.text('Alle Aktivitäten löschen'));
    await tapOn(tester, find.widgetWithText(FilledButton, 'Löschen'));
    expect(on.writes.single, wrote('DELETE /me/activity'));
    expect(find.text('Die Datenbank antwortet nicht'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
