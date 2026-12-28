import 'dart:convert';

import 'package:covey_mobile/host.dart';
import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/prefs.dart';
import 'package:covey_mobile/push.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, Locale;
import 'package:flutter_test/flutter_test.dart';

import 'fake_instance.dart';

// Notifications (#379) from the switch to the system's side: what a phone
// registers and takes back, and what the Mac shows of what came in.

const _channel = MethodChannel('covey/push');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final push = PushNotices.instance;
  late Strings strings;
  late List<MethodCall> calls;
  Object? Function(MethodCall)? native;

  Iterable<Object?> told(String method) => calls.where((c) => c.method == method).map((c) => c.arguments);

  setUpAll(() async => strings = await Strings.load(const Locale('de')));
  setUp(() {
    Prefs.instance.inMemory();
    calls = [];
    native = null;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      return native?.call(call);
    });
  });
  tearDown(() async {
    await push.setEnabled(false);
    Host.debugOverride = null;
    messenger.setMockMethodCallHandler(_channel, null);
  });

  group('a phone', () {
    setUp(() {
      Host.debugOverride = TargetPlatform.iOS;
      native = (c) => c.method == 'register' ? 'token-1' : null;
    });

    test('registers with its language and sound, and takes itself back when switched off', () async {
      final on = FakeInstance();
      await push.start(on.api, strings);
      expect(
        on.writes.single,
        wrote('POST /me/push/devices', {
          'token': 'token-1',
          'platform': 'ios',
          'environment': 'production',
          'lang': 'de',
          'sound': 'bot',
          'withdraws': true,
        }),
      );

      await push.setEnabled(false);
      expect(on.writes.last.$1, 'DELETE /me/push/devices/token-1');
      on.writes.clear();
      await push.start(on.api, strings);
      expect(on.writes, isEmpty, reason: 'switched off stays off at the next start');
    });

    test('a new sound is played and told to the instance, silence is not played', () async {
      final on = FakeInstance();
      await push.start(on.api, strings);
      await push.setSound('glas');
      expect(told('preview'), ['covey-glas-question.caf']);
      expect(on.writes.last.$2, containsPair('sound', 'glas'));
      await push.setSound('none');
      expect(told('preview'), hasLength(1));
      expect(on.writes.last.$2, containsPair('sound', 'none'));
    });

    test('a token the system replaced is registered anew', () async {
      final on = FakeInstance();
      await push.start(on.api, strings);
      native = (c) => c.method == 'register' ? 'token-2' : null;
      await messenger.handlePlatformMessage(
        'covey/push',
        const StandardMethodCodec().encodeMethodCall(const MethodCall('token')),
        (_) {},
      );
      await pumpEventQueue();
      expect(on.writes.last.$2, containsPair('token', 'token-2'));
    });

    test('a refused device is not taken for a registered one', () async {
      final on = FakeInstance()..fail['POST /me/push/devices'] = (403, 'off');
      await push.start(on.api, strings);
      on.writes.clear();
      await push.setEnabled(false);
      expect(on.writes, isEmpty, reason: 'nothing to take back');
    });

    test('a permission the person refused is no failure', () async {
      native = (c) => c.method == 'register' ? throw PlatformException(code: 'denied') : null;
      final on = FakeInstance();
      await push.start(on.api, strings);
      expect(on.writes, isEmpty);
    });
  });

  test('a tapped notification names what it opens', () async {
    Host.debugOverride = TargetPlatform.iOS;
    await push.start(FakeInstance().api, strings);
    final opened = push.opens.first;
    await messenger.handlePlatformMessage(
      'covey/push',
      const StandardMethodCodec().encodeMethodCall(const MethodCall('open', 'conversation:7')),
      (_) {},
    );
    expect(PushNotices.linkFor(await opened).toString(), 'covey://team/c/7');
  });

  group('the Mac', () {
    FakeInstance? on;
    void unread(Map<String, (int, String)> of, {String text = 'Darf ich?', String kind = 'question'}) =>
        on!.reads['/me/threads'] = {
          'threads': [
            for (final MapEntry(:key, :value) in of.entries)
              {'agent_id': key, 'unread': value.$1, 'last_at': value.$2, 'last_kind': kind, 'last_text': text},
          ],
        };

    setUp(() {
      Host.debugOverride = TargetPlatform.macOS;
      on = FakeInstance({
        '/agents': [
          {'id': 'a1', 'slug': 'kim', 'display_name': 'Kim', 'status': 'sleeping', 'hired_at': '2026-01-01T00:00:00Z'},
        ],
      });
    });

    /// One look after another, as switching on takes one at once.
    Future<void> look() async {
      await push.setEnabled(true);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }

    test('what was there before the first look is counted and not announced; what comes after is, once', () async {
      unread({'a1': (2, '2026-03-02T09:00:00Z'), 'a2': (0, '2026-03-02T08:00:00Z')});
      await push.start(on!.api, strings);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(told('badge'), [2]);
      expect(told('notify'), isEmpty);
      expect((told('settle').single! as Map)['read'], ['a2']);

      unread({'a1': (3, '2026-03-02T10:00:00Z')});
      await look();
      final n = told('notify').single! as Map;
      expect((n['title'], n['body'], n['agent']), ('Kim', 'Darf ich?', 'a1'));
      expect(n['sound'], 'covey-bot-question.caf');
      await look();
      expect(told('notify'), hasLength(1));
    });

    group('conversations', () {
      Map<String, dynamic> talk(String id, int unread, String at, {bool muted = false, String by = 'human'}) => {
        'id': id,
        'kind': 'group',
        'title': 'Umzug',
        'muted': muted,
        'unread': unread,
        'last_message_at': at,
        'members': [
          {'kind': 'human', 'id': 'h2', 'name': 'Bo'},
          {'kind': 'agent', 'id': 'a1', 'name': 'Kim'},
        ],
        'last': {
          'id': 'm$at',
          'conversation_id': id,
          'author_kind': by,
          'author_id': by == 'agent' ? 'a1' : 'h2',
          'author_name': by == 'agent' ? 'Kim' : 'Bo',
          'text': 'Kartons sind da',
          'kind': 'text',
          'created_at': at,
        },
      };
      void talks(List<Map<String, dynamic>> of) => on!.reads['/conversations'] = {'conversations': of};
      Future<void> begin() async {
        unread({'a1': (1, '2026-03-02T09:00:00Z')});
        await push.start(on!.api, strings);
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }

      test('a new line in a group is announced once, with who wrote and where, and counted', () async {
        talks([talk('c1', 1, '2026-03-02T09:00:00Z')]);
        await begin();
        expect(told('badge').last, 2, reason: 'the thread and the group');
        expect(told('notify'), isEmpty, reason: 'there before the first look');
        talks([talk('c1', 2, '2026-03-02T10:00:00Z')]);
        await look();
        final n = told('notify').single! as Map;
        expect(
          (n['title'], n['body'], n['agent'], n['sound']),
          ('Bo · Umzug', 'Kartons sind da', 'conversation:c1', 'covey-bot-answer.caf'),
        );
        expect(n.containsKey('face'), isFalse, reason: 'a person has no bird');
        await look();
        expect(told('notify'), hasLength(1));
        talks([talk('c1', 1, '2026-03-02T11:00:00Z', by: 'agent')]);
        await look();
        expect(told('notify').last, containsPair('title', 'Kim · Umzug'));
        expect(told('notify').last, contains('face'));
        talks([talk('c1', 0, '2026-03-02T11:00:00Z')]);
        await look();
        expect((told('settle').last! as Map)['read'], ['conversation:c1']);
      });

      test('a muted one is counted and not announced, nor an agent whose thread is muted', () async {
        talks([talk('c1', 0, '2026-03-02T09:00:00Z', muted: true)]);
        await begin();
        talks([
          talk('c1', 1, '2026-03-02T10:00:00Z', muted: true),
          {
            'id': 'c2',
            'kind': 'direct',
            'muted': true,
            'members': [
              {'kind': 'agent', 'id': 'a1', 'name': 'Kim'},
            ],
          },
        ]);
        unread({'a1': (2, '2026-03-02T10:00:00Z')});
        await look();
        expect(told('badge').last, 3);
        expect(told('notify'), isEmpty);
      });

      test('the first look that knows them takes stock; a list that fails is no news', () async {
        await begin(); // an instance or an app that knew no conversations
        talks([talk('c1', 3, '2026-03-02T08:00:00Z')]);
        await look();
        expect(told('notify'), isEmpty);
        on!.fail['GET /conversations'] = (500, 'down');
        await look();
        on!.fail.clear();
        await look();
        expect(told('notify'), isEmpty);
        talks([talk('c1', 3, '2026-03-02T08:00:00Z'), talk('c3', 1, '2026-03-02T10:00:00Z')]);
        await look();
        expect((told('notify').single! as Map)['agent'], 'conversation:c3');
      });

      test('what is open in front of the person is not announced; behind another app it is', () async {
        final binding = TestWidgetsFlutterBinding.instance;
        addTearDown(() => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        talks([talk('c1', 0, '2026-03-02T09:00:00Z')]);
        await begin();
        push.shown('conversation:c1');
        talks([talk('c1', 1, '2026-03-02T10:00:00Z')]);
        await look();
        expect(told('notify'), isEmpty);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        talks([talk('c1', 1, '2026-03-02T11:00:00Z')]);
        await look();
        expect(told('notify'), hasLength(1));
        push.hidden('conversation:c1');
      });
    });

    test('during a call the badge is kept and nothing is shown; it is made up for afterwards', () async {
      unread({'a1': (0, '2026-03-02T09:00:00Z')});
      await push.start(on!.api, strings);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      push.hush(true);
      unread({'a1': (1, '2026-03-02T10:00:00Z')}, kind: 'note', text: '');
      await look();
      expect(told('badge').last, 1);
      expect(told('notify'), isEmpty);
      push.hush(false);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final n = told('notify').single! as Map;
      expect(n['sound'], 'covey-bot-answer.caf');
      expect(n['body'], isNotEmpty, reason: 'without words of its own it says how much is unread');
    });

    test('what came in while the app was closed is announced by the next one', () async {
      unread({'a1': (0, '2026-03-02T09:00:00Z')});
      await push.start(on!.api, strings);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final key = 'push.seen.${on!.api.fingerprint}';
      final kept = await Prefs.instance.read(key);
      expect(jsonDecode(kept!), {'a1': '2026-03-02T09:00:00.000Z'});
      expect(kept, isNot(contains('covey_k')), reason: 'the key itself stays in the keychain');

      // Another start, with only what the file holds.
      await push.setEnabled(false);
      unread({'a1': (1, '2026-03-02T10:00:00Z')});
      await look();
      expect(told('notify'), hasLength(1));
    });
  });
}
