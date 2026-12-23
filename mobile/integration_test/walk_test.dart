import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:covey_mobile/admin/areas.dart';
import 'package:covey_mobile/face.dart';
import 'package:covey_mobile/icons.dart';
import 'package:covey_mobile/level.dart';
import 'package:covey_mobile/main.dart' as app;
import 'package:covey_mobile/pdf.dart';
import 'package:covey_mobile/photo.dart';
import 'package:covey_mobile/profile.dart';
import 'package:covey_mobile/screens/agent_tools.dart';
import 'package:covey_mobile/screens/onboarding.dart';
import 'package:covey_mobile/screens/settings.dart';
import 'package:covey_mobile/screens/thread.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

// A walk through the running app on a device: a simulator, or the Mac. The
// widget tests draw the screens with a fake instance; this starts the real
// app against a real one and goes where a person goes first.
//
//   flutter test integration_test/walk_test.dart -d <device> \
//     --dart-define=COVEY_INSTANCE=http://localhost:8494 --dart-define=COVEY_KEY=covey_…
//
// The instance needs the team surface and at least one agent (`go run
// ./demo/seed` gives both). At each stop the test prints `SHOT <name>` and
// holds still for a moment, so that whoever started it can take a picture
// from outside (`xcrun simctl io <device> screenshot`): a picture taken by
// the device shows the status bar, the safe areas and the real blur, which a
// picture taken from inside the app does not. The test keeps one of those as
// well and prints `FILE <path>`.

/// A ZIP with two skills, one of them with a name the server refuses.
const _archive =
    'UEsDBBQAAAAIAHE+l12yB6PwVwAAAGYAAAAWAAAAd2Vla2x5LXJlcG9ydC9TS0lMTC5tZC3MwQ2AIBBE0TtVbAGuBXC1BgswMIlE'
    'XMiyhti9GL1N8l+GmZ1sJzx14Mg3K2pRcxEtaKqWinhaG8j21KjvkLHwY/owjRIvzI7H2VJyRrDpZUJdk43wAFBLAwQUAAAACABx'
    'PpddGr+eygkAAAAHAAAAGQAAAHdlZWtseS1yZXBvcnQvdGVtcGxhdGUubWRTVghPTc3mAgBQSwMEFAAAAAgAcT6XXc/o7zwZAAAA'
    'GgAAAA8AAABicm9rZW4vU0tJTEwubWTT1dXlykvMTbVScCrKz07NU/ADcrh0gaIAUEsBAhQDFAAAAAgAcT6XXbIHo/BXAAAAZgAA'
    'ABYAAAAAAAAAAAAAAIABAAAAAHdlZWtseS1yZXBvcnQvU0tJTEwubWRQSwECFAMUAAAACABxPpddGr+eygkAAAAHAAAAGQAAAAAA'
    'AAAAAAAAgAGLAAAAd2Vla2x5LXJlcG9ydC90ZW1wbGF0ZS5tZFBLAQIUAxQAAAAIAHE+l13P6O88GQAAABoAAAAPAAAAAAAAAAAA'
    'AACAAcsAAABicm9rZW4vU0tJTEwubWRQSwUGAAAAAAMAAwDIAAAAEQEAAAAA';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  Future<void> settle(WidgetTester tester, [int seconds = 2]) async {
    for (var i = 0; i < seconds * 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  Future<void> shot(WidgetTester tester, String name) async {
    await settle(tester, 1);
    // ignore: avoid_print
    print('SHOT $name');
    await settle(tester, 4);
    // And the app's own picture of itself, for when the system has put a
    // question over the screen (the first start asks about notifications,
    // and nothing outside the device can answer it). On a simulator the
    // temporary directory is a folder of the Mac.
    final view = tester.binding.renderViews.first;
    final layer = view.debugLayer! as OffsetLayer;
    // The root layer is in device pixels already.
    final image = await layer.toImage(Offset.zero & (view.size * tester.view.devicePixelRatio));
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    final file = File('${Directory.systemTemp.path}/covey-walk-$name.png');
    await file.writeAsBytes(bytes!.buffer.asUint8List());
    // ignore: avoid_print
    print('FILE ${file.path}');
  }

  /// The tour, on a first start: left at its first card.
  Future<void> skipTour(WidgetTester tester) async {
    for (final skip in ['Überspringen', 'Skip']) {
      if (find.text(skip).evaluate().isNotEmpty) {
        await tester.tap(find.text(skip));
        await settle(tester);
      }
    }
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    final at = find.byKey(ValueKey(key));
    await tester.ensureVisible(at);
    await tester.tap(at);
    await settle(tester);
  }

  Finder keyed(bool Function(String key) which) =>
      find.byWidgetPredicate((w) => w.key is ValueKey<String> && which((w.key! as ValueKey<String>).value));

  /// The first PDF in the agent's home (#874), where there is one: drawn by
  /// the system itself, which no widget test has.
  Future<void> aPdf(WidgetTester tester) async {
    final pdf = keyed((k) => k.startsWith('entry:') && k.endsWith('.pdf'));
    if (pdf.evaluate().isEmpty) return;
    await tester.ensureVisible(pdf.first);
    await tester.tap(pdf.first);
    await settle(tester, 3);
    expect(find.descendant(of: find.byType(PdfPage), matching: find.byType(Image)), findsWidgets);
    await shot(tester, '4-agent-files-pdf');
    await tapKey(tester, 'pdf-page:0');
    await settle(tester, 2);
    await shot(tester, '4-agent-files-pdf-page');
    await tester.tap(find.byType(CloseButton));
    await settle(tester);
    await tester.drag(find.byType(PdfPage).first, const Offset(0, -700));
    await settle(tester, 2);
    await shot(tester, '4-agent-files-pdf-further');
    // The way back stands above the pages, which are only built in view.
    await tester.dragUntilVisible(
      find.byKey(const ValueKey('sheet-back')),
      find.ancestor(of: find.byType(PdfPage), matching: find.byType(ListView)).first,
      const Offset(0, 300),
    );
    await tapKey(tester, 'sheet-back');
  }

  /// A skill's form and the check of an archive; nothing is stored.
  Future<void> skills(WidgetTester tester) async {
    await tapKey(tester, 'tools:skills');
    await settle(tester, 2);
    await shot(tester, '4-agent-skills');
    final edit = keyed((k) => k.startsWith('skill-edit:'));
    if (edit.evaluate().isNotEmpty) {
      await tester.ensureVisible(edit.first);
      await tester.tap(edit.first);
      await settle(tester, 2);
      await tester.ensureVisible(find.byKey(const ValueKey('skill-name')));
      await settle(tester);
      await shot(tester, '4-agent-skill');
      await tester.ensureVisible(find.byKey(const ValueKey('skill-file-add')));
      await settle(tester);
      await shot(tester, '4-agent-skill-files');
      await tapKey(tester, 'sheet-cancel');
    }
    if (find.byKey(const ValueKey('skill-import')).evaluate().isEmpty) return;
    // The system's file dialog is not the app's to press.
    pickArchive = () async => (name: 'skills.zip', bytes: base64Decode(_archive));
    await tapKey(tester, 'skill-import');
    await tapKey(tester, 'skill-from:file');
    await tapKey(tester, 'skill-zip');
    await tapKey(tester, 'sheet-save');
    await settle(tester, 2);
    expect(find.text('weekly-report'), findsOneWidget);
    await shot(tester, '4-agent-skill-import');
  }

  testWidgets('the team, a conversation, the agent beside it, tasks, knowledge, administration', (tester) async {
    // Its own store for the connection: on a Mac the app would find the one
    // the person uses in their keychain, and walk through that instance.
    runApp(app.CoveyApp(profiles: MemoryProfileStore()));
    await settle(tester, 8);

    // The first start (#873): the setup's pages one by one for whoever may set
    // the organisation up, the one question for everybody else.
    for (var page = 1; find.byType(SetupScreen).evaluate().isNotEmpty && page <= 5; page++) {
      await shot(tester, '0-setup-$page');
      final skip = find.byKey(const ValueKey('setup-skip'));
      await tester.tap(skip.evaluate().isEmpty ? find.byKey(const ValueKey('setup-next')) : skip);
      await settle(tester);
    }
    if (find.byType(LevelScreen).evaluate().isNotEmpty) {
      await shot(tester, '0-level');
      await tester.tap(find.byKey(const ValueKey('first-level:tech')));
      await settle(tester);
    }
    await skipTour(tester);
    // Every place and tab shows on the technical level.
    LevelPref.level.value = Level.tech;
    // What the device gives the app: its size in points and the edges the
    // system keeps for itself. On a foldable's outer display the status bar
    // stands at the side, which no table of device sizes says.
    final view = tester.view;
    final r = view.devicePixelRatio;
    final pad = view.padding;
    // ignore: avoid_print
    print(
      'VIEW ${view.physicalSize.width / r} x ${view.physicalSize.height / r} @$r '
      'left ${pad.left / r} top ${pad.top / r} right ${pad.right / r} bottom ${pad.bottom / r}',
    );
    await shot(tester, '1-first');

    IconData icon(AppIcon i) => i.of(tester.element(find.byType(Scaffold).first));
    // A place, by its entry in the capsule, the rail or the sidebar.
    Future<void> place(AppIcon i) async {
      await tester.tap(find.byIcon(icon(i)).first);
      await settle(tester, 3);
      expect(tester.takeException(), isNull);
    }

    // The team's other views, switched in the title (#886).
    for (final v in ['list', 'org']) {
      await tapKey(tester, 'view:$v');
      await shot(tester, '2-team-$v');
    }

    await place(AppIcons.chat);
    await shot(tester, '3-conversations');
    // The first conversation with an agent.
    await tester.tap(find.descendant(of: keyed((k) => k.startsWith('talk:')), matching: find.byType(Face)).first);
    await settle(tester, 4);
    expect(find.byType(ThreadScreen), findsOneWidget);
    await shot(tester, '3-conversation');

    // The agent beside the conversation: from the head.
    await tester.tap(find.byKey(const ValueKey('panel-toggle')));
    await settle(tester, 4);
    await shot(tester, '4-agent');
    for (final tab in ['tasks', 'browser', 'files', 'terminal', 'activity']) {
      final at = find.byKey(ValueKey('panel-tab:$tab'));
      // The terminal stands on the technical level only.
      if (at.evaluate().isEmpty) continue;
      await tester.ensureVisible(at);
      await tester.tap(at);
      await settle(tester, 3);
      await shot(tester, '4-agent-$tab');
      if (tab == 'files') await aPdf(tester);
    }
    // What it knows and can do, from its profile.
    await tapKey(tester, 'panel-tab:profile');
    for (final part in ['memory', 'tools']) {
      await tapKey(tester, 'profile-$part');
      await shot(tester, '4-agent-$part');
      if (part == 'tools') await skills(tester);
      await tapKey(tester, 'panel-profile');
    }

    // Back to the list where the conversation and the agent were pages.
    for (var i = 0; i < 2; i++) {
      final back = find.byType(BackButton);
      if (back.evaluate().isEmpty) break;
      await tester.tap(back.last);
      await settle(tester);
    }

    await place(AppIcons.checked);
    await shot(tester, '5-tasks');
    await tapKey(tester, 'view:flows');
    await shot(tester, '5-workflows');

    await place(AppIcons.book);
    await shot(tester, '6-pages');
    final wiki = keyed((k) => k.startsWith('wiki:'));
    if (wiki.evaluate().isNotEmpty) {
      await tester.tap(wiki.first);
      await settle(tester, 3);
      await shot(tester, '6-page');
      final back = find.byType(BackButton);
      if (back.evaluate().isNotEmpty) {
        await tester.tap(back.last);
        await settle(tester);
      }
    }
    for (final v in ['notes', 'skills']) {
      await tapKey(tester, 'view:$v');
      await shot(tester, '6-$v');
    }

    // The administration (#884): every place this seat sees, opened in turn.
    // On a wide window it stands beside the list, else it is a page.
    await place(AppIcons.gear);
    await shot(tester, '7-admin');
    for (final area in AdminArea.values) {
      final row = find.byWidgetPredicate((w) => w is InkWell && w.key == ValueKey('area:${area.name}'));
      if (row.evaluate().isEmpty) continue;
      await tester.ensureVisible(row);
      await settle(tester, 1);
      await tester.tap(row);
      await settle(tester, 2);
      expect(tester.takeException(), isNull, reason: area.name);
      await shot(tester, '7-admin-${area.name}');
      final back = find.byType(BackButton);
      if (back.evaluate().isNotEmpty) {
        await tester.tap(back.last);
        await settle(tester, 1);
      }
    }

    // The settings, behind the person's own picture.
    await tester.tap(find.byType(PersonPhoto).first);
    await settle(tester);
    // The menu stands before the settings where a connection is saved (#895).
    final entry = find.byKey(const ValueKey('person-settings'));
    if (entry.evaluate().isNotEmpty) await tester.tap(entry);
    await settle(tester, 3);
    expect(find.byType(SettingsScreen), findsOneWidget);
    await shot(tester, '8-settings');
    expect(tester.takeException(), isNull);
  });
}
