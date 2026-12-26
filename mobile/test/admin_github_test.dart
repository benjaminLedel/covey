import 'package:covey_mobile/admin/targets_github.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'admin_members_support.dart';

// GitHub through a GitHub App: its state, and disconnecting it.

void main() {
  final disconnect = find.byKey(const ValueKey('github-disconnect'));
  final browser = find.byKey(const ValueKey('github-browser'));
  var changed = 0;
  setUp(() => changed = 0);

  Future<void> open(WidgetTester tester, Instance i, {String role = 'org_admin'}) => show(
    tester,
    Scaffold(
      body: SingleChildScrollView(
        child: GitHubAppPanel(i.admin(role: role), onChanged: () async => changed++),
      ),
    ),
  );

  Instance connected({Map<String, String> failing = const {}}) => Instance({
    '/integrations/github': {
      'installed': true,
      'bot_login': 'acme-agents[bot]',
      'connection': {'source': 'own', 'account_login': 'acme'},
    },
  }, failing: failing);

  testWidgets('disconnecting asks first and is told to the page around it', (tester) async {
    final i = connected();
    await open(tester, i);
    expect(find.text('Connected as acme-agents[bot] · acme'), findsOneWidget);
    await tap(tester, disconnect);
    await tester.tapAt(const Offset(2, 2));
    await settle(tester);
    expect(i.writes, isEmpty);
    await tap(tester, disconnect);
    i.reads['/integrations/github'] = {'installed': false, 'can_create': true, 'connection': <String, Object?>{}};
    await tap(tester, find.byKey(const ValueKey('confirm-yes')));
    expect(i.writes.single.$1, 'DELETE /integrations/github');
    expect(changed, 1);
    expect(disconnect, findsNothing);
    expect(browser, findsOneWidget);
  });

  testWidgets('a refusal is said, and it stays connected', (tester) async {
    await open(tester, connected(failing: {'DELETE /integrations/github': 'agents still use it'}));
    await tap(tester, disconnect);
    await tap(tester, find.byKey(const ValueKey('confirm-yes')));
    expect(find.text('agents still use it'), findsOneWidget);
    expect(disconnect, findsOneWidget);
    expect(changed, 0);
  });

  testWidgets('another role sees the state and changes nothing', (tester) async {
    await open(tester, connected(), role: 'agent_owner');
    expect(find.text('Connected as acme-agents[bot] · acme'), findsOneWidget);
    expect(disconnect, findsNothing);
  });

  testWidgets('created but not installed, and an instance without an address', (tester) async {
    await open(
      tester,
      Instance({
        '/integrations/github': {
          'installed': false,
          'can_create': false,
          'connection': {'source': 'own', 'app_slug': 'acme-agents'},
        },
      }),
    );
    expect(find.text('App acme-agents is created but not installed yet.'), findsOneWidget);
    expect(find.textContaining('Needs a site address'), findsOneWidget);
    expect(browser, findsNothing);
    expect(disconnect, findsNothing);
  });

  testWidgets('back from the browser the state is read anew', (tester) async {
    final i = Instance({
      '/integrations/github': {'installed': false, 'can_create': true},
    });
    await open(tester, i);
    i.reads['/integrations/github'] = {
      'installed': true,
      'bot_login': 'b',
      'connection': {'account_login': 'acme'},
    };
    await tap(tester, find.byKey(const ValueKey('github-refresh')));
    expect(find.text('Connected as b · acme'), findsOneWidget);
    expect(changed, 1);
  });
}
