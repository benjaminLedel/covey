import 'dart:convert';
import 'dart:io';

import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/screens/agent_browser.dart';
import 'package:covey_mobile/theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';

// The live browser of an agent (#887): watching, taking over, giving back,
// and what stands there when there is nothing to see.

const _pixel = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';

class _Instance {
  _Instance({this.state = 'open', this.mayAct = true});

  String state;
  bool mayAct;
  String mode = 'agent';
  bool mine = false, missing = false;
  int looks = 0;

  /// What the agent waits for somebody at the page for (#959).
  String asks = '';

  /// The person may let the agent stay signed in (#980).
  bool mayKeep = false;
  String? notKept;
  final sent = <Map<String, dynamic>>[];
  List<Map<String, Object>> trail = [];
  Map<String, String> asked = {};

  /// The server still has the page the agent was on last (#929).
  bool last = false;

  String image = Platform.environment['LIVE_FRAME'] == null
      ? _pixel
      : base64Encode(File(Platform.environment['LIVE_FRAME']!).readAsBytesSync());

  late final api = CoveyApi(
    Uri.parse('https://c.example'),
    'the-key',
    client: MockClient((req) async {
      http.Response json(Object? b, [int s = 200]) =>
          http.Response.bytes(utf8.encode(jsonEncode(b)), s, headers: {'content-type': 'application/json'});
      if (req.method == 'PATCH' || req.method == 'PUT') {
        sent.add({'${req.method} ${req.url.path}': jsonDecode(req.body)});
        if (req.method == 'PUT') state = 'asleep';
        return json({});
      }
      if (req.url.path.endsWith('/config')) {
        return json({
          'files': {'ACCESS.md': '- system: jira\n'},
        });
      }
      if (req.method == 'POST') {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        sent.add(body);
        if (req.url.path.endsWith('/control')) {
          mode = body['mode'] as String;
          mine = mode != 'agent';
          return json({'mode': mode, if (body['keep'] == true) 'not_kept': ?notKept});
        }
        return http.Response('', 204);
      }
      looks++;
      asked = req.url.queryParameters;
      if (missing) return http.Response('404 page not found\n', 404);
      return json({
        'state': state,
        if (state == 'open' || last)
          'page': {
            'url': 'https://shop.example.org/prices',
            'title': 'Prices',
            'width': 1000,
            'height': 640,
            'back': true,
            'forward': false,
            'x': 500,
            'y': 200,
            'trail': trail,
          },
        if (last) 'at': '2026-09-26T10:00:00Z',
        if ((state == 'open' || last) && req.url.queryParameters['have'] != 'r1') 'image': image,
        'rev': 'r1',
        'steps': [
          {'action': 'navigate', 'state': 'ok', 'at': '2026-09-26T10:00:00Z'},
          {'action': 'type', 'target': '#q', 'state': 'run', 'at': '2026-09-26T10:00:02Z'},
        ],
        'mode': mode,
        'by': 'Kim',
        'mine': mine,
        'may_act': mayAct,
        if (asks.isNotEmpty) 'asks': asks,
        if (mayKeep) 'may_keep': true,
      });
    }),
  );
}

Future<void> _show(WidgetTester tester, _Instance i, {bool active = true}) async {
  final strings = await tester.runAsync(() => Strings.load(const Locale('de')));
  await tester.pumpWidget(
    MaterialApp(
      theme: coveyTheme(Brightness.light),
      builder: (context, child) => StringsScope(strings: strings!, child: child!),
      home: Scaffold(
        body: AgentBrowser(
          api: i.api,
          me: Me(email: 'kim@example.org', displayName: 'Kim', role: 'org_admin', teamSurface: true, id: 'h1'),
          agent: AgentDetail(id: 'a1', slug: 'mira', displayName: 'Mira', status: 'working'),
          active: active,
          mayGive: true,
        ),
      ),
    ),
  );
  await _settle(tester);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  setUpAll(() => initializeDateFormatting());
  setUp(
    () => TestWidgetsFlutterBinding.instance.platformDispatcher.views.first
      ..physicalSize = const Size(420, 860)
      ..devicePixelRatio = 1,
  );

  testWidgets('shows the page and what the agent does; watching is not acting', (tester) async {
    final i = _Instance(mayAct: false);
    await _show(tester, i);
    expect(find.text('Prices'), findsOneWidget);
    expect(find.text('Mira steuert'), findsOneWidget);
    expect(find.text('füllt ein Feld aus'), findsOneWidget);
    expect(find.text('Übernehmen'), findsNothing);
    await tester.tap(find.byType(Image));
    await _settle(tester);
    expect(i.sent, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('says what the agent asks for, and wakes it once that is done (#959)', (tester) async {
    final i = _Instance()..asks = 'Bitte bestätige, dass du kein Roboter bist.';
    await _show(tester, i);
    expect(find.text('Mira braucht dich im Browser'), findsOneWidget);
    expect(find.text(i.asks), findsOneWidget);
    expect(find.text('Erledigt, weiter'), findsNothing);
    await tester.tap(find.text('Übernehmen'));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('browser-done')));
    await _settle(tester);
    expect(i.sent, [
      {'mode': 'taken'},
      {'mode': 'agent', 'done': true},
    ]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('whoever signed in decides whether the agent stays signed in (#980)', (tester) async {
    final i = _Instance()..mayKeep = true;
    await _show(tester, i);
    expect(find.byKey(const ValueKey('browser-stay')), findsNothing);
    Future<void> round(String button, {bool tick = false}) async {
      await tester.tap(find.text('Übernehmen'));
      await _settle(tester);
      expect(find.textContaining('angemeldet lassen'), findsOneWidget);
      if (tick) await tester.tap(find.byKey(const ValueKey('browser-stay')));
      await _settle(tester);
      await tester.tap(find.text(button));
      await _settle(tester);
    }

    // By themselves: only when they say so. Asked by the agent: unless they say no.
    await round('Zurückgeben');
    i.notKept = 'nothing to keep';
    await round('Zurückgeben', tick: true);
    expect(find.textContaining('nothing to keep'), findsOneWidget);
    i
      ..notKept = null
      ..asks = 'Bitte melde dich an.';
    await _settle(tester);
    await round('Erledigt, weiter');
    await round('Erledigt, weiter', tick: true);
    expect(i.sent.where((s) => s['mode'] == 'agent').toList(), [
      {'mode': 'agent'},
      {'mode': 'agent', 'keep': true},
      {'mode': 'agent', 'done': true, 'keep': true},
      {'mode': 'agent', 'done': true},
    ]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the last page stays once the agent is asleep, without a hand on it (#929)', (tester) async {
    final i = _Instance()
      ..state = 'asleep'
      ..last = true;
    await _show(tester, i);
    expect(find.text('Prices'), findsOneWidget);
    expect(find.text('Zuletzt offen'), findsOneWidget);
    expect(find.text('Übernehmen'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an agent without a browser gets one in a single step (#929)', (tester) async {
    final i = _Instance()..state = 'unequipped';
    await _show(tester, i);
    expect(find.text('Mira hat noch keinen Browser.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('give-browser')));
    await _settle(tester);
    expect(i.sent, [
      {
        'PATCH /api/v1/targets/browser': {'enabled': true},
      },
      {
        'PUT /api/v1/agents/a1/config': {
          'files': {'ACCESS.md': '- system: jira\n- system: browser\n'},
        },
      },
    ]);
    expect(find.textContaining('Mira schläft'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('taken over: taps, text and scrolling reach the page, leaving gives it back', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final i = _Instance();
    await _show(tester, i);
    await tester.tap(find.text('Übernehmen'));
    await _settle(tester);
    expect(find.text('Du steuerst'), findsOneWidget);
    expect(find.text('Mira wartet, bis du zurückgibst'), findsOneWidget);

    final pic = tester.getTopLeft(find.byType(Image));
    final scale = tester.getSize(find.byType(Image)).width / 1000;
    await tester.tapAt(pic + Offset(300 * scale, 100 * scale));
    await _settle(tester);
    expect(i.sent.last, {'type': 'click', 'x': 300, 'y': 100, 'count': 1});

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _settle(tester);
    expect(i.sent.last, {'type': 'key', 'key': 'Enter'});

    await tester.enterText(find.byType(TextField).last, 'parcel');
    await tester.tap(find.byTooltip('Einfügen'));
    await _settle(tester);
    expect(i.sent.last, {'type': 'text', 'text': 'parcel'});

    await tester.dragFrom(pic + const Offset(200, 200), const Offset(0, -100));
    await _settle(tester);
    expect(i.sent.last['type'], 'scroll');
    expect(i.sent.last['dy'] as int, greaterThan(0));

    await tester.enterText(find.byType(TextField).first, 'example.org/find');
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await _settle(tester);
    expect(i.sent.last, {'type': 'navigate', 'url': 'https://example.org/find'});

    await _show(tester, i, active: false);
    expect(i.sent.last, {'mode': 'agent'});
    final looks = i.looks;
    await tester.pump(const Duration(seconds: 5));
    expect(i.looks, looks, reason: 'nobody is looking, so nothing is asked');
    await tester.pumpWidget(const SizedBox());
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('a click on the picture takes over, and the page has the size of the view (#954)', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final i = _Instance();
    await _show(tester, i);
    await tester.pump(const Duration(milliseconds: 600));
    final view = tester.getSize(find.byType(SingleChildScrollView).last);
    expect((i.asked['w'], i.asked['h']), ('${view.width.round()}', '${view.height.round()}'));

    await tester.tap(find.byType(Image));
    await _settle(tester);
    expect(i.sent, [
      {'mode': 'taken'},
    ]);
    final pic = tester.getTopLeft(find.byType(Image));
    final scale = tester.getSize(find.byType(Image)).width / 1000;
    await tester.dragFrom(
      pic + Offset(100 * scale, 100 * scale),
      Offset(200 * scale, 0),
      kind: PointerDeviceKind.mouse,
    );
    await _settle(tester);
    expect(i.sent.last['type'], 'drag');
    expect(i.sent.last['tx'] as int, greaterThan(i.sent.last['x'] as int));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('the pointer goes its way, and a click is seen (#954)', (tester) async {
    final i = _Instance()
      ..trail = [
        {'n': 1, 'x': 500, 'y': 200},
      ];
    await _show(tester, i);
    double left() => tester.widget<AnimatedPositioned>(find.byType(AnimatedPositioned)).left!;
    final scale = tester.getSize(find.byType(Image)).width / 1000;
    expect(left(), closeTo(500 * scale, 0.1));
    i.trail = [
      ...i.trail,
      {'n': 2, 'x': 600, 'y': 200},
      {'n': 3, 'x': 700, 'y': 200, 'click': true},
    ];
    final seen = <int>{};
    for (var k = 0; k < 30; k++) {
      await tester.pump(const Duration(milliseconds: 40));
      seen.add((left() / scale).round());
    }
    expect(seen, {500, 600, 700});
    expect(find.byKey(const ValueKey('click:3')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('opens the browser of a sleeping agent and takes it over (#954)', (tester) async {
    final i = _Instance(state: 'asleep');
    await _show(tester, i);
    await tester.tap(find.byKey(const ValueKey('open-browser')));
    await _settle(tester);
    expect(find.text('Wird geöffnet …'), findsOneWidget);
    i.state = 'none';
    await tester.pump(const Duration(milliseconds: 1100));
    await _settle(tester);
    expect(i.sent.skip(1), [
      {'mode': 'taken'},
      {'type': 'navigate', 'url': 'https://www.bing.com/'},
    ]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an instance without the live browser is said to be older, not "404" (#904)', (tester) async {
    final i = _Instance()..missing = true;
    await _show(tester, i);
    expect(find.textContaining('älter als die App'), findsOneWidget);
    expect(find.textContaining('404'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('says why there is nothing to see', (tester) async {
    final i = _Instance(state: 'asleep');
    await _show(tester, i);
    expect(find.textContaining('Mira schläft'), findsOneWidget);
    i.state = 'withheld';
    await tester.pump(const Duration(seconds: 4));
    await _settle(tester);
    expect(find.textContaining('geringsten Tiefe'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
