import 'package:flutter/material.dart';

import '../api.dart';
import '../face.dart';
import '../i18n.dart';
import '../models.dart';
import '../roster.dart';
import '../theme.dart';
import '../ui.dart';
import 'agent_computer.dart';
import 'inbox_space.dart';

typedef OpenThread = void Function(String agentId, String name, String slug, FaceState state);

FaceState _state(Agent a) => faceStateOf(killed: a.killed, status: a.status);

/// The team, live (#886): on top what waits for the person, then who is at
/// work and on what, then who rests. The birds stand in the open, as large as
/// they are in a conversation's profile; a tap opens the conversation.
class LivePlace extends StatelessWidget {
  const LivePlace({
    super.key,
    required this.api,
    required this.me,
    required this.roster,
    required this.onOpen,
    this.bottomClearance = capsuleClearance,
  });

  final CoveyApi api;
  final Me me;
  final Roster roster;
  final OpenThread onOpen;
  final double bottomClearance;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([roster, inboxAsking]),
    builder: (context, _) {
      final all = roster.agents;
      final stopped = <Agent>[], work = <Agent>[], rest = <Agent>[];
      for (final a in all ?? const <Agent>[]) {
        if (inboxAsking.value.contains(a.id)) continue;
        final s = _state(a);
        (s == FaceState.killed
                ? stopped
                : s == FaceState.sleeping && roster.workOf(a.id) == null
                ? rest
                : work)
            .add(a);
      }
      VoidCallback? open(Agent a) => me.canChat ? () => onOpen(a.id, a.displayName, a.slug, _state(a)) : null;
      String line(Agent a) => roster.workOf(a.id)?.title ?? '';
      Widget wide(List<Agent> who) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Wrap(
          spacing: 14,
          runSpacing: 4,
          children: [for (final a in who) _Bird(agent: a, line: line(a), onTap: open(a))],
        ),
      );
      Widget perched(List<Agent> who) => Wrap(
        children: [for (final a in who) _Perched(agent: a, onTap: open(a))],
      );
      Widget group(String title, List<Agent> who, {required bool busy, bool departments = false}) {
        // Who rests stands by department (#898), once there is one in use.
        final byDepartment = departments ? roster.byDepartment(who) : const <(String, List<Agent>)>[];
        final parts = byDepartment.any((g) => g.$1.isNotEmpty) ? byDepartment : [('', who)];
        final named = parts.length > 1 || parts.first.$1.isNotEmpty;
        Widget name(String of) => Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 2),
          child: Semantics(
            header: true,
            child: Text(of.isEmpty ? context.t('team.ohneAbteilung') : of, style: context.type.titleSmall),
          ),
        );
        return SliverToBoxAdapter(
          child: LayoutBuilder(
            builder: (context, box) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (box.maxWidth >= 600)
                  const Padding(padding: EdgeInsets.fromLTRB(18, 22, 18, 0), child: Divider(height: 0.6)),
                SectionTitle(title),
                if (box.maxWidth >= 600)
                  for (final (of, members) in parts) ...[
                    if (named) Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: name(of)),
                    wide(members),
                    if (named) const SizedBox(height: 8),
                  ]
                // In one column who works has a card each, with what it is at;
                // the others perch together.
                else if (busy)
                  for (final a in who)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: InsetGroup(
                        children: [
                          GroupRow(
                            key: ValueKey('bird:${a.id}'),
                            leading: PlacedFace(agent: a, state: _state(a), size: 46),
                            title: a.displayName,
                            subtitle: line(a).isEmpty ? a.jobTitle : line(a),
                            onTap: open(a),
                          ),
                        ],
                      ),
                    )
                else
                  InsetGroup(
                    children: [
                      for (final (of, members) in parts)
                        Padding(
                          padding: const EdgeInsets.all(8),
                          child: SizedBox(
                            width: double.infinity,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [if (named) name(of), perched(members)],
                            ),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        );
      }

      return InboxSpace(
        api: api,
        me: me,
        onOpen: onOpen,
        bottomClearance: bottomClearance,
        below: [
          if (all == null)
            SliverToBoxAdapter(
              child: EmptyNote(
                roster.error == null
                    ? context.t('common.loading')
                    : context.t('mobile.fehler', args: {'error': '${roster.error}'}),
              ),
            )
          else if (all.isEmpty)
            SliverToBoxAdapter(child: EmptyNote(context.t('chat.noAgents'))),
          if (work.isNotEmpty) group(context.t('place.atWork'), work, busy: true),
          if (rest.isNotEmpty) group(context.t('place.resting'), rest, busy: false, departments: true),
          if (stopped.isNotEmpty) group(context.t('place.stopped'), stopped, busy: false),
        ],
      );
    },
  );
}

/// A bird at rest among others: small, its first name under it.
class _Perched extends StatelessWidget {
  const _Perched({required this.agent, this.onTap});

  final Agent agent;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: onTap != null,
    label: [agent.displayName, PlacedFace.words(context, agent)].where((s) => s.isNotEmpty).join('. '),
    excludeSemantics: true,
    child: InkWell(
      key: ValueKey('bird:${agent.id}'),
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: SizedBox(
        width: 66,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            children: [
              PlacedFace(agent: agent, state: _state(agent), size: 46),
              const SizedBox(height: 2),
              Text(
                agent.displayName.split(' ').first,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.type.labelSmall?.copyWith(color: context.colors.textSecondary),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _Bird extends StatelessWidget {
  const _Bird({required this.agent, required this.line, this.onTap});

  final Agent agent;
  final String line;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: onTap != null,
    child: InkWell(
      key: ValueKey('bird:${agent.id}'),
      borderRadius: BorderRadius.circular(18),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            PlacedFace(agent: agent, state: _state(agent), size: 72),
            const SizedBox(width: 12),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 230),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    agent.displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.type.titleMedium,
                  ),
                  if (line.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      line,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: context.type.bodyMedium?.copyWith(color: context.colors.textSecondary),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// The team as a list (#886): everybody by department, with role and state.
class TeamList extends StatefulWidget {
  const TeamList({
    super.key,
    required this.me,
    required this.roster,
    required this.onOpen,
    this.bottomClearance = capsuleClearance,
  });

  final Me me;
  final Roster roster;
  final OpenThread onOpen;
  final double bottomClearance;

  @override
  State<TeamList> createState() => _TeamListState();
}

class _TeamListState extends State<TeamList> {
  String _query = '';

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.roster,
    builder: (context, _) {
      final r = widget.roster;
      final q = _query.trim().toLowerCase();
      final found = [
        for (final a in r.agents ?? const <Agent>[])
          if (q.isEmpty || '${a.displayName} ${a.slug} ${a.jobTitle} ${r.department(a)}'.toLowerCase().contains(q)) a,
      ];
      final groups = r.byDepartment(found);
      return SpaceScroll(
        title: context.t('place.list'),
        bottomClearance: widget.bottomClearance,
        compact: true,
        onRefresh: r.load,
        search: SearchField(hint: context.t('team.suche'), onChanged: (v) => setState(() => _query = v)),
        slivers: [
          if (r.agents == null)
            SliverToBoxAdapter(
              child: EmptyNote(
                r.error == null
                    ? context.t('common.loading')
                    : context.t('mobile.fehler', args: {'error': '${r.error}'}),
              ),
            )
          else if (found.isEmpty)
            SliverToBoxAdapter(child: EmptyNote(context.t(q.isEmpty ? 'chat.noAgents' : 'team.nichtsGefunden'))),
          for (final (name, who) in groups) ...[
            SliverToBoxAdapter(child: SectionTitle(name.isEmpty ? context.t('team.ohneAbteilung') : name)),
            SliverToBoxAdapter(
              child: InsetGroup(
                children: [
                  for (final a in who)
                    GroupRow(
                      key: ValueKey('listed:${a.id}'),
                      leading: PlacedFace(agent: a, state: _state(a), size: 36),
                      title: a.displayName,
                      subtitle: r.workOf(a.id)?.title ?? (a.jobTitle.isEmpty ? a.slug : a.jobTitle),
                      trailing: Text(
                        context.t('status.${a.killed ? 'killed' : a.status}'),
                        style: context.type.labelSmall,
                      ),
                      onTap: widget.me.canChat ? () => widget.onOpen(a.id, a.displayName, a.slug, _state(a)) : null,
                    ),
                ],
              ),
            ),
          ],
        ],
      );
    },
  );
}
