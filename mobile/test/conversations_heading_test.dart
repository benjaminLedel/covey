import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/screens/team_space.dart';
import 'package:covey_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

// #485: in the iPad's portrait list pane (about 320 pt) the heading broke
// inside the word. Where heading and labelled action do not fit side by
// side, the action is its icon alone.

Future<void> _pump(WidgetTester tester, double width, Locale locale) async {
  final strings = await tester.runAsync(() => Strings.load(locale));
  await tester.pumpWidget(
    MaterialApp(
      theme: coveyTheme(Brightness.light),
      builder: (context, child) => StringsScope(strings: strings!, child: child!),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            child: ConversationsHeading(onNew: () {}),
          ),
        ),
      ),
    ),
  );
}

void main() {
  for (final locale in const [Locale('en'), Locale('de'), Locale('pl')]) {
    testWidgets('a narrow pane keeps the heading whole (${locale.languageCode})', (tester) async {
      await _pump(tester, 320, locale);
      final strings = await tester.runAsync(() => Strings.load(locale));
      final title = strings!.t('conversation.title');
      // One line: the heading is not broken anywhere.
      final heading = tester.renderObject<RenderParagraph>(find.text(title));
      final lines = heading
          .getBoxesForSelection(TextSelection(baseOffset: 0, extentOffset: title.length))
          .map((b) => b.top.round())
          .toSet();
      expect(lines, hasLength(1), reason: '"$title" has to stay on one line');
      expect(find.byType(IconButton), findsOneWidget);
      expect(find.byTooltip(strings.t('conversation.new')), findsOneWidget);
    });
  }

  testWidgets('a wide pane shows the labelled action', (tester) async {
    await _pump(tester, 700, const Locale('en'));
    expect(find.text('New conversation'), findsOneWidget);
    expect(find.byType(IconButton), findsNothing);
  });
}
