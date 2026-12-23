// What the tests of the setup group's pages share (#884).
import 'dart:convert';
import 'dart:io';

import 'package:covey_mobile/admin/kit.dart';
import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../tool/locales.dart';

/// The web's own English catalogue, so a test does not wait for the copy.
final strings = () {
  final en = webCatalogue(Directory('../web/src/locales'), 'en');
  return Strings('en', en, en);
}();

/// An instance that answers [get] by path, records every write into [sent] and
/// refuses what [fail] names.
Admin admin({
  required Map<String, Object?> get,
  List<(String, Object?)>? sent,
  String role = 'org_admin',
  Map<String, (int, String)> fail = const {},
  Map<String, Object?> answer = const {},
}) {
  http.Response json(Object? body, [int status = 200]) => http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
  final api = CoveyApi(
    Uri.parse('https://c.example.org'),
    'k',
    client: MockClient((req) async {
      final p = req.url.path.replaceFirst('/api/v1', '');
      final at = '${req.method} $p';
      if (req.method != 'GET') {
        final text = utf8.decode(req.bodyBytes, allowMalformed: true);
        Object? body;
        try {
          body = text.isEmpty ? null : jsonDecode(text);
        } on FormatException {
          body = text;
        }
        sent?.add(('$at${req.url.hasQuery ? '?${req.url.query}' : ''}', body));
      }
      if (fail[at] case (final status, final message)) return json({'error': message}, status);
      if (req.method != 'GET') return json(answer[at] ?? {'ok': true});
      return get.containsKey(p) ? json(get[p]) : json({'error': 'no route $p'}, 404);
    }),
  );
  return (api: api, me: Me(email: 'ada@example.org', displayName: 'Ada', role: role, teamSurface: true));
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
}

Future<void> pumpPage(WidgetTester tester, Widget page, {Size size = const Size(430, 2400)}) async {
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

Future<void> tap(WidgetTester tester, String key) async {
  final at = find.byKey(ValueKey(key));
  await tester.ensureVisible(at);
  await tester.pump();
  await tester.tap(at);
  await settle(tester);
}

Future<void> type(WidgetTester tester, String key, String text) async {
  await tester.ensureVisible(find.byKey(ValueKey(key)));
  await tester.enterText(find.byKey(ValueKey(key)), text);
  await tester.pump();
}

bool there(String key) => find.byKey(ValueKey(key)).evaluate().isNotEmpty;

const sizes = [Size(320, 640), Size(669, 951), Size(1400, 900)];

/// Draws [page] at the three widths and scrolls it through; an overflow fails
/// the test by itself.
Future<void> atAllSizes(WidgetTester tester, Widget Function() page) async {
  for (final size in sizes) {
    await tester.pumpWidget(const SizedBox());
    await pumpPage(tester, page(), size: size);
    for (var i = 0; i < 12; i++) {
      final list = find.byType(ListView);
      if (list.evaluate().isEmpty) break;
      await tester.drag(list.first, const Offset(0, -500));
      await tester.pump();
    }
    expect(tester.takeException(), isNull, reason: '$size');
  }
}
