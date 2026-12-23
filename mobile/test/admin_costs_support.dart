import 'dart:convert';
import 'dart:io';

import 'package:covey_mobile/admin/kit.dart';
import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/prefs.dart';
import 'package:covey_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';

import '../tool/locales.dart';

/// What the tests of costs and supervision (#884) share.

const sizes = [Size(320, 640), Size(669, 951), Size(1400, 900)];

/// The web's own catalogue, so a key that does not exist shows itself.
late Strings strings;

Future<void> prepare() async {
  await initializeDateFormatting();
  Prefs.instance.inMemory();
  final web = Directory('../web/src/locales');
  strings = Strings('de', webCatalogue(web, 'de'), webCatalogue(web, 'en'));
}

String tr(String key, {Map<String, Object?> args = const {}, int? count}) => strings.t(key, args: args, count: count);

/// [reads] answers by path (without /api/v1); writes are collected.
Admin fakeAdmin(
  Object? Function(String path, Map<String, String> query) reads, {
  String role = 'org_admin',
  List<(String, Object?)>? sent,
  List<String>? read,
  Object? Function(String method, String path)? answer,
  bool failing = false,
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
      if (req.method != 'GET') {
        sent?.add(('${req.method} $p', req.body.isEmpty ? null : jsonDecode(req.body)));
        if (failing) return json({'error': 'boom'}, 500);
        return json(answer?.call(req.method, p) ?? {});
      }
      read?.add(req.url.hasQuery ? '$p?${req.url.query}' : p);
      if (failing) return json({'error': 'boom'}, 500);
      final body = reads(p, req.url.queryParameters);
      if (body is int) return json({'error': 'refused'}, body);
      if (body == null) return http.Response('', 404);
      return json(body);
    }),
  );
  return (api: api, me: Me(email: 'ada@example.org', displayName: 'Ada', role: role, teamSurface: true));
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
}

Future<void> show(WidgetTester tester, Widget page, {Size size = const Size(430, 2600)}) async {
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

/// Scrolls the page from top to bottom, so that what a lazy list has not
/// built yet is laid out too.
Future<void> scrollThrough(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.drag(find.byType(ListView).first, const Offset(0, -500));
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(tester.takeException(), isNull);
}

Future<void> tapOn(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f);
  await settle(tester);
}
