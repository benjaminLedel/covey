import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:covey_mobile/api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// What the app makes of an instance that refuses, answers strangely, or does
// not answer: every screen shows the words an ApiException carries.

CoveyApi _api(Future<http.Response> Function(http.Request) answer) =>
    CoveyApi(Uri.parse('https://c.example.org'), 'k', client: MockClient(answer));

CoveyApi _stream(http.StreamedResponse Function(http.BaseRequest) answer) =>
    CoveyApi(Uri.parse('https://c.example.org'), 'k', client: MockClient.streaming((req, _) async => answer(req)));

Matcher _fails(int status, Object message) =>
    throwsA(isA<ApiException>().having((e) => e.status, 'status', status).having((e) => e.message, 'message', message));

void main() {
  test('no connection is a status of its own on every way to the instance', () async {
    final api = _api((_) async => throw http.ClientException('Connection refused'));
    final none = _fails(0, contains('Connection refused'));
    await expectLater(api.get('/x'), none);
    await expectLater(api.getCached('/x'), none);
    await expectLater(api.post('/x', const {}), none);
    await expectLater(api.delete('/x'), none);
    await expectLater(api.speechModelFile(), none);
    await expectLater(api.synthesizeSpeechStream('Hallo'), none);
    expect(await api.reachable(), isFalse);
  });

  test('a page in place of an answer is no success', () async {
    final api = _api((_) async => http.Response('<html>Sign in to the network</html>', 200));
    await expectLater(api.get('/agents'), _fails(200, startsWith('not JSON')));
  });

  test('a refusal without words still says its status', () async {
    await expectLater(_api((_) async => http.Response('', 502)).get('/x'), _fails(502, 'HTTP 502'));
    await expectLater(_api((_) async => http.Response('{}', 500)).get('/x'), _fails(500, 'HTTP 500'));
  });

  test('an unchanged list is not sent again, and a failure does not replace it', () async {
    var status = 200;
    final tags = <String?>[];
    final api = _api((req) async {
      tags.add(req.headers['If-None-Match']);
      return switch (status) {
        200 => http.Response('[1]', 200, headers: {'etag': '"a"'}),
        304 => http.Response('', 304),
        _ => http.Response('{"error": "later"}', status),
      };
    });
    expect(await api.getCached('/x'), [1]);
    status = 304;
    expect(await api.getCached('/x'), [1]);
    status = 503;
    await expectLater(api.getCached('/x'), _fails(503, 'later'));
    status = 304;
    expect(await api.getCached('/x'), [1]);
    expect(tags, [null, '"a"', '"a"', '"a"']);
  });

  group('the spoken reply', () {
    http.StreamedResponse lines(Stream<String> s, [int status = 200]) =>
        http.StreamedResponse(s.map(utf8.encode), status);
    Future<List<String?>> heard(CoveyApi api) async => [
      await for (final p in api.spokenReply('c1', 'm1')) p.end ? null : p.text,
    ];

    test('comes sentence by sentence up to its end', () async {
      final api = _stream(
        (_) => lines(
          Stream.fromIterable([
            '{"text":"Eins."}\n{"te',
            'xt":"Zwei."}\n\n',
            '{"end":true}\n{"done":true}\n{"text":"nie"}\n',
          ]),
        ),
      );
      expect(await heard(api), ['Eins.', 'Zwei.', null]);
    });

    test('that breaks off or is not there ends quietly: the message comes anyway', () async {
      Stream<String> cut() async* {
        yield '{"text":"Eins."}\n';
        throw http.ClientException('reset');
      }

      expect(await heard(_stream((_) => lines(cut()))), ['Eins.']);
      expect(await heard(_stream((_) => lines(const Stream.empty(), 404))), isEmpty);
      expect(await heard(_api((_) async => throw http.ClientException('no route'))), isEmpty);
    });
  });

  test('speech is asked for with what was chosen and nothing else; a refusal keeps its words', () async {
    late Map<String, dynamic> body;
    final api = _stream((req) {
      body = jsonDecode((req as http.Request).body) as Map<String, dynamic>;
      return http.StreamedResponse(Stream.value([1, 2]), 200, headers: {'content-type': 'audio/mpeg'});
    });
    final (type, audio) = await api.synthesizeSpeechStream('Hallo', speed: 1, voice: 'v1', agent: 'a1');
    expect(type, 'audio/mpeg');
    expect(await audio.expand((b) => b).toList(), [1, 2]);
    expect(body, {'text': 'Hallo', 'stream': true, 'voice': 'v1', 'agent': 'a1'});

    final refused = _stream((_) => http.StreamedResponse(Stream.value(utf8.encode('{"error":"no voice set"}')), 409));
    await expectLater(refused.synthesizeSpeechStream('Hallo'), _fails(409, 'no voice set'));
    final proxy = _stream((_) => http.StreamedResponse(Stream.value(utf8.encode('<html>')), 502));
    await expectLater(proxy.synthesizeSpeechStream('Hallo'), _fails(502, 'HTTP 502'));
  });

  test('a turn to be recognised goes as audio, with its language and agent', () async {
    late http.Request seen;
    final api = _api((req) async {
      seen = req;
      return http.Response('{"text":"Hallo"}', 200);
    });
    expect(await api.transcribeSpeech(Uint8List.fromList([1, 2]), language: 'de-DE', agent: 'a1'), 'Hallo');
    expect(seen.url.queryParameters, {'language': 'de-DE', 'agent': 'a1'});
    expect(seen.headers['content-type'], 'audio/wav');
    expect(seen.bodyBytes, [1, 2]);
  });

  test('dictated text is cleaned with its place only where one is given', () async {
    final bodies = <Object?>[];
    final api = _api((req) async {
      bodies.add(jsonDecode(req.body));
      return http.Response('{"text":"ok"}', 200);
    });
    await api.cleanDictation('äh hallo');
    await api.cleanDictation('hallo', app: 'Mail', context: {'before': 'Liebe'});
    expect(bodies, [
      {'text': 'äh hallo'},
      {
        'text': 'hallo',
        'app': 'Mail',
        'context': {'before': 'Liebe'},
      },
    ]);
  });

  test('the photo and a note\'s picture are uploaded as files, and refused with words', () async {
    late http.Request seen;
    final api = _api((req) async {
      seen = req;
      return http.Response('{"photo_id":"p2"}', 200);
    });
    expect(await api.setPhoto(Uint8List.fromList([9])), 'p2');
    expect((seen.method, seen.url.path), ('PUT', '/api/v1/me/photo'));
    expect(seen.headers['content-type'], startsWith('multipart/form-data'));
    final refused = _api((_) async => http.Response('{"error":"not a picture"}', 415));
    await expectLater(refused.setPhoto(Uint8List(0)), _fails(415, 'not a picture'));
  });
}
