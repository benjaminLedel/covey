import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/screens/agent_terminal.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_instance.dart';

// The commands an agent ran (#886), to look into.

Map<String, Object?> _event(int id, Map<String, Object?> block) => {
  'id': id,
  'kind': 'runtime',
  'payload': {
    'message': {
      'content': [block],
    },
  },
};

void main() {
  final agent = AgentDetail.fromJson(const {'id': 'a1', 'slug': 'bea', 'display_name': 'Bea'});
  Future<void> open(WidgetTester tester, FakeInstance on) => show(
    tester,
    Scaffold(
      body: AgentTerminal(api: on.api, agent: agent),
    ),
  );

  testWidgets('commands and what came back, oldest first; other tools are left out', (tester) async {
    await open(
      tester,
      FakeInstance({
        '/agents/a1/recording': [
          _event(4, {'type': 'tool_result', 'tool_use_id': 'c2', 'content': 'kein Platz', 'is_error': true}),
          _event(3, {
            'type': 'tool_use',
            'id': 'c2',
            'name': 'Bash',
            'input': {'command': 'make'},
          }),
          _event(2, {'type': 'tool_result', 'tool_use_id': 'c1', 'content': 'a.txt'}),
          _event(1, {
            'type': 'tool_use',
            'id': 'c1',
            'name': 'Bash',
            'input': {'command': 'ls'},
          }),
          _event(5, {
            'type': 'tool_use',
            'id': 'c3',
            'name': 'Read',
            'input': {'file_path': 'geheim.txt'},
          }),
        ],
      }),
    );
    expect(find.text('\$ ls\na.txt\n\n\$ make\nkein Platz\n', findRichText: true), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('none yet and not readable are two things', (tester) async {
    await open(tester, FakeInstance({'/agents/a1/recording': <Object>[]}));
    expect(find.text('Noch keine Befehle.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());

    await open(tester, FakeInstance()..fail['GET /agents/a1/recording'] = (403, 'Dazu fehlt dir das Recht'));
    expect(find.text('Dazu fehlt dir das Recht'), findsOneWidget);
    expect(find.text('Noch keine Befehle.'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
