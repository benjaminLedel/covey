import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../format.dart';
import '../i18n.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import '../workspace.dart';
import 'kit.dart';
import 'members_parts.dart';

/// The one settings page of a personal workspace (#948): what it may use, how
/// many agents it has room for, where they work, and who has looked in.
class WorkspacePage extends StatefulWidget {
  const WorkspacePage(this.admin, {super.key});

  final Admin admin;

  @override
  State<WorkspacePage> createState() => _WorkspacePageState();
}

class _WorkspacePageState extends State<WorkspacePage> {
  int _generation = 0;

  @override
  Widget build(BuildContext context) => AdminPage(
    title: context.t('personal.title'),
    intro: context.t('personal.lead'),
    onRefresh: () async => setState(() => _generation++),
    children: [
      Loaded<(Workspace, int)>(
        key: ValueKey(_generation),
        read: () async => (await widget.admin.api.workspace(), (await widget.admin.api.agents()).length),
        builder: (context, data, _) {
          final (space, agents) = data;
          final lang = Strings.of(context).language;
          final share = space.limitUsd > 0 ? (space.spentUsd / space.limitUsd).clamp(0.0, 1.0) : 0.0;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SheetCard(
                title: context.t('personal.usage'),
                children: [
                  SheetHint(context.t('personal.usageText')),
                  const SizedBox(height: 10),
                  if (space.connected && space.limitUsd > 0) ...[
                    Semantics(
                      label: context.t('team.profil.anteil', args: {'n': (share * 100).round()}),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(99),
                        child: LinearProgressIndicator(
                          value: share,
                          minHeight: 8,
                          backgroundColor: context.colors.fill2,
                          valueColor: AlwaysStoppedAnimation(
                            share >= 0.8 ? context.colors.textWait : context.colors.textPrimary,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  Text(
                    space.connected && space.limitUsd > 0
                        ? context.t(
                            'personal.spent',
                            args: {
                              'spent': fmtUsd(space.spentUsd, lang),
                              'limit': fmtUsd(space.limitUsd, lang),
                              'date': space.renews(context),
                            },
                          )
                        : space.waits(context),
                    style: context.type.bodyMedium?.copyWith(color: context.colors.textPrimary),
                  ),
                ],
              ),
              SheetCard(
                title: context.t('nav.agents'),
                children: [
                  SheetHint(context.t('personal.agentsText')),
                  const SizedBox(height: 10),
                  Text(
                    context.t('personal.agentsCount', args: {'have': agents, 'max': space.maxAgents}),
                    style: context.type.bodyMedium?.copyWith(color: context.colors.textPrimary),
                  ),
                ],
              ),
              SheetCard(
                title: context.t('personal.looks'),
                children: [
                  SheetHint(context.t('personal.looksText')),
                  const SizedBox(height: 6),
                  if (space.looks.isEmpty)
                    SheetHint(context.t('personal.looksNone'))
                  else
                    SheetRows([
                      for (final l in space.looks)
                        SheetLine(
                          title: l.reason,
                          small: [
                            l.by,
                            if (l.at case final at?) DateFormat.yMMMd(lang).add_Hm().format(at),
                          ].join(' · '),
                        ),
                    ]),
                ],
              ),
            ],
          );
        },
      ),
    ],
  );
}
