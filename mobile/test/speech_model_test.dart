import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/prefs.dart';
import 'package:covey_mobile/speech_model.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// The speech model on the device (#348, #353, #366): only a verified file is
// ever used, a broken download goes on where it stopped, and one model does
// not stay beside the next.

const _files = {'encoder.onnx': 'encoder of the model', 'tokens.txt': 'a b c'};

/// What the instance says about one model whose files are [_files].
Map<String, Object?> _model(String name, {Map<String, Object?> more = const {}}) => {
  'enabled': true,
  'name': name,
  'sha256': 'digest-$name',
  'size': _files.values.fold<int>(0, (n, f) => n + f.length),
  'ready': true,
  'default': 'base',
  'files': [
    for (final f in _files.entries)
      {'name': f.key, 'sha256': '${sha256.convert(utf8.encode(f.value))}', 'size': f.value.length},
  ],
  ...more,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory home;
  final model = SpeechModel.instance;

  /// The files asked for, with the byte they were asked from.
  late List<(String, String?)> asked;
  late Map<String, Map<String, Object?>> offered;

  /// What is sent in place of a file's own bytes.
  late Map<String, http.StreamedResponse Function()> instead;

  CoveyApi api() => CoveyApi(
    Uri.parse('https://c.example.org'),
    'k',
    client: MockClient.streaming((req, _) async {
      http.StreamedResponse json(Object? body, [int status = 200]) =>
          http.StreamedResponse(Stream.value(utf8.encode(jsonEncode(body))), status);
      final q = req.url.queryParameters;
      if (!req.url.path.endsWith('/file')) {
        final m = offered[q['name'] ?? 'base'];
        return m == null ? json({'error': 'no such model'}, 404) : json(m);
      }
      final file = q['file']!;
      asked.add((file, req.headers['Range']));
      if (instead[file] case final other?) return other();
      final from = int.parse(RegExp(r'\d+').firstMatch(req.headers['Range'] ?? '0')![0]!);
      return http.StreamedResponse(Stream.value(utf8.encode(_files[file]!).sublist(from)), from > 0 ? 206 : 200);
    }),
  );

  File at(String name, String file) => File('${home.path}/speech/digest-$name/$file');

  setUp(() async {
    home = Directory.systemTemp.createTempSync('speech');
    addTearDown(() => home.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => home.path,
    );
    Prefs.instance.inMemory({});
    asked = [];
    instead = {};
    offered = {'base': _model('base'), 'sensevoice': _model('sensevoice')};
    await model.choose(null);
    model.appLanguage = 'de';
  });

  test('every file is fetched, verified and kept; the next time nothing is fetched', () async {
    expect(await model.ensure(api()), '${home.path}/speech/digest-base');
    expect(at('base', 'encoder.onnx').readAsStringSync(), _files['encoder.onnx']);
    expect(model.onDevice, isTrue);
    asked.clear();
    model.reset();
    expect(await model.ensure(api()), isNotNull);
    expect(asked, isEmpty);
  });

  test('two that ask at once share one download', () async {
    final a = api();
    await Future.wait([model.ensure(a), model.ensure(a)]);
    expect(asked, hasLength(_files.length));
  });

  test('a file that is not what the digest says is never used', () async {
    instead['tokens.txt'] = () => http.StreamedResponse(Stream.value(utf8.encode('x y z')), 200);
    expect(await model.ensure(api()), isNull);
    expect(model.problem, SpeechModelProblem.failed);
    expect(model.onDevice, isFalse);
    expect(at('base', 'tokens.txt').existsSync(), isFalse);
    expect(at('base', 'tokens.txt.part').existsSync(), isFalse, reason: 'or the next try would go on from it');
    // The next try works, and does not fetch again what was right.
    instead.clear();
    asked.clear();
    expect(await model.ensure(api()), isNotNull);
    expect(asked, [('tokens.txt', null)]);
  });

  test('a download that broke off goes on where it stopped', () async {
    instead['encoder.onnx'] = () => http.StreamedResponse(() async* {
      yield utf8.encode('encoder');
      throw http.ClientException('Connection reset');
    }(), 200);
    expect(await model.ensure(api()), isNull);
    expect(model.detail, contains('Connection reset'));
    expect(model.downloading, isFalse);
    instead.clear();
    asked.clear();
    expect(await model.ensure(api()), isNotNull);
    expect(asked.first, ('encoder.onnx', 'bytes=7-'));
    expect(at('base', 'encoder.onnx').readAsStringSync(), _files['encoder.onnx']);
  });

  test('an instance that sends the whole file anyway starts it over', () async {
    at('base', 'encoder.onnx.part')
      ..createSync(recursive: true)
      ..writeAsStringSync('encoder');
    instead['encoder.onnx'] = () => http.StreamedResponse(Stream.value(utf8.encode(_files['encoder.onnx']!)), 200);
    expect(await model.ensure(api()), isNotNull);
    expect(at('base', 'encoder.onnx').readAsStringSync(), _files['encoder.onnx']);
  });

  test('switched off, not there yet and without files are three reasons', () async {
    offered['base'] = _model('base', more: {'enabled': false});
    expect(await model.ensure(api()), isNull);
    expect(model.problem, SpeechModelProblem.off);
    offered['base'] = _model('base', more: {'ready': false});
    expect(await model.ensure(api()), isNull);
    expect(model.problem, SpeechModelProblem.notReady);
    offered['base'] = _model('base', more: {'ready': false, 'error': 'mirror is gone'});
    expect(await model.ensure(api()), isNull);
    expect((model.problem, model.detail), (SpeechModelProblem.failed, 'mirror is gone'));
    offered['base'] = _model('base', more: {'files': <Object>[]});
    expect(await model.ensure(api()), isNull);
    expect(model.problem, SpeechModelProblem.failed, reason: 'no files is no complete download');
    expect(asked, isEmpty);
  });

  test('another model replaces the one before, once it is verified', () async {
    await model.ensure(api());
    await model.choose('sensevoice');
    expect(model.onDevice, isFalse);
    instead['tokens.txt'] = () => http.StreamedResponse(const Stream.empty(), 503);
    await model.ensure(api());
    expect(model.problem, SpeechModelProblem.notReady);
    expect(at('base', 'tokens.txt').existsSync(), isTrue, reason: 'not before the new one is there');
    instead.clear();
    await model.ensure(api());
    expect(at('sensevoice', 'tokens.txt').existsSync(), isTrue);
    expect(at('base', 'tokens.txt').existsSync(), isFalse);
  });

  test('a chosen model the instance no longer offers falls back to its default', () async {
    await model.choose('gone');
    expect(await model.ensure(api()), endsWith('digest-base'));
    expect(model.chosen, isNull);
    expect(await Prefs.instance.read('speech.model'), isNull);
  });

  test('a fixed model the instance does not have is missing, not replaced by the default', () async {
    expect(await SpeechModel.speaker.ensure(api()), isNull);
    expect(SpeechModel.speaker.problem, SpeechModelProblem.failed);
    expect(asked, isEmpty);
  });

  test('the app in Japanese takes the model for it, unless one was chosen', () async {
    model.appLanguage = 'ja';
    expect(await model.ensure(api()), endsWith('digest-sensevoice'));
    await model.choose('base');
    expect(await model.ensure(api()), endsWith('digest-base'));
  });

  test('looking at the settings downloads nothing', () async {
    await model.refresh(api());
    expect(model.onDevice, isFalse);
    expect(asked, isEmpty);
    await model.ensure(api());
    model.reset();
    await model.refresh(api());
    expect(model.onDevice, isTrue);
    await model.remove();
    expect(model.onDevice, isFalse);
    expect(at('base', 'tokens.txt').existsSync(), isFalse);
  });
}
