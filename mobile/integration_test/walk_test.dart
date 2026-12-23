import 'dart:io';
import 'dart:ui' as ui;

import 'package:covey_mobile/face.dart';
import 'package:covey_mobile/icons.dart';
import 'package:covey_mobile/main.dart' as app;
import 'package:covey_mobile/profile.dart';
import 'package:covey_mobile/screens/onboarding.dart';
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

  testWidgets('inbox, team, a conversation, the agent beside it, notes', (tester) async {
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
      await tester.tap(find.byKey(const ValueKey('first-level:standard')));
      await settle(tester);
    }
    await skipTour(tester);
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

    await tester.tap(find.byIcon(icon(AppIcons.team)).first);
    await settle(tester, 3);
    await shot(tester, '2-team');

    // The first agent in the list: a row with a face.
    final face = find.byType(Face);
    expect(face, findsWidgets, reason: 'the instance has agents');
    await tester.tap(face.first);
    await settle(tester, 4);
    expect(find.byType(ThreadScreen), findsOneWidget);
    await shot(tester, '3-conversation');

    // The agent beside the conversation: from the head.
    await tester.tap(find.byKey(const ValueKey('panel-toggle')));
    await settle(tester, 4);
    await shot(tester, '4-agent');
    for (final tab in ['tasks', 'files', 'memory', 'tools', 'activity']) {
      final at = find.byKey(ValueKey('panel-tab:$tab'));
      await tester.ensureVisible(at);
      await tester.tap(at);
      await settle(tester, 3);
      await shot(tester, '4-agent-$tab');
    }

    // Back to the list where the conversation and the agent were pages.
    for (var i = 0; i < 2; i++) {
      final back = find.byType(BackButton);
      if (back.evaluate().isEmpty) break;
      await tester.tap(back.last);
      await settle(tester);
    }

    await tester.tap(find.byIcon(icon(AppIcons.notes)).first);
    await settle(tester, 3);
    await shot(tester, '5-notes');
    expect(tester.takeException(), isNull);
  });
}
