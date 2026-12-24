import 'package:flutter/material.dart';

import '../i18n.dart';
import '../screens/agent_parts.dart';
import 'kit.dart';
import 'platform_accounts.dart';
import 'platform_orgs.dart';
import 'platform_push.dart';
import 'platform_settings.dart';
import 'platform_waitlist.dart';
import 'platform_workspaces.dart';

enum PlatformTab { orgs, accounts, workspaces, settings, mail, push, waitlist }

/// The installation, not an organisation inside it: for its system admins.
class PlatformPage extends StatefulWidget {
  const PlatformPage(this.admin, {super.key});

  final Admin admin;

  @override
  State<PlatformPage> createState() => _PlatformPageState();
}

class _PlatformPageState extends State<PlatformPage> {
  PlatformTab _tab = PlatformTab.orgs;
  int _generation = 0;

  @override
  Widget build(BuildContext context) => AdminPage(
    title: context.t('platform.title'),
    intro: context.t('platform.subtitle'),
    onRefresh: () async => setState(() => _generation++),
    children: [
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 6),
          CapsuleTabs<PlatformTab>(
            name: 'platform',
            tabs: [
              (PlatformTab.orgs, context.t('platform.tabOrgs')),
              (PlatformTab.accounts, context.t('platform.tabAccounts')),
              (PlatformTab.workspaces, context.t('personal.tab')),
              (PlatformTab.settings, context.t('platform.tabSettings')),
              (PlatformTab.mail, context.t('platform.tabMail')),
              (PlatformTab.push, context.t('platform.tabPush')),
              (PlatformTab.waitlist, context.t('platform.tabWaitlist')),
            ],
            selected: _tab,
            onSelect: (t) => setState(() => _tab = t),
          ),
          KeyedSubtree(
            key: ValueKey((_tab, _generation)),
            child: switch (_tab) {
              PlatformTab.orgs => Organizations(widget.admin),
              PlatformTab.accounts => Accounts(widget.admin),
              PlatformTab.workspaces => Workspaces(widget.admin),
              PlatformTab.settings => InstallationSettings(widget.admin),
              PlatformTab.mail => MailSettings(widget.admin),
              PlatformTab.push => PushSettingsPanel(widget.admin),
              PlatformTab.waitlist => Waitlist(widget.admin),
            },
          ),
        ],
      ),
    ],
  );
}
