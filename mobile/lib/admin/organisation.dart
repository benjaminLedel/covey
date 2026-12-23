import 'package:flutter/material.dart';

import '../i18n.dart';
import '../screens/agent_parts.dart';
import 'kit.dart';
import 'members.dart';
import 'members_parts.dart';
import 'organisation_diagnostics.dart';
import 'organisation_profile.dart';
import 'organisation_sso.dart';

enum OrganisationTab { profile, members, signIn, usage, diagnostics }

/// The administration of the organisation one is working in.
class OrganisationPage extends StatefulWidget {
  const OrganisationPage(this.admin, {super.key, this.only});

  /// One of its parts as a page of its own (#886): the sign-in and the
  /// diagnostics are places among the technical ones.
  final OrganisationTab? only;

  final Admin admin;

  @override
  State<OrganisationPage> createState() => _OrganisationPageState();
}

class _OrganisationPageState extends State<OrganisationPage> {
  late OrganisationTab _tab = widget.only ?? OrganisationTab.profile;
  int _generation = 0;
  String _name = '';

  @override
  void initState() {
    super.initState();
    _readName();
  }

  Future<void> _readName() async {
    final org = object(await optional(() => widget.admin.api.get('/org')));
    if (mounted) setState(() => _name = str(org['name']));
  }

  @override
  Widget build(BuildContext context) {
    final admin = widget.admin;
    return AdminPage(
      title: context.t(switch (widget.only) {
        OrganisationTab.signIn => 'place.signIn',
        OrganisationTab.diagnostics => 'place.diagnostics',
        _ => 'place.settings',
      }),
      intro: _name.isEmpty ? context.t('administration.subtitle') : _name,
      onRefresh: () async {
        setState(() => _generation++);
        await _readName();
      },
      // One child, so a form scrolled out of sight keeps what was typed.
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 6),
            if (widget.only == null)
              CapsuleTabs<OrganisationTab>(
                name: 'organisation',
                tabs: [
                  (OrganisationTab.profile, context.t('administration.tabProfile')),
                  (OrganisationTab.usage, context.t('administration.tabUsage')),
                ],
                selected: _tab,
                onSelect: (t) => setState(() => _tab = t),
              ),
            KeyedSubtree(
              key: ValueKey((_tab, _generation)),
              child: switch (_tab) {
                OrganisationTab.profile => OrganisationProfile(admin),
                OrganisationTab.members => MembersList(admin),
                OrganisationTab.signIn => SsoSettings(admin),
                OrganisationTab.usage => OrganisationUsage(admin),
                OrganisationTab.diagnostics => Diagnostics(admin),
              },
            ),
          ],
        ),
      ],
    );
  }
}
