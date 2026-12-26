import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:covey_mobile/anywhere.dart';
import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/diagnostics.dart';
import 'package:covey_mobile/dictation.dart';
import 'package:covey_mobile/host.dart';
import 'package:covey_mobile/prefs.dart';
import 'package:covey_mobile/speech_model.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// Dictating into other programs (#355, #971): the shortcut held, tapped and
// let go of at any moment, and what may leave the device.

class _Model extends ChangeNotifier implements SpeechModel {
  Completer<void>? slow;

  @override
  String get engine => 'fake';

  @override
  Future<String?> ensure(CoveyApi api) async {
    await slow?.future;
    return '/model';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Engine implements SpeechEngine {
  String says = '';
  int starts = 0, stops = 0;

  @override
  Future<bool> hasPermission() async => true;
  @override
  Future<void> start({
    required String modelPath,
    required void Function(String) partials,
    void Function(double)? level,
  }) async => starts++;
  @override
  Future<String> stop() async {
    stops++;
    return says;
  }

  @override
  void dispose() {}
}

void main() {
  final anywhere = DictateAnywhere.instance;
  const flow = MethodChannel('covey/flow');
  const keys = MethodChannel('dev.leanflutter.plugins/hotkey_manager');
  const events = 'dev.leanflutter.plugins/hotkey_manager_event';

  late _Engine engine;
  late _Model model;
  late Map<String, Object?> front;
  late List<String> inserted, cleaned;
  late bool panel;
  Completer<void>? lookingUp;

  Future<void> press(WidgetTester tester) async {
    anywhere.keyDown();
    await tester.pump();
  }

  /// Lets go; [held] longer than a tap, on the clock the shortcut reads.
  Future<void> release(WidgetTester tester, {bool held = true}) async {
    if (held) await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 400)));
    anywhere.keyUp();
    await tester.pump(const Duration(milliseconds: 10));
  }

  void dictated(String what, Future<void> Function(WidgetTester tester) act) => testWidgets(what, (tester) async {
    Host.debugOverride = TargetPlatform.macOS;
    Prefs.instance.inMemory({'flow.enabled': 'on'});
    engine = _Engine();
    model = _Model();
    front = {'app': 'Mail', 'window': 'Entwurf', 'field': 'Textfeld', 'before': 'Hallo', 'after': ''};
    inserted = [];
    cleaned = [];
    panel = false;
    lookingUp = null;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel(events), (_) async => null);
    messenger.setMockMethodCallHandler(keys, (_) async => null);
    messenger.setMockMethodCallHandler(flow, (call) async {
      switch (call.method) {
        case 'trusted':
          return true;
        case 'focus':
          await lookingUp?.future;
          return front;
        case 'show':
          panel = true;
        case 'hide':
          panel = false;
        case 'insert':
          inserted.add((call.arguments as Map)['text'] as String);
          return true;
      }
      return null;
    });
    anywhere.dictationFor = (api) => Dictation(api: api, engine: engine, model: model);
    await anywhere.attach(
      CoveyApi(
        Uri.parse('https://c.example.org'),
        'k',
        client: MockClient((req) async {
          if (req.url.path.endsWith('/dictation/clean')) {
            final text = (jsonDecode(req.body) as Map)['text'] as String;
            cleaned.add(text);
            return http.Response(jsonEncode({'text': '$text (bereinigt)'}), 200);
          }
          return http.Response('{"enabled": true, "clean": true}', 200);
        }),
      ),
    );
    try {
      await act(tester);
    } finally {
      await anywhere.detach();
      Host.debugOverride = null;
    }
  });

  dictated('held, spoken, let go: the text goes in, cleaned up', (tester) async {
    engine.says = 'bis morgen';
    await press(tester);
    expect((engine.starts, panel), (1, true));
    await release(tester);
    expect(cleaned, ['bis morgen']);
    expect(inserted, [' bis morgen (bereinigt)']);
    expect(panel, isFalse);
  });

  dictated('what goes into a secure field stays on the device', (tester) async {
    front = {'app': 'Mail', 'secure': true};
    engine.says = 'Sonnenblume sieben';
    final home = Directory.systemTemp.createTempSync('anywhere');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => home.path,
    );
    final log = Diagnostics.instance;
    await tester.runAsync(() => log.setEnabled(true));
    await press(tester);
    await release(tester);
    expect(inserted, ['Sonnenblume sieben']);
    expect(cleaned, isEmpty);
    final written = await tester.runAsync(log.read);
    expect(written, allOf(contains('a secure field in Mail'), isNot(contains('Sonnenblume'))));
    await tester.runAsync(() => log.setEnabled(false));
    home.deleteSync(recursive: true);
  });

  dictated('a secure field reached while speaking counts too', (tester) async {
    engine.says = 'Sonnenblume sieben';
    await press(tester);
    front = {'app': 'Mail', 'secure': true};
    await release(tester);
    expect(inserted, ['Sonnenblume sieben']);
    expect(cleaned, isEmpty);
  });

  dictated('let go while the field is still looked up, the microphone stays closed', (tester) async {
    lookingUp = Completer();
    await press(tester);
    await release(tester);
    lookingUp!.complete();
    await tester.pump(const Duration(milliseconds: 10));
    expect((engine.starts, panel), (0, false));
    // And the shortcut works again.
    engine.says = 'da';
    await press(tester);
    expect(engine.starts, 1);
    await release(tester);
    expect(inserted, [' da (bereinigt)']);
  });

  dictated('let go while the model still loads, the microphone stays closed', (tester) async {
    model.slow = Completer();
    await press(tester);
    expect(panel, isTrue);
    await release(tester);
    expect(panel, isFalse);
    model.slow!.complete();
    await tester.pump(const Duration(milliseconds: 10));
    expect((engine.starts, panel), (0, false));
  });

  dictated('a tap listens until the next one', (tester) async {
    engine.says = 'da';
    await press(tester);
    await release(tester, held: false);
    expect((engine.starts, engine.stops), (1, 0));
    await press(tester);
    await tester.pump(const Duration(milliseconds: 10));
    expect(engine.stops, 1);
    expect(inserted, [' da (bereinigt)']);
  });
}
