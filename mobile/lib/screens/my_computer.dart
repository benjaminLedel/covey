import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../admin/members_parts.dart' show AdminSelect, AdminSwitch;
import '../api.dart';
import '../computer.dart';
import '../face.dart';
import '../i18n.dart';
import '../level.dart';
import '../live.dart';
import '../models.dart';
import '../theme.dart';
import '../ui.dart';
import 'agent_computer.dart';
import 'agent_parts.dart';

/// This computer as a place for agents (#905): whether it is connected, who
/// works here, one's other agents with the way to bring them, and on the
/// technical level what one agent may take of it.
class MyComputer extends StatefulWidget {
  const MyComputer({super.key, required this.api, required this.me});

  final CoveyApi api;
  final Me me;

  @override
  State<MyComputer> createState() => _MyComputerState();
}

class _MyComputerState extends State<MyComputer> {
  List<Agent>? _agents;
  String? _error;
  bool _busy = false;
  final _reads = Latest();
  late final StreamSubscription<void> _live;

  @override
  void initState() {
    super.initState();
    _live = LiveEvents.instance.of({'roster'}).listen((_) => unawaited(_load()));
    unawaited(_load());
  }

  @override
  void dispose() {
    _live.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final ticket = _reads.begin();
    try {
      final all = await widget.api.agents();
      if (!mounted || !_reads.isCurrent(ticket)) return;
      setState(
        () =>
            _agents = all.where((a) => !a.isApplicant && AgentAccess.canManage(widget.me.role, a.access)).toList()
              ..sort((a, b) => a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase())),
      );
    } catch (e) {
      // The computer's own part of the page stands without the list.
      if (mounted) setState(() => _error = e is ApiException ? e.message : '$e');
    }
  }

  Future<void> _do(Future<String?> Function() act) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await act();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
    });
    await _load();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([ThisComputer.instance, LevelPref.level]),
    builder: (context, _) {
      final pc = ThisComputer.instance;
      final r = pc.computer;
      final state = switch (r.state) {
        'on' => context.t('computer.on', args: {'n': pc.agentCount}),
        'connecting' => context.t('computer.connecting'),
        'no_docker' => context.t('computer.docker'),
        'error' => r.error,
        // Just brought here; the helper has not spoken yet.
        _ when pc.agentCount > 0 => context.t('computer.connecting'),
        _ => context.t('computer.off'),
      };
      final agents = _agents ?? const <Agent>[];
      final here = agents.where((a) => pc.carries(a.id)).toList();
      final away = agents.where((a) => !pc.carries(a.id)).toList();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionTitle(context.t('computer.page')),
          InsetGroup(
            children: [
              Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 6,
                  children: [
                    if (pc.name.isNotEmpty) Text(pc.name, style: context.type.titleSmall),
                    Text(state, style: context.type.bodyMedium),
                    SheetHint(context.t('computer.pageText')),
                    if (pc.ready && !pc.allowed) ...[
                      SheetHint(pc.mayAllow ? context.t('computer.allowText') : context.t('computer.keepOff')),
                      if (pc.mayAllow)
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: FilledButton(
                            key: const ValueKey('computer-allow'),
                            onPressed: _busy
                                ? null
                                : () => _do(() async {
                                    try {
                                      await pc.allow();
                                      return null;
                                    } on ApiException catch (e) {
                                      return e.message;
                                    }
                                  }),
                            child: Text(context.t('computer.allow')),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (_error != null) Padding(padding: const EdgeInsets.symmetric(horizontal: 32), child: SheetError(_error!)),
          if (_agents != null && (pc.allowed || here.isNotEmpty)) ...[
            SectionTitle(context.t('computer.worksHere')),
            InsetGroup(
              children: [
                if (here.isEmpty)
                  Padding(padding: const EdgeInsets.all(14), child: SheetHint(context.t('computer.nobodyHere'))),
                for (final a in here) _row(context, a, here: true),
              ],
            ),
            if (away.isNotEmpty) ...[
              SectionTitle(context.t('computer.worksElsewhere')),
              InsetGroup(children: [for (final a in away) _row(context, a, here: false)]),
            ],
          ],
          if (LevelPref.level.value == Level.tech) ...[
            const SizedBox(height: 18),
            InsetGroup(
              children: [
                Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      AdminSwitch(
                        key: const ValueKey('use-docker'),
                        title: context.t('computer.useDocker'),
                        text: context.t('computer.useDockerText'),
                        value: pc.docker,
                        onChanged: pc.ready ? (v) => pc.limit(docker: v) : null,
                      ),
                      if (pc.docker) ...[
                        AdminSelect<String>(
                          label: context.t('computer.memory'),
                          value: pc.memory,
                          items: [
                            ('', context.t('computer.noLimit')),
                            for (final g in [2, 4, 8, 16, 32]) ('${g}g', '$g GB'),
                          ],
                          onChanged: pc.ready ? (v) => pc.limit(memory: v) : null,
                        ),
                        AdminSelect<String>(
                          label: context.t('computer.cpus'),
                          value: pc.cpus,
                          items: [
                            ('', context.t('computer.noLimit')),
                            for (final n in [1, 2, 4, 8, 16])
                              if (n <= Platform.numberOfProcessors) ('$n', '$n'),
                          ],
                          onChanged: pc.ready ? (v) => pc.limit(cpus: v) : null,
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ],
        ],
      );
    },
  );

  Widget _row(BuildContext context, Agent a, {required bool here}) {
    final pc = ThisComputer.instance;
    final folders = pc.of(a.id).where((f) => !f.removed).map((f) => f.name).join(', ');
    final h = a.host;
    // A folder kept in step says how it stands (#934).
    final synced = [
      for (final f in pc.of(a.id))
        if (!f.removed && !f.onComputer) '${f.name}: ${syncWords(context, pc.report(f.id))}',
    ];
    // On another computer its folders may lie: it is moved from there.
    final fetch = !here && h == null;
    return GroupRow(
      key: ValueKey('place:${a.id}'),
      leading: Face(
        slug: a.slug,
        state: faceStateOf(killed: a.killed, status: a.status),
        size: 36,
      ),
      title: a.displayName,
      subtitle: pc.moves(a.id)
          ? context.t('computer.moving')
          : here
          ? folders
          : h == null
          ? [context.t('computer.inCloud'), ...synced].join(' · ')
          : PlacedFace.words(context, a),
      trailing: pc.moves(a.id) || !(here || fetch)
          ? null
          : ConstrainedBox(
              // Breaks its line in a narrow window, beside the name.
              constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width < 600 ? 120 : 260),
              child: SheetLink(
                key: ValueKey('move:${a.id}'),
                label: here ? context.t('computer.toCloud') : context.t('computer.toHere'),
                quiet: true,
                onTap: _busy || !pc.ready
                    ? null
                    : () => _do(
                        () => here
                            ? moveToCloud(
                                context,
                                widget.api,
                                agentId: a.id,
                                name: a.displayName,
                                host: h ?? (id: '', name: pc.name, connected: true, mine: true),
                              )
                            : bringHere(context, a.id),
                      ),
              ),
            ),
    );
  }
}
