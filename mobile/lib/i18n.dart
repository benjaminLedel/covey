import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart' show Intl;

/// The ten languages of the web interface, and the same wording (spec/27):
/// an agent that "parks" in one place and "waits" in the other is two
/// products to whoever uses both.
///
/// The catalogues under assets/locales are not written by hand. They are a
/// copy of the keys this app uses, taken from web/src/locales by
/// tool/sync_locales.dart, and test/locales_test.dart fails when the copy is
/// stale or a key used in lib/ is missing from it.
const supportedLanguages = ['en', 'de', 'es', 'fr', 'it', 'nl', 'pl', 'pt', 'ja', 'zh'];

class Strings {
  Strings(this.language, this._map, this._fallback);

  final String language;
  final Map<String, String> _map;
  final Map<String, String> _fallback;

  static Future<Strings> load(Locale locale) async {
    final lang = supportedLanguages.contains(locale.languageCode) ? locale.languageCode : 'en';
    final en = await _read('en');
    return Strings(lang, lang == 'en' ? en : await _read(lang), en);
  }

  static Future<Map<String, String>> _read(String lang) async {
    // Not loadString: past 50 kB that decodes in an isolate of its own, which
    // costs more than the decoding and never ends under a widget test's clock.
    final bytes = await rootBundle.load('assets/locales/$lang.json');
    final raw = utf8.decode(Uint8List.sublistView(bytes));
    return (jsonDecode(raw) as Map<String, dynamic>).map((k, v) => MapEntry(k, v as String));
  }

  /// Looks up a key the way i18next does on the web: `{{name}}` is
  /// interpolated, and a [count] picks the plural form the language uses for
  /// it (`_one`, `_few`, `_many`, `_other`). A missing key shows itself instead of an empty line.
  String t(String key, {Map<String, Object?> args = const {}, int? count}) {
    String? s;
    if (count != null) {
      // The form this language uses for the number (Polish has four), then
      // the catalogue's general one. English is the fallback for a missing
      // text, with English's own rule.
      String? form(Map<String, String> map, String language) =>
          map['${key}_${_plural(count, language)}'] ?? map['${key}_other'];
      s = form(_map, language) ?? _map[key] ?? form(_fallback, 'en');
    }
    s ??= _map[key] ?? _fallback[key] ?? key;
    final all = {...args, 'count': ?count};
    return s.replaceAllMapped(RegExp(r'\{\{\s*(\w+)\s*\}\}'), (m) => '${all[m[1]] ?? ''}');
  }

  static String _plural(int count, String language) => Intl.pluralLogic(
    count,
    locale: language,
    one: 'one',
    two: 'two',
    few: 'few',
    many: 'many',
    other: 'other',
  );

  static Strings of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<StringsScope>()!.strings;
}

class StringsScope extends InheritedWidget {
  const StringsScope({super.key, required this.strings, required super.child});

  final Strings strings;

  @override
  bool updateShouldNotify(StringsScope old) => old.strings != strings;
}

extension StringsContext on BuildContext {
  String t(String key, {Map<String, Object?> args = const {}, int? count}) =>
      Strings.of(this).t(key, args: args, count: count);
}
