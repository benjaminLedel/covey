// Shared by the tests of the members, organisation, infrastructure and
// platform pages: a mocked instance that records what is written to it.
import 'dart:convert';
import 'dart:io';

import 'package:covey_mobile/admin/kit.dart';
import 'package:covey_mobile/admin/members_parts.dart';
import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../tool/locales.dart';

/// The web's whole English catalogue: the words these pages take from it.
final strings = () {
  final en = webCatalogue(Directory('../web/src/locales'), 'en');
  return Strings('en', en, en);
}();

/// An instance answering GET from [reads] (by path without the query) and
/// every write with [answers] or an empty object. A path that is not there is
/// refused, and [failing] writes are refused with the server's words.
class Instance {
  Instance(this.reads, {this.answers = const {}, this.failing = const {}});

  final Map<String, Object?> reads;
  final Map<String, Object?> answers;
  final Map<String, String> failing;
  final List<(String, Object?)> writes = [];
  final List<String> asked = [];

  Object? bodyOf(String write) => writes.firstWhere((w) => w.$1 == write).$2;

  Admin admin({String role = 'org_admin', bool system = false}) => (
    api: CoveyApi(
      Uri.parse('https://c.example.org'),
      'k',
      client: MockClient((req) async {
        final path = req.url.path.replaceFirst('/api/v1', '');
        final full = req.url.hasQuery ? '$path?${Uri.decodeQueryComponent(req.url.query)}' : path;
        asked.add(full);
        if (req.method != 'GET') {
          final key = '${req.method} $full';
          writes.add((key, req.body.isEmpty ? null : jsonDecode(req.body)));
          if (failing[key] case final words?) return _json({'error': words}, 409);
          return _json(answers[key] ?? <String, Object?>{});
        }
        if (failing['GET $path'] case final words?) return _json({'error': words}, 403);
        return reads.containsKey(path) ? _json(reads[path]) : _json({'error': 'not found'}, 404);
      }),
    ),
    me: Me(
      id: 'u1',
      orgId: 'o1',
      email: 'ada@example.org',
      displayName: 'Ada',
      role: role,
      teamSurface: true,
      systemAdmin: system,
    ),
  );
}

http.Response _json(Object? body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

Future<void> show(WidgetTester tester, Widget page, {Size size = const Size(800, 5000)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: coveyTheme(Brightness.light),
      builder: (context, child) => StringsScope(strings: strings, child: child!),
      home: page,
    ),
  );
  await settle(tester);
}

const sizes = [Size(320, 640), Size(669, 951), Size(1400, 900)];

Future<void> tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await settle(tester);
}

/// The button with this label (filled, outlined or text).
Finder button(String label) =>
    find.ancestor(of: find.text(label), matching: find.byWidgetPredicate((w) => w is ButtonStyleButton)).last;

bool enabled(WidgetTester tester, String label) => tester.widget<ButtonStyleButton>(button(label)).onPressed != null;

/// The field standing under [label].
Finder field(String label) => find
    .descendant(
      of: find.byWidgetPredicate((w) => w is AdminInput && w.label == label),
      matching: find.byType(TextField),
    )
    .last;

Future<void> type(WidgetTester tester, Finder f, String text) async {
  await tester.ensureVisible(f);
  await tester.enterText(f, text);
  await tester.pump();
}

Future<void> choose(WidgetTester tester, Finder dropdown, String item) async {
  await tap(tester, dropdown);
  await tester.tap(find.text(item).last);
  await settle(tester);
}
