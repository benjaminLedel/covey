import 'dart:convert';

import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/corner.dart';
import 'package:covey_mobile/corner_panel.dart';
import 'package:covey_mobile/face.dart';
import 'package:covey_mobile/host.dart';
import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/prefs.dart';
import 'package:covey_mobile/theme.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response _json(Object body) => http.Response.bytes(utf8.encode(jsonEncode(body)), 200);

Agent _agent(String id, {bool hired = true}) => Agent.fromJson({
  'id': id,
  'slug': id,
  'display_name': id,
  'status': 'sleeping',
  if (hired) 'hired_at': '2026-09-01T00:00:00Z',
});

ThreadState _at(String id, int minute) =>
    ThreadState(agentId: id, unread: 0, lastAt: DateTime.utc(2026, 1, 1, 9, minute));

class _Window extends CornerWindow {
  final did = <String>[];
  final sizes = <Size>[];
  @override
  Future<void> size(Size s) async => sizes.add(s);
  @override
  void focus(bool on) => did.add('focus $on');
  @override
  void drag(String phase) => did.add('drag $phase');
  @override
  void open(String agentId) => did.add('open $agentId');
  @override
  void read() => did.add('read');
  @override
  void off() => did.add('off');
}

void main() {
  group('who stands in the corner', () {
    List<String> ids(List<Agent> l) => [for (final a in l) a.id];

    test('the four last written with, filled up with colleagues', () {
      final agents = [for (final i in 'abcdef'.split('')) _agent(i), _agent('draft', hired: false)];
      final threads = {for (final (i, id) in 'fedcb'.split('').indexed) id: _at(id, i)};
      expect(ids(cornerBirds(agents, threads)), ['b', 'c', 'd', 'e']);
      expect(ids(cornerBirds(agents.take(2).toList(), {'b': _at('b', 1)})), ['b', 'a']);
      expect(cornerBirds([_agent('draft', hired: false)], const {}), isEmpty);
    });

    test('whoever stands there keeps their place', () {
      final agents = [for (final i in 'abcde'.split('')) _agent(i)];
      final before = {'a': _at('a', 4), 'b': _at('b', 3), 'c': _at('c', 2), 'd': _at('d', 1)};
      final seats = ids(cornerBirds(agents, before));
      expect(seats, ['a', 'b', 'c', 'd']);
      expect(ids(cornerBirds(agents, {...before, 'd': _at('d', 9)}, before: seats)), seats);
      // A new one takes the place of the one who goes.
      expect(ids(cornerBirds(agents, {...before, 'e': _at('e', 9)}, before: seats)), ['a', 'b', 'c', 'e']);
    });
  });

  testWidgets('a click opens the conversation, an answer and a line are sent', (tester) async {
    tester.view.physicalSize = const Size(400, 560);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final posts = <String>[];
    final api = CoveyApi(
      Uri.parse('https://c.example'),
      'k',
      client: MockClient((req) async {
        final p = req.url.path;
        if (req.method == 'POST') {
          posts.add('${p.split('/v1').last} ${req.body}');
          return _json({'woken': true});
        }
        if (p.endsWith('/agents')) {
          return _json([
            {
              'id': 'a1',
              'slug': 'bea',
              'display_name': 'Bea',
              'status': 'sleeping',
              'hired_at': '2026-09-01T00:00:00Z',
            },
            {
              'id': 'a2',
              'slug': 'cem',
              'display_name': 'Cem',
              'status': 'sleeping',
              'hired_at': '2026-09-01T00:00:00Z',
            },
          ]);
        }
        if (p.endsWith('/me/threads')) {
          return _json({
            'threads': [
              {'agent_id': 'a1', 'unread': 1, 'last_at': '2026-01-01T09:00:00Z', 'last_kind': 'question'},
            ],
          });
        }
        if (p.endsWith('/agents/a1/thread')) {
          return _json({
            'pending': false,
            'entries': [
              {
                'kind': 'message',
                'id': 'm1',
                'author': 'chat:a@b.c',
                'text': 'Bitte ablegen',
                'at': '2026-01-01T08:59:00Z',
              },
              {
                'kind': 'question', 'id': 'q1', 'task_id': 't1', 'task_state': 'blocked', 'author': 'agent',
                'text': 'In welchen Ordner?', 'suggestions': ['Rechnungen'], 'at': '2026-01-01T09:00:00Z', //
              },
            ],
          });
        }
        return http.Response('', 404);
      }),
    );
    final window = _Window();
    final strings = await tester.runAsync(() => Strings.load(const Locale('de')));
    await tester.pumpWidget(
      MaterialApp(
        theme: coveyTheme(Brightness.light),
        home: StringsScope(
          strings: strings!,
          child: Corner(api: api, window: window),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await settle();
    expect(find.byType(Face), findsNWidgets(2));
    expect(window.sizes.single, Corner.sizeFor(2, open: false));
    expect(find.byKey(const ValueKey('corner-unread:bea')), findsOneWidget);
    expect(find.byKey(const ValueKey('corner-unread:cem')), findsNothing);

    // The pointer over a bird names it.
    final bea = tester.getCenter(find.byKey(const ValueKey('corner-bird:bea')));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    expect(find.text('Bea'), findsNothing);
    await mouse.moveTo(bea);
    await settle();
    expect(find.text('Bea'), findsOneWidget);

    // A drag moves the window and opens nothing.
    await mouse.down(bea);
    await mouse.moveTo(bea + const Offset(9, 0));
    await mouse.moveTo(bea + const Offset(12, 0));
    await mouse.up();
    await settle();
    expect(window.did, ['drag start', 'drag move', 'drag end']);
    expect(find.byType(CornerChat), findsNothing);
    window.did.clear();

    // A click with a hand that is not quite still is a click.
    await mouse.down(bea);
    await mouse.moveTo(bea + const Offset(3, 2));
    await mouse.up();
    await settle();
    expect(window.sizes.last, Corner.sizeFor(2, open: true));
    expect(window.did, containsAllInOrder(['focus true', 'read']));
    expect(find.text('In welchen Ordner?'), findsOneWidget);
    expect(posts.single, startsWith('/agents/a1/thread/read'));

    await mouse.removePointer();
    await tester.tap(find.text('Rechnungen'));
    await settle();
    expect(posts.last, '/tasks/t1/reply {"text":"Rechnungen"}');

    await tester.enterText(find.byKey(const ValueKey('corner-text')), 'Danke dir');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle();
    expect(posts.last, '/agents/a1/messages {"text":"Danke dir"}');
    expect(find.text('Danke dir'), findsNothing, reason: 'sent, so the line is empty');

    await tester.tap(find.byKey(const ValueKey('corner-open')));
    await settle();
    expect(window.did, containsAllInOrder(['open a1', 'focus false']));
    expect(find.byType(CornerChat), findsNothing);
    expect(window.sizes.last, Corner.sizeFor(2, open: false));
    await tester.pumpWidget(const SizedBox());
  });

  test('how many is kept, and none takes them away', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    Host.debugOverride = TargetPlatform.macOS;
    addTearDown(() => Host.debugOverride = null);
    Prefs.instance.inMemory({'corner.count': '3'});
    final calls = <MethodCall>[];
    const channel = MethodChannel('covey/corner');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (c) async {
      calls.add(c);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final corner = CornerBirds.instance;
    await corner.attach(CoveyApi(Uri.parse('https://c.example'), 'k'), Strings('de', const {}, const {}));
    expect(calls.last.method, 'show');
    expect(calls.last.arguments, {'instance': 'https://c.example', 'key': 'k', 'language': 'de', 'count': 3});
    await corner.setCount(9);
    expect((calls.last.arguments as Map)['count'], 4);
    await corner.setCount(0);
    expect(calls.last.method, 'hide');
    expect(await Prefs.instance.read('corner.count'), isNull);
    await corner.setCount(1);
    await corner.attach(null, null);
    expect(calls.last.method, 'hide', reason: 'disconnected');
  });
}
