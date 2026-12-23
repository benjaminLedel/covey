import 'dart:convert';

import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/screens/inbox_space.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:covey_mobile/theme.dart';

// Applications in the inbox (#792, #794): a seat that may hire sees the
// drafts as cards, hires and rejects them one by one or several at once
// through the applications routes; a draft that is not ready says what is
// missing and cannot be ticked; a seat that may not hire sees none of it.

Future<Widget> _app(Widget home) async {
  await initializeDateFormatting();
  final strings = await Strings.load(const Locale('de'));
  return MaterialApp(
    theme: coveyTheme(Brightness.light),
    builder: (context, child) => StringsScope(strings: strings, child: child!),
    home: home,
  );
}

http.Response _json(Object? body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

Me _me(String role) => Me(email: 'ada@example.org', displayName: 'Ada', role: role, teamSurface: true);

Map<String, Object?> _ready() => {
  'id': 'a-1',
  'slug': 'bea',
  'display_name': 'Bea',
  'job_title': 'Support',
  'department_name': 'Kundendienst',
  'budget_usd': 25,
  'runtime': 'claude-code',
  'created_at': '2026-10-20T08:00:00Z',
  'drafted_by': {'agent_name': 'Personal'},
  'accesses': [
    {
      'system': 'zammad',
      'label': 'Zammad',
      'scopes': ['read', 'write'],
      'enabled': true,
      'credentials': 'in place',
    },
  ],
  'ready': true,
  'missing_secrets': <String>[],
};

Map<String, Object?> _unready() => {
  'id': 'a-2',
  'slug': 'cem',
  'display_name': 'Cem',
  'job_title': 'Entwickler',
  'budget_usd': 0,
  'runtime': 'claude-code',
  'created_at': '2026-10-21T08:00:00Z',
  'accesses': [
    {
      'system': 'gitlab',
      'label': 'GitLab',
      'scopes': ['read'],
      'enabled': true,
      'credentials': 'missing',
      'missing_secrets': ['gitlab_token'],
    },
  ],
  'ready': false,
  'missing_secrets': ['gitlab_token'],
};

/// An instance with applications and no workflow approvals; [refuse]
/// answers the applications list with 403.
class _Instance {
  _Instance(this.apps, {this.refuse = false});

  List<Map<String, Object?>> apps;
  final bool refuse;
  final posts = <(String, Map<String, dynamic>)>[];
  final gets = <String>[];

  CoveyApi api() => CoveyApi(
    Uri.parse('https://c.example'),
    'k',
    client: MockClient((req) async {
      final p = req.url.path;
      if (req.method == 'POST') {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        posts.add((p, body));
        final ids = (body['ids'] as List).cast<String>();
        final results = [
          for (final id in ids)
            if (apps.any((a) => a['id'] == id && a['ready'] == true) || p.endsWith('/reject'))
              {'id': id, 'ok': true}
            else
              {'id': id, 'ok': false, 'error': 'missing credentials: gitlab_token'},
        ];
        return _json({'results': results});
      }
      gets.add(p);
      if (p.endsWith('/workflows/mine')) return _json([]);
      if (p.endsWith('/applications')) {
        return refuse ? _json({'error': 'forbidden'}, 403) : _json(apps);
      }
      return _json({});
    }),
  );
}

Future<void> _space(WidgetTester tester, _Instance inst, String role) async {
  await tester.pumpWidget(
    await tester.runAsync(
          () => _app(
            Scaffold(
              body: InboxSpace(api: inst.api(), me: _me(role)),
            ),
          ),
        )
        as Widget,
  );
  await _settle(tester);
}

void main() {
  tearDown(() => inboxOpen.value = 0);

  testWidgets('applications stand as cards with what decides them', (tester) async {
    final inst = _Instance([_ready(), _unready()]);
    await _space(tester, inst, 'org_admin');
    expect(find.text('Neue Kollegen'), findsOneWidget);
    expect(find.text('Bea'), findsOneWidget);
    expect(find.text('Support · Kundendienst'), findsOneWidget);
    expect(find.textContaining('Zammad (read, write)'), findsOneWidget);
    expect(find.textContaining('25,00'), findsOneWidget);
    expect(find.text('Entworfen von Personal'), findsOneWidget);
    expect(find.text('Bereit zur Einstellung'), findsOneWidget);
    expect(find.text('Fehlt: gitlab_token'), findsOneWidget);
    expect(find.textContaining('kein Deckel'), findsOneWidget);
    expect(inboxOpen.value, 2, reason: 'the applications count on the badge');

    // The draft that is not ready cannot be hired from its card.
    final hires = find.widgetWithText(FilledButton, 'Einstellen');
    expect(hires, findsNWidgets(2));
    expect(tester.widget<FilledButton>(hires.at(1)).onPressed, isNull);

    await tester.tap(hires.first);
    await _settle(tester);
    expect(inst.posts.single.$1, endsWith('/applications/hire'));
    expect(inst.posts.single.$2, {
      'ids': ['a-1'],
    });
    expect(find.text('Eingestellt'), findsOneWidget);
    expect(inboxOpen.value, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a rejection asks first', (tester) async {
    final inst = _Instance([_ready()]);
    await _space(tester, inst, 'agent_owner');
    await tester.tap(find.widgetWithText(OutlinedButton, 'Ablehnen'));
    await _settle(tester);
    expect(find.text('Bea ablehnen?'), findsOneWidget);
    await tester.tap(find.text('Abbrechen'));
    await _settle(tester);
    expect(inst.posts, isEmpty, reason: 'cancelled, nothing sent');

    await tester.tap(find.widgetWithText(OutlinedButton, 'Ablehnen'));
    await _settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Ablehnen'));
    await _settle(tester);
    expect(inst.posts.single.$1, endsWith('/applications/reject'));
    expect(inst.posts.single.$2, {
      'ids': ['a-1'],
    });
    expect(find.text('Abgelehnt'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('several are hired at once; one not ready cannot be ticked', (tester) async {
    final third = _ready()
      ..['id'] = 'a-3'
      ..['slug'] = 'dora'
      ..['display_name'] = 'Dora';
    final inst = _Instance([_ready(), _unready(), third]);
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _space(tester, inst, 'org_admin');
    await tester.tap(find.text('Auswählen'));
    await _settle(tester);

    final boxes = find.byType(Checkbox);
    expect(boxes, findsNWidgets(3));
    expect(tester.widget<Checkbox>(boxes.at(1)).onChanged, isNull, reason: 'not ready, not selectable');
    expect(find.text('Fehlt: gitlab_token'), findsOneWidget, reason: 'and it says why');
    final hireSelected = find.widgetWithText(FilledButton, 'Auswahl einstellen (0)');
    expect(tester.widget<FilledButton>(hireSelected).onPressed, isNull);

    await tester.tap(boxes.at(0));
    await tester.pump();
    await tester.tap(boxes.at(2));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Auswahl einstellen (2)'));
    await _settle(tester);

    expect(inst.posts.single.$1, endsWith('/applications/hire'));
    expect(inst.posts.single.$2, {
      'ids': ['a-1', 'a-3'],
    });
    expect(find.text('Eingestellt'), findsNWidgets(2));
    expect(find.text('2 eingestellt, 0 nicht eingestellt'), findsOneWidget);
    expect(find.byType(Checkbox), findsNothing, reason: 'the selection ends with the batch');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('select all ticks every ready application and hires them in one call', (tester) async {
    // #805: a team drafted at once is hired at once. Select all skips the
    // draft that is not ready, turns into deselect all, and the batch goes
    // out as one request with every id.
    final third = _ready()
      ..['id'] = 'a-3'
      ..['slug'] = 'dora'
      ..['display_name'] = 'Dora';
    final inst = _Instance([_ready(), _unready(), third]);
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _space(tester, inst, 'org_admin');
    await tester.tap(find.text('Auswählen'));
    await _settle(tester);

    await tester.tap(find.widgetWithText(TextButton, 'Alle auswählen'));
    await tester.pump();
    final boxes = find.byType(Checkbox);
    expect(tester.widget<Checkbox>(boxes.at(0)).value, isTrue);
    expect(tester.widget<Checkbox>(boxes.at(1)).value, isFalse, reason: 'not ready, not selected');
    expect(tester.widget<Checkbox>(boxes.at(2)).value, isTrue);
    expect(find.widgetWithText(FilledButton, 'Auswahl einstellen (2)'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, 'Auswahl aufheben'));
    await tester.pump();
    expect(find.widgetWithText(FilledButton, 'Auswahl einstellen (0)'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, 'Alle auswählen'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Auswahl einstellen (2)'));
    await _settle(tester);
    expect(inst.posts.single.$1, endsWith('/applications/hire'));
    expect(inst.posts.single.$2, {
      'ids': ['a-1', 'a-3'],
    });
    expect(find.text('2 eingestellt, 0 nicht eingestellt'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a refused item in a batch shows the server reason', (tester) async {
    // The server decides readiness; a draft that turned unready between the
    // read and the click comes back refused, with its reason on the card.
    final stale = _unready()..['ready'] = true;
    final inst = _Instance([stale]);
    await _space(tester, inst, 'org_admin');
    inst.apps = [_unready()];
    await tester.tap(find.widgetWithText(FilledButton, 'Einstellen'));
    await _settle(tester);
    expect(find.text('missing credentials: gitlab_token'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a seat that may not hire sees no applications', (tester) async {
    final inst = _Instance([_ready()]);
    await _space(tester, inst, 'auditor');
    expect(inst.gets.any((p) => p.endsWith('/applications')), isFalse, reason: 'not even asked');
    expect(find.text('Neue Kollegen'), findsNothing);
    expect(find.text('Nichts wartet auf dich.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a 403 from the server hides the section quietly', (tester) async {
    final inst = _Instance([_ready()], refuse: true);
    await _space(tester, inst, 'agent_owner');
    expect(find.text('Neue Kollegen'), findsNothing);
    expect(find.text('Nichts wartet auf dich.'), findsOneWidget);
    expect(inboxOpen.value, 0);
    await tester.pumpWidget(const SizedBox());
  });
}
