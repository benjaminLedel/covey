import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/dictation.dart';
import 'package:covey_mobile/prefs.dart';
import 'package:covey_mobile/speech_model.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// Dictation (#336, #350, #359): speech cut at the pauses without losing a
// word, noise that makes no text, and a microphone that is open only while
// somebody dictates.

/// A tenth of a second of audio: speech or silence.
Uint8List _audio(bool voice) {
  final data = ByteData(3200);
  for (var i = 0; i < 1600; i++) {
    data.setInt16(i * 2, voice ? (i.isEven ? 8000 : -8000) : 0, Endian.little);
  }
  return data.buffer.asUint8List();
}

/// "Recognises" a segment as the next of [words], after [holding] is through.
class _Recogniser extends SegmentedEngine {
  _Recogniser(this.words);

  final List<String> words;
  final fed = <int>[];
  Completer<void>? holding, loading;
  bool released = false;

  @override
  String get kind => 'fake';
  @override
  Future<void> prepare() async => await loading?.future;
  @override
  Future<void> openSegment() async => fed.add(0);
  @override
  void feedSegment(Uint8List chunk) => fed.last += chunk.length;
  @override
  Future<String> closeSegment() async {
    await holding?.future;
    return words.removeAt(0);
  }

  @override
  Future<void> release() async => released = true;
}

class _Engine implements SpeechEngine {
  bool allowed = true, broken = false, disposed = false;
  int starts = 0, stops = 0, pauses = 0, resumes = 0;
  late void Function(String) partials;

  @override
  Future<bool> hasPermission() async => allowed;
  @override
  Future<void> start({
    required String modelPath,
    required void Function(String) partials,
    void Function(double)? level,
  }) async {
    if (broken) throw StateError('no input device');
    starts++;
    this.partials = partials;
  }

  @override
  Future<void> pause() async => pauses++;
  @override
  Future<void> resume() async {
    if (broken) throw StateError('no input device');
    resumes++;
  }

  @override
  Future<String> stop() async {
    stops++;
    return '';
  }

  @override
  void dispose() => disposed = true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the segments', () {
    late StreamController<Uint8List> mic;
    late List<String> seen;
    setUp(() {
      mic = StreamController<Uint8List>();
      seen = [];
    });

    Future<_Recogniser> listen(List<String> words) async {
      final e = _Recogniser(words)..source = () => mic.stream;
      await e.start(modelPath: '', partials: seen.add);
      return e;
    }

    Future<void> say(bool voice, int tenths) async {
      for (var i = 0; i < tenths; i++) {
        mic.add(_audio(voice));
      }
      await pumpEventQueue();
    }

    test('a pause ends a segment, and the text goes on', () async {
      final e = await listen(['Guten Tag.', 'Ich komme später.']);
      await say(true, 20);
      await say(false, 7);
      expect(seen.last, 'Guten Tag.');
      await say(true, 10);
      expect(await e.stop(), 'Guten Tag. Ich komme später.');
      expect(e.released, isTrue);
    });

    test('what is said while a segment is being finished is not lost', () async {
      final e = await listen(['Eins.', 'Zwei.']);
      e.holding = Completer();
      await say(true, 20);
      await say(false, 7);
      await say(true, 5);
      expect(e.fed, hasLength(1), reason: 'the next one is not open yet');
      e.holding!.complete();
      await pumpEventQueue();
      expect(e.fed.last, 5 * 3200);
      expect(await e.stop(), 'Eins. Zwei.');
      expect(e.fed.reduce((a, b) => a + b), 32 * 3200);
    });

    test('paused, it hears nothing; going on, the text continues (#976)', () async {
      final e = await listen(['Eins.', 'Zwei.']);
      await say(true, 10);
      await e.pause();
      expect(seen.last, 'Eins.', reason: 'what was being said is finished');
      final before = e.fed.reduce((a, b) => a + b);
      await say(true, 20);
      expect(e.fed.reduce((a, b) => a + b), before);
      await e.resume();
      await say(true, 10);
      expect(await e.stop(), 'Eins. Zwei.');
    });

    test('stopped while paused, it keeps what was said', () async {
      final e = await listen(['Eins.', '']);
      await say(true, 10);
      await e.pause();
      expect(await e.stop(), 'Eins.');
    });

    test('a pause before two seconds is part of the sentence', () async {
      final e = await listen(['Äh, ja.']);
      await say(true, 5);
      await say(false, 8);
      expect(e.fed, hasLength(1));
      expect(await e.stop(), 'Äh, ja.');
    });

    test('somebody who never pauses is cut at fifteen seconds', () async {
      final e = await listen(['a', 'b']);
      await say(true, 151);
      expect(e.fed.length, 2);
      await e.stop();
    });

    test('a knock makes no words, whatever the model hears in it', () async {
      final e = await listen(['Vielen Dank.', '']);
      await say(false, 10);
      await say(true, 2);
      await say(false, 10);
      expect(await e.stop(), isEmpty);
    });

    test('stopped while the model is loaded into memory, no microphone opens', () async {
      var opened = 0;
      final e = _Recogniser(['', 'Neu.'])
        ..loading = Completer()
        ..source = () {
          opened++;
          return mic.stream;
        };
      final started = e.start(modelPath: '', partials: seen.add);
      await pumpEventQueue();
      final stopped = e.stop();
      e.loading!.complete();
      await started;
      expect(await stopped, isEmpty);
      expect((opened, e.released), (0, true));
      // The next one is not held back by it.
      e.words.remove('');
      await e.start(modelPath: '', partials: seen.add);
      await say(true, 20);
      expect((opened, await e.stop()), (1, 'Neu.'));
    });

    test('what a model makes of noise is no sentence', () {
      for (final noise in ['[Musik]', '(Applaus)', '*seufzt*', 'Untertitel der Amara.org-Community']) {
        expect(isHallucination(noise), isTrue, reason: noise);
      }
      for (final said in ['Der Untertitel fehlt.', 'Nimm (wenn möglich) den Zug.']) {
        expect(isHallucination(said), isFalse, reason: said);
      }
    });
  });

  group('one dictation', () {
    late Directory home;
    late _Engine engine;
    Completer<void>? slow;
    var enabled = true;

    CoveyApi api() => CoveyApi(
      Uri.parse('https://c.example.org'),
      'k',
      client: MockClient((req) async {
        if (req.url.path.endsWith('/file')) return http.Response('abc', 200);
        await slow?.future;
        return http.Response(
          '{"enabled": $enabled, "name": "m", "sha256": "d", "size": 3, "ready": true,'
          ' "files": [{"name": "f", "sha256": "${sha256.convert('abc'.codeUnits)}", "size": 3}]}',
          200,
        );
      }),
    );

    setUp(() async {
      home = Directory.systemTemp.createTempSync('dictation');
      addTearDown(() => home.deleteSync(recursive: true));
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => home.path,
      );
      Prefs.instance.inMemory({});
      engine = _Engine();
      slow = null;
      enabled = true;
      await SpeechModel.instance.choose(null);
    });

    test('without the microphone\'s permission, or without speech here, nothing listens', () async {
      final d = Dictation(api: api(), engine: engine..allowed = false);
      expect(await d.start(), isFalse);
      expect((d.failure, d.running), (DictationFailure.denied, false));
      enabled = false;
      await SpeechModel.instance.choose(null);
      expect(await d.start(), isFalse);
      expect(d.failure, DictationFailure.off);
      expect(engine.starts, 0);
      expect(await Dictation(engine: engine).start(), isFalse, reason: 'no instance');
    });

    test('a microphone that does not start says why and can be tried again', () async {
      final d = Dictation(api: api(), engine: engine..broken = true);
      expect(await d.start(), isFalse);
      expect((d.failure, d.running), (DictationFailure.unavailable, false));
      expect(d.detail, contains('no input device'));
      engine.broken = false;
      expect(await d.start(), isTrue);
      expect(d.failure, isNull);
    });

    test('stopping keeps the last words, even when the recogniser returns none', () async {
      final d = Dictation(api: api(), engine: engine);
      await d.start();
      engine.partials('Milch und Eier ');
      expect(await d.stop(), 'Milch und Eier');
      expect(d.running, isFalse);
      await d.stop();
      expect(engine.stops, 1);
      await d.start();
      expect(d.text, isEmpty, reason: 'a new one begins empty');
      d.dispose();
      expect(engine.disposed, isTrue);
    });

    test('called off, nothing of it is left (#976)', () async {
      final d = Dictation(api: api(), engine: engine);
      await d.start();
      engine.partials('Milch');
      await d.cancel();
      expect((d.text, d.running, engine.stops), ('', false, 1));
    });

    test('paused it still runs; a microphone that does not come back leaves it paused', () async {
      final d = Dictation(api: api(), engine: engine);
      await d.start();
      engine.partials('Milch');
      await d.pause();
      expect((d.running, d.paused, engine.pauses), (true, true, 1));
      engine.broken = true;
      expect(await d.resume(), isFalse);
      expect((d.paused, d.text), (true, 'Milch'));
      engine.broken = false;
      expect(await d.resume(), isTrue);
      expect((d.paused, engine.resumes), (false, 1));
      await d.pause();
      await d.stop();
      expect(d.paused, isFalse);
    });

    test('stopped while the model still loads, the microphone stays closed', () async {
      slow = Completer();
      final d = Dictation(api: api(), engine: engine);
      final started = d.start();
      await pumpEventQueue();
      expect(d.preparing, isTrue);
      await d.stop();
      slow!.complete();
      await started;
      expect(engine.starts, 0);
      expect(d.running, isFalse);
    });

    test('left while the model still loads, the microphone stays closed', () async {
      slow = Completer();
      final d = Dictation(api: api(), engine: engine);
      final started = d.start();
      await pumpEventQueue();
      d.dispose();
      slow!.complete();
      await started;
      expect(engine.starts, 0);
    });

    test('stopped and started again while the model loads, it listens once', () async {
      slow = Completer();
      final d = Dictation(api: api(), engine: engine);
      final first = d.start();
      await pumpEventQueue();
      await d.stop();
      final second = d.start();
      slow!.complete();
      expect((await first, await second), (false, true));
      expect((engine.starts, d.running, d.failure), (1, true, null));
    });
  });
}
