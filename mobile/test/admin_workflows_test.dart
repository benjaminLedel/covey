import 'dart:convert';
import 'dart:ui' show PointerDeviceKind;

import 'package:covey_mobile/admin/workflows.dart';
import 'package:covey_mobile/admin/workflows_canvas.dart';
import 'package:covey_mobile/admin/workflows_model.dart';
import 'package:covey_mobile/admin/workflows_page.dart';
import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// The workflows of the administration (#884).

/// A text the way somebody wrote it, with a comment and keys this app does
/// not know.
const _source = '''
# Written by hand.
workflow: "Customer ticket"
owner: "ada"
mode: off
sla: strict

steps:
  t:
    type: trigger
    title: "Ticket"
    next: b
  b:
    type: agent
    title: "Build"
    role: "Engineering"
    color: blue
    hints:
      - one
      - two
    next: c
  c:
    type: condition
    title: "Accepted?"
    on: "b.result"
    next:
      "no": b
      "yes": e
  e:
    type: end
    title: "Done"

layout:
  t: [40, 80]
  b: [330, 80]
  c: [620, 80]
  e: [910, 80]
''';

Map<String, Object?> _workflow() => {
  'id': 'w1',
  'slug': 'customer-ticket',
  'name': 'Customer ticket',
  'version': 3,
  'mode': 'off',
  'owner': 'ada',
  'scope': '',
  'roles': {
    'Engineering': ['bea'],
  },
  'updated_at': '2026-03-01T09:00:00Z',
  'runs': {'open': 1, 'working': 0, 'queued': 0, 'waiting': 1, 'stuck': 0},
  'source': _source,
  'steps': [
    {
      'id': 't',
      'kind': 'trigger',
      'title': 'Ticket',
      'next': {'out': 'b'},
    },
    {
      'id': 'b',
      'kind': 'agent',
      'title': 'Build',
      'role': 'Engineering',
      'next': {'out': 'c'},
    },
    {
      'id': 'c',
      'kind': 'condition',
      'title': 'Accepted?',
      'on': 'b.result',
      'next': {'no': 'b', 'yes': 'e'},
    },
    {'id': 'e', 'kind': 'end', 'title': 'Done'},
  ],
};

final _run = {
  'id': 'r1',
  'case': '#7',
  'title': 'Printer',
  'step': 'b',
  'state': 'waiting',
  'since': '2026-03-01T09:00:00Z',
  'log': [
    {'at': '2026-03-01T09:00:00Z', 'step': 'b', 'text': 'handed to bea'},
  ],
};

http.Response _json(Object? body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

CoveyApi _api(List<(String, Object?)> sent, {String? refuse}) => CoveyApi(
  Uri.parse('https://covey.example.org'),
  'k',
  client: MockClient((req) async {
    final p = req.url.path.replaceFirst('/api/v1', '');
    if (req.method != 'GET') {
      if (p == '/workflows/check') return _json({'problems': []});
      sent.add(('${req.method} $p', req.body.isEmpty ? null : jsonDecode(req.body)));
      if (refuse != null) return _json({'error': refuse}, 409);
      return _json(p.endsWith('/runs') ? {'id': 'r1'} : {'id': 'w1', 'version': 4});
    }
    return switch (p) {
      '/workflows' => _json([_workflow()]),
      '/workflows/mine' => _json([]),
      '/workflows/w1' => _json(_workflow()),
      '/workflows/w1/runs' => _json([_run]),
      '/workflows/w1/runs/r1' => _json(_run),
      '/agents' => _json([
        {'slug': 'bea', 'display_name': 'Bea', 'hired_at': '2026-01-01T00:00:00Z'},
      ]),
      '/targets' => _json([
        {'name': 'zammad', 'enabled': true},
      ]),
      _ => _json({'error': 'not found'}, 404),
    };
  }),
);

Me _me(String role) => Me(email: 'ada@example.org', displayName: 'Ada', role: role, teamSurface: true);

late Strings _en;

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
}

Future<List<(String, Object?)>> _pump(
  WidgetTester tester, {
  Size size = const Size(1400, 900),
  String role = 'org_admin',
  String? refuse,
  bool list = false,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final sent = <(String, Object?)>[];
  final admin = (api: _api(sent, refuse: refuse), me: _me(role));
  await tester.pumpWidget(
    MaterialApp(
      theme: coveyTheme(Brightness.light),
      builder: (context, child) => StringsScope(strings: _en, child: child!),
      home: list ? WorkflowsPage(admin) : WorkflowPage(admin, ref: 'w1'),
    ),
  );
  await _settle(tester);
  return sent;
}

Future<void> _tap(WidgetTester tester, String key) async {
  final f = find.byKey(ValueKey(key));
  await tester.ensureVisible(f.first);
  await tester.pump();
  await tester.tap(f.first);
  await _settle(tester);
}

/// Where a point of the canvas's world is on the screen.
Offset _at(WidgetTester tester, Offset world) {
  final state = tester.state<WorkflowCanvasState>(find.byType(WorkflowCanvas));
  return tester.getTopLeft(find.byKey(const ValueKey('workflow-canvas'))) + state.toLocal(world);
}

String _sourceOf(List<(String, Object?)> sent) =>
    (sent.lastWhere((s) => s.$1 == 'PUT /workflows/w1').$2 as Map)['source'] as String;

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    _en = await Strings.load(const Locale('en'));
  });

  group('model', () {
    test('an unchanged flow is written from the text it came as', () {
      final doc = fromWorkflow(_workflow());
      expect(doc.source, _source);
      expect(doc.positions['c'], const Offset(620, 80));
    });

    test('keys the app does not know survive being written again', () {
      final doc = fromWorkflow(_workflow());
      final out = toSource(doc);
      expect(out, contains('sla: strict\n'));
      expect(out, contains('    color: blue\n    hints:\n      - one\n      - two\n'));
      // And once more: what was written reads back the same.
      final again = toSource(fromWorkflow({..._workflow(), 'source': out}));
      expect(again, out);
    });

    test('the text is the web\'s', () {
      final doc = fromWorkflow({..._workflow(), 'source': ''});
      expect(toSource(doc), '''
workflow: "Customer ticket"
owner: "ada"
mode: off

roles:
  "Engineering": [bea]

steps:
  t:
    type: trigger
    title: "Ticket"
    next: b
  b:
    type: agent
    title: "Build"
    role: "Engineering"
    next: c
  c:
    type: condition
    title: "Accepted?"
    on: "b.result"
    next:
      "no": b
      "yes": e
  e:
    type: end
    title: "Done"

layout:
  t: [40, 80]
  b: [330, 80]
  c: [620, 80]
  e: [910, 80]
''');
    });

    test('durations, limits and parameters', () {
      expect(durationText(1209600), '14d');
      expect(durationSeconds('4h'), 14400);
      expect(paramsOf(['a: {{case.no}}', 'broken']), {'a': '{{case.no}}'});
      expect(slugOf('Kundenprüfung & Maß'), 'kundenprufung-mass');
    });
  });

  testWidgets('the list shows the workflows, and creating sends the text', (tester) async {
    final sent = await _pump(tester, list: true);
    expect(find.text('Customer ticket'), findsOneWidget);
    await _tap(tester, 'wf-new');
    await tester.enterText(find.byKey(const ValueKey('wf-new-name')), 'Orders');
    await tester.pump();
    await _tap(tester, 'sheet-save');
    expect(sent.single.$1, 'POST /workflows');
    final body = sent.single.$2 as Map;
    expect(body['slug'], 'orders');
    expect(body['source'], contains('workflow: "Orders"\nowner: "ada"\nmode: off\n'));
  });

  testWidgets('a mode change is saved, unknown keys with it', (tester) async {
    final sent = await _pump(tester);
    expect(find.byKey(const ValueKey('wf-save')), findsNothing);
    await _tap(tester, 'wf-mode:watch');
    await _tap(tester, 'wf-save');
    expect(_sourceOf(sent), contains('mode: watch\n'));
    expect(_sourceOf(sent), contains('sla: strict'));
    expect(_sourceOf(sent), contains('color: blue'));
  });

  testWidgets('a block is dragged and a connection drawn', (tester) async {
    final sent = await _pump(tester);
    final scale = tester.state<WorkflowCanvasState>(find.byType(WorkflowCanvas)).scale;
    // The end block, a hundred down.
    await tester.dragFrom(_at(tester, const Offset(960, 110)), Offset(0, 100 * scale), kind: PointerDeviceKind.mouse);
    await _settle(tester);
    // From the trigger's handle to the condition: the old way on is replaced.
    final from = _at(tester, const Offset(260, 109));
    await tester.dragFrom(from, _at(tester, const Offset(700, 110)) - from, kind: PointerDeviceKind.mouse);
    await _settle(tester);
    await _tap(tester, 'wf-save');
    final out = _sourceOf(sent);
    expect(out, contains('  e: [910, 180]\n'));
    expect(out, contains('    title: "Ticket"\n    next: c\n'));
  });

  testWidgets('the rail adds a block, the inspector changes and removes it', (tester) async {
    final sent = await _pump(tester);
    await _tap(tester, 'add:wait');
    await tester.enterText(find.byKey(const ValueKey('wf-title')), 'Customer test');
    await tester.enterText(find.byKey(const ValueKey('wf-until')), 'label:ok');
    await _settle(tester);
    await _tap(tester, 'wf-save');
    expect(_sourceOf(sent), contains('  w1:\n    type: wait\n    title: "Customer test"\n    until: "label:ok"\n'));
  });

  testWidgets('a token is asked for and shown', (tester) async {
    final sent = await _pump(tester);
    await tester.tapAt(_at(tester, const Offset(100, 110)));
    await _settle(tester);
    expect(find.byKey(const ValueKey('wf-every')), findsOneWidget);
    await tester.ensureVisible(find.text(_en.t('workflows.trigger.token')));
    await tester.pump();
    await tester.tap(find.text(_en.t('workflows.trigger.token')));
    await _settle(tester);
    await _tap(tester, 'wf-token');
    expect(sent.last.$1, 'POST /workflows/w1/token');
  });

  testWidgets('an off workflow can be deleted, after asking', (tester) async {
    final sent = await _pump(tester);
    await tester.tap(find.byTooltip(_en.t('workflows.delete')));
    await _settle(tester);
    await _tap(tester, 'confirm-yes');
    expect(sent.single.$1, 'DELETE /workflows/w1');
  });

  testWidgets('a run is ended with a reason', (tester) async {
    final sent = await _pump(tester);
    await _tap(tester, 'wf-tab:run');
    await _tap(tester, 'run-filter:all');
    await _tap(tester, 'case:r1');
    expect(find.textContaining('handed to bea'), findsOneWidget);
    await _tap(tester, 'wf-end');
    await tester.enterText(find.byKey(const ValueKey('wf-end-reason')), 'done by hand');
    await _tap(tester, 'sheet-save');
    expect(sent.single.$1, 'POST /workflows/w1/runs/r1/cancel');
    expect(sent.single.$2, {'reason': 'done by hand'});
  });

  testWidgets('on a phone blocks are added, connected and removed through menus', (tester) async {
    final sent = await _pump(tester, size: const Size(390, 1400));
    expect(find.byType(WorkflowCanvas), findsNothing);
    await _tap(tester, 'menu:t');
    await _tap(tester, 'connect:out');
    await _tap(tester, 'to:e');
    await _tap(tester, 'menu:c');
    await _tap(tester, 'menu-remove');
    await _tap(tester, 'wf-save');
    final out = _sourceOf(sent);
    expect(out, contains('    title: "Ticket"\n    next: e\n'));
    expect(out, isNot(contains('type: condition')));
  });

  testWidgets('a seat that may not manage sees no action', (tester) async {
    await _pump(tester, role: 'member', list: true);
    expect(find.byKey(const ValueKey('wf-new')), findsNothing);
    await _pump(tester, role: 'member');
    expect(find.byKey(const ValueKey('add:wait')), findsNothing);
    expect(find.byTooltip(_en.t('workflows.delete')), findsNothing);
    await _tap(tester, 'wf-tab:run');
    expect(find.byKey(const ValueKey('wf-start')), findsNothing);
  });

  testWidgets('a refusal is shown in the server\'s words', (tester) async {
    await _pump(tester, refuse: 'runs still stand there');
    await _tap(tester, 'wf-mode:watch');
    await _tap(tester, 'wf-save');
    expect(find.textContaining('runs still stand there'), findsWidgets);
  });

  for (final size in const [Size(320, 640), Size(669, 951), Size(1400, 900)]) {
    testWidgets('nothing overflows at ${size.width.round()}', (tester) async {
      await _pump(tester, size: size, list: true);
      expect(tester.takeException(), isNull);
      await _pump(tester, size: size);
      for (final tab in const ['edit', 'live', 'run', 'file']) {
        await _tap(tester, 'wf-tab:$tab');
        expect(tester.takeException(), isNull, reason: tab);
      }
    });
  }
}
