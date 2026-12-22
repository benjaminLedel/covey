import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

/// Fonts for a test that keeps a picture of what it drew: the icon fonts the
/// app bundles, and the platform's typeface where the machine has one.
///
/// The app names no family (theme.dart), so on a device the text is set in
/// the system's own. A test has no system: without this every letter is a
/// box. The file is read from where the operating system keeps it and
/// registered under the names Flutter asks for on each platform; on a
/// machine without it the boxes stay, and nothing fails.
Future<void> loadFontsForPictures() async {
  final manifest = jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
  for (final f in manifest.cast<Map<String, dynamic>>()) {
    final loader = FontLoader(f['family'] as String);
    for (final a in (f['fonts'] as List).cast<Map<String, dynamic>>()) {
      loader.addFont(rootBundle.load(a['asset'] as String));
    }
    await loader.load();
  }
  const files = [
    '/System/Library/Fonts/SFNS.ttf',
    '/usr/share/fonts/truetype/roboto/unhinted/RobotoTTF/Roboto-Regular.ttf',
  ];
  const families = ['CupertinoSystemText', 'CupertinoSystemDisplay', '.AppleSystemUIFont', 'Roboto', 'Segoe UI'];
  for (final path in files) {
    final file = File(path);
    if (!file.existsSync()) continue;
    final bytes = ByteData.sublistView(file.readAsBytesSync());
    for (final family in families) {
      final loader = FontLoader(family)..addFont(Future.value(bytes));
      await loader.load();
    }
    return;
  }
}
