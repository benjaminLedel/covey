import 'package:flutter/material.dart';

import '../i18n.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'kit.dart';
import 'targets_bits.dart';

/// GitHub through a GitHub App. Connecting and creating one leave for
/// github.com and come back to a browser that has to hold covey's flow cookie,
/// so they happen on the web; the state and disconnecting are here.
class GitHubAppPanel extends StatefulWidget {
  const GitHubAppPanel(this.admin, {super.key, required this.onChanged});

  final Admin admin;
  final Future<void> Function() onChanged;

  @override
  State<GitHubAppPanel> createState() => _GitHubAppPanelState();
}

class _GitHubAppPanelState extends State<GitHubAppPanel> with AdminReads {
  Map<String, dynamic>? _status;

  @override
  Future<void> read() async => _status = obj(await widget.admin.api.get('/integrations/github'));

  /// The web's page of the connected systems.
  Uri get _web => widget.admin.api.base.replace(path: '${widget.admin.api.base.path}/targets');

  Future<void> _disconnect() async {
    final yes = await confirmDanger(
      context,
      title: context.t('targets.githubApp.disconnect'),
      text: context.t('targets.githubApp.title'),
      yes: context.t('targets.githubApp.disconnect'),
    );
    if (!yes || !mounted) return;
    if (await run(() => widget.admin.api.delete('/integrations/github'))) await widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final s = _status;
    if (s == null) return error == null ? const SizedBox.shrink() : SheetError(error!);
    final connection = obj(s['connection']);
    final installed = flag(s['installed']);
    final canEdit = widget.admin.me.isSecurity;
    final waiting = !installed && str(connection['source']) == 'own';
    return SheetCard(
      title: context.t('targets.githubApp.title'),
      children: [
        SheetHint(context.t('targets.githubApp.desc')),
        const SizedBox(height: 8),
        if (installed && connection.isNotEmpty)
          StateWord(
            context.t(
              'targets.githubApp.connected',
              args: {'bot': str(s['bot_login']), 'account': str(connection['account_login'])},
            ),
            tone: context.colors.textSuccess,
          ),
        if (waiting) SheetHint(context.t('targets.githubApp.notInstalled', args: {'app': str(connection['app_slug'])})),
        if (installed) SheetHint(context.t('targets.githubApp.routingHint')),
        if (!installed && !flag(s['can_create'])) SheetError(context.t('targets.githubApp.noSite')),
        if (str(s['error']).isNotEmpty) SheetError(str(s['error'])),
        if (error != null) SheetError(error!),
        if (canEdit && installed)
          SheetLink(
            key: const ValueKey('github-disconnect'),
            label: context.t('targets.githubApp.disconnect'),
            danger: true,
            quiet: true,
            onTap: busy ? null : _disconnect,
          ),
        if (canEdit && !installed && flag(s['can_create'])) ...[
          SheetHint(context.t('mobile.targetsInBrowser')),
          Wrap(
            spacing: 20,
            children: [
              SheetLink(
                key: const ValueKey('github-browser'),
                label: context.t('mobile.targetsOpenBrowser'),
                quiet: true,
                onTap: () => openOrSay(context, _web),
              ),
              // Coming back from the browser, the state is read anew.
              SheetLink(
                key: const ValueKey('github-refresh'),
                label: context.t('targets.wizard.probeBtn'),
                quiet: true,
                onTap: busy
                    ? null
                    : () async {
                        await reload();
                        await widget.onChanged();
                      },
              ),
            ],
          ),
        ],
        if (!installed) SheetHint(context.t('targets.githubApp.orToken')),
      ],
    );
  }
}
