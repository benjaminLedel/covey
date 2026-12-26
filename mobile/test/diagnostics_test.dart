import 'dart:io';

import 'package:covey_mobile/diagnostics.dart';
import 'package:covey_mobile/prefs.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// The diagnostic log (#352): nothing is written unless somebody switched it
// on, and it does not grow without end.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final log = Diagnostics.instance;
  late Directory home;

  setUp(() {
    home = Directory.systemTemp.createTempSync('diagnostics');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => home.path,
    );
    Prefs.instance.inMemory({});
  });
  tearDown(() async {
    await log.setEnabled(false);
    home.deleteSync(recursive: true);
  });

  test('off, nothing reaches the device', () async {
    await log.init();
    diag('api', 'GET /me 200');
    expect(home.listSync(), isEmpty);
    expect(await log.read(), isEmpty);
    expect(await log.size(), 0);
  });

  test('on, it is kept over a restart; off again, it ends', () async {
    await log.setEnabled(true);
    diag('api', 'GET /me 200');
    expect(await log.read(), contains('[api] GET /me 200'));
    expect(await Prefs.instance.read('diagnostics.enabled'), 'on');
    await log.setEnabled(false);
    diag('api', 'GET /later 200');
    expect(await log.read(), isNot(contains('/later')));
    await Prefs.instance.write('diagnostics.enabled', 'on');
    await log.init();
    diag('api', 'GET /again 200');
    expect(await log.read(), allOf(contains('GET /me 200'), contains('GET /again 200')));
  });

  test('clearing leaves nothing, and what follows is written', () async {
    await log.setEnabled(true);
    diag('api', 'GET /old 200');
    await log.clear();
    expect(await log.size(), 0);
    diag('api', 'GET /new 200');
    expect(await log.read(), allOf(contains('/new'), isNot(contains('/old'))));
  });

  test('past a megabyte the oldest part goes', () async {
    final logs = Directory('${home.path}/logs')..createSync();
    File('${logs.path}/covey.1.log').writeAsStringSync('part 0\n');
    File('${logs.path}/covey.log').writeAsStringSync('part 1\n${'x' * (1 << 20)}\n');
    await log.setEnabled(true);
    // The files are changed over beside the line that found them full.
    await Future<void>.delayed(const Duration(milliseconds: 200));
    diag('app', 'part 2');
    expect(await log.read(), allOf(contains('part 1'), contains('part 2'), isNot(contains('part 0'))));
    expect(await log.size(), lessThan(3 << 19));
  });
}
