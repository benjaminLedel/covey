import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/screens/agent_activity.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'fake_instance.dart';

// The activity tab (#873): one task's recording or everything, who may read
// the record, and what is shown when the recording cannot be read.

Map<String, Object?> _done(int id, String status) => {
  'id': id,
  'kind': 'lifecycle',
  'payload': {'status': status},
  'created_at': '2026-03-02T09:00:00Z',
};

void main() {
  setUpAll(initializeDateFormatting);

  FakeInstance instance() => FakeInstance({
    '/agents/a1/recording': [_done(1, 'task_done'), _done(2, 'killed')],
    '/agents/a1/recording?task_id=t1': [_done(1, 'task_done')],
    '/agents/a1/placement': {'runner_name': 'build-host', 'live': true},
  });

  final filter = ValueNotifier<TaskFilter?>(null);
  setUp(() => filter.value = null);

  Future<void> open(WidgetTester tester, FakeInstance on, {String role = 'org_admin', String access = ''}) => show(
    tester,
    Scaffold(
      body: AgentActivity(
        api: on.api,
        me: seat(role: role),
        agent: AgentDetail.fromJson({'id': 'a1', 'slug': 'bea', 'display_name': 'Bea', 'access': access}),
        filter: filter,
      ),
    ),
  );

  testWidgets('one task alone, and back to everything', (tester) async {
    final on = instance();
    filter.value = (id: 't1', title: 'Beleg ablegen');
    await open(tester, on);
    expect(find.text('Aufgabe: Beleg ablegen'), findsOneWidget);
    expect(on.asked, isNot(contains('/agents/a1/recording')));
    expect(find.text('Aufgabe abgeschlossen'), findsOneWidget);
    await tapOn(tester, find.byKey(const ValueKey('recording-all')));
    expect(on.asked, contains('/agents/a1/recording'));
    expect(find.text('Aufgabe: Beleg ablegen'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('it goes on reading while it is open, and stops when it is left', (tester) async {
    final on = instance();
    await open(tester, on);
    int reads() => on.asked.where((a) => a == '/agents/a1/recording').length;
    final first = reads();
    await tester.pump(const Duration(seconds: 6));
    expect(reads(), first + 1);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 20));
    expect(reads(), first + 1);
  });

  testWidgets('a lost connection keeps what was read and says so; back again it is quiet', (tester) async {
    final on = instance();
    await open(tester, on);
    on.fail['GET /agents/a1/recording'] = (0, 'Connection refused');
    await tester.pump(const Duration(seconds: 6));
    await settle(tester);
    expect(find.textContaining('Connection refused'), findsOneWidget);
    expect(find.text('Aufgabe abgeschlossen'), findsOneWidget);
    on.fail.clear();
    await tester.pump(const Duration(seconds: 6));
    await settle(tester);
    expect(find.textContaining('Connection refused'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('nothing recorded is not the same as not readable', (tester) async {
    final on = instance()..reads['/agents/a1/recording'] = <Object>[];
    await open(tester, on);
    expect(find.text('Noch keine Aufzeichnung.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await open(tester, instance()..fail['GET /agents/a1/recording'] = (403, 'Dazu fehlt dir das Recht'));
    expect(find.text('Dazu fehlt dir das Recht'), findsOneWidget);
    expect(find.text('Noch keine Aufzeichnung.'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a cut-off recording says that there is more', (tester) async {
    final on = instance()..reads['/agents/a1/recording'] = [for (var i = 0; i < 500; i++) _done(i, 'task_done')];
    await open(tester, on);
    await tester.drag(find.byType(ListView), const Offset(0, -60000));
    await settle(tester);
    expect(find.textContaining('500'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the record is for who may read it', (tester) async {
    final record = find.byKey(const ValueKey('activity:record'));
    await open(tester, instance());
    expect(record, findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await open(tester, instance(), role: 'member', access: 'use');
    expect(record, findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
