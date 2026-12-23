import 'package:covey_mobile/icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Goes to a place (#886) by its entry in the capsule, the rail or the
/// sidebar, whichever the window shows.
Future<void> goTo(WidgetTester tester, AppIcon place) =>
    _tap(tester, find.byWidgetPredicate((w) => w is Icon && (w.icon == place.apple || w.icon == place.material)).first);

/// Switches the view in the place's title.
Future<void> look(WidgetTester tester, String view) => _tap(tester, find.byKey(ValueKey('view:$view')));

Future<void> _tap(WidgetTester tester, Finder at) async {
  await tester.tap(at);
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}
