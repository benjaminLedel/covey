import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/computer.dart';
import 'package:covey_mobile/face.dart';
import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/prefs.dart';
import 'package:covey_mobile/profile.dart';
import 'package:covey_mobile/screens/agent_computer.dart';
import 'package:covey_mobile/screens/my_computer.dart';
import 'package:covey_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:intl/date_symbol_data_local.dart';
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

  /// Whether the organisation allows personal computers, and this seat's role.
  bool allowed = true;
  String role = 'agent_owner';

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
          return json({'id': 'h1', 'email': 'ada@example.org', 'org_id': 'o1', 'Role': role});
        case ('GET', '/me/computers'):
          return json({
            'allowed': allowed,
            'computers': [
              for (final c in computers) {'id': c, 'name': 'Laptop', 'connected': true},
            ],
          });
        case ('POST', '/me/computers'):
          final id = 'c${++made}';
          computers.add(id);
          return json({'id': id, 'org_id': 'o1', 'name': 'Laptop', 'token': 'token-$id'}, 201);
        case ('PUT', '/org/access'):
          allowed = (jsonDecode(req.body) as Map)['personal_computers'] as bool;
          return json({});
        case ('GET', '/agents'):
          return json([
            {'id': 'a1', 'slug': 'kim', 'display_name': 'Kim', 'access': 'own', 'status': 'sleeping', 'hired_at': 'x'},
            {'id': 'a2', 'slug': 'bo', 'display_name': 'Bo', 'access': 'view', 'status': 'sleeping', 'hired_at': 'x'},
            {
              'id': 'a3',
              'slug': 'ida',
              'display_name': 'Ida',
              'access': 'own',
              'status': 'sleeping',
              'hired_at': 'x',
              'host': {'id': 'cx', 'name': 'Studio', 'connected': false, 'mine': true},
            },
          ]);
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
  setUpAll(() async {
    await initializeDateFormatting();
    strings = await Strings.load(const Locale('de'));
  });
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
  }

  testWidgets('a folder kept in step shows how the sync is going (#934)', (tester) async {
    ThisComputer.instance = pc;
    late final SharedFolder plans;
    await tester.runAsync(() async {
      await pc.attach(_Instance().api, store);
      await share(local: false, path: '/Users/ada/Plans');
      plans = pc.folders.single;
    });
    Future<void> hear(Map<String, Object> r) async {
      await tester.runAsync(() async {
        helper.say({'type': 'share', 'id': plans.id, ...r});
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump(const Duration(milliseconds: 300));
    }

    await show(
      tester,
      ListView(
        children: [
          SharedFolders(agent: AgentDetail.fromJson({'id': 'a1', 'slug': 'kim', 'display_name': 'Kim'})),
        ],
      ),
      320,
    );
    final bar = find.byKey(const ValueKey('sync-progress:Plans'));
    expect(tester.widget<LinearProgressIndicator>(bar).value, isNull, reason: 'nothing to count yet');

    await hear({'state': 'syncing', 'done': 3, 'total': 12});
    expect(tester.widget<LinearProgressIndicator>(bar).value, 0.25);
    expect(find.textContaining('3 von 12'), findsOneWidget);

    await hear({'state': 'ok', 'files': 12, 'bytes': 2048});
    expect(bar, findsNothing);
    expect(find.textContaining('12 Dateien · 2.0 kB · zuletzt abgeglichen'), findsOneWidget);

    await hear({'state': 'missing'});
    expect(bar, findsNothing);
    expect(find.textContaining('zuletzt abgeglichen'), findsNothing);
    expect(tester.takeException(), isNull);
    pc.halt();
  });

  final kim = AgentDetail.fromJson(const {'id': 'a1', 'slug': 'kim', 'display_name': 'Kim'});

  // The birds never rest, so there is nothing to wait for but time.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  /// The service answers in its own time, outside the test's clock.
  Future<void> tap(WidgetTester tester, String key) async {
    await tester.ensureVisible(find.byKey(ValueKey(key)));
    await tester.runAsync(() async {
      await tester.tap(find.byKey(ValueKey(key)));
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await settle(tester);
  }

  Future<void> attach(WidgetTester tester, _Instance on) async {
    ThisComputer.instance = pc;
    addTearDown(pc.halt);
    await tester.runAsync(() => pc.attach(on.api, store));
  }

  testWidgets('a new agent works in the cloud until this computer is chosen (#905)', (tester) async {
    final on = _Instance();
    await attach(tester, on);
    await show(
      tester,
      ListView(
        children: [WherePicker(api: on.api, agent: kim)],
      ),
      402,
    );
    expect(on.placed, isEmpty);
    expect(find.byKey(const ValueKey('share-folder')), findsNothing);
    await tap(tester, 'where-here');
    expect(on.placed, ['c1']);
    // Its folders are what it is here for.
    expect(find.byKey(const ValueKey('share-folder')), findsOneWidget);
    await tap(tester, 'where-cloud');
    expect(on.placed.last, isNull);
    expect(pc.carries('a1'), isFalse);
  });

  testWidgets('where the organisation has switched it off, the app says so and asks nothing (#922)', (tester) async {
    final on = _Instance()
      ..allowed = false
      ..role = 'org_admin';
    await attach(tester, on);
    await show(
      tester,
      ListView(
        children: [WherePicker(api: on.api, agent: kim)],
      ),
      402,
    );
    await tap(tester, 'where-here');
    expect(find.text(strings.t('computer.keepOff')), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(on.placed, isEmpty);
  });

  testWidgets('a chosen folder is shared at once, to read and write (#922)', (tester) async {
    final on = _Instance();
    await attach(tester, on);
    final folder = Directory('${dir.path}/Offers')..createSync();
    var files = 3;
    await show(
      tester,
      ListView(
        children: [
          SharedFolders(agent: kim, pick: () async => folder.path, measure: (_) async => (files: files, bytes: 10)),
        ],
      ),
      402,
    );
    await tap(tester, 'share-folder');
    expect(find.byType(AlertDialog), findsNothing);
    final f = pc.of('a1').single;
    expect((f.name, f.readOnly, f.onComputer), ('Offers', false, true));
    expect(on.placed, ['c1', 'c1']);

    await tap(tester, 'write:Offers');
    expect(pc.of('a1').single.readOnly, isTrue);
    expect(on.placed, hasLength(3), reason: 'the agent is started anew and then knows');
    await tap(tester, 'write:Offers');
    expect(pc.of('a1').single.readOnly, isFalse);

    // A copy, and one that is too large.
    await tester.runAsync(() => pc.unshare(pc.of('a1').single));
    await settle(tester);
    files = maxSyncFiles + 1;
    await tap(tester, 'sync-folder');
    expect(find.textContaining('Zu groß zum Abgleichen'), findsOneWidget);
    expect(pc.of('a1'), isEmpty);
    files = 3;
    await tap(tester, 'sync-folder');
    expect(pc.of('a1').single.onComputer, isFalse);
  });

  testWidgets('without Docker, when its owner says so (#922)', (tester) async {
    final on = _Instance();
    await attach(tester, on);
    await tester.runAsync(() async {
      await pc.bring('a1');
      await pc.limit(docker: false);
    });
    expect(helper.last['computer'], containsPair('no_docker', true));
    await tester.runAsync(() => pc.attach(on.api, store));
    expect(pc.docker, isFalse);
  });

  for (final width in [402.0, 900.0]) {
    testWidgets('the page about this computer at $width (#905)', (tester) async {
      final on = _Instance();
      await attach(tester, on);
      final me = Me.fromJson(const {'Email': 'ada@example.org', 'Role': 'agent_owner', 'TeamSurface': true});
      await tester.runAsync(() async {
        await show(
          tester,
          ListView(
            children: [MyComputer(api: on.api, me: me)],
          ),
          width,
        );
        await Future<void>.delayed(const Duration(milliseconds: 60));
      });
      await settle(tester);
      expect(find.text(strings.t('computer.nobodyHere')), findsOneWidget);
      expect(find.text('Bo'), findsNothing, reason: 'somebody else is responsible');
      // On another computer: said, and moved from there.
      expect(find.textContaining('Studio'), findsOneWidget);
      expect(find.byKey(const ValueKey('move:a3')), findsNothing);
      await tap(tester, 'move:a1');
      expect(on.placed, ['c1']);
      expect(find.text(strings.t('computer.nobodyHere')), findsNothing);
      expect(find.text(strings.t('computer.off')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a bird carries the laptop only where a computer does (#905)', (tester) async {
    late List<Agent> all;
    await tester.runAsync(() async => all = await _Instance().api.agents());
    await show(
      tester,
      Column(
        children: [for (final a in all) PlacedFace(agent: a, state: FaceState.sleeping, size: 40)],
      ),
      402,
    );
    expect(find.byKey(const ValueKey('host:a1')), findsNothing);
    expect(find.byKey(const ValueKey('host:a3')), findsOneWidget);
    expect(find.byTooltip(strings.t('computer.markOff', args: {'computer': 'Studio'})), findsOneWidget);
  });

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
    expect(find.text('Ordner teilst du in der covey-App auf dem Mac.'), findsOneWidget);
    expect(find.byKey(const ValueKey('share-folder')), findsNothing);
  });
}
