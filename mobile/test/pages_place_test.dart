import 'package:covey_mobile/roster.dart';
import 'package:covey_mobile/screens/pages_place.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'fake_instance.dart';

// The place of what the agents know (#886): searching, reading, changing.

Map<String, Object?> _page(String id, String title) => {
  'id': id,
  'agent_id': 'a1',
  'slug': title.toLowerCase(),
  'title': title,
  'content': '$title zahlt spät.',
  'updated_at': '2026-03-02T09:00:00Z',
};

void main() {
  setUpAll(initializeDateFormatting);

  late Roster roster;

  FakeInstance instance() => FakeInstance({
    '/agents': [
      {
        'id': 'a1',
        'slug': 'bea',
        'display_name': 'Bea',
        'status': 'sleeping',
        'hired_at': '2026-01-01T00:00:00Z',
        'access': 'own',
      },
    ],
    '/departments': <Object>[],
    '/tasks': <Object>[],
    '/wiki/pages': [_page('p1', 'Globex'), _page('p2', 'Initech')],
    '/wiki/pages?q=glo': [_page('p1', 'Globex')],
    '/wiki/pages?q=nix': <Object>[],
    '/agents/a1/memories': [_page('p1', 'Globex'), _page('p2', 'Initech')],
  });

  Future<void> open(WidgetTester tester, FakeInstance on, {String role = 'org_admin', Size size = phone}) async {
    roster = Roster(on.api);
    await roster.load();
    await show(
      tester,
      Scaffold(
        body: PagesPlace(
          api: on.api,
          me: seat(role: role),
          roster: roster,
        ),
      ),
      size: size,
    );
  }

  /// The roster polls: it and the page go before the test ends.
  void place(String what, Future<void> Function(WidgetTester tester) act, {bool skip = false}) =>
      testWidgets(what, skip: skip, (tester) async {
        await act(tester);
        await tester.pumpWidget(const SizedBox());
        roster.dispose();
      });

  Finder key(String k) => find.byKey(ValueKey(k));

  Future<void> search(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(EditableText).first, text);
    await settle(tester);
  }

  place('the search asks the instance once somebody stops typing', (tester) async {
    final on = instance();
    await open(tester, on);
    await tester.enterText(find.byType(EditableText).first, 'g');
    await tester.pump(const Duration(milliseconds: 50));
    await search(tester, 'glo');
    expect(on.asked.where((a) => a.contains('?q=')), ['/wiki/pages?q=glo']);
    expect(find.text('Initech'), findsNothing);
    await search(tester, 'nix');
    expect(find.text('Noch keine Seiten. Agenten legen hier ab, was sie bei der Arbeit herausfinden.'), findsNothing);
    expect(find.text('Globex'), findsNothing);
  });

  place('no connection is said and not taken for an empty memory', (tester) async {
    final on = instance()..fail['GET /wiki/pages'] = (0, 'Connection refused');
    await open(tester, on);
    expect(find.textContaining('Connection refused'), findsOneWidget);
    expect(find.textContaining('Noch keine Seiten'), findsNothing);
  });

  place('a wide window reads beside the list, a phone on a page of its own', (tester) async {
    await open(tester, instance(), size: wide);
    expect(find.text('Wähle links eine Seite.'), findsOneWidget);
    await tapOn(tester, key('wiki:p1'));
    expect(find.textContaining('Globex zahlt spät.', findRichText: true), findsOneWidget);
    expect(key('wiki:p2'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    roster.dispose();

    await open(tester, instance());
    await tapOn(tester, key('wiki:p1'));
    expect(find.textContaining('Globex zahlt spät.', findRichText: true), findsOneWidget);
    expect(key('wiki:p2'), findsNothing);
  });

  place('who may only read the pages changes and forgets none', (tester) async {
    final on = instance();
    ((on.reads['/agents']! as List).first as Map)['access'] = 'view';
    await open(tester, on, role: 'auditor', size: wide);
    await tapOn(tester, key('wiki:p1'));
    expect(key('page-view:globex'), findsOneWidget);
    expect(key('page-edit'), findsNothing);
    expect(key('page-forget'), findsNothing);
  });

  place('a page is forgotten after a yes, and the list is read again', (tester) async {
    final on = instance();
    await open(tester, on, size: wide);
    await tapOn(tester, key('wiki:p1'));
    await tapOn(tester, key('page-forget'));
    expect(on.writes, isEmpty);
    on.reads['/wiki/pages'] = [_page('p2', 'Initech')];
    await tapOn(tester, key('confirm-yes'));
    expect(on.writes.single, wrote('DELETE /memories/p1'));
    expect(key('wiki:p1'), findsNothing);
  });

  place('a refused change keeps what was written', (tester) async {
    final on = instance()..fail['PATCH /memories/p1'] = (409, 'Bea schreibt gerade daran');
    await open(tester, on, size: wide);
    await tapOn(tester, key('wiki:p1'));
    await tapOn(tester, key('page-edit'));
    await tester.enterText(key('memory-text'), 'Zahlt wieder pünktlich.');
    await settle(tester);
    await tapOn(tester, key('sheet-save'));
    expect(on.writes.single, wrote('PATCH /memories/p1', {'content': 'Zahlt wieder pünktlich.', 'title': 'Globex'}));
    expect(find.textContaining('Bea schreibt gerade daran'), findsOneWidget);
    expect(tester.widget<TextField>(key('memory-text')).controller!.text, 'Zahlt wieder pünktlich.');
  });
}
