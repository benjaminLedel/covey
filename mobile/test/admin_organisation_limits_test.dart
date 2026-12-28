import 'package:covey_mobile/admin/organisation.dart';
import 'package:covey_mobile/level.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'admin_members_support.dart';

// The settings of an organisation that narrow, delete or expose something.

Instance _instance({Map<String, Object?> org = const {}, Map<String, Object?> more = const {}}) => Instance({
  '/org': {
    'name': 'Example',
    'description': 'We make things',
    'platform_repo_system': 'gitlab',
    'platform_repo_project': '42',
    'platform_repo_can_file': true,
    ...org,
  },
  '/org/profile-fields': [
    {'id': 'f1', 'key': 'site', 'label': 'Location'},
  ],
  '/org/chat-triage': {'mode': 'off', 'available': false},
  '/org/access': {
    'model': 'open',
    'private_agents': 'member',
    'private_agent_max': 1,
    'private_agent_budget_usd': 10,
    'private_sharing': 'owner',
  },
  '/org/access/preview': {'changes': <Object>[]},
  '/org/recording-level': {'level': 'standard', 'retention_days': 30},
  '/build': {'source_system': 'github', 'source_project': 'example/covey'},
  '/targets': [
    {'name': 'gitlab', 'label': 'GitLab', 'enabled': true},
    {'name': 'jira', 'label': 'Jira', 'enabled': false},
  ],
  '/org/chart': {
    'agents': [
      {'id': 'd1', 'slug': 'covey-doctor', 'display_name': 'Doctor'},
    ],
  },
  '/agents/d1/systems': [
    {'name': 'gitlab', 'label': 'GitLab', 'enabled': true, 'access': true},
  ],
  ...more,
});

void main() {
  // Recording and the repository stand on the technical level.
  setUp(() => LevelPref.level.value = Level.tech);
  tearDown(() => LevelPref.level.value = Level.standard);

  Future<void> open(WidgetTester tester, Instance i) async {
    await tester.pumpWidget(const SizedBox());
    await show(tester, OrganisationPage(i.admin()), size: const Size(800, 9000));
  }

  Finder card(String title) =>
      find.ancestor(of: find.text(title), matching: find.byWidgetPredicate((w) => '${w.runtimeType}' == 'SheetCard'));
  Finder save(String title) => find.descendant(of: card(title), matching: find.text('Save'));

  testWidgets('how long a transcript is kept: a number, nothing below zero, and only a change', (tester) async {
    final i = _instance();
    await open(tester, i);
    bool can() =>
        tester
            .widget<ButtonStyleButton>(
              find.ancestor(
                of: save('Recording').last,
                matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
              ),
            )
            .onPressed !=
        null;
    final days = field('Keep the transcript (days)');
    expect(can(), isFalse);
    for (final wrong in ['-1', 'soon', '30']) {
      await type(tester, days, wrong);
      expect(can(), isFalse, reason: wrong);
    }
    await type(tester, days, '7');
    await tap(tester, save('Recording').last);
    expect(i.bodyOf('PATCH /org/recording-retention'), {'retention_days': 7});
  });

  testWidgets('a profile field is renamed; deleting it names what goes with it', (tester) async {
    final i = _instance();
    await open(tester, i);
    await tap(tester, find.byTooltip('Rename'));
    final name = find.descendant(of: card('Profile fields of your organization'), matching: find.byType(TextField));
    await type(tester, name.first, ' Office ');
    await tap(tester, find.byKey(const ValueKey('sheet-save')));
    expect(i.bodyOf('PATCH /org/profile-fields/f1'), {'label': 'Office'});
    i.writes.clear();
    await tap(
      tester,
      find.descendant(of: card('Profile fields of your organization'), matching: find.byTooltip('Delete')),
    );
    expect(find.textContaining('along with all entered values'), findsOneWidget);
    expect(i.writes, isEmpty);
    await tap(tester, find.byKey(const ValueKey('confirm-yes')));
    expect(i.writes.single.$1, 'DELETE /org/profile-fields/f1');
  });

  testWidgets('deciding between answer and task is not offered without a model', (tester) async {
    final i = _instance();
    await open(tester, i);
    expect(find.textContaining('Not available: the control plane has no model access'), findsOneWidget);
    final select = find.descendant(
      of: card('Answer or task'),
      matching: find.byWidgetPredicate((w) => w is DropdownButton<String>),
    );
    expect(tester.widget<DropdownButton<String>>(select.last).onChanged, isNull);
  });

  testWidgets('the repository says whether covey Doctor can use it', (tester) async {
    await open(tester, _instance());
    expect(find.textContaining('In effect: covey Doctor files there'), findsOneWidget);

    await open(tester, _instance(org: {'platform_repo_can_file': false}));
    expect(find.textContaining('Nothing is filed: no account is stored for gitlab'), findsOneWidget);

    Map<String, Object?> system(Map<String, Object?> s) => {
      '/agents/d1/systems': [
        {'name': 'gitlab', 'label': 'GitLab', ...s},
      ],
    };
    await open(tester, _instance(more: system({'enabled': true, 'access': false})));
    expect(find.textContaining('Filing yes, reading no'), findsOneWidget);

    await open(tester, _instance(more: system({'enabled': false})));
    expect(find.textContaining('GitLab is not enabled for this organization'), findsOneWidget);
  });

  testWidgets('the repository is switched off whole: no project stays behind', (tester) async {
    final i = _instance();
    await open(tester, i);
    final title = card('This platform\'s source');
    await tap(tester, find.descendant(of: title, matching: find.text('edit')));
    expect(find.text('Jira'), findsNothing, reason: 'it is not enabled');
    await choose(tester, find.descendant(of: title, matching: find.text('GitLab')).last, '— not at all —');
    await tap(tester, find.byKey(const ValueKey('sheet-save')));
    expect(i.bodyOf('PATCH /org/platform-repo'), {'system': '-', 'project': ''});
  });
}
