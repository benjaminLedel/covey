import 'dart:convert';

import 'package:covey_mobile/admin/voices.dart';
import 'package:covey_mobile/admin/voices_model.dart';
import 'package:covey_mobile/admin/voices_speech.dart';
import 'package:covey_mobile/admin/voices_steps.dart';
import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// The voices of the administration (#884).

final _voice = <String, Object?>{
  'id': 'v1',
  'name': 'House',
  'language': 'de',
  'purpose': 'blog',
  'source': '',
  'version': 1,
  'profile': {
    'bands': {'x': 1},
  },
  'documents': 1,
  'words': 400,
  'card': 'Short sentences.',
  'released_card': 'Old card.',
  'exemplars': [
    {'role': 'opening', 'text': 'Hello.'},
  ],
  'draft_exemplars': <Object>[],
  'agents': [
    {'display_name': 'Bea'},
  ],
  'corpus': [
    {'id': 'c1', 'name': 'post.md', 'kind': 'author', 'words': 400},
  ],
  'checks': <Object>[],
  'used_by': [
    {'holder': 'agent', 'id': 'a1', 'occasion': 'chat', 'name': 'Bea'},
  ],
  'tone': '',
  'assignable': true,
};

http.Response _json(Object? body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

CoveyApi _api(List<(String, Object?)> sent, {String? refuse}) => CoveyApi(
  Uri.parse('https://covey.example.org'),
  'k',
  client: MockClient((req) async {
    final p = req.url.path.replaceFirst('/api/v1', '');
    if (req.method != 'GET') {
      sent.add(('${req.method} $p', req.body.isEmpty ? null : jsonDecode(req.body)));
      if (refuse != null) return _json({'error': refuse}, 409);
      if (p == '/voices') return _json({..._voice, 'id': 'v1'}, 201);
      if (p.endsWith('/preview')) return _json({'text': 'A sample.', 'kind': 'mail', 'version': 'draft'});
      return _json({'ok': true});
    }
    return switch (p) {
      '/voices' => _json([_voice]),
      '/voices/v1' => _json(_voice),
      '/voices/v1/corrections' => _json([
        {
          'id': 'k1',
          'action': 'mail',
          'source': 'x',
          'created_at': '2026-01-02T10:00:00Z',
          'before': 'a',
          'after': 'b',
        },
      ]),
      '/voices/assignments' => _json({
        'occasions': occasions,
        'rows': [
          {
            'department': {'id': 'd1', 'name': 'Engineering'},
            'cells': {
              'chat': {
                'voice_id': 'v1',
                'voice': 'House',
                'level': 'department',
                'reason': 'department:Engineering×chat',
              },
            },
          },
        ],
      }),
      '/org/voices' => _json({'slots': <String, Object?>{}}),
      '/agents' => _json([
        {'id': 'a1', 'display_name': 'Bea'},
      ]),
      '/agents/a1/voices' => _json({'slots': <String, Object?>{}, 'effective': <String, Object?>{}}),
      '/departments' => _json([
        {'id': 'd1', 'name': 'Engineering'},
      ]),
      '/assist/status' => _json({'available': true}),
      '/speech/model' => _json({'synthesize': true}),
      '/org/voice-provider/voices' => _json({
        'listed': true,
        'voices': [
          {'name': 'nova', 'display_name': 'Nova', 'language': 'en'},
        ],
      }),
      _ => _json({'error': 'not found'}, 404),
    };
  }),
);

late Strings _en;

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
}

Future<List<(String, Object?)>> _pump(
  WidgetTester tester, {
  Size size = const Size(900, 2000),
  String role = 'org_admin',
  String? refuse,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final sent = <(String, Object?)>[];
  final admin = (
    api: _api(sent, refuse: refuse),
    me: Me(email: 'ada@example.org', displayName: 'Ada', role: role, teamSurface: true),
  );
  await tester.pumpWidget(
    MaterialApp(
      key: UniqueKey(),
      theme: coveyTheme(Brightness.light),
      builder: (context, child) => StringsScope(strings: _en, child: child!),
      home: VoicesPage(admin),
    ),
  );
  await _settle(tester);
  return sent;
}

Future<void> _tap(WidgetTester tester, String key) async {
  final f = find.byKey(ValueKey(key));
  await tester.ensureVisible(f.last);
  await tester.pump();
  await tester.tap(f.last);
  await _settle(tester);
}

Future<void> _enter(WidgetTester tester, String key, String text) async {
  await tester.ensureVisible(find.byKey(ValueKey(key)));
  await tester.enterText(find.byKey(ValueKey(key)), text);
  await _settle(tester);
}

Future<void> _choose(WidgetTester tester, String key, String label) async {
  await _tap(tester, key);
  await tester.tap(find.text(label).last);
  await _settle(tester);
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    _en = await Strings.load(const Locale('en'));
  });

  test('the steps say what waits', () {
    final steps = flowSteps(name: 'House', purpose: 'blog', source: '', voice: _voice);
    expect(currentStep(steps), 'release');
    expect(nextAction(steps), (step: 'release', label: 'release'));
    expect(voiceAssignable(_voice), isTrue);
  });

  testWidgets('the list names the voice and who it reaches', (tester) async {
    await _pump(tester);
    expect(find.text('House (de)'), findsWidgets);
    expect(find.text('Engineering'), findsOneWidget);
    expect(find.byKey(const ValueKey('voice-next:v1')), findsOneWidget);
  });

  testWidgets('a default voice sends only its occasion', (tester) async {
    final sent = await _pump(tester);
    await _choose(tester, 'org-slot:chat', 'House (de)');
    expect(sent.single.$1, 'PATCH /org/voices');
    expect(sent.single.$2, {'chat': 'v1'});
  });

  testWidgets('an agent’s slots are sent whole', (tester) async {
    final sent = await _pump(tester);
    await _choose(tester, 'matrix-agent', 'Bea');
    await _choose(tester, 'agent-slot:customers', 'House (de)');
    expect(sent.single.$1, 'PUT /agents/a1/voices');
    expect(sent.single.$2, {'chat': '', 'customers': 'v1', 'publications': ''});
  });

  testWidgets('a new voice is created on the way', (tester) async {
    final sent = await _pump(tester);
    await _tap(tester, 'voice-new');
    await _enter(tester, 'voice-name', 'Plain');
    await _tap(tester, 'purpose:blog');
    await _tap(tester, 'voice-forward');
    await _tap(tester, 'source:texts');
    await _tap(tester, 'voice-forward');
    expect(sent.single.$1, 'POST /voices');
    expect(sent.single.$2, {'name': 'Plain', 'language': 'de', 'purpose': 'blog'});
    expect(find.byKey(const ValueKey('voice-build')), findsOneWidget);
  });

  testWidgets('texts are added, built and removed', (tester) async {
    final sent = await _pump(tester);
    pickVoiceTexts = () async => [('b.md', 'from a file')];
    await _tap(tester, 'voice:v1');
    await _tap(tester, 'voice-step:material');
    await _tap(tester, 'doc-files');
    await _enter(tester, 'doc-name', 'a');
    await _enter(tester, 'doc-body', 'body');
    await _tap(tester, 'doc-add');
    await _tap(tester, 'voice-build');
    final bin = find.descendant(of: find.byKey(const ValueKey('doc:c1')), matching: find.byType(IconButton));
    await tester.ensureVisible(bin);
    await tester.tap(bin);
    await _settle(tester);
    await _tap(tester, 'confirm-yes');
    expect(
      [for (final s in sent) s.$1],
      [
        'POST /voices/v1/documents',
        'POST /voices/v1/documents',
        'POST /voices/v1/build',
        'DELETE /voices/v1/documents/c1',
      ],
    );
    expect(sent[0].$2, {'name': 'b.md', 'body': 'from a file', 'kind': 'author'});
  });

  testWidgets('tone and speech are saved, and a voice is heard', (tester) async {
    final sent = await _pump(tester);
    final heard = <String>[];
    sayVoiceSample = (api, text, voice, language) async => heard.add('${voice.voice}|${voice.speed}');
    await _tap(tester, 'voice:v1');
    await _tap(tester, 'voice-step:tone');
    await _choose(tester, 'tone-address', _en.t('chatTone.address_du'));
    await _tap(tester, 'tone-save');
    await _choose(tester, 'speech-voice', 'Nova (en)');
    await _tap(tester, 'voice-listen');
    await _tap(tester, 'speech-save');
    expect(heard, ['nova|1.0']);
    expect(sent[0].$1, 'PUT /voices/v1/chat-tone');
    expect(sent[0].$2, {'address': 'du'});
    expect(sent[1].$1, 'PUT /voices/v1/speech');
    expect(sent[1].$2, {'voice': 'nova'});
  });

  testWidgets('a sample is written, the card refined and released', (tester) async {
    final sent = await _pump(tester);
    await _tap(tester, 'voice:v1');
    await _tap(tester, 'voice-step:release');
    await _enter(tester, 'preview-topic', 'A delay');
    await _tap(tester, 'preview-write');
    expect(find.text('A sample.'), findsOneWidget);
    await _enter(tester, 'card-instruction', 'Shorter');
    await _tap(tester, 'card-refine');
    await _tap(tester, 'card-release');
    expect(
      [for (final s in sent) s.$1],
      ['POST /voices/v1/preview', 'POST /voices/v1/refine', 'POST /voices/v1/release'],
    );
    expect(sent[0].$2, {'topic': 'A delay', 'kind': '', 'version': 'draft'});
    expect(sent[2].$2, {'card': 'Short sentences.'});
  });

  testWidgets('a correction and the voice are deleted after asking', (tester) async {
    final sent = await _pump(tester);
    await _tap(tester, 'voice:v1');
    await _tap(tester, 'voice-tab:corrections');
    final bin = find.descendant(of: find.byKey(const ValueKey('pair:k1')), matching: find.byType(IconButton));
    await tester.ensureVisible(bin);
    await tester.tap(bin);
    await _settle(tester);
    await _tap(tester, 'confirm-yes');
    await _tap(tester, 'voice-delete');
    await _tap(tester, 'confirm-yes');
    expect([for (final s in sent) s.$1], ['DELETE /voices/v1/corrections/k1', 'DELETE /voices/v1']);
  });

  testWidgets('a seat that may not edit sees no action', (tester) async {
    await _pump(tester, role: 'member');
    expect(find.byKey(const ValueKey('voice-new')), findsNothing);
    expect(find.byKey(const ValueKey('voice-next:v1')), findsNothing);
    await _tap(tester, 'voice:v1');
    expect(find.byKey(const ValueKey('voice-delete')), findsNothing);
    await _tap(tester, 'voice-step:material');
    expect(find.byKey(const ValueKey('doc-add')), findsNothing);
    expect(find.byKey(const ValueKey('voice-build')), findsNothing);
  });

  testWidgets('a refusal is said', (tester) async {
    await _pump(tester, refuse: 'voice in use');
    await _tap(tester, 'voice:v1');
    await _tap(tester, 'voice-delete');
    await _tap(tester, 'confirm-yes');
    expect(find.textContaining('voice in use'), findsOneWidget);
  });

  for (final size in const [Size(320, 640), Size(669, 951), Size(1400, 900)]) {
    testWidgets('nothing overflows at ${size.width.round()}', (tester) async {
      await _pump(tester, size: size);
      expect(tester.takeException(), isNull);
      final row = find.byKey(const ValueKey('voice:v1'));
      await tester.ensureVisible(row);
      await tester.tap(row);
      await _settle(tester);
      for (final s in voiceStepKeys) {
        final chip = find.byKey(ValueKey('voice-step:$s'));
        await tester.scrollUntilVisible(chip, -300, scrollable: find.byType(Scrollable).first);
        await tester.ensureVisible(chip);
        await tester.pump();
        await tester.tap(chip);
        await _settle(tester);
        expect(tester.takeException(), isNull, reason: s);
      }
    });
  }
}
