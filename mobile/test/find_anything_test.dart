import 'dart:convert';

import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/screens/home.dart';
import 'package:covey_mobile/screens/openers.dart';
import 'package:covey_mobile/screens/thread.dart';
import 'package:covey_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';

/// The search over everything (#927) and the messages one tap sends (#928).

Map<String, dynamic> _agent(String id, String name, String job) => {
  'id': id,
  'slug': id,
  'display_name': name,
  'job_title': job,
  'hired_at': '2026-09-01T00:00:00Z',
  'status': 'sleeping',
  'department_id': 'd1',
};

Map<String, dynamic> _line(int i, String text) => {
  'kind': i.isEven ? 'message' : 'answer',
  'id': 'e$i',
  'author': i.isEven ? 'human:h1' : 'agent',
  'text': text,
  'at': DateTime.utc(2026, 9, 1).add(Duration(hours: i)).toIso8601String(),
};

class _Server {
  final sent = <String>[];
  final asked = <String>[];

  late final api = CoveyApi(
    Uri.parse('https://c.example'),
    'k',
    client: MockClient((req) async {
      http.Response json(Object? b) =>
          http.Response.bytes(utf8.encode(jsonEncode(b)), 200, headers: {'content-type': 'application/json'});
      final p = req.url.path;
      if (req.method == 'POST' && p.endsWith('/messages')) {
        sent.add((jsonDecode(req.body) as Map)['text'] as String);
        return json({});
      }
      if (p.endsWith('/auth/me')) {
        return json({
          'ID': 'h1',
          'Email': 'a@b.c',
          'DisplayName': 'Ada',
          'Role': 'org_admin',
          'TeamSurface': true,
          'team_surface': true,
        });
      }
      if (p.endsWith('/departments')) {
        return json([
          {'id': 'd1', 'name': 'Buchhaltung'},
        ]);
      }
      if (p.endsWith('/agents')) return json([_agent('bea', 'Bea', 'Rechnungen'), _agent('cid', 'Cid', 'Support')]);
      if (p.endsWith('/agents/bea/thread')) {
        final q = req.url.queryParameters['q'];
        if (q != null) {
          asked.add(q);
          return json({
            'entries': [_line(-900, 'Ein Storno aus alter Zeit'), _line(2, 'Storno Nummer 2')],
          });
        }
        return json({
          'entries': [for (var i = 0; i < 60; i++) _line(i, i == 2 ? 'Storno Nummer 2' : 'Zeile $i')],
        });
      }
      if (p.endsWith('/conversations')) {
        return json({
          'conversations': [
            {
              'id': 'g1',
              'kind': 'group',
              'title': 'Angebotsrunde',
              'members': [
                {'kind': 'human', 'id': 'h1', 'name': 'Ada'},
                {'kind': 'human', 'id': 'h2', 'name': 'Grace'},
                {'kind': 'agent', 'id': 'bea', 'name': 'Bea'},
              ],
            },
          ],
        });
      }
      if (p.endsWith('/thread')) return json({'entries': <Object>[]});
      if (p.endsWith('/inbox')) return json({'items': <Object>[], 'pending': 0});
      if (p.endsWith('/me/threads')) return json({'threads': <Object>[]});
      return http.Response('404 page not found', 404);
    }),
  );
}

Future<void> _settle(WidgetTester tester, [int n = 12]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _show(WidgetTester tester, Widget home, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final strings = await tester.runAsync(() => Strings.load(const Locale('de')));
  await tester.pumpWidget(
    MaterialApp(
      theme: coveyTheme(Brightness.light),
      builder: (context, child) => StringsScope(strings: strings!, child: child!),
      home: home,
    ),
  );
  await _settle(tester);
}

void main() {
  setUpAll(() => initializeDateFormatting());

  for (final (name, size) in [('wide', const Size(1400, 900)), ('a phone', const Size(390, 844))]) {
    testWidgets('$name: the head of a conversation opens the search with its colleague marked (#939)', (tester) async {
      final s = _Server();
      await _show(tester, HomeScreen(api: s.api, onDisconnect: () {}), size);
      await tester.tap(find.byKey(const ValueKey('search')));
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('found:bea')));
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('find-toggle')));
      await _settle(tester);
      expect(find.byKey(const ValueKey('search-marked')), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('search-field')), 'storno');
      await _settle(tester);
      expect(s.asked, ['storno']);
      await tester.tap(find.byKey(const ValueKey('line:1')));
      await _settle(tester, 30);
      expect(find.byKey(const ValueKey('search-field')), findsNothing);
      expect(find.text('Ein Storno aus alter Zeit').hitTestable(), findsOneWidget, reason: 'shown in its place');

      // Without the mark it is the search over everybody, and leads there.
      await tester.tap(find.byKey(const ValueKey('find-toggle')));
      await _settle(tester);
      await tester.tap(find.byTooltip('Abbrechen'));
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('found:cid')));
      await _settle(tester);
      expect(find.byKey(const ValueKey('thread:cid')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$name: one magnifier, and a group is found by a member (#936)', (tester) async {
      await _show(tester, HomeScreen(api: _Server().api, onDisconnect: () {}), size);
      expect(find.byKey(const ValueKey('search')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('search')));
      await _settle(tester);
      expect(find.byKey(const ValueKey('found:g1')), findsNothing);
      await tester.enterText(find.byKey(const ValueKey('search-field')), 'grace');
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('found:g1')));
      await _settle(tester);
      expect(find.byKey(const ValueKey('search-field')), findsNothing);
      expect(find.text('Angebotsrunde'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$name: a colleague by department, then a line of the conversation, and it stands there', (
      tester,
    ) async {
      final s = _Server();
      await _show(tester, HomeScreen(api: s.api, onDisconnect: () {}), size);
      await tester.tap(find.byKey(const ValueKey('search')));
      await _settle(tester);
      expect(tester.takeException(), isNull);
      await tester.enterText(find.byKey(const ValueKey('search-field')), 'buchh');
      await _settle(tester);
      expect(find.byKey(const ValueKey('found:bea')), findsOneWidget);
      expect(find.byKey(const ValueKey('found:cid')), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('search-field')), 'rechn');
      await _settle(tester);
      expect(find.byKey(const ValueKey('found:cid')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('mark:bea')));
      await _settle(tester);
      await tester.enterText(find.byKey(const ValueKey('search-field')), 'storno');
      await _settle(tester);
      expect(s.asked, ['storno']);
      // Newest first.
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('line:0'))).dy,
        lessThan(tester.getTopLeft(find.byKey(const ValueKey('line:1'))).dy),
      );
      await tester.tap(find.byKey(const ValueKey('line:0')));
      await _settle(tester, 40);
      expect(find.text('Storno Nummer 2').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
  }

  testWidgets('a line from before the thread is put in front of it', (tester) async {
    final s = _Server();
    await _show(tester, HomeScreen(api: s.api, onDisconnect: () {}), const Size(1400, 900));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await _settle(tester);
    // The keyboard alone: Tab marks, Enter opens.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await _settle(tester);
    expect(find.byKey(const ValueKey('search-marked')), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('search-field')), 'storno');
    await _settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await _settle(tester, 40);
    expect(find.text('Ein Storno aus alter Zeit').hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('an opener is sent with one tap, and steps aside while somebody writes', (tester) async {
    final s = _Server();
    final me = Me(email: 'a@b.c', displayName: 'Ada', role: 'org_admin', teamSurface: true, id: 'h1');
    await _show(
      tester,
      ThreadScreen(api: s.api, agentId: 'cid', agentName: 'Cid', agentSlug: 'cid', me: me),
      const Size(390, 844),
    );
    expect(find.byKey(const ValueKey('opener:help')), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'Hallo');
    await _settle(tester);
    expect(find.byKey(const ValueKey('opener:help')), findsNothing);
    await tester.enterText(find.byType(TextField).last, '');
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('opener:help')));
    await _settle(tester);
    expect(s.sent, ['Was kannst du für mich tun?']);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  test('which opener fits when', () {
    ThreadEntry last(String kind) => ThreadEntry.fromJson({'kind': kind, 'id': 'x'});
    expect(openersFor(last: null, running: false, offered: false), [Opener.help]);
    expect(openersFor(last: last('message'), running: true, offered: false), [Opener.progress]);
    expect(
      openersFor(last: last('result'), running: false, offered: false),
      isEmpty,
      reason: 'written for it, or none (#933)',
    );
    expect(openersFor(last: last('answer'), running: false, offered: true), isEmpty);
    expect(openersFor(last: last('question'), running: false, offered: false), isEmpty);
  });
}
