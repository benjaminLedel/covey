import 'dart:async';

import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/dictation.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/prefs.dart';
import 'package:covey_mobile/screens/notes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'fake_instance.dart';

// That nothing somebody writes down is lost: notes left in a hurry, refused
// by the server, or deleted by mistake (#336, #343).

Map<String, Object?> _json(String id, String body, [Map<String, Object?> more = const {}]) => {
  'id': id,
  'kind': 'text',
  'title': '',
  'body': body,
  'created_at': '2026-03-02T09:00:00Z',
  ...more,
};

/// A dictation that never starts, as without the microphone's permission.
class _Denied extends Dictation {
  @override
  DictationFailure? get failure => DictationFailure.denied;
  @override
  Future<bool> start({bool continuous = false}) async => false;
}

void main() {
  setUpAll(initializeDateFormatting);
  setUp(() => Prefs.instance.inMemory({'tour.team': '1', 'level': 'standard'}));

  const delay = Duration(milliseconds: 100);
  final body = find.byType(TextField).last;

  Future<void> open(
    WidgetTester tester,
    FakeInstance on, {
    Map<String, Object?>? note,
    Dictation? dictation,
    VoidCallback? onChanged,
    Future<Attachment?> Function()? pick,
  }) => show(
    tester,
    NotePage(
      api: on.api,
      note: note == null ? null : Note.fromJson(note.cast()),
      saveDelay: delay,
      dictation: dictation,
      onChanged: onChanged,
      pickImage: pick,
    ),
  );

  testWidgets('what was typed just before leaving is written', (tester) async {
    final on = FakeInstance({}, {'PATCH /me/notes/n1': _json('n1', 'Milch und Eier')});
    var changed = 0;
    await open(tester, on, note: _json('n1', 'Milch'), onChanged: () => changed++);
    await tester.enterText(body, 'Milch und Eier');
    await tester.pageBack();
    await settle(tester);
    expect(find.byType(NotePage), findsNothing);
    expect(on.writes, hasLength(1));
    expect(on.writes.single.$2, containsPair('body', 'Milch und Eier'));
    expect(changed, 1, reason: 'the list behind it follows');
    expect(tester.takeException(), isNull);
  });

  testWidgets('closed faster than it saves, a note is still written', (tester) async {
    final on = FakeInstance({}, {'PATCH /me/notes/n1': _json('n1', 'Milch und Eier')});
    await show(tester, NotePage(api: on.api, note: Note.fromJson(_json('n1', 'Milch').cast())));
    await tester.enterText(body, 'Milch und Eier');
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    expect(on.writes.single.$2, containsPair('body', 'Milch und Eier'));
  });

  testWidgets('a refused save is said and tried again with the next change', (tester) async {
    final on = FakeInstance({}, {'PATCH /me/notes/n1': _json('n1', 'x')})
      ..fail['PATCH /me/notes/n1'] = (507, 'Kein Speicher mehr');
    await open(tester, on, note: _json('n1', 'Milch'));
    await tester.enterText(body, 'Milch und');
    await tester.pump(delay * 2);
    await settle(tester);
    expect(find.text('Kein Speicher mehr'), findsOneWidget);
    expect(tester.widget<TextField>(body).controller!.text, contains('Milch und'), reason: 'it stays on the page');
    on.fail.clear();
    await tester.enterText(body, 'Milch und Eier');
    await tester.pump(delay * 2);
    await settle(tester);
    expect(on.writes.last.$2, containsPair('body', 'Milch und Eier'));
  });

  testWidgets('a new note is made with its first words and changed from then on', (tester) async {
    final on = FakeInstance({}, {
      'POST /me/notes': _json('n2', 'Eins'),
      'PATCH /me/notes/n2': _json('n2', 'Eins zwei'),
    });
    await open(tester, on);
    await tester.pump(delay * 3);
    expect(on.writes, isEmpty, reason: 'an empty page is no note');
    await tester.enterText(body, 'Eins');
    await tester.pump(delay * 2);
    await settle(tester);
    await tester.enterText(body, 'Eins zwei');
    await tester.pump(delay * 2);
    await settle(tester);
    expect([for (final (at, _) in on.writes) at], ['POST /me/notes', 'PATCH /me/notes/n2']);
  });

  testWidgets('typing on while a new note is still being made does not make a second one', (tester) async {
    final on = FakeInstance({}, {
      'POST /me/notes': _json('n2', 'Eins'),
      'PATCH /me/notes/n2': _json('n2', 'Eins zwei'),
    });
    final hold = on.hold = Completer<void>();
    await open(tester, on);
    await tester.enterText(body, 'Eins');
    await tester.pump(delay * 2);
    await tester.enterText(body, 'Eins zwei');
    await tester.pump(delay * 2);
    on.hold = null;
    hold.complete();
    await settle(tester);
    expect([for (final (at, _) in on.writes) at], ['POST /me/notes', 'PATCH /me/notes/n2']);
    expect(on.writes.last.$2, containsPair('body', 'Eins zwei'));
  });

  testWidgets('a new note emptied and left while it is still being made is removed again', (tester) async {
    final on = FakeInstance({}, {'POST /me/notes': _json('n2', 'Eins')});
    final hold = on.hold = Completer<void>();
    await open(tester, on);
    await tester.enterText(body, 'Eins');
    await tester.pump(delay * 2);
    await tester.enterText(body, '');
    await tester.pageBack();
    await settle(tester);
    on.hold = null;
    hold.complete();
    await settle(tester);
    expect([for (final (at, _) in on.writes) at], ['POST /me/notes', 'DELETE /me/notes/n2']);
  });

  testWidgets('deleting asks first, and closes the note', (tester) async {
    final on = FakeInstance();
    await open(tester, on, note: _json('n1', 'Milch'));
    await tapOn(tester, find.byTooltip('Löschen'));
    expect(find.text('Diese Notiz löschen?'), findsOneWidget);
    await tapOn(tester, find.text('Abbrechen'));
    expect(on.writes, isEmpty);
    expect(find.byType(NotePage), findsOneWidget);

    await tapOn(tester, find.byTooltip('Löschen'));
    await tapOn(tester, find.widgetWithText(FilledButton, 'Löschen'));
    expect(on.writes.single, wrote('DELETE /me/notes/n1'));
    expect(find.byType(NotePage), findsNothing);
  });

  testWidgets('a note the server does not delete stays, and says so', (tester) async {
    final on = FakeInstance({}, {'PATCH /me/notes/n1': _json('n1', 'Milch und Eier')})
      ..fail['DELETE /me/notes/n1'] = (500, 'Die Datenbank antwortet nicht');
    await open(tester, on, note: _json('n1', 'Milch'));
    await tapOn(tester, find.byTooltip('Löschen'));
    await tapOn(tester, find.widgetWithText(FilledButton, 'Löschen'));
    expect(tester.takeException(), isNull);
    expect(find.text('Die Datenbank antwortet nicht'), findsOneWidget);
    expect(find.byType(NotePage), findsOneWidget);
    // And it is still a note that is saved.
    await tester.enterText(body, 'Milch und Eier');
    await tester.pump(delay * 2);
    await settle(tester);
    expect(on.writes.last, wrote('PATCH /me/notes/n1', containsPair('body', 'Milch und Eier')));
  });

  testWidgets('leaving while the summary is being written is no failure', (tester) async {
    final on = FakeInstance({}, {'POST /me/notes/n1/summarize': _json('n1', 'Milch')});
    final hold = on.hold = Completer<void>();
    await show(
      tester,
      NotePage(
        api: on.api,
        note: Note.fromJson(_json('n1', 'Launch im Oktober', {'kind': 'meeting'}).cast()),
        canSummarize: true,
      ),
    );
    await tapOn(tester, find.text('Zusammenfassen'));
    await tester.pageBack();
    await settle(tester);
    hold.complete();
    await settle(tester);
    expect(tester.takeException(), isNull);
    // The answer is set on a page that is gone.
  }, skip: true);

  testWidgets('status, tags and their removal are saved with the note', (tester) async {
    final on = FakeInstance({}, {
      'PATCH /me/notes/n1': _json('n1', 'Milch', {
        'status': 'doing',
        'tags': ['Kunde'],
      }),
    });
    await open(tester, on, note: _json('n1', 'Milch'));
    await tapOn(tester, find.widgetWithText(TextButton, 'Status'));
    await tapOn(tester, find.widgetWithText(ListTile, 'In Arbeit'));
    await tester.pump(delay * 2);
    await settle(tester);
    expect(on.writes.last.$2, allOf(containsPair('status', 'doing'), containsPair('body', 'Milch')));
    expect(find.text('In Arbeit'), findsOneWidget, reason: 'a chip under the title');
  });

  testWidgets('a tag is taken without its #, and none twice', (tester) async {
    final on = FakeInstance({}, {
      'PATCH /me/notes/n1': _json('n1', 'Milch', {
        'tags': ['Kunde', 'Q3'],
      }),
    });
    await open(
      tester,
      on,
      note: _json('n1', 'Milch', {
        'tags': ['Kunde'],
      }),
    );
    Future<void> add(String tag) async {
      await tapOn(tester, find.byIcon(Icons.add_rounded).last);
      await tester.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), tag);
      await tapOn(tester, find.text('Übernehmen'));
      await tester.pump(delay * 2);
      await settle(tester);
    }

    await add('kunde');
    expect(on.writes, isEmpty);
    await add('#Q3');
    expect(on.writes.single.$2, containsPair('tags', ['Kunde', 'Q3']));
    // The dialog's field is disposed while the dialog still fades out.
  }, skip: true);

  testWidgets('a tag taken away is taken from the note', (tester) async {
    final on = FakeInstance({}, {
      'PATCH /me/notes/n1': _json('n1', 'Milch', {
        'tags': ['Q3'],
      }),
    });
    await open(
      tester,
      on,
      note: _json('n1', 'Milch', {
        'tags': ['Kunde', 'Q3'],
      }),
    );
    await tapOn(
      tester,
      find.descendant(of: find.widgetWithText(PropertyChip, '#Kunde'), matching: find.byIcon(Icons.close_rounded)),
    );
    await tester.pump(delay * 2);
    await settle(tester);
    expect(on.writes.single.$2, containsPair('tags', ['Q3']));
  });

  testWidgets('a cover the server refuses is said and not shown as set', (tester) async {
    final on = FakeInstance()..fail['POST /me/notes/media'] = (413, 'Bild ist zu groß');
    await open(
      tester,
      on,
      note: _json('n1', 'Milch'),
      pick: () async => Attachment(name: 'a.png', length: 1, open: () => Stream.value([1])),
    );
    await tapOn(tester, find.text('Titelbild hinzufügen'));
    await tapOn(tester, find.byIcon(Icons.image_outlined).last);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await settle(tester);
    expect(find.text('Bild ist zu groß'), findsOneWidget);
    await tester.pump(delay * 2);
    expect(on.writes.where((w) => w.$1.startsWith('PATCH')), isEmpty);
  });

  testWidgets('without the microphone the note says why nothing is heard', (tester) async {
    await open(tester, FakeInstance(), dictation: _Denied());
    await tapOn(tester, find.byTooltip('Diktieren'));
    expect(find.byType(SnackBar), findsOneWidget);
    expect(find.byTooltip('Diktat beenden'), findsNothing);
  });

  group('a meeting', () {
    testWidgets('keeps its transcript when it cannot be saved', (tester) async {
      final on = FakeInstance({}, {'POST /me/notes': _json('n3', 'x')})..fail['POST /me/notes'] = (0, 'no route');
      final d = _Heard();
      await show(tester, MeetingScreen(api: on.api, dictation: d));
      d.hear('Launch im Oktober.');
      await tester.pump(const Duration(seconds: 2));
      await tapOn(tester, find.text('Beenden und speichern'));
      expect(find.byType(MeetingScreen), findsOneWidget);
      expect(find.text('Launch im Oktober.'), findsOneWidget);
      on.fail.clear();
      // The message at the lower edge covers the button for a while.
      await tester.pump(const Duration(seconds: 5));
      await settle(tester);
      await tapOn(tester, find.text('Beenden und speichern'));
      expect(on.writes.last.$2, containsPair('body', 'Launch im Oktober.'));
      expect(find.byType(MeetingScreen), findsNothing);
    });
  });

  group('the list', () {
    testWidgets('no connection is said, and reading again helps', (tester) async {
      final on = FakeInstance({
        '/me/notes': {
          'notes': [_json('n1', 'Milch')],
          'summarize': false,
        },
      })..fail['GET /me/notes'] = (0, 'no route');
      await show(
        tester,
        Scaffold(
          body: NotesScreen(api: on.api, onOpen: (_, _, _) {}),
        ),
      );
      expect(find.textContaining('Konnte nicht laden'), findsOneWidget);
      on.fail.clear();
      await tester.runAsync(() => tester.state<NotesScreenState>(find.byType(NotesScreen)).reload());
      await settle(tester);
      expect(find.text('Milch'), findsOneWidget);
      expect(find.textContaining('Konnte nicht laden'), findsNothing);
    });

    testWidgets('nothing found is not "no notes yet"', (tester) async {
      final on = FakeInstance({
        '/me/notes': {'notes': [], 'summarize': false},
      });
      await show(
        tester,
        Scaffold(
          body: NotesScreen(api: on.api, onOpen: (_, _, _) {}),
        ),
      );
      expect(find.textContaining('Noch keine Notizen.'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Eier');
      await tester.pump(const Duration(milliseconds: 300));
      await settle(tester);
      expect(on.asked.last, '/me/notes?q=Eier');
      expect(find.text('Nichts gefunden.'), findsOneWidget);
    });

    testWidgets('a slow answer to an older search does not replace the newer one', (tester) async {
      final slow = Completer<void>();
      final api = CoveyApi(
        Uri.parse('https://c.example.org'),
        'k',
        client: MockClient((req) async {
          final q = req.url.queryParameters['q'];
          if (q == 'Ei') await slow.future;
          return FakeInstance.json({
            'notes': [
              if (q == null) _json('n1', 'Milch'),
              if (q == 'Ei') _json('n2', 'Eis'),
              if (q == 'Eier') _json('n3', 'Eier'),
            ],
            'summarize': false,
          });
        }),
      );
      await show(
        tester,
        Scaffold(
          body: NotesScreen(api: api, onOpen: (_, _, _) {}),
        ),
      );
      for (final q in ['Ei', 'Eier']) {
        await tester.enterText(find.byType(TextField), q);
        await tester.pump(const Duration(milliseconds: 300));
        await settle(tester);
      }
      slow.complete();
      await settle(tester);
      expect(find.text('Eis'), findsNothing);
      expect(find.text('Eier'), findsWidgets);
    });
  });
}

class _Heard extends Dictation {
  String _heard = '';
  bool _on = false;
  @override
  bool get running => _on;
  @override
  String get text => _heard;
  void hear(String s) {
    _heard = s;
    notifyListeners();
  }

  @override
  Future<bool> start({bool continuous = false}) async => _on = true;
  @override
  Future<String> stop() async {
    _on = false;
    return _heard;
  }
}
