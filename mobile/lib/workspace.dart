import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'api.dart';
import 'i18n.dart';
import 'theme.dart';

/// What a personal workspace (#948) may use, and who has looked into it
/// (GET /me/workspace).
class Workspace {
  Workspace.fromJson(Map<String, dynamic> j)
    : open = j['open'] as bool? ?? false,
      full = j['full'] as bool? ?? false,
      connected = j['connected'] as bool? ?? false,
      limitUsd = (j['limit_usd'] as num? ?? 0).toDouble(),
      spentUsd = (j['spent_usd'] as num? ?? 0).toDouble(),
      renewsAt = DateTime.tryParse(j['renews_at'] as String? ?? ''),
      maxAgents = j['max_agents'] as int? ?? 0,
      upgrade = j['upgrade'] as bool? ?? false,
      upgradeAt = DateTime.tryParse(j['upgrade_at'] as String? ?? '')?.toLocal(),
      looks = [
        for (final l in (j['inspections'] as List? ?? const []).cast<Map<String, dynamic>>())
          (
            reason: l['reason'] as String? ?? '',
            by: l['inspector'] as String? ?? '',
            at: DateTime.tryParse(l['created_at'] as String? ?? '')?.toLocal(),
          ),
      ];

  /// Whether its agents may work right now.
  final bool open;

  /// What all workspaces on the standard limit share is used up (#1002).
  final bool full;
  final bool connected;
  final double limitUsd;
  final double spentUsd;
  final DateTime? renewsAt;
  final int maxAgents;

  /// Whether one can ask for more here (#1000), and since when a request is open.
  final bool upgrade;
  final DateTime? upgradeAt;
  final List<({String reason, String by, DateTime? at})> looks;

  /// How much of the month's amount is used, in whole percent: 100 only once
  /// nothing is left, and 1 as soon as anything is used.
  int get usedPercent => limitUsd <= 0 || spentUsd <= 0
      ? 0
      : spentUsd >= limitUsd
      ? 100
      : (spentUsd / limitUsd * 100).round().clamp(1, 99);

  /// The share used and when it starts again, or why there is none. Never an
  /// amount of money.
  String usage(BuildContext context) => connected && limitUsd > 0
      ? context.t('personal.spent', args: {'percent': usedPercent, 'date': renews(context)})
      : waits(context);

  /// The day the amount starts again, in the reader's words.
  String renews(BuildContext context) =>
      renewsAt == null ? '' : DateFormat.MMMMd(Strings.of(context).language).format(renewsAt!.toLocal());

  /// Why nothing happens; empty while the agents may work.
  String waits(BuildContext context) => open
      ? ''
      : connected && limitUsd > 0
      ? full
            ? context.t('personal.allUsedUp', args: {'date': renews(context)})
            : context.t('personal.usedUp', args: {'date': renews(context)})
      : connected
      ? context.t('personal.notOpen')
      : context.t('personal.notConnected');
}

extension WorkspaceApi on CoveyApi {
  Future<Workspace> workspace() async => Workspace.fromJson(await get('/me/workspace') as Map<String, dynamic>);
}

/// Says in a workspace that its agents wait because nothing may be spent.
/// Stands there only while that is so.
class WorkspaceNotice extends StatefulWidget {
  const WorkspaceNotice({super.key, required this.api});

  final CoveyApi api;

  @override
  State<WorkspaceNotice> createState() => _WorkspaceNoticeState();
}

class _WorkspaceNoticeState extends State<WorkspaceNotice> {
  Workspace? _space;
  Timer? _again;
  late final AppLifecycleListener _back;

  @override
  void initState() {
    super.initState();
    _back = AppLifecycleListener(onResume: _load);
    _again = Timer.periodic(const Duration(minutes: 1), (_) => _load());
    unawaited(_load());
  }

  @override
  void dispose() {
    _again?.cancel();
    _back.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final space = await widget.api.workspace();
      if (mounted) setState(() => _space = space);
    } on ApiException {
      // What was known stands.
    }
  }

  @override
  Widget build(BuildContext context) {
    final words = _space?.waits(context) ?? '';
    if (words.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Semantics(
        liveRegion: true,
        child: Container(
          key: const ValueKey('workspace-notice'),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
          decoration: BoxDecoration(color: context.colors.surface2, borderRadius: BorderRadius.circular(14)),
          child: Text(words, style: context.type.bodyMedium?.copyWith(color: context.colors.textPrimary)),
        ),
      ),
    );
  }
}
