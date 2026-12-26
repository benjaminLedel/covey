import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/screens/agent_files.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'fake_instance.dart';

// An agent's files (#873) where something is in the way: a refusal, a home
// nobody may write to, a file too big to be saved whole.

Map<String, Object?> _file(String name, [Map<String, Object?> more = const {}]) => {
  'name': name,
  'path': name,
  'is_dir': false,
  'size': 20,
  ...more,
};

void main() {
  setUpAll(initializeDateFormatting);

  final agent = AgentDetail.fromJson(const {
    'id': 'a1',
    'slug': 'bea',
    'display_name': 'Bea',
    'status': 'sleeping',
    'access': 'own',
  });

  FakeInstance instance({Map<String, Object?> listing = const {}, Map<String, Object?> content = const {}}) =>
      FakeInstance({
        '/agents/a1/files': {
          'path': '',
          'exists': true,
          'entries': [
            _file('notiz.txt'),
            _file('berichte', {'is_dir': true, 'size': 0}),
            _file('fremd', {'symlink': '/etc', 'outside': true}),
          ],
          ...listing,
        },
        '/agents/a1/files/content': {'path': 'notiz.txt', 'size': 5, 'preview': 'text', 'content': 'Hallo', ...content},
      });

  Future<void> open(WidgetTester tester, FakeInstance on, {bool mayWrite = true}) => show(
    tester,
    Scaffold(
      body: AgentFiles(api: on.api, agent: agent, mayWrite: mayWrite),
    ),
    size: const Size(430, 1400),
  );

  Finder key(String k) => find.byKey(ValueKey(k));

  Future<void> act(WidgetTester tester, String path, String label) async {
    await tapOn(tester, key('entry-menu:$path'));
    await tapOn(tester, find.text(label).last);
  }

  testWidgets('files that cannot be read say why, and nothing is offered to be changed', (tester) async {
    final on = instance()..fail['GET /agents/a1/files'] = (502, 'Der Runner ist nicht verbunden');
    await open(tester, on);
    expect(find.text('Der Runner ist nicht verbunden'), findsOneWidget);
    expect(key('files-new'), findsNothing);
    expect(find.text('Dieser Ordner ist leer.'), findsNothing, reason: 'nobody knows that');
  });

  testWidgets('renaming goes to the same folder; a refusal keeps the file and is said', (tester) async {
    final on = instance()..fail['POST /agents/a1/files/move'] = (409, 'Den Namen gibt es schon');
    await open(tester, on);
    await act(tester, 'notiz.txt', 'Umbenennen');
    await tester.enterText(find.byType(TextField).last, 'brief.txt');
    await settle(tester);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);
    expect(on.writes.single, wrote('POST /agents/a1/files/move', {'from': 'notiz.txt', 'to': 'brief.txt'}));
    expect(find.text('Den Namen gibt es schon'), findsOneWidget);
    expect(key('entry:notiz.txt'), findsOneWidget);
  });

  testWidgets('a refused deletion is said, and the file stays', (tester) async {
    final on = instance()..fail['DELETE /agents/a1/files'] = (403, 'Dazu fehlt dir das Recht');
    await open(tester, on);
    await act(tester, 'berichte', 'Löschen');
    expect(find.textContaining('samt Inhalt'), findsOneWidget, reason: 'a folder takes everything in it along');
    await tapOn(tester, key('confirm-yes'));
    expect(on.writes.single, wrote('DELETE /agents/a1/files?path=berichte'));
    expect(find.text('Dazu fehlt dir das Recht'), findsOneWidget);
    expect(key('entry:berichte'), findsOneWidget);
  });

  testWidgets('a new file does not empty one that is there', (tester) async {
    final on = instance();
    await open(tester, on);
    await tapOn(tester, key('files-new'));
    await tester.enterText(find.byType(TextField).last, 'notiz.txt');
    await settle(tester);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);
    expect(on.writes, isEmpty);
  });

  testWidgets('a home that is only to be read says why and offers no change', (tester) async {
    final on = instance(listing: {'read_only': true, 'read_only_reason': 'Der Runner ist fort'});
    await open(tester, on);
    expect(find.text('Der Runner ist fort'), findsOneWidget);
    expect(key('files-new'), findsNothing);
    await tapOn(tester, key('entry-menu:notiz.txt'));
    expect(find.text('Herunterladen'), findsOneWidget);
    expect(find.text('Löschen'), findsNothing);
    await tester.tapAt(const Offset(5, 5));
    await settle(tester);
    await tapOn(tester, key('entry:notiz.txt'));
    expect(key('file-text'), findsNothing);
    expect(find.text('Hallo'), findsOneWidget);
  });

  testWidgets('what points out of the home is not followed', (tester) async {
    final on = instance();
    await open(tester, on);
    await tapOn(tester, key('entry:fremd'));
    expect(key('entry:notiz.txt'), findsOneWidget);
    expect(on.asked.where((a) => a.contains('fremd')), isEmpty);
  });

  testWidgets('a file shown in part cannot be saved over the whole one', (tester) async {
    await open(tester, instance(content: {'truncated': true}));
    await tapOn(tester, key('entry:notiz.txt'));
    expect(find.textContaining('zu groß zum Bearbeiten'), findsOneWidget);
    expect(key('file-text'), findsNothing);
  });

  testWidgets('a refused save keeps what was typed', (tester) async {
    final on = instance()..fail['PUT /agents/a1/files/content'] = (507, 'Die Platte ist voll');
    await open(tester, on);
    await tapOn(tester, key('entry:notiz.txt'));
    await tester.enterText(key('file-text'), 'Hallo Welt');
    await settle(tester);
    await tapOn(tester, key('sheet-save'));
    expect(on.writes.single, wrote('PUT /agents/a1/files/content', {'path': 'notiz.txt', 'content': 'Hallo Welt'}));
    expect(find.text('Die Platte ist voll'), findsOneWidget);
    expect(tester.widget<TextField>(key('file-text')).controller!.text, 'Hallo Welt');
  });

  testWidgets('an unsaved change is taken back, and nothing is written', (tester) async {
    final on = instance();
    await open(tester, on);
    await tapOn(tester, key('entry:notiz.txt'));
    await tester.enterText(key('file-text'), 'weg');
    await settle(tester);
    await tapOn(tester, find.text('Abbrechen'));
    expect(tester.widget<TextField>(key('file-text')).controller!.text, 'Hallo');
    expect(on.writes, isEmpty);
  });
}
