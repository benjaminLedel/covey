// A person's own Google and Microsoft accounts (#985): the card on the own
// page, the dialog, and the operator's settings.
import 'package:covey_mobile/admin/kit.dart';
import 'package:covey_mobile/admin/members_connections.dart';
import 'package:covey_mobile/admin/platform_settings.dart';
import 'package:covey_mobile/admin/targets_bits.dart';
import 'package:covey_mobile/api_connections.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/screens/account_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'admin_members_support.dart';

Map<String, Object?> _google({bool ended = false}) => {
  'provider': 'google',
  'email': 'ada@example.org',
  'capabilities': ['mail:read', 'mail:write', 'calendar:read'],
  'ended': ended,
  'agents': [
    {'id': 'a1', 'name': 'Mira', 'org': 'North', 'org_id': 'o1'},
    {'id': 'x9', 'name': 'Juno', 'org': 'South', 'org_id': 'o2'},
  ],
};

Instance _instance(List<Object?> connections, {List<String> offered = const ['google', 'microsoft']}) => Instance(
  {
    '/me/connections': {
      'offered': offered,
      'connections': connections,
      'callback': 'https://covey.example.org/api/connect/callback',
    },
    '/agents': [
      {'id': 'a1', 'slug': 'mira', 'display_name': 'Mira'},
      {'id': 'a2', 'slug': 'theo', 'display_name': 'Theo'},
    ],
  },
  answers: const {
    'POST /me/connections/google': {'url': 'https://accounts.example/x'},
    'DELETE /me/connections/google': {'ended': false},
  },
);

Widget _page(Admin admin) => Scaffold(
  body: ListView(children: [ConnectionsCard(admin: admin)]),
);

void main() {
  late List<Uri> opened;
  setUp(() {
    opened = [];
    final before = openBrowser;
    openBrowser = (uri) async {
      opened.add(uri);
      return true;
    };
    addTearDown(() => openBrowser = before);
  });

  testWidgets('an account is connected in the browser, with what was chosen', (tester) async {
    final i = _instance(const []);
    await show(tester, _page(i.admin()));
    await tap(tester, find.byKey(const ValueKey('connect:google')));
    expect(find.text('Connect Google'), findsOneWidget);
    await tap(tester, find.byKey(const ValueKey('connect-go')));
    expect(i.bodyOf('POST /me/connections/google'), {
      'capabilities': ['mail:read', 'calendar:read'],
      'app': true,
    });
    expect(opened, [Uri.parse('https://accounts.example/x')]);
    expect(find.text('Connect Google'), findsNothing);

    // What came back from the browser is read again.
    i.reads['/me/connections'] = {
      'offered': ['google'],
      'connections': [_google()],
    };
    connectionsChanged.value++;
    await settle(tester);
    expect(find.text('Google · ada@example.org'), findsOneWidget);
    expect(find.text('Mail: Read and edit · Calendar: Read only'), findsOneWidget);
  });

  testWidgets('agents are allowed one by one, and it ends after a second tap', (tester) async {
    final i = _instance([_google()]);
    await show(tester, _page(i.admin()));
    await tap(tester, find.byKey(const ValueKey('share:google:a2')));
    // Shared in another organisation: seen here, and taken back from here.
    expect(find.text('Juno (South)'), findsOneWidget);
    await tap(tester, find.byKey(const ValueKey('share:google:x9')));
    await tap(tester, find.byKey(const ValueKey('disconnect:google')));
    expect(i.writes.map((w) => w.$1), [
      'PUT /me/connections/google/agents/a2',
      'DELETE /me/connections/google/agents/x9',
    ]);
    i.reads['/me/connections'] = {
      'offered': ['google'],
      'connections': <Object?>[],
    };
    await tap(tester, find.byKey(const ValueKey('disconnect:google')));
    expect(i.writes.last.$1, 'DELETE /me/connections/google');
    await tap(tester, find.text('Remove it there'));
    expect(opened.single.host, 'myaccount.google.com');
  });

  testWidgets('an ended sign-in says so, and nothing stands where nothing is offered', (tester) async {
    await show(tester, _page(_instance([_google(ended: true)]).admin()));
    expect(find.text('Sign in again'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await show(tester, _page(_instance(const [], offered: const []).admin()));
    expect(find.text('Google and Microsoft'), findsNothing);
  });

  testWidgets('an agent that asks only gets what is connected already', (tester) async {
    final i = _instance([_google()]);
    bool? shared;
    await show(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () async => shared = await showAccountDialog(
            context,
            api: i.admin().api,
            provider: 'google',
            agent: (id: 'a2', name: 'Theo'),
          ),
          child: const Text('ask'),
        ),
      ),
    );
    await tap(tester, find.text('ask'));
    await tap(tester, find.text('Share with Theo'));
    expect(i.writes.single.$1, 'PUT /me/connections/google/agents/a2');
    expect(shared, isTrue);
  });

  test('an entry says who may connect', () {
    final e = ThreadEntry.fromJson(const {'connect': 'google', 'connect_for': 'u1'});
    expect((e.connect, e.connectFor), ('google', 'u1'));
  });

  testWidgets('the operator registers covey, and a stored secret stays unseen', (tester) async {
    Map<String, Object?> s(String key, {String value = '', bool secret = false, bool set = false}) => {
      'key': key,
      'value': value,
      'default': '',
      'secret': secret,
      'set': set,
    };
    final i = _instance(const []);
    i.reads['/platform/settings'] = [
      s('site.name', value: 'covey'),
      s('connect.google_client_id'),
      s('connect.google_client_secret', secret: true),
      s('connect.microsoft_client_id', value: 'ms-client'),
      s('connect.microsoft_client_secret', secret: true, set: true),
      s('connect.microsoft_tenant', value: 'common'),
    ];
    await show(
      tester,
      Scaffold(body: ListView(children: [InstallationSettings(i.admin(system: true))])),
      size: const Size(700, 2400),
    );
    expect(find.text('https://covey.example.org/api/connect/callback'), findsOneWidget);
    expect(find.text('connect.google_client_id'), findsNothing, reason: 'no loose rows beside the card');
    Finder field(String key) => find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(TextField));
    await type(tester, field('connect.google_client_id'), ' my-client ');
    await type(tester, field('connect.google_client_secret'), 'hush-hush');
    await tap(tester, find.byKey(const ValueKey('save:connect.google_client_id')));
    expect(i.writes, hasLength(2));
    expect(i.bodyOf('PUT /platform/settings/connect.google_client_id'), {'value': 'my-client'});
    expect(i.bodyOf('PUT /platform/settings/connect.google_client_secret'), {'value': 'hush-hush'});
    expect(tester.widget<TextField>(field('connect.microsoft_client_secret')).obscureText, isTrue);
  });
}
