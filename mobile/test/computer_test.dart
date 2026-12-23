import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/computer.dart';
import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/prefs.dart';
import 'package:covey_mobile/profile.dart';
import 'package:covey_mobile/screens/agent_computer.dart';
import 'package:covey_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// This computer as a place for agents (#885): what is shared, who works here,
// and what the helper is told.

class _Helper implements Helper {
  final _out = StreamController<String>();
  final _end = Completer<void>();
  final heard = <Map<String, dynamic>>[];
  bool closed = false;

  Map<String, dynamic> get last => heard.last;
  void say(Map<String, Object> r) => _out.add(jsonEncode(r));

  @override
  Stream<String> get lines => _out.stream;
  @override
  Future<void> get ended => _end.future;
  @override
  void send(String line) => heard.add(jsonDecode(line) as Map<String, dynamic>);
  @override
  void close() => closed = true;
}

/// An instance that knows one agent and this person's computers.
class _Instance {
  String? host;
  final computers = <String>{};
  final placed = <String?>[];
  int made = 0;

  late final api = CoveyApi(
    Uri.parse('https://c.example'),
    'the-key',
    client: MockClient((req) async {
      final p = req.url.path.replaceFirst('/api/v1', '');
      http.Response json(Object? b, [int s = 200]) => http.Response(jsonEncode(b), s);
      Object? view() => {
        'computer': host == null ? null : {'id': host, 'name': 'Laptop', 'connected': true},
        'mine': true,
      };
      switch ((req.method, p)) {
        case ('GET', '/auth/me'):
          return json({'id': 'h1', 'email': 'ada@example.org', 'org_id': 'o1', 'role': 'agent_owner'});
        case ('GET', '/me/computers'):
          return json({
            'allowed': true,
            'computers': [
              for (final c in computers) {'id': c, 'name': 'Laptop', 'connected': true},
            ],
          });
        case ('POST', '/me/computers'):
          final id = 'c${++made}';
          computers.add(id);
          return json({'id': id, 'org_id': 'o1', 'name': 'Laptop', 'token': 'token-$id'}, 201);
        case ('GET', '/agents/a1/host'):
          return json(view());
        case ('PUT', '/agents/a1/host'):
          host = (jsonDecode(req.body) as Map)['computer_id'] as String?;
          placed.add(host);
          return json(view());
        case ('DELETE', _):
          computers.remove(p.split('/').last);
          return json({'ok': true});
      }
      return json({'error': 'not found'}, 404);
    }),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Strings strings;
  setUpAll(() async => strings = await Strings.load(const Locale('de')));
  late Directory dir;
  late _Helper helper;
  late ThisComputer pc;
  final store = MemoryProfileStore();

  ThisComputer make() => ThisComputer.forTest(() async => helper = _Helper(), dir);

  setUp(() {
    dir = Directory.systemTemp.createTempSync('covey-computer');
    Prefs.instance.inMemory();
    store.values.clear();
    ThisComputer.debugAble = true;
    ThisComputer.debugHome = dir.path;
    pc = make();
  });
  tearDown(() {
    pc.halt();
    ThisComputer.debugAble = null;
    ThisComputer.debugHome = null;
    dir.deleteSync(recursive: true);
  });

  Future<void> share({bool local = true, String path = '/Users/ada/Offers'}) =>
      pc.share(agentId: 'a1', agentName: 'Kim', path: path, readOnly: true, onComputer: local);

  test('a folder that stays here brings its agent here, and takes it back when it goes', () async {
    final on = _Instance();
    await pc.attach(on.api, store);
    await share();
    expect(on.host, 'c1');
    expect(helper.last['computer'], containsPair('agents', ['a1']));
    expect(helper.last['computer'], containsPair('token', 'token-c1'));
    expect(helper.last['shares'].single, containsPair('on_computer', true));

    await pc.unshare(pc.of('a1').single);
    expect(on.host, isNull);
    expect(pc.of('a1'), isEmpty);
    expect(helper.closed, isTrue);
  });

  test('the token stays out of the settings file', () async {
    await pc.attach(_Instance().api, store);
    await share();
    final seat = store.values.keys.single;
    expect(store.values[seat], 'token-c1');
    expect(await Prefs.instance.read(seat), isNot(contains('token-c1')));
  });

  test('a copy is taken back before the folder leaves the list', () async {
    final on = _Instance();
    await pc.attach(on.api, store);
    await share(local: false);
    expect(on.placed, isEmpty);
    expect(helper.last.containsKey('computer'), isFalse);

    final f = pc.of('a1').single;
    await pc.unshare(f);
    expect(helper.last['shares'].single, containsPair('removed', true));
    helper.say({'type': 'share', 'id': f.id, 'state': 'removed'});
    await pumpEventQueue();
    expect(pc.of('a1'), isEmpty);
  });

  test('moving with the folders waits until they are at covey', () async {
    final on = _Instance();
    await pc.attach(on.api, store);
    await share();
    await share(path: '/Users/ada/Plans');
    await pc.send('a1', sync: true);
    expect(pc.moves('a1'), isTrue);
    expect(on.host, 'c1');
    final [a, b] = pc.of('a1');
    helper.say({'type': 'share', 'id': a.id, 'state': 'ok'});
    await pumpEventQueue();
    expect(on.host, 'c1');
    helper.say({'type': 'share', 'id': b.id, 'state': 'ok'});
    await pumpEventQueue();
    expect(on.host, isNull);
    expect(pc.carries('a1'), isFalse);
    expect(helper.last.containsKey('computer'), isFalse);
  });

  test('the next start goes on where this one ended', () async {
    final on = _Instance();
    await pc.attach(on.api, store);
    await share();
    pc.halt();
    pc = make();
    await pc.attach(on.api, store);
    expect(pc.carries('a1'), isTrue);
    expect(helper.last['shares'], hasLength(1));
    expect(on.made, 1);
  });

  test('a computer whose token is gone is registered anew, its agents with it', () async {
    final on = _Instance();
    await pc.attach(on.api, store);
    await share();
    pc.halt();
    store.values.clear();
    pc = make();
    await pc.attach(on.api, store);
    expect(on.host, 'c2');
    expect(on.computers, {'c2'});
  });

  test('an agent moved away elsewhere is not carried any more', () async {
    final on = _Instance();
    await pc.attach(on.api, store);
    await share();
    pc.halt();
    on.host = null;
    pc = make();
    await pc.attach(on.api, store);
    expect(pc.carries('a1'), isFalse);
  });

  test('without a connection nothing runs', () async {
    await pc.attach(_Instance().api, store);
    await share();
    await pc.attach(null, store);
    expect(helper.closed, isTrue);
    expect(pc.of('a1'), isEmpty);
  });

  test('what can be shared', () {
    const home = '/Users/ada';
    for (final ok in ['$home/Documents', '$home/Documents/x', '/Volumes/Disk/x', '/Users/Shared/x']) {
      expect(ThisComputer.shareable(ok, home), isTrue, reason: ok);
    }
    for (final no in [
      '/',
      '/Users',
      home,
      '$home/Library',
      '$home/library/Keychains',
      '$home/.ssh',
      '/etc',
      '/Volumes',
      '/Users/bo/Documents',
    ]) {
      expect(ThisComputer.shareable(no, home), isFalse, reason: no);
    }
  });

  test('a name the agent can use, and none twice', () {
    expect(ThisComputer.nameFor('/x/Angebote, 2026', const []), 'Angebote- 2026');
    expect(ThisComputer.nameFor('/x/.hidden', const []), 'hidden');
    expect(ThisComputer.nameFor('/x/Offers', const ['offers', 'Offers 2']), 'Offers 3');
    expect(ThisComputer.nameFor('/x/***', const []), 'Folder');
  });

  Future<void> show(WidgetTester tester, Widget child, double width) async {
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: coveyTheme(Brightness.light),
        builder: (context, child) => StringsScope(strings: strings, child: child!),
        home: Scaffold(body: child),
      ),
    );
  }

  for (final width in [320.0, 900.0]) {
    testWidgets('the folders and how they stand at $width', (tester) async {
      ThisComputer.instance = pc;
      // Outside the test's clock: the service answers in its own time.
      await tester.runAsync(() async {
        await pc.attach(_Instance().api, store);
        await share();
        await share(local: false, path: '/Users/ada/Plans');
      });
      await show(
        tester,
        ListView(
          children: [
            SharedFolders(agent: AgentDetail.fromJson({'id': 'a1', 'slug': 'kim', 'display_name': 'Kim'})),
          ],
        ),
        width,
      );
      expect(find.text('Nur lesen · bleibt auf diesem Rechner'), findsOneWidget);
      expect(find.text('Nur lesen · wird abgeglichen'), findsOneWidget);
      expect(tester.takeException(), isNull);
      pc.halt();
    });

    testWidgets('how a folder is shared at $width', (tester) async {
      Object? chosen;
      Widget opener({required bool mayStay, required int files}) => Builder(
        builder: (context) => TextButton(
          onPressed: () async => chosen = await showDialog<Object>(
            context: context,
            builder: (_) => FolderDialog(
              path: '/Users/ada/Offers',
              name: 'Kim',
              mayStay: mayStay,
              measure: (_) async => (files: files, bytes: 10),
            ),
          ),
          child: const Text('open'),
        ),
      );
      await show(tester, opener(mayStay: true, files: 3), width);
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Standard'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('share-read')));
      await tester.pumpAndSettle();
      expect(chosen, (local: true, readOnly: true));

      // Neither way is open: too large to copy, and nothing may stay.
      await show(tester, opener(mayStay: false, files: maxSyncFiles + 1), width);
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(find.byKey(const ValueKey('share-read'))).onPressed, isNull);
      expect(find.textContaining('Zu groß zum Abgleichen'), findsOneWidget);
    });
  }

  testWidgets('an app that cannot share says where it is done', (tester) async {
    ThisComputer.debugAble = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: coveyTheme(Brightness.light),
        builder: (context, child) => StringsScope(strings: strings, child: child!),
        home: Scaffold(
          body: SharedFolders(agent: AgentDetail.fromJson({'id': 'a1', 'slug': 'kim', 'display_name': 'Kim'})),
        ),
      ),
    );
    expect(find.text('Ordner teilen Sie in der covey-App auf dem Mac.'), findsOneWidget);
    expect(find.byKey(const ValueKey('share-folder')), findsNothing);
  });
}
