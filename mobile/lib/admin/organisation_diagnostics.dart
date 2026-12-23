import 'package:flutter/material.dart';

import '../i18n.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import '../format.dart';
import 'kit.dart';
import 'members_parts.dart';

/// What the organisation uses: people, agents, and what they cost.
class OrganisationUsage extends StatelessWidget {
  const OrganisationUsage(this.admin, {super.key});

  final Admin admin;

  @override
  Widget build(BuildContext context) => Loaded<({List<Map<String, dynamic>> agents, Object? users, Object? cost})>(
    read: () async => (
      agents: rows(await admin.api.get('/agents')),
      users: await optional(() => admin.api.get('/users')),
      cost: await optional(() => admin.api.get('/cost/org?days=30')),
    ),
    builder: (context, d, _) {
      // "Not sleeping" is busy; a stopped agent consumes nothing.
      final busy = d.agents.where((a) => a['status'] != 'sleeping' && a['status'] != 'killed').length;
      final cost = object(d.cost)['total_usd'];
      return SheetCard(
        title: context.t('administration.tabUsage'),
        children: [
          SheetHint(context.t('administration.usageDesc')),
          SheetRows([
            for (final (label, value) in [
              (context.t('administration.members'), d.users == null ? '–' : '${rows(d.users).length}'),
              (context.t('administration.agents'), '${d.agents.length}'),
              (context.t('administration.agentsActive'), '$busy'),
              (
                context.t('administration.cost30d'),
                cost is num ? fmtUsd(cost.toDouble(), Strings.of(context).language) : '–',
              ),
            ])
              SheetLine(
                title: label,
                trailing: Text(value, style: context.type.titleMedium),
              ),
          ]),
        ],
      );
    },
  );
}

/// What a restart would run into, and which agent configurations need catching
/// up after an upgrade.
class Diagnostics extends StatelessWidget {
  const Diagnostics(this.admin, {super.key});

  final Admin admin;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(padding: const EdgeInsets.only(top: 10), child: SheetHint(context.t('diagnostics.intro'))),
      // The doctor reads the whole installation, so only its administrators.
      if (admin.me.systemAdmin)
        Loaded<Map<String, dynamic>>(
          read: () async => object(await admin.api.get('/platform/doctor')),
          builder: (context, report, reload) => _Doctor(admin: admin, report: report, reload: reload),
        ),
      Loaded<List<Map<String, dynamic>>>(
        read: () async => rows(await admin.api.get('/platform/lint')),
        builder: (context, agents, _) => SheetCard(
          title: context.t('diagnostics.lintTitle'),
          children: [
            SheetHint(context.t('diagnostics.lintHint')),
            if (agents.isEmpty) SheetHint(context.t('diagnostics.lintClean')),
            SheetRows([
              for (final a in agents)
                SheetLine(
                  title: str(a['slug']),
                  below: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final f in rows(a['findings']))
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                str(f['rule']),
                                style: context.type.bodySmall?.copyWith(
                                  fontFamily: 'Menlo',
                                  color: f['severity'] == 'warn' ? context.colors.textDanger : context.colors.textMuted,
                                ),
                              ),
                              Text(str(f['message']), style: context.type.bodySmall),
                              if (str(f['hint']).isNotEmpty) SheetHint('→ ${str(f['hint'])}'),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
            ]),
          ],
        ),
      ),
    ],
  );
}

class _Doctor extends StatefulWidget {
  const _Doctor({required this.admin, required this.report, required this.reload});

  final Admin admin;
  final Map<String, dynamic> report;
  final Future<void> Function() reload;

  @override
  State<_Doctor> createState() => _DoctorState();
}

class _DoctorState extends State<_Doctor> with Acting {
  Future<void> _confirm(bool confirmed) async {
    final ok = await act(() => widget.admin.api.post('/platform/doctor/home-store-backup', {'confirmed': confirmed}));
    if (ok) await widget.reload();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final blocking = numOf(widget.report['blocking']).toInt();
    return SheetCard(
      title: context.t('diagnostics.stateTitle'),
      children: [
        SheetHint(context.t('diagnostics.stateHint')),
        if (blocking > 0) SheetError(context.t('diagnostics.blocking', count: blocking)),
        SheetRows([
          for (final f in rows(widget.report['findings']))
            SheetLine(
              leading: Semantics(
                label: f['blocking'] == true
                    ? context.t('diagnostics.markBlocking')
                    : f['ok'] == true
                    ? context.t('diagnostics.markOk')
                    : context.t('diagnostics.markNote'),
                child: Dot(
                  f['blocking'] == true
                      ? c.textDanger
                      : f['ok'] == true
                      ? c.textSuccess
                      : c.textSecondary,
                ),
              ),
              title: str(f['what']),
              small: [str(f['detail']), if (str(f['remedy']).isNotEmpty) '→ ${str(f['remedy'])}'].join('\n'),
              // The one finding the platform cannot settle by itself.
              below: f['what'] != 'home store'
                  ? null
                  : Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: MainButton(
                        quiet: true,
                        label: f['ok'] == true
                            ? context.t('diagnostics.backupWithdraw')
                            : context.t('diagnostics.backupConfirm'),
                        onPressed: busy ? null : () => _confirm(f['ok'] != true),
                      ),
                    ),
            ),
        ]),
        failureLine,
      ],
    );
  }
}
