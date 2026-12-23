import 'package:flutter/material.dart';

import '../api.dart';
import '../i18n.dart';
import '../icons.dart';
import '../models.dart';
import '../theme.dart';
import '../ui.dart';
import 'audit.dart';
import 'costs.dart';
import 'egress.dart';
import 'guardrails.dart';
import 'infrastructure.dart';
import 'kit.dart';
import 'members.dart';
import 'org.dart';
import 'organisation.dart';
import 'platform.dart';
import 'requests.dart';
import 'secrets.dart';
import 'skills.dart';
import 'targets.dart';
import 'templates.dart';
import 'voices.dart';
import 'workflows.dart';

/// The places of the administration (#884), in the web's order and groups.
enum AdminArea {
  workflows('nav.workflows', AppIcons.flow),
  org('nav.org', AppIcons.team),
  costs('nav.costs', AppIcons.chart),
  targets('nav.targets', AppIcons.link),
  secrets('nav.secrets', AppIcons.key),
  skills('nav.skills', AppIcons.book),
  voices('nav.voices', AppIcons.voice),
  templates('nav.templates', AppIcons.layers),
  guardrails('nav.guardrails', AppIcons.shield),
  egress('nav.egress', AppIcons.globe),
  audit('nav.audit', AppIcons.log),
  requests('nav.requests', AppIcons.traffic),
  members('nav.members', AppIcons.person),
  organisation('nav.administration', AppIcons.gear),
  infrastructure('nav.infrastructure', AppIcons.server),
  platform('nav.platform', AppIcons.box);

  const AdminArea(this.label, this.icon);

  final String label;
  final AppIcon icon;

  /// Who sees the place: the web's conditions. The server checks either way.
  bool openTo(Me me) => switch (this) {
    audit => const {'org_admin', 'security', 'auditor'}.contains(me.role),
    requests => me.isSecurity,
    members || organisation => me.isOrgAdmin,
    platform => me.systemAdmin,
    _ => true,
  };

  Widget page(Admin a) => switch (this) {
    workflows => WorkflowsPage(a),
    org => OrgPage(a),
    costs => CostsPage(a),
    targets => TargetsPage(a),
    secrets => SecretsPage(a),
    skills => SkillsPage(a),
    voices => VoicesPage(a),
    templates => TemplatesPage(a),
    guardrails => GuardrailsPage(a),
    egress => EgressPage(a),
    audit => AuditPage(a),
    requests => RequestsPage(a),
    members => MembersPage(a),
    organisation => OrganisationPage(a),
    infrastructure => InfrastructurePage(a),
    platform => PlatformPage(a),
  };
}

const _groups = <(String?, List<AdminArea>)>[
  (null, [AdminArea.workflows, AdminArea.org, AdminArea.costs]),
  ('nav.setup', [AdminArea.targets, AdminArea.secrets, AdminArea.skills, AdminArea.voices, AdminArea.templates]),
  ('nav.control', [AdminArea.guardrails, AdminArea.egress, AdminArea.audit, AdminArea.requests]),
  (
    'nav.administrationSection',
    [AdminArea.members, AdminArea.organisation, AdminArea.infrastructure, AdminArea.platform],
  ),
];

/// The administration as a space: the list of its places. What is chosen
/// stands beside it, or over it where the window has no room.
class AdminSpace extends StatelessWidget {
  const AdminSpace({
    super.key,
    required this.api,
    required this.me,
    required this.onOpen,
    this.open,
    this.actions = const [],
    this.bottomClearance = capsuleClearance,
    this.compact = false,
  });

  final CoveyApi api;
  final Me me;
  final ValueChanged<AdminArea> onOpen;

  /// The place that stands beside the list, marked in it.
  final AdminArea? open;
  final List<Widget> actions;
  final double bottomClearance;
  final bool compact;

  @override
  Widget build(BuildContext context) => SpaceScroll(
    title: context.t('team.verwaltung'),
    actions: actions,
    bottomClearance: bottomClearance,
    compact: compact,
    slivers: [
      SliverList.list(
        children: [
          for (final (title, areas) in _groups)
            if (areas.any((a) => a.openTo(me))) ...[
              if (title != null) SectionTitle(context.t(title)) else const SizedBox(height: 14),
              InsetGroup(
                dividerIndent: 58,
                children: [
                  for (final a in areas)
                    if (a.openTo(me)) _AreaRow(area: a, open: a == open, onTap: () => onOpen(a)),
                ],
              ),
            ],
        ],
      ),
    ],
  );
}

class _AreaRow extends StatelessWidget {
  const _AreaRow({required this.area, required this.open, required this.onTap});

  final AdminArea area;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: open,
    child: ColoredBox(
      color: open ? context.colors.fill2 : Colors.transparent,
      child: InkWell(
        key: ValueKey('area:${area.name}'),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Row(
              children: [
                SizedBox(width: 30, child: Icon(area.icon.of(context), size: 21, color: context.colors.textSecondary)),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    context.t(area.label),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.type.bodyLarge?.copyWith(
                      color: context.colors.textPrimary,
                      fontWeight: open ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
