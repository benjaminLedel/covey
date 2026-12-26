import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/computer.dart';
import 'package:covey_mobile/prefs.dart';
import 'package:covey_mobile/profile.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_instance.dart';

// Folder sync and the runner on this computer when something goes wrong: the
// server refuses, the helper ends, the settings are older than the instance.

class _Helper implements Helper {
  final _out = StreamController<String>();
  final end = Completer<void>();
  final heard = <Map<String, dynamic>>[];
  bool closed = false;

  Map<String, dynamic> get last => heard.last;
  void say(Object r) => _out.add(r is String ? r : jsonEncode(r));

  @override
  Stream<String> get lines => _out.stream;
  @override
  Future<void> get ended => end.future;
  @override
  void send(String line) => heard.add(jsonDecode(line) as Map<String, dynamic>);
  @override
  void close() => closed = true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late ThisComputer pc;
  late FakeInstance on;
  late MemoryProfileStore store;
  final helpers = <_Helper>[];
  bool noHelper = false;

  ThisComputer make() => ThisComputer.forTest(() async {
    if (noHelper) return null;
    helpers.add(_Helper());
    return helpers.last;
  }, dir);

  setUp(() {
    dir = Directory.systemTemp.createTempSync('covey-computer');
    Prefs.instance.inMemory();
    helpers.clear();
    noHelper = false;
    store = MemoryProfileStore();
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

  List<Object?> placed() => [
    for (final (at, body) in on.writes)
      if (at == 'PUT /agents/a1/host') (body! as Map)['computer_id'],
  ];

  test('an agent the server does not move here gets no folder, and the helper is not started', () async {
    await pc.attach(on.api, store);
    on.fail['PUT /agents/a1/host'] = (403, 'not yours');
    await expectLater(share(), throwsA(isA<ApiException>().having((e) => e.message, 'message', 'not yours')));
    expect(pc.of('a1'), isEmpty);
    expect(pc.carries('a1'), isFalse);
    expect(helpers, isEmpty);
  });

  test('a folder stays shared when the server does not take the agent back', () async {
    await pc.attach(on.api, store);
    await share();
    on.fail['PUT /agents/a1/host'] = (0, 'no route');
    await expectLater(pc.unshare(pc.of('a1').single), throwsA(isA<ApiException>()));
    expect(pc.of('a1'), hasLength(1), reason: 'the agent still works in it');
    expect(pc.carries('a1'), isTrue);
  });

  test('only the last folder of an agent sends it back, and not when it is to stay', () async {
    await pc.attach(on.api, store);
    await share();
    await share(path: '/Users/ada/Plans');
    on.writes.clear();
    await pc.unshare(pc.of('a1').first);
    expect(placed(), isEmpty);
    await pc.unshare(pc.of('a1').single, stay: true);
    expect(placed(), isEmpty);
    expect(pc.carries('a1'), isTrue);
  });

  test('moving at once leaves the folders of this computer and keeps the copies', () async {
    await pc.attach(on.api, store);
    await share();
    await share(local: false, path: '/Users/ada/Plans');
    await pc.send('a1', sync: false);
    expect(placed().last, isNull);
    expect(pc.of('a1').single.name, 'Plans');
    expect(helpers.last.last.containsKey('computer'), isFalse, reason: 'nobody works here any more');
  });

  test('a move the server refuses is tried again with the next word of the helper', () async {
    await pc.attach(on.api, store);
    await share();
    await pc.send('a1', sync: true);
    final id = pc.of('a1').single.id;
    on.fail['PUT /agents/a1/host'] = (503, 'busy');
    helpers.last.say({'type': 'share', 'id': id, 'state': 'ok'});
    await pumpEventQueue();
    expect(pc.moves('a1'), isTrue);
    expect(pc.carries('a1'), isTrue);

    on.fail.clear();
    helpers.last.say({'type': 'share', 'id': id, 'state': 'ok'});
    await pumpEventQueue();
    expect(placed().last, isNull);
    expect(pc.moves('a1'), isFalse);
    expect(pc.carries('a1'), isFalse);
  });

  test('what the helper says is kept per folder; a line that is none is passed over', () async {
    await pc.attach(on.api, store);
    await share(local: false);
    final id = pc.of('a1').single.id;
    helpers.last
      ..say('panic: not json')
      ..say({
        'type': 'share',
        'id': id,
        'state': 'error',
        'error': 'disk full',
        'skipped': 2,
        'conflicts': ['a.txt'],
      })
      ..say({'type': 'computer', 'state': 'ok', 'way': 'docker'});
    await pumpEventQueue();
    final r = pc.report(id)!;
    expect((r.state, r.error, r.skipped, r.conflicts.single), ('error', 'disk full', 2, 'a.txt'));
    expect((pc.computer.state, pc.computer.way), ('ok', 'docker'));
  });

  testWidgets('a helper that ends is started again a little later, with all it was told', (tester) async {
    await tester.runAsync(() => pc.attach(on.api, store));
    await share(local: false);
    expect(helpers, hasLength(1));
    helpers.last.end.complete();
    await tester.pump(const Duration(seconds: 14));
    expect(helpers, hasLength(1));
    await tester.pump(const Duration(seconds: 2));
    expect(helpers, hasLength(2));
    expect(helpers.last.last['shares'].single, containsPair('path', '/Users/ada/Offers'));
    pc.halt();
  });

  testWidgets('an instance that is away is asked again, and the folders are there once it answers', (tester) async {
    await tester.runAsync(() => pc.attach(on.api, store));
    await share(local: false);
    pc.halt();
    pc = make();
    on.fail['GET /auth/me'] = (0, 'no route');
    await pc.attach(on.api, store);
    expect(pc.ready, isFalse);
    expect(pc.folders, isEmpty);
    on.fail.clear();
    await tester.pump(const Duration(seconds: 31));
    await tester.pump();
    expect(pc.ready, isTrue);
    expect(pc.folders.single.name, 'Offers');
    pc.halt();
  });

  test('without the helper in the build the folders are remembered and nothing runs', () async {
    noHelper = true;
    await pc.attach(on.api, store);
    await share(local: false);
    expect(pc.computer.state, 'off');
    noHelper = false;
    pc.halt();
    pc = make();
    await pc.attach(on.api, store);
    expect(helpers.single.last['shares'], hasLength(1));
  });

  test('another organisation has its own folders', () async {
    await pc.attach(on.api, store);
    await share(local: false);
    on.reads['/auth/me'] = {'ID': 'h2', 'Email': 'ada@example.org', 'OrgID': 'o2', 'Role': 'member'};
    await pc.attach(on.api, store);
    expect(pc.folders, isEmpty);
    expect(pc.mayAllow, isFalse, reason: 'only an administrator lets people use their computers');
    on.reads['/auth/me'] = {'ID': 'h1', 'Email': 'ada@example.org', 'OrgID': 'o1', 'Role': 'org_admin'};
    await pc.attach(on.api, store);
    expect(pc.folders.single.name, 'Offers');
    expect(pc.mayAllow, isTrue);
  });

  test('an administrator allows it for the organisation; a refusal leaves it off', () async {
    on.reads['/me/computers'] = {'allowed': false, 'computers': []};
    await pc.attach(on.api, store);
    on.fail['PUT /org/access'] = (403, 'forbidden');
    await expectLater(pc.allow(), throwsA(isA<ApiException>()));
    expect(pc.allowed, isFalse);
    on.fail.clear();
    await pc.allow();
    expect(on.writes.last, wrote('PUT /org/access', {'personal_computers': true}));
    expect(pc.allowed, isTrue);
  });

  test('the limits reach the helper and the next start', () async {
    await pc.attach(on.api, store);
    await pc.bring('a1');
    await pc.limit(memory: '8g', cpus: '4');
    expect(helpers.last.last['computer'], allOf(containsPair('memory', '8g'), containsPair('cpus', '4')));
    pc.halt();
    pc = make();
    await pc.attach(on.api, store);
    expect((pc.memory, pc.cpus), ('8g', '4'));
  });

  test('a folder is looked up where it really lies, and no part of a shared one is shared again', () async {
    await pc.attach(on.api, store);
    final offers = Directory('${dir.path}/Offers/2026')..createSync(recursive: true);
    Directory('${dir.path}/Library/Keys').createSync(recursive: true);
    Link('${dir.path}/Harmless').createSync('${dir.path}/Library/Keys');

    expect((await pc.look('a1', '${dir.path}/Harmless')).refusal, FolderRefusal.place, reason: 'a link to the keys');
    expect((await pc.look('a1', dir.path)).refusal, FolderRefusal.place, reason: 'the whole home');
    final found = await pc.look('a1', offers.parent.path);
    expect(found.refusal, isNull);
    await share(local: false, path: found.path);
    expect((await pc.look('a1', offers.path)).refusal, FolderRefusal.taken);
    expect((await pc.look('a2', offers.path)).refusal, isNull, reason: 'another agent may have it');
  });

  test('a folder is measured with what lies below it, links not followed', () async {
    Directory('${dir.path}/a/b').createSync(recursive: true);
    File('${dir.path}/a/one').writeAsStringSync('1234');
    File('${dir.path}/a/b/two').writeAsStringSync('56');
    Link('${dir.path}/a/b/up').createSync('${dir.path}/a');
    expect(await measureFolder('${dir.path}/a'), (files: 2, bytes: 6));
  });
}
