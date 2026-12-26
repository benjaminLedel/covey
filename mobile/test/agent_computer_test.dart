import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:covey_mobile/computer.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/prefs.dart';
import 'package:covey_mobile/profile.dart';
import 'package:covey_mobile/screens/agent_computer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_instance.dart';

// Where an agent works (#905): bringing it to this computer and sending it to
// the cloud, and what is asked about the folders that lie only here.

class _Helper implements Helper {
  final heard = <Map<String, dynamic>>[];
  @override
  Stream<String> get lines => const Stream.empty();
  @override
  Future<void> get ended => Completer<void>().future;
  @override
  void send(String line) => heard.add(jsonDecode(line) as Map<String, dynamic>);
  @override
  void close() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final before = ThisComputer.instance;
  late Directory dir;
  late ThisComputer pc;
  late FakeInstance on;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('covey-where');
    Prefs.instance.inMemory();
    on = FakeInstance(
      {
        '/auth/me': {'ID': 'h1', 'Email': 'ada@example.org', 'OrgID': 'o1', 'Role': 'org_admin'},
        '/me/computers': {
          'allowed': true,
          'computers': [
            {'id': 'c1'},
          ],
        },
        '/agents/a1/host': {
          'computer': {'id': 'c1', 'name': 'Laptop', 'connected': true},
          'mine': true,
        },
      },
      {
        'POST /me/computers': {'id': 'c1', 'org_id': 'o1', 'name': 'Laptop', 'token': 'token-c1'},
      },
    );
    ThisComputer.debugAble = true;
    ThisComputer.debugHome = dir.path;
    pc = ThisComputer.instance = ThisComputer.forTest(() async => _Helper(), dir);
  });
  tearDown(() {
    pc.halt();
    ThisComputer.instance = before;
    ThisComputer.debugAble = null;
    ThisComputer.debugHome = null;
    dir.deleteSync(recursive: true);
  });

  List<Object?> placed() => [
    for (final (at, body) in on.writes)
      if (at == 'PUT /agents/a1/host') (body! as Map)['computer_id'],
  ];

  /// The profile's word on the place. Files are real here, so what a tap
  /// starts is waited for outside the test's clock.
  Future<void> open(WidgetTester tester, {AgentHost? host, bool mayMove = true}) => show(
    tester,
    Scaffold(
      body: RunsOn(api: on.api, agentId: 'a1', name: 'Kim', mayMove: mayMove, host: host, onChanged: () {}),
    ),
  );

  Future<void> press(WidgetTester tester, Finder at) async {
    await tester.tap(at);
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 80));
    }
  }

  Finder key(String k) => find.byKey(ValueKey(k));
  const here = (id: 'c1', name: 'Laptop', connected: true, mine: true);

  Future<void> attach(WidgetTester tester, {bool folder = false, bool carried = true}) => tester.runAsync(() async {
    await pc.attach(on.api, MemoryProfileStore());
    if (folder) {
      await pc.share(agentId: 'a1', agentName: 'Kim', path: '/Users/ada/Offers', readOnly: true, onComputer: true);
    } else if (carried) {
      await pc.bring('a1');
    }
    on.writes.clear();
  });

  testWidgets('without a folder here it goes at once', (tester) async {
    await attach(tester);
    await open(tester, host: here);
    await press(tester, key('to-cloud'));
    expect(placed(), [null]);
    expect(pc.carries('a1'), isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('with a folder that lies only here it asks, and does nothing when left', (tester) async {
    await attach(tester, folder: true);
    await open(tester, host: here);
    await press(tester, key('to-cloud'));
    expect(find.text('Offers'), findsOneWidget);
    await press(tester, find.text('Abbrechen'));
    expect(placed(), isEmpty);
    expect(pc.of('a1'), hasLength(1));

    await press(tester, key('to-cloud'));
    await press(tester, key('move-sync'));
    expect(placed(), isEmpty, reason: 'it stays until the folder is in step');
    expect(pc.moves('a1'), isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('dropping the folders moves it at once', (tester) async {
    await attach(tester, folder: true);
    await open(tester, host: here);
    await press(tester, key('to-cloud'));
    await press(tester, key('move-drop'));
    expect(placed(), [null]);
    expect(pc.of('a1'), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('from another computer it is moved after a warning, and a refusal is said', (tester) async {
    await attach(tester, carried: false);
    on.fail['PUT /agents/a1/host'] = (409, 'Kim arbeitet gerade');
    await open(tester, host: (id: 'c9', name: 'Büro', connected: false, mine: false));
    expect(find.text('Rechner „Büro“'), findsOneWidget);
    await press(tester, key('to-cloud'));
    expect(find.textContaining('nur auf „Büro“ liegen'), findsOneWidget);
    expect(key('move-sync'), findsNothing, reason: 'nobody here can sync those');
    await press(tester, key('move-drop'));
    expect(placed(), [null]);
    expect(find.text('Kim arbeitet gerade'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('bringing it here is refused where the organisation has not allowed it', (tester) async {
    on.reads['/me/computers'] = {'allowed': false, 'computers': <Object>[]};
    await attach(tester, carried: false);
    await open(tester);
    await press(tester, key('to-here'));
    expect(find.textContaining('muss deine Administration'), findsOneWidget);
    expect(on.writes, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('brought here it is the instance that says so', (tester) async {
    await attach(tester, carried: false);
    await open(tester);
    await press(tester, key('to-here'));
    expect(placed(), ['c1']);
    expect(pc.carries('a1'), isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('who is not responsible reads where it works and moves nothing', (tester) async {
    await attach(tester, carried: false);
    await open(tester, host: here, mayMove: false);
    expect(find.text('deinem Rechner „Laptop“'), findsOneWidget);
    expect(key('to-cloud'), findsNothing);
    await open(tester, mayMove: false);
    expect(key('to-here'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a new agent is put here or in the cloud, and takes effect at once', (tester) async {
    await attach(tester, carried: false);
    final agent = AgentDetail.fromJson(const {'id': 'a1', 'slug': 'kim', 'display_name': 'Kim'});
    await show(
      tester,
      Scaffold(
        body: SingleChildScrollView(
          child: WherePicker(api: on.api, agent: agent),
        ),
      ),
    );
    await press(tester, key('where-cloud'));
    expect(on.writes, isEmpty, reason: 'it is there already');
    await press(tester, key('where-here'));
    expect(placed(), ['c1']);
    await press(tester, key('where-cloud'));
    expect(placed(), ['c1', null]);
    await tester.pumpWidget(const SizedBox());
  });
}
