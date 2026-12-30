import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:covey_mobile/admin/areas.dart';
import 'package:covey_mobile/admin/kit.dart';
import 'package:covey_mobile/admin/platform.dart';
import 'package:covey_mobile/admin/targets.dart';
import 'package:covey_mobile/admin/workspace.dart';
import 'package:covey_mobile/icons.dart';
import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/level.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/pairing.dart';
import 'package:covey_mobile/profile.dart';
import 'package:covey_mobile/prefs.dart';
import 'package:covey_mobile/screens/home.dart';
import 'package:covey_mobile/screens/new_agent.dart';
import 'package:covey_mobile/theme.dart';
import 'package:covey_mobile/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'admin_members_support.dart';
import 'places.dart';
import 'system_font.dart';

// The personal workspace (#948) in the app.

Me _me({bool personal = true, bool system = false}) => Me.fromJson({
  'ID': 'u1',
  'Role': 'org_admin',
  'DisplayName': 'Ada',
  'Personal': personal,
  if (system) 'PlatformRole': 'system_admin',
});

Admin _admin(Instance i, {Me? me}) => (api: i.admin().api, me: me ?? _me());

Map<String, Object?> _space({double limit = 20, double spent = 5, bool open = true, List<Object?> looks = const []}) =>
    {
      'enabled': true,
      'connected': true,
      'limit_usd': limit,
      'spent_usd': spent,
      'renews_at': '2027-01-01T12:00:00Z',
      'open': open,
      'max_agents': 3,
      'inspections': looks,
    };

Map<String, Object?> _agent(int n) => {'id': 'a$n', 'slug': 'bird-$n', 'display_name': 'Bird $n', 'status': 'sleeping'};

void main() {
  setUpAll(() async {
    await initializeDateFormatting('en');
    if (Platform.environment['SHOTS_DIR'] != null) await loadFontsForPictures();
  });

  test('a workspace shows its two settings, and the installation to who runs it', () {
    List<AdminArea> shown(Me me, Level level) => [for (final (_, areas) in adminGroups(me, level)) ...areas];
    expect(shown(_me(), Level.simple), [AdminArea.workspace, AdminArea.targets]);
    expect(shown(_me(), Level.tech), [AdminArea.workspace, AdminArea.targets, AdminArea.secrets]);
    expect(shown(_me(system: true), Level.tech).last, AdminArea.platform);
    expect(shown(_me(personal: false), Level.tech), isNot(contains(AdminArea.workspace)));
  });

  test('a pairing brings the workspace along, and the app remembers what it is', () async {
    final paired = await redeemPairing(
      PairingCode(Uri.parse('https://c.example.org'), 'code'),
      device: 'test',
      client: MockClient(
        (_) async => http.Response(
          jsonEncode({
            'token': 'covey_a',
            'others': [
              {'token': 'covey_b', 'org_id': 'w1', 'org_name': 'Personal workspace', 'personal': true},
            ],
          }),
          201,
        ),
      ),
    );
    final store = MemoryProfileStore();
    final w = paired.others.single;
    await store.write(w.instance, w.key, orgId: w.orgId, label: w.label, personal: w.personal);
    expect((await store.all()).single.personal, isTrue);
    await store.write(w.instance, 'covey_c', orgId: 'o1', label: 'Acme');
    expect((await store.all()).last.personal, isFalse);
  });

  testWidgets('its page says what is used and who looked in', (tester) async {
    final i = Instance({
      '/me/workspace': _space(
        looks: [
          {'id': 'l1', 'inspector': 'Bo', 'reason': 'A run that does not end', 'created_at': '2026-12-01T10:00:00Z'},
        ],
      ),
      '/agents': [_agent(1)],
    });
    await show(tester, WorkspacePage(_admin(i)));
    expect(find.textContaining('25% used'), findsOneWidget);
    expect(find.textContaining(r'$'), findsNothing);
    expect(find.textContaining('1 of 3'), findsOneWidget);
    expect(find.text('A run that does not end'), findsOneWidget);
  });

  testWidgets('the notice stands only while the agents wait', (tester) async {
    for (final (space, words) in [
      (_space(), null),
      (_space(limit: 0, open: false), strings.t('personal.notOpen')),
      ({..._space(open: false), 'connected': false}, strings.t('personal.notConnected')),
      (_space(spent: 20, open: false), strings.t('personal.usedUp', args: {'date': 'January 1'})),
    ]) {
      final i = Instance({'/me/workspace': space});
      await show(
        tester,
        Scaffold(
          body: WorkspaceNotice(key: UniqueKey(), api: i.admin().api),
        ),
      );
      expect(find.byKey(const ValueKey('workspace-notice')), words == null ? findsNothing : findsOneWidget);
      if (words != null) expect(find.text(words), findsOneWidget);
    }
  });

  testWidgets('a full workspace says so before anybody describes a fourth agent', (tester) async {
    final i = Instance({
      '/me/workspace': _space(),
      '/agents': [_agent(1), _agent(2), _agent(3)],
      '/templates': [],
    });
    await show(tester, NewAgentScreen(admin: _admin(i)), size: const Size(800, 1200));
    expect(find.text(strings.t('personal.fullText')), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('new-agent-next'))).onPressed, isNull);
  });

  testWidgets('its connections have no store and no systems of one\'s own', (tester) async {
    final i = Instance({'/targets': []});
    await show(tester, TargetsPage(_admin(i)));
    expect(find.byKey(const ValueKey('targets:store')), findsNothing);
    expect(find.byKey(const ValueKey('targets-mcp')), findsNothing);
    await show(tester, TargetsPage(_admin(i, me: _me(personal: false))));
    expect(find.byKey(const ValueKey('targets:store')), findsOneWidget);
  });

  testWidgets('the operator sets the access, the limit for all and one person\'s', (tester) async {
    final i = Instance({
      '/platform/orgs': [],
      '/platform/settings': [
        {'key': 'personal.workspaces', 'value': 'on', 'default': 'on'},
        {'key': 'personal.limit_usd', 'value': '0', 'default': '0'},
        {'key': 'personal.anthropic_api_key', 'value': '', 'default': '', 'secret': true, 'set': false},
      ],
      '/platform/mail-server': {'server': null},
      '/platform/workspaces': [
        {
          'org_id': 'w1',
          'email': 'bo@example.org',
          'display_name': 'Bo',
          'agents': 1,
          'spent_usd': 2.5,
          'limit_usd': 10,
        },
      ],
      '/platform/workspaces/total': {'limit_usd': null, 'spent_usd': 12},
    });
    await show(tester, PlatformPage(i.admin(system: true)));
    await tap(tester, find.byKey(const ValueKey('platform:settings')));
    expect(find.textContaining('personal.'), findsNothing, reason: 'they have a page of their own');
    await tap(tester, find.byKey(const ValueKey('platform:workspaces')));
    expect(find.textContaining('bo@example.org'), findsOneWidget);
    expect(find.text('No server connected yet.'), findsOneWidget);

    Finder amount(String name) =>
        find.descendant(of: find.byKey(ValueKey('amount:$name')), matching: find.byType(TextField));
    await type(tester, amount('all'), '15');
    await tap(tester, button('Save'));
    expect(find.textContaining('used this month.'), findsOneWidget);
    await type(tester, amount('total'), '1000');
    await tap(tester, button('Save'));
    expect(i.bodyOf('PUT /platform/settings/personal.total_limit_usd'), {'value': '1000'});
    await type(tester, amount('w1'), '');
    await tap(tester, button('Save'));
    expect(i.bodyOf('PUT /platform/settings/personal.limit_usd'), {'value': '15'});
    expect(i.bodyOf('PATCH /platform/workspaces/w1'), {'limit_usd': null});
  });

  testWidgets('a shared subscription never reuses a personal token', (tester) async {
    final i = Instance({
      '/platform/orgs': [],
      '/platform/settings': [
        {'key': 'personal.workspaces', 'value': 'on', 'default': 'on'},
        {'key': 'personal.access', 'value': 'subscription', 'default': 'anthropic'},
        {'key': 'personal.claude_subscription', 'value': '', 'secret': true, 'set': true},
        {'key': 'personal.shared_claude_subscription', 'value': '', 'secret': true},
      ],
      '/platform/workspaces': [],
    });
    await show(tester, PlatformPage(i.admin(system: true)));
    await tap(tester, find.byKey(const ValueKey('platform:workspaces')));
    final input = find.descendant(of: find.byKey(const ValueKey('workspace-secret')), matching: find.byType(TextField));
    expect(find.byKey(const ValueKey('workspace-key-remove')), findsOneWidget);
    await type(tester, input, 'sk-ant-oat01-private');
    await choose(tester, find.text('Personal Claude subscription'), 'Shared Claude subscription');
    expect(find.byKey(const ValueKey('workspace-key-remove')), findsNothing);
    expect(tester.widget<TextField>(input).controller!.text, isEmpty);
    expect(tester.widget<TextField>(input).obscureText, isTrue);
    expect(enabled(tester, 'Save'), isFalse);
    await type(tester, input, ' sk-ant-oat01-shared ');
    await tap(tester, button('Save'));
    expect(i.writes.map((w) => w.$1), [
      'PUT /platform/settings/personal.shared_claude_subscription',
      'PUT /platform/settings/personal.access',
    ]);
    expect(i.bodyOf('PUT /platform/settings/personal.shared_claude_subscription'), {'value': 'sk-ant-oat01-shared'});
    expect(i.bodyOf('PUT /platform/settings/personal.access'), {'value': 'shared_subscription'});
  });

  testWidgets('the workspaces work on another service, at a price somebody entered (#952)', (tester) async {
    final i = Instance({
      '/platform/orgs': [],
      '/platform/settings': [
        {'key': 'personal.workspaces', 'value': 'on', 'default': 'on'},
        {'key': 'personal.limit_usd', 'value': '5', 'default': '0'},
        {'key': 'personal.access', 'value': 'anthropic', 'default': 'anthropic'},
        {'key': 'personal.anthropic_api_key', 'value': '', 'default': '', 'secret': true, 'set': true},
      ],
      '/platform/workspaces': [],
    });
    await show(tester, PlatformPage(i.admin(system: true)));
    await tap(tester, find.byKey(const ValueKey('platform:workspaces')));
    expect(find.byKey(const ValueKey('workspace-key-remove')), findsOneWidget);
    await choose(tester, find.text('Anthropic'), 'Seven AI');
    expect(find.byKey(const ValueKey('workspace-key-remove')), findsNothing);
    Finder input(String key) => find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(TextField));
    await type(tester, input('workspace-secret'), 'token');
    await type(tester, input('personal.endpoint_price_in'), '0,2');
    await type(tester, input('personal.endpoint_price_out'), '1');
    await tap(tester, button('Save'));
    expect(i.bodyOf('PUT /platform/settings/personal.endpoint_token'), {'value': 'token'});
    expect(i.bodyOf('PUT /platform/settings/personal.endpoint_url'), {'value': 'https://api.educaai.de'});
    expect(i.bodyOf('PUT /platform/settings/personal.endpoint_price_in'), {'value': '0.2'});
    expect(i.bodyOf('PUT /platform/settings/personal.access'), {'value': 'endpoint'});
  });

  for (final (name, size) in [('phone', const Size(402, 874)), ('wide', const Size(1280, 860))]) {
    testWidgets('the places leave out what one person has no use for, on a $name', (tester) async {
      Prefs.instance.inMemory({'tour.team': '1', 'level': 'standard'});
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final i = Instance({
        '/auth/me': {
          'ID': 'u1',
          'DisplayName': 'Ada',
          'Role': 'org_admin',
          'TeamSurface': true,
          'OrgID': 'w1',
          'Personal': true,
        },
        '/auth/memberships': [
          {'org_id': 'w1', 'org_name': 'Personal workspace', 'role': 'org_admin', 'personal': true},
        ],
        '/me/workspace': _space(limit: 0, open: false),
        '/inbox': {'items': [], 'pending': 0},
        '/me/threads': {'threads': []},
        '/conversations': {'conversations': []},
        '/departments': [],
        '/agents': [_agent(1)],
      });
      final shot = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: shot,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: coveyThemeFor(Brightness.light, size.width).copyWith(platform: TargetPlatform.iOS),
            builder: (context, child) => StringsScope(strings: strings, child: child!),
            home: HomeScreen(api: i.admin().api, onDisconnect: () {}),
          ),
        ),
      );
      await settle(tester);
      Future<void> picture(String of) async {
        final dir = Platform.environment['SHOTS_DIR'];
        if (dir == null) return;
        await tester.runAsync(() async {
          final box = shot.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final data = await (await box.toImage(pixelRatio: 1.5)).toByteData(format: ui.ImageByteFormat.png);
          File('$dir/ws-$of-$name.png').writeAsBytesSync(data!.buffer.asUint8List());
        });
      }

      expect(find.byKey(const ValueKey('workspace-notice')), findsOneWidget);
      expect(find.byKey(const ValueKey('view:list')), findsOneWidget);
      expect(find.byKey(const ValueKey('view:org')), findsNothing);
      await picture('team');
      await goTo(tester, AppIcons.book);
      expect(find.byKey(const ValueKey('view:notes')), findsOneWidget);
      expect(find.byKey(const ValueKey('view:skills')), findsNothing);
      await goTo(tester, AppIcons.gear);
      expect(find.text(strings.t('personal.title')), findsWidgets);
      expect(find.text(strings.t('place.guardrails')), findsNothing);
      await picture('settings');
      await tester.pumpWidget(const SizedBox());
    });
  }
}
