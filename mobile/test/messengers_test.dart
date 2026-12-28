// Writing with the agents from a messenger (#987): the card on the own page,
// the organisation's switch and the operator's bot.
import 'package:covey_mobile/admin/members_messengers.dart';
import 'package:covey_mobile/admin/platform_settings.dart';
import 'package:covey_mobile/admin/targets_bits.dart';
import 'package:covey_mobile/screens/agent_parts.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'admin_members_support.dart';

const _link = {'name': 'Ada', 'everything': true};

Map<String, Object?> _telegram({Object? link, bool available = true}) => {
  'channel': 'telegram',
  'available': available,
  'link': ?link,
};

Future<void> _show(WidgetTester tester, Widget card) async {
  await show(tester, Scaffold(body: ListView(children: [card])));
}

Future<void> _tap(WidgetTester tester, String key) async {
  await tester.ensureVisible(find.byKey(ValueKey(key)));
  await tester.tap(find.byKey(ValueKey(key)));
  await tester.pump(const Duration(milliseconds: 100));
}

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

  testWidgets('a messenger is linked in the browser, and the card notices', (tester) async {
    final reads = <String, Object?>{
      '/me/messengers': [_telegram()],
    };
    final on = Instance(reads);
    await _show(tester, MessengersCard(admin: on.admin()));
    expect(find.textContaining('is stored by Telegram'), findsOneWidget);
    expect(find.textContaining('connect in the browser'), findsOneWidget);
    await _tap(tester, 'link:telegram');
    // The app's key cannot make a link that would outlive it.
    expect(opened, [Uri.parse('https://c.example.org/profile')]);
    expect(on.writes, isEmpty);

    reads['/me/messengers'] = [_telegram(link: _link)];
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.text('Telegram: Ada'), findsOneWidget);
    final asked = on.asked.length;
    await tester.pump(const Duration(seconds: 10));
    expect(on.asked, hasLength(asked), reason: 'it stops looking once linked');
  });

  testWidgets('what is sent can be changed, and the link ended after asking', (tester) async {
    final on = Instance(
      {
        '/me/messengers': [_telegram(link: _link, available: false)],
      },
      answers: {
        'PATCH /me/messengers/telegram': [
          _telegram(link: const {'name': 'Ada', 'everything': false}),
        ],
        'DELETE /me/messengers/telegram': [_telegram()],
      },
    );
    await _show(tester, MessengersCard(admin: on.admin()));
    expect(find.textContaining('cannot reach an agent there'), findsOneWidget);
    await _tap(tester, 'everything:telegram');
    await tester.pumpAndSettle();
    expect(on.bodyOf('PATCH /me/messengers/telegram'), {'everything': false});
    await _tap(tester, 'link:telegram');
    expect(on.writes, hasLength(1));
    await _tap(tester, 'link:telegram');
    await tester.pumpAndSettle();
    expect(on.writes.last.$1, 'DELETE /me/messengers/telegram');
    expect(find.text('Connect'), findsOneWidget);
  });

  testWidgets('an instance without messengers shows no card', (tester) async {
    await _show(tester, MessengersCard(admin: Instance({}).admin()));
    expect(find.byType(SheetHint), findsNothing);
    await _show(tester, OrgMessengersCard(admin: Instance({}).admin()));
    expect(find.byType(SheetHint), findsNothing);
  });

  testWidgets('the organisation allows it, approvals only with it', (tester) async {
    final on = Instance(
      {
        '/org/messengers': {
          'channels': <String>[],
          'approvals': false,
          'offered': ['telegram'],
        },
      },
      answers: {
        'PUT /org/messengers': {
          'channels': ['telegram'],
          'approvals': false,
          'offered': ['telegram'],
        },
      },
    );
    await _show(tester, OrgMessengersCard(admin: on.admin()));
    await _tap(tester, 'messenger:approvals');
    expect(on.writes, isEmpty);
    await _tap(tester, 'allow:telegram');
    await tester.pumpAndSettle();
    expect(on.writes.single.$2, {
      'channels': ['telegram'],
      'approvals': false,
    });
    await _tap(tester, 'messenger:approvals');
    await tester.pumpAndSettle();
    expect(on.writes.last.$2, {
      'channels': ['telegram'],
      'approvals': true,
    });
  });

  testWidgets('a member sees the switch and cannot turn it', (tester) async {
    final on = Instance({
      '/org/messengers': {
        'channels': ['telegram'],
        'approvals': false,
        'offered': ['telegram'],
      },
    });
    await _show(tester, OrgMessengersCard(admin: on.admin(role: 'member')));
    await _tap(tester, 'allow:telegram');
    expect(on.writes, isEmpty);
  });

  testWidgets('the operator enters the token and sees which bot answers', (tester) async {
    final on = Instance({
      '/platform/settings': [
        {'key': 'messenger.telegram_token', 'secret': true, 'set': true},
      ],
      '/platform/messengers': {
        'telegram': {'bot': 'covey_test_bot', 'trouble': 'another program reads this bot'},
      },
    });
    await show(tester, Scaffold(body: SingleChildScrollView(child: InstallationSettings(on.admin(system: true)))));
    expect(find.text('Connected as @covey_test_bot'), findsOneWidget);
    expect(find.textContaining('another program reads this bot'), findsOneWidget);
    await tester.enterText(
      find.descendant(of: find.byKey(const ValueKey('messenger.telegram_token')), matching: find.byType(TextField)),
      ' 12345:abc ',
    );
    await tester.pump();
    await _tap(tester, 'save:messenger.telegram_token');
    await tester.pumpAndSettle();
    expect(on.bodyOf('PUT /platform/settings/messenger.telegram_token'), {'value': '12345:abc'});
    await tester.ensureVisible(find.text('Remove'));
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(on.writes.last.$2, {'value': ''});
  });
}
