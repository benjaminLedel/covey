import 'dart:convert';

import 'package:covey_mobile/admin/org.dart';
import 'package:covey_mobile/admin/org_model.dart';
import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// The org chart of the administration (#884).

final _chart = {
  'departments': [
    {
      'id': 'd1',
      'name': 'Engineering',
      'color': '#6b7a99',
      'description': '',
      'leads': [
        {'kind': 'human', 'id': 'h1'},
      ],
    },
  ],
  'humans': [
    {'id': 'h1', 'display_name': 'Ada Keller', 'role': 'org_admin', 'department_id': 'd1'},
  ],
  'agents': [
    {
      'id': 'a1',
      'slug': 'bea',
      'display_name': 'Bea',
      'status': 'sleeping',
      'hired_at': '2026-01-01T00:00:00Z',
      'department_id': 'd1',
    },
    {'id': 'a2', 'slug': 'theo', 'display_name': 'Theo', 'status': 'applicant'},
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
      sent.add(('${req.method} $p', req.body.isEmpty ? null : jsonDecode(req.body)));
      return refuse == null ? _json({'ok': true}) : _json({'error': refuse}, 409);
    }
    return switch (p) {
      '/org/chart' => _json(_chart),
      '/org' => _json({'name': 'Example', 'description': 'We make things.'}),
      '/voices' => _json([
        {
          'id': 'v1',
          'name': 'House',
          'source': 'described',
          'released_card': 'x',
          'exemplars': [
            {'role': 'a', 'text': 'b'},
          ],
        },
      ]),
      _ => _json({'error': 'not found'}, 404),
    };
  }),
);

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
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final sent = <(String, Object?)>[];
  final admin = (
    api: _api(sent, refuse: refuse),
    me: Me(email: 'ada@example.org', displayName: 'Ada', role: role, teamSurface: true),
  );
  await tester.pumpWidget(
    MaterialApp(
      key: UniqueKey(),
      theme: coveyTheme(Brightness.light),
      builder: (context, child) => StringsScope(strings: _en, child: child!),
      home: OrgPage(admin),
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

Future<void> _choose(WidgetTester tester, String key, String label) async {
  await _tap(tester, key);
  await tester.tap(find.text(label).last);
  await _settle(tester);
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    _en = await Strings.load(const Locale('en'));
  });

  test('the tree: departments, leads first, the rest without one', () {
    final model = buildOrg(_chart, (_, _) => true);
    expect([for (final n in model.root.children) n.id], ['dept:d1', unassignedNode]);
    expect([for (final n in model.root.children.first.children) n.id], ['m:h1', 'm:a1']);
    expect(layoutOrg(model.root).nodes.length, 6);
  });

  testWidgets('the chart shows the organisation', (tester) async {
    await _pump(tester);
    expect(find.text('Example'), findsWidgets);
    expect(find.text('Ada Keller'), findsOneWidget);
    expect(find.text('Bea'), findsOneWidget);
    expect(find.byKey(const ValueKey('org-chart')), findsOneWidget);
    await _tap(tester, 'org-view:list');
    expect(find.byKey(const ValueKey('org-chart')), findsNothing);
    expect(find.text('Theo'), findsOneWidget);
  });

  testWidgets('a move sends supervisor and department', (tester) async {
    final sent = await _pump(tester);
    await _tap(tester, 'card:m:a1');
    await _choose(tester, 'org-boss', 'Ada Keller');
    expect([for (final s in sent) s.$1], ['PATCH /agents/a1/supervisor', 'PATCH /agents/a1/department']);
    expect(sent.first.$2, {'supervisor_id': 'h1'});
    expect(sent.last.$2, {'department_id': 'd1'});
  });

  testWidgets('a lead is set after asking', (tester) async {
    final sent = await _pump(tester);
    await _tap(tester, 'card:m:a1');
    await _tap(tester, 'org-lead');
    await _tap(tester, 'confirm-yes');
    expect(sent.single.$1, 'POST /departments/d1/leads');
    expect(sent.single.$2, {'kind': 'agent', 'member_id': 'a1'});
  });

  testWidgets('a department is renamed, coloured and deleted', (tester) async {
    final sent = await _pump(tester);
    await _tap(tester, 'card:dept:d1');
    await tester.enterText(find.byKey(const ValueKey('org-dept-name')), 'Product');
    await tester.pump();
    await _tap(tester, 'org-rename');
    await _tap(tester, 'tone:2');
    await _tap(tester, 'org-delete');
    await _tap(tester, 'confirm-yes');
    expect(
      [for (final s in sent) s.$1],
      ['PATCH /departments/d1/name', 'PATCH /departments/d1/color', 'DELETE /departments/d1'],
    );
    expect(sent[0].$2, {'name': 'Product'});
    expect(sent[1].$2, {'color': '#7a8f6f'});
  });

  testWidgets('a department is created', (tester) async {
    final sent = await _pump(tester);
    await _tap(tester, 'org-edit');
    await _tap(tester, 'org-new-dept');
    await tester.enterText(find.byKey(const ValueKey('org-new-name')), 'Sales');
    await tester.pump();
    await _tap(tester, 'sheet-save');
    expect(sent.single.$1, 'POST /departments');
    expect(sent.single.$2, {'name': 'Sales', 'description': '', 'color': ''});
  });

  testWidgets('audience note and voices of a department are saved', (tester) async {
    final sent = await _pump(tester);
    await _tap(tester, 'card:dept:d1');
    await _tap(tester, 'org-dept-voices');
    await tester.enterText(find.byKey(const ValueKey('org-audience')), 'Short, please.');
    await tester.pump();
    await _choose(tester, 'slot:chat', 'House');
    await _tap(tester, 'org-voices-save');
    expect(sent.first.$1, 'PATCH /departments/d1/audience');
    expect(sent.last.$1, 'PUT /departments/d1/voices');
    expect(sent.last.$2, {'chat': 'v1', 'customers': '', 'publications': ''});
  });

  testWidgets('the company description is changed', (tester) async {
    final sent = await _pump(tester);
    await _tap(tester, 'org-company-edit');
    await tester.enterText(find.byKey(const ValueKey('org-company')), 'We sell things.');
    await _tap(tester, 'sheet-save');
    expect(sent.single.$1, 'PATCH /org/description');
    expect(sent.single.$2, {'description': 'We sell things.'});
  });

  testWidgets('in edit mode a member is dragged onto the unassigned', (tester) async {
    final sent = await _pump(tester);
    await _tap(tester, 'org-edit');
    final from = tester.getCenter(find.byKey(const ValueKey('card:m:a1')));
    final to = tester.getCenter(find.byKey(const ValueKey('card:unassigned')));
    final drag = await tester.startGesture(from);
    await tester.pump(const Duration(milliseconds: 700));
    await drag.moveTo(to);
    await tester.pump();
    await drag.up();
    await _settle(tester);
    expect(sent.first.$2, {'supervisor_id': ''});
    expect(sent.last.$2, {'department_id': ''});
  });

  testWidgets('a seat that may not manage sees no action', (tester) async {
    await _pump(tester, role: 'member');
    expect(find.byKey(const ValueKey('org-edit')), findsNothing);
    expect(find.byKey(const ValueKey('org-company-edit')), findsNothing);
    await _tap(tester, 'card:dept:d1');
    expect(find.byKey(const ValueKey('org-delete')), findsNothing);
    expect(find.byKey(const ValueKey('org-rename')), findsNothing);
  });

  testWidgets('a refusal is said', (tester) async {
    await _pump(tester, refuse: 'that would be a circle');
    await _tap(tester, 'card:m:a1');
    await _choose(tester, 'org-boss', 'Ada Keller');
    expect(find.textContaining('that would be a circle'), findsWidgets);
  });

  for (final size in const [Size(320, 640), Size(669, 951), Size(1400, 900)]) {
    testWidgets('nothing overflows at ${size.width.round()}', (tester) async {
      await _pump(tester, size: size);
      expect(tester.takeException(), isNull);
      await _tap(tester, 'org-view:${size.width < 600 ? 'chart' : 'list'}');
      await _tap(tester, 'org-edit');
      expect(tester.takeException(), isNull);
      await _tap(tester, 'org-view:list');
      await _tap(tester, 'card:dept:d1');
      expect(tester.takeException(), isNull);
    });
  }
}
