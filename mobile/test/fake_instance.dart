// An instance a screen talks to, and the screen in the German catalogue:
// shared by the tests that need no server of their own.
import 'dart:async';
import 'dart:convert';

import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Answers GET from [reads] by path, or by path and query where that is
/// named, and every write from [answers] or with an empty object. What
/// [fail] names is refused; status 0 is no answer at all.
class FakeInstance {
  FakeInstance([Map<String, Object?>? reads, this.answers = const {}]) : reads = reads ?? {};

  final Map<String, Object?> reads;
  final Map<String, Object?> answers;
  final Map<String, (int, String)> fail = {};

  /// Holds a write back until it completes.
  Completer<void>? hold;

  /// The writes as `METHOD path?query` and body.
  final writes = <(String, Object?)>[];
  final asked = <String>[];

  late final api = CoveyApi(Uri.parse('https://c.example.org'), 'covey_k', client: MockClient(_answer));

  Future<http.Response> _answer(http.Request req) async {
    final path = req.url.path.replaceFirst('/api/v1', '');
    final full = req.url.hasQuery ? '$path?${req.url.query}' : path;
    if (req.method == 'GET') {
      asked.add(full);
    } else {
      final text = utf8.decode(req.bodyBytes, allowMalformed: true);
      final json = (req.headers['content-type'] ?? '').contains('json');
      writes.add(('${req.method} $full', text.isEmpty || !json ? null : jsonDecode(text)));
      await hold?.future;
    }
    if (fail['${req.method} $path'] case (final status, final words)) {
      if (status == 0) throw http.ClientException(words);
      return json({'error': words}, status);
    }
    if (req.method != 'GET') return json(answers['${req.method} $path'] ?? <String, Object?>{});
    final key = reads.containsKey(full) ? full : path;
    return reads.containsKey(key) ? json(reads[key]) : json({'error': 'no route $path'}, 404);
  }

  static http.Response json(Object? body, [int status = 200]) => http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

/// One of [FakeInstance.writes]: what was asked, and the body it carried.
Matcher wrote(String at, [Object? body]) =>
    isA<(String, Object?)>().having((w) => w.$1, 'request', at).having((w) => w.$2, 'body', body);

Me seat({String role = 'org_admin', bool canWrite = true, bool teamSurface = true, bool personal = false}) => Me(
  id: 'h1',
  orgId: 'o1',
  email: 'ada@example.org',
  displayName: 'Ada',
  role: role,
  canWrite: canWrite,
  teamSurface: teamSurface,
  personal: personal,
);

const phone = Size(430, 900);
const wide = Size(1280, 860);

/// Pumps for a fixed time: birds never settle.
Future<void> settle(WidgetTester tester, [int n = 8]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
}

/// Shows [page] pushed over an empty one, so that it can close itself.
Future<void> show(WidgetTester tester, Widget page, {Size size = phone, String language = 'de'}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final strings = await tester.runAsync(() => Strings.load(Locale(language)));
  final nav = GlobalKey<NavigatorState>();
  await tester.pumpWidget(
    MaterialApp(
      navigatorKey: nav,
      theme: coveyTheme(Brightness.light),
      builder: (context, child) => StringsScope(strings: strings!, child: child!),
      home: const Scaffold(),
    ),
  );
  unawaited(nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => page)));
  await settle(tester);
}

Future<void> tapOn(WidgetTester tester, Finder at) async {
  await tester.ensureVisible(at);
  await tester.pump();
  await tester.tap(at);
  await settle(tester);
}

/// Whether the button with this label can be pressed.
bool canPress(WidgetTester tester, String label) =>
    tester
        .widget<ButtonStyleButton>(
          find.ancestor(of: find.text(label), matching: find.byWidgetPredicate((w) => w is ButtonStyleButton)).last,
        )
        .onPressed !=
    null;
