import 'package:flutter/material.dart';

import '../api.dart';
import '../i18n.dart';
import '../icons.dart';
import '../level.dart';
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
import 'organisation.dart';
import 'platform.dart';
import 'requests.dart';
import 'secrets.dart';
import 'targets.dart';
import 'templates.dart';
import 'voices.dart';
import 'workspace.dart';

/// The places of the administration (#884), with the level of detail from
/// which they are shown (#886). Workflows, skills and the org chart are not
/// among them: they stand with the tasks, the knowledge and the team.
enum AdminArea {
  workspace('personal.title', AppIcons.person),
  guardrails('place.guardrails', AppIcons.shield),
  egress('nav.egress', AppIcons.globe, Level.tech),
  audit('nav.audit', AppIcons.log, Level.standard),
  targets('place.connections', AppIcons.link),
  secrets('nav.secrets', AppIcons.key, Level.standard),
  voices('nav.voices', AppIcons.voice),
  templates('nav.templates', AppIcons.layers),
  members('nav.members', AppIcons.person),
  costs('nav.costs', AppIcons.chart),
  organisation('place.settings', AppIcons.gear),
  infrastructure('place.machines', AppIcons.server, Level.tech),
  requests('nav.requests', AppIcons.traffic, Level.tech),
  signIn('place.signIn', AppIcons.lock, Level.tech),
  diagnostics('place.diagnostics', AppIcons.pulse, Level.tech),
  platform('nav.platform', AppIcons.box, Level.tech);

  const AdminArea(this.label, this.icon, [this.from = Level.simple]);

  final String label;
  final AppIcon icon;
  final Level from;

  /// Who sees the place: the web's conditions. The server checks either way.
  bool openTo(Me me) => switch (this) {
    workspace => me.personal,
    audit => const {'org_admin', 'security', 'auditor'}.contains(me.role),
    requests => me.isSecurity,
    members || organisation || signIn || diagnostics => me.isOrgAdmin,
    platform => me.systemAdmin,
    _ => true,
  };

  Widget page(Admin a) => switch (this) {
    workspace => WorkspacePage(a),
    costs => CostsPage(a),
    targets => TargetsPage(a),
    secrets => SecretsPage(a),
    voices => VoicesPage(a),
    templates => TemplatesPage(a),
    guardrails => GuardrailsPage(a),
    egress => EgressPage(a),
    audit => AuditPage(a),
    requests => RequestsPage(a),
    members => MembersPage(a),
    organisation => OrganisationPage(a),
    signIn => OrganisationPage(a, only: OrganisationTab.signIn),
    diagnostics => OrganisationPage(a, only: OrganisationTab.diagnostics),
    infrastructure => InfrastructurePage(a),
    platform => PlatformPage(a),
  };
}

const _groups = <(String, List<AdminArea>)>[
  ('place.gRules', [AdminArea.guardrails, AdminArea.egress, AdminArea.audit]),
  ('place.gTools', [AdminArea.targets, AdminArea.secrets, AdminArea.voices, AdminArea.templates]),
  ('place.gCompany', [AdminArea.members, AdminArea.costs, AdminArea.organisation]),
  ('place.gTechnology', [AdminArea.infrastructure, AdminArea.requests, AdminArea.signIn, AdminArea.diagnostics]),
  ('place.gInstallation', [AdminArea.platform]),
];

/// A personal workspace (#948) has two settings, and the operator's page where
/// the person runs the installation.
const _personal = <(String, List<AdminArea>)>[
  ('place.settings', [AdminArea.workspace, AdminArea.targets, AdminArea.secrets]),
  ('place.gInstallation', [AdminArea.platform]),
];

List<(String, List<AdminArea>)> _groupsOf(Me me) => me.personal ? _personal : _groups;

/// The groups as this seat sees them at [level], empty ones left out.
List<(String, List<AdminArea>)> adminGroups(Me me, Level level) => [
  for (final (title, areas) in _groupsOf(me))
    if (areas.where((a) => a.openTo(me) && level.atLeast(a.from)).toList() case final shown when shown.isNotEmpty)
      (title, shown),
];

/// Whether a more detailed level would show this seat more places.
bool _hides(Me me, Level level) => _groupsOf(me).any((g) => g.$2.any((a) => a.openTo(me) && !level.atLeast(a.from)));

/// The administration unfolded in the sidebar (#886), under its own entry:
/// quiet group names and indented rows.
class AdminNav extends StatelessWidget {
  const AdminNav({super.key, required this.me, required this.open, required this.onOpen});

  final Me me;
  final AdminArea? open;
  final ValueChanged<AdminArea> onOpen;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Level>(
    valueListenable: LevelPref.level,
    builder: (context, level, _) {
      final c = context.colors;
      return ListView(
        padding: const EdgeInsets.fromLTRB(32, 0, 10, 12),
        children: [
          for (final (title, areas) in adminGroups(me, level)) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(11, 12, 8, 4),
              child: Text(
                context.t(title),
                style: context.type.labelMedium?.copyWith(color: c.textMuted, fontWeight: FontWeight.w600),
              ),
            ),
            for (final a in areas)
              Semantics(
                button: true,
                selected: a == open,
                child: Material(
                  color: a == open ? c.fill2 : Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                  child: InkWell(
                    key: ValueKey('area:${a.name}'),
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => onOpen(a),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 38),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 11),
                        child: Row(
                          children: [
                            Icon(a.icon.of(context), size: 18, color: a == open ? c.textPrimary : c.textMuted),
                            const SizedBox(width: 11),
                            Expanded(
                              child: Text(
                                context.t(a.label),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: context.type.bodyMedium?.copyWith(
                                  color: a == open ? c.textPrimary : c.textSecondary,
                                  fontWeight: a == open ? FontWeight.w600 : FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
          if (_hides(me, level))
            Padding(
              padding: const EdgeInsets.fromLTRB(11, 14, 8, 0),
              child: Text(context.t('place.moreAreas'), style: context.type.bodySmall?.copyWith(color: c.textMuted)),
            ),
        ],
      );
    },
  );
}

/// The administration as a space: the list of its places. What is chosen
/// stands beside it, or over it where the window has no room.
class AdminSpace extends StatelessWidget {
  const AdminSpace({
    super.key,
    required this.api,
    required this.me,
    required this.onOpen,
    this.open,
    this.head,
    this.actions = const [],
    this.bottomClearance = capsuleClearance,
    this.compact = false,
  });

  final CoveyApi api;
  final Me me;
  final ValueChanged<AdminArea> onOpen;

  /// The place that stands beside the list, marked in it.
  final AdminArea? open;

  /// The person, above the groups, where no sidebar has them at its foot.
  final Widget? head;
  final List<Widget> actions;
  final double bottomClearance;
  final bool compact;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Level>(
    valueListenable: LevelPref.level,
    builder: (context, level, _) => _build(context, level),
  );

  Widget _build(BuildContext context, Level level) => SpaceScroll(
    title: context.t(me.personal ? 'place.settings' : 'team.verwaltung'),
    actions: actions,
    bottomClearance: bottomClearance,
    compact: compact,
    slivers: [
      SliverList.list(
        children: [
          if (head case final head?)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: InsetGroup(
                children: [Padding(padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6), child: head)],
              ),
            ),
          for (final (title, areas) in adminGroups(me, level)) ...[
            SectionTitle(context.t(title)),
            InsetGroup(
              dividerIndent: 58,
              children: [for (final a in areas) _AreaRow(area: a, open: a == open, onTap: () => onOpen(a))],
            ),
          ],
          if (_hides(me, level)) EmptyNote(context.t('place.moreAreas')),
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
