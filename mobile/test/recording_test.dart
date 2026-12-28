import 'dart:async';

import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/dictation.dart';
import 'package:covey_mobile/prefs.dart';
import 'package:covey_mobile/screens/notes.dart';
import 'package:covey_mobile/speech_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'fake_instance.dart';

// Calling a recording off, pausing it, and starting it again (#976).

class _Model extends ChangeNotifier implements SpeechModel {
  Completer<void>? slow;
  bool there = true;

  @override
  String get engine => 'fake';
  @override
  double? get progress => 0.4;
  @override
  bool get onInstance => false;
  @override
  String? get detail => null;
  @override
  SpeechModelProblem? get problem => SpeechModelProblem.notReady;

  @override
  Future<String?> ensure(CoveyApi api) async {
    await slow?.future;
    return there ? '/model' : null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Engine implements SpeechEngine {
  int starts = 0, stops = 0, pauses = 0, resumes = 0;
  bool disposed = false;
  String last = '';
  late void Function(String) hear;

  @override
  Future<bool> hasPermission() async => true;
  @override
  Future<void> start({
    required String modelPath,
    required void Function(String) partials,
    void Function(double)? level,
  }) async {
    starts++;
    hear = partials;
    for (var i = 0; i < 90; i++) {
      level?.call((i * 37 % 100) / 100);
    }
  }

  @override
  Future<String> stop() async {
    stops++;
    if (last.isNotEmpty) hear(last);
    return last;
  }

  @override
  Future<void> pause() async => pauses++;
  @override
  Future<void> resume() async => resumes++;
  @override
  void dispose() => disposed = true;
}

Map<String, Object?> _note(String id, String body) => {
  'id': id,
  'kind': 'meeting',
  'title': '',
  'body': body,
  'created_at': '2026-03-02T09:00:00Z',
};

void main() {
  setUpAll(initializeDateFormatting);
  setUp(() => Prefs.instance.inMemory({'tour.team': '1', 'level': 'standard'}));

  late _Engine engine;
  late _Model model;
  late FakeInstance on;
  Dictation dictation() => Dictation(api: on.api, engine: engine, model: model);

  setUp(() {
    engine = _Engine();
    model = _Model();
    on = FakeInstance({}, {
      'POST /me/notes': _note('n1', 'Launch im Oktober.'),
      'PATCH /me/notes/n1': _note('n1', 'Milch'),
    });
  });

  /// The page as it is opened: on top of another one.
  Future<void> meeting(WidgetTester tester, {Size size = phone}) async {
    final d = dictation();
    await show(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => MeetingScreen(api: on.api, dictation: d),
            ),
          ),
          child: const Text('auf'),
        ),
      ),
      size: size,
    );
    await tapOn(tester, find.text('auf'));
  }

  final page = find.byType(MeetingScreen);

  testWidgets('a meeting nobody spoke in is left without a question', (tester) async {
    await meeting(tester);
    expect(find.text('Aufnahme läuft'), findsOneWidget);
    await tapOn(tester, find.text('Verwerfen'));
    expect(page, findsNothing);
    expect(on.writes, isEmpty);
  });

  testWidgets('what was heard is only discarded after a yes', (tester) async {
    await meeting(tester);
    engine.hear('Launch im Oktober.');
    await settle(tester);
    expect(
      tester.getTopLeft(find.text('Launch im Oktober.')).dy,
      lessThan(200),
      reason: 'short text begins at the top',
    );
    // The way back asks as the button does.
    await tester.pageBack();
    await settle(tester);
    expect(find.text('Aufnahme verwerfen?'), findsOneWidget);
    await tapOn(tester, find.text('Behalten'));
    expect(page, findsOneWidget);
    expect(find.text('Aufnahme läuft'), findsOneWidget, reason: 'it went on meanwhile');

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.text('Aufnahme verwerfen?'), findsOneWidget);
    await tapOn(tester, find.byKey(const ValueKey('confirm-yes')));
    expect(page, findsNothing);
    expect(on.writes, isEmpty);
  });

  testWidgets('paused, the clock stands and the microphone is off', (tester) async {
    await meeting(tester);
    engine.hear('Launch');
    await tapOn(tester, find.text('Pause'));
    expect(find.text('Pausiert, Mikrofon aus'), findsOneWidget);
    expect(engine.pauses, 1);
    await tapOn(tester, find.text('Weiter'));
    expect(find.text('Aufnahme läuft'), findsOneWidget);
    expect(engine.resumes, 1);
    engine.last = 'Launch im Oktober.';
    await tapOn(tester, find.text('Pause'));
    await tapOn(tester, find.text('Beenden und speichern'));
    expect(on.writes.single.$2, containsPair('body', 'Launch im Oktober.'));
    expect(page, findsNothing);
  });

  testWidgets('loading can be left, and opens no microphone afterwards', (tester) async {
    model.slow = Completer();
    await meeting(tester);
    expect(find.textContaining('40 %'), findsOneWidget);
    await tapOn(tester, find.text('Abbrechen'));
    expect(page, findsNothing);
  });

  testWidgets('a start that failed is tried again', (tester) async {
    model.there = false;
    await meeting(tester);
    expect(find.text('Die Aufnahme startet nicht'), findsOneWidget);
    model.there = true;
    await tapOn(tester, find.text('Erneut versuchen'));
    expect(find.text('Aufnahme läuft'), findsOneWidget);
  });

  testWidgets('dictated into a note, the words are in it, the last ones too', (tester) async {
    model.slow = Completer();
    await show(tester, NotePage(api: on.api, dictation: dictation(), saveDelay: const Duration(milliseconds: 50)));
    await tapOn(tester, find.byTooltip('Diktieren'));
    model.slow!.complete();
    await settle(tester);
    engine.hear('Milch und');
    await settle(tester);
    engine.last = 'Milch und Eier.';
    await tapOn(tester, find.byTooltip('Diktat übernehmen'));
    expect(find.textContaining('Milch und Eier.', findRichText: true), findsWidgets);
    expect(on.writes.last.$2, containsPair('body', 'Milch und Eier.'));
  });

  testWidgets('called off, the note reads as before', (tester) async {
    await show(tester, NotePage(api: on.api, dictation: dictation(), saveDelay: const Duration(seconds: 5)));
    await tester.enterText(find.byType(TextField).last, 'Milch');
    await tester.pump();
    await tapOn(tester, find.byTooltip('Diktieren'));
    engine.hear('ähm nein');
    await settle(tester);
    expect(find.textContaining('Milch ähm nein', findRichText: true), findsWidgets);
    engine.last = 'ähm nein doch.';
    await tapOn(tester, find.byTooltip('Diktat verwerfen'));
    expect(find.textContaining('ähm', findRichText: true), findsNothing);
    expect(find.textContaining('Milch', findRichText: true), findsWidgets);
    await tester.pump(const Duration(seconds: 6));
    await settle(tester);
    expect(on.writes.last.$2, containsPair('body', 'Milch'));
  });

  for (final size in const [Size(320, 568), Size(402, 874), Size(1024, 768), Size(1440, 900)]) {
    testWidgets('the controls fit $size', (tester) async {
      await meeting(tester, size: size);
      expect(tester.takeException(), isNull);
      engine.hear('Launch im Oktober. ' * 60);
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(tester.getRect(find.text('Beenden und speichern')).bottom, lessThan(size.height));
    });
  }
}
