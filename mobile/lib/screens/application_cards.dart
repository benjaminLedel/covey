import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../face.dart';
import '../i18n.dart';
import '../models.dart';
import '../theme.dart';

// Applications in the app (#792): a draft waiting to be hired, as a card in
// the approvals space with what the web's hire dialog shows — job title,
// department, the accesses it asks for, the budget — and whether those
// accesses would work today. The decisions go through the server's
// applications routes, which hire through the single route's own path.

/// The roles that may hire (internal/httpapi/server.go: manage);
/// `platform_admin` is the old name of `org_admin`.
const _hiringRoles = {'org_admin', 'platform_admin', 'agent_owner'};

bool mayHire(Me? me) => me != null && _hiringRoles.contains(me.role);

/// What became of an application in this session: hired, rejected, or the
/// server's reason for refusing.
class ApplicationOutcome {
  const ApplicationOutcome.hired() : ok = true, rejected = false, error = '';
  const ApplicationOutcome.rejected() : ok = true, rejected = true, error = '';
  const ApplicationOutcome.failed(this.error) : ok = false, rejected = false;

  final bool ok;
  final bool rejected;
  final String error;
}

/// One application. In selection mode the actions give way to a checkbox;
/// a draft that is not ready cannot be ticked and says why.
class ApplicationCard extends StatelessWidget {
  const ApplicationCard({
    super.key,
    required this.application,
    this.selecting = false,
    this.selected = false,
    this.busy = false,
    this.outcome,
    this.onSelected,
    this.onHire,
    this.onReject,
  });

  final Application application;
  final bool selecting;
  final bool selected;
  final bool busy;
  final ApplicationOutcome? outcome;
  final ValueChanged<bool>? onSelected;
  final VoidCallback? onHire;
  final VoidCallback? onReject;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final a = application;
    final done = outcome != null && outcome!.ok;
    final subtitle = [if (a.jobTitle.isNotEmpty) a.jobTitle, if (a.department.isNotEmpty) a.department].join(' · ');
    final budget = a.budgetUsd > 0
        ? NumberFormat.simpleCurrency(name: 'USD', locale: Strings.of(context).language).format(a.budgetUsd)
        : context.t('hire.noBudget');
    final accesses = a.accesses
        .map((x) => x.scopes.isEmpty ? _label(x) : '${_label(x)} (${x.scopes.join(', ')})')
        .join(' · ');
    final selectable = a.ready && !done;
    return AnimatedOpacity(
      duration: const Duration(milliseconds: 200),
      opacity: done ? 0.6 : 1,
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        decoration: BoxDecoration(color: c.surface2, borderRadius: BorderRadius.circular(18)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (selecting)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: Checkbox(
                        value: selected && selectable,
                        onChanged: selectable && !busy ? (v) => onSelected?.call(v ?? false) : null,
                        semanticLabel: context.t('dashboard.selectApplication', args: {'name': a.displayName}),
                      ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.only(right: 12, top: 2),
                  child: Face(slug: a.slug, state: FaceState.sleeping, size: 36),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(a.displayName, style: context.type.titleMedium),
                      if (subtitle.isNotEmpty)
                        Text(subtitle, style: context.type.bodyMedium?.copyWith(color: c.textSecondary)),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            _Line(label: context.t('hire.systems'), value: accesses.isEmpty ? context.t('hire.noSystems') : accesses),
            _Line(label: context.t('hire.budget'), value: budget),
            if (a.draftedBy.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  context.t('mobile.bewerbungVon', args: {'name': a.draftedBy}),
                  style: context.type.labelSmall?.copyWith(color: c.textMuted),
                ),
              ),
            const SizedBox(height: 8),
            _Readiness(application: a),
            if (outcome != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: outcome!.ok
                    ? Row(
                        children: [
                          Icon(Icons.check_rounded, size: 18, color: c.textAccent),
                          const SizedBox(width: 6),
                          Text(
                            context.t(outcome!.rejected ? 'mobile.bewerbungAbgelehnt' : 'mobile.bewerbungEingestellt'),
                            style: context.type.bodyMedium,
                          ),
                        ],
                      )
                    : Text(outcome!.error, style: context.type.bodySmall?.copyWith(color: c.textDanger)),
              ),
            if (!selecting && !done)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Row(
                  children: [
                    Expanded(
                      child: FilledButton(
                        style: FilledButton.styleFrom(minimumSize: const Size(44, 40), shape: const StadiumBorder()),
                        onPressed: busy || !a.ready ? null : onHire,
                        child: Text(context.t('hire.action')),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(minimumSize: const Size(44, 40), shape: const StadiumBorder()),
                        onPressed: busy ? null : onReject,
                        child: Text(context.t('dashboard.reject')),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  static String _label(ApplicationAccess x) => x.label.isNotEmpty ? x.label : x.system;
}

/// Whether the accesses work today, in words: ready, or what is missing.
class _Readiness extends StatelessWidget {
  const _Readiness({required this.application});

  final Application application;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final a = application;
    if (a.ready) {
      return Text(context.t('mobile.bewerbungBereit'), style: context.type.labelMedium?.copyWith(color: c.textSuccess));
    }
    final style = context.type.labelMedium?.copyWith(color: c.textDanger);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (a.missingSecrets.isNotEmpty)
          Text(context.t('mobile.bewerbungFehlt', args: {'names': a.missingSecrets.join(', ')}), style: style),
        if (a.unavailable.isNotEmpty)
          Text(context.t('mobile.bewerbungNichtAktiv', args: {'names': a.unavailable.join(', ')}), style: style),
        if (a.missingSecrets.isEmpty && a.unavailable.isEmpty)
          Text(context.t('mobile.bewerbungNichtAuswaehlbar'), style: style),
      ],
    );
  }
}

class _Line extends StatelessWidget {
  const _Line({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 2),
    child: Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '$label: ',
            style: TextStyle(color: context.colors.textMuted),
          ),
          TextSpan(text: value),
        ],
      ),
      style: context.type.bodySmall,
    ),
  );
}
