import 'package:covey_mobile/activity.dart';
import 'package:covey_mobile/host.dart';
import 'package:covey_mobile/screens/review.dart';
import 'package:covey_mobile/screens/suggestions.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'fake_instance.dart';
import 'system_font.dart';

// The daily reviews (#368) and the agent suggestions (#370) made from the
// activity log.

final _suggestions = {
  'days': 14,
  'sessions': 80,
  'created_at': '2026-03-02T09:00:00Z',
  'suggestions': [
    {
      'title': 'Rechnungen ablegen',
      'pattern': 'montags',
      'minutes_per_week': 45,
      'systems': ['Zammad'],
      'brief': 'Du legst Rechnungen ab.',
      'evidence': ['12-mal in zwei Wochen'],
    },
  ],
};

void main() {
  setUpAll(initializeDateFormatting);
  setUp(() => Host.debugOverride = TargetPlatform.iOS);
  tearDown(() => Host.debugOverride = null);

  group('the reviews', () {
    final today = ActivityRecorder.dayOf(DateTime.now());
    FakeInstance instance() => FakeInstance(
      {
        '/me/activity/days': {
          'days': [
            {'day': today, 'sessions': 12},
            {'day': '2026-03-02', 'sessions': 30, 'review': 'n1', 'stale': true},
          ],
        },
        '/me/notes/n1': {'id': 'n1', 'title': 'Rückblick', 'body': 'Montag', 'kind': 'text'},
      },
      {
        'POST /me/activity/review': {'id': 'n2', 'title': 'Rückblick heute', 'body': 'Neu', 'kind': 'text'},
      },
    );

    testWidgets('a day without one is written, a day with one is opened or written anew', (tester) async {
      final on = instance();
      final opened = <String>[];
      await show(tester, ReviewScreen(api: on.api, onOpen: (n) => opened.add(n.id)));
      expect(find.text('Heute'), findsOneWidget);
      expect(find.text('Montag, 2. März 2026'), findsOneWidget);

      await tapOn(tester, find.text('Montag, 2. März 2026'));
      expect(opened, ['n1']);
      expect(on.writes, isEmpty, reason: 'opening writes nothing');

      await tapOn(tester, find.text('Neu erstellen'));
      expect(on.writes.single.$1, startsWith('POST /me/activity/review?day=2026-03-02&'));
      expect((on.writes.single.$2! as Map)['lang'], 'de');
      expect((on.writes.single.$2! as Map)['title'], contains('2. März 2026'));

      await tapOn(tester, find.text('Heute'));
      expect(on.writes.last.$1, startsWith('POST /me/activity/review?day=$today&'));
      expect(opened, ['n1', 'n2', 'n2']);
    });

    testWidgets('a refusal is said, and the day can be tried again', (tester) async {
      final on = instance()..fail['POST /me/activity/review'] = (503, 'Kein Modell verbunden');
      await show(tester, ReviewScreen(api: on.api, onOpen: (_) => fail('nothing to open')));
      await tapOn(tester, find.text('Neu erstellen'));
      expect(find.text('Kein Modell verbunden'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(canPress(tester, 'Neu erstellen'), isTrue);
    });

    testWidgets('no days, and no connection', (tester) async {
      final on = instance()..reads['/me/activity/days'] = {'days': []};
      await show(tester, ReviewScreen(api: on.api, onOpen: (_) {}));
      expect(find.textContaining('Noch keine Aktivitäten.'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      on.fail['GET /me/activity/days'] = (500, 'Die Datenbank antwortet nicht');
      await show(tester, ReviewScreen(api: on.api, onOpen: (_) {}));
      expect(find.text('Die Datenbank antwortet nicht'), findsOneWidget);
    });
  });

  group('the suggestions', () {
    testWidgets('are computed when asked for, and a failure can be tried again', (tester) async {
      final on = FakeInstance(
        {
          '/me/activity/suggestions': {'suggestions': null},
        },
        {'POST /me/activity/suggestions': _suggestions},
      )..fail['POST /me/activity/suggestions'] = (503, 'Kein Modell verbunden');
      await show(tester, SuggestionsScreen(api: on.api, canHire: true));
      expect(on.writes, isEmpty, reason: 'a model turn is not started by looking');
      await tapOn(tester, find.byType(FilledButton));
      expect(find.text('Kein Modell verbunden'), findsOneWidget);
      on.fail.clear();
      await tapOn(tester, find.byType(FilledButton));
      expect(on.writes.last.$1, contains('lang=de'));
      expect(find.text('Rechnungen ablegen'), findsOneWidget);
      expect(find.text('Kein Modell verbunden'), findsNothing);
    });

    testWidgets('the job posting goes as it was edited', (tester) async {
      final on = FakeInstance({'/me/activity/suggestions': _suggestions});
      await show(tester, SuggestionsScreen(api: on.api, canHire: true));
      await tapOn(tester, find.byType(FilledButton));
      expect(find.text('Du legst Rechnungen ab.'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Du legst nur Eingangsrechnungen ab.');
      await tapOn(tester, find.descendant(of: find.byType(AlertDialog), matching: find.byType(FilledButton)));
      expect(find.byType(AlertDialog), findsNothing);
      expect(
        on.writes.single,
        wrote('POST /hiring/brief?lang=de', {'description': 'Du legst nur Eingangsrechnungen ab.'}),
      );
    });

    testWidgets('a posting that is not wanted is not sent, and its dialog closes', (tester) async {
      final on = FakeInstance({'/me/activity/suggestions': _suggestions});
      await show(tester, SuggestionsScreen(api: on.api, canHire: true));
      await tapOn(tester, find.byType(FilledButton));
      await tapOn(tester, find.text('Abbrechen'));
      expect(on.writes, isEmpty);
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('a seat that may not hire can only copy it', (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      final on = FakeInstance({'/me/activity/suggestions': _suggestions});
      await show(tester, SuggestionsScreen(api: on.api, canHire: false));
      expect(find.byType(FilledButton), findsNothing);
      await tapOn(tester, find.descendant(of: find.byType(ListView), matching: find.byType(TextButton)));
      expect(copied, 'Du legst Rechnungen ab.');
    });

    testWidgets('fit a phone in German', (tester) async {
      await tester.runAsync(loadFontsForPictures);
      final on = FakeInstance({'/me/activity/suggestions': _suggestions});
      for (final width in [375.0, 402.0, 430.0]) {
        for (final canHire in [true, false]) {
          await show(
            tester,
            SuggestionsScreen(api: on.api, canHire: canHire),
            size: Size(width, 874),
          );
          expect(tester.takeException(), isNull, reason: '$width, may hire: $canHire');
          await tester.pumpWidget(const SizedBox());
        }
      }
    });
  });
}
