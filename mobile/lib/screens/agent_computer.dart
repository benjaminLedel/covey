import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../api.dart';
import '../computer.dart';
import '../face.dart';
import '../format.dart';
import '../i18n.dart';
import '../icons.dart';
import '../models.dart';
import '../theme.dart';
import 'agent_parts.dart';
import 'onboarding.dart' show OptionCard;

/// Whose computer an agent works on, asked again when this one changes and
/// every now and then: a laptop is closed without saying so.
mixin HostWatch<T extends StatefulWidget> on State<T> {
  AgentHost? host;
  Timer? _hostTimer;
  int _hostTurn = 0;

  CoveyApi get hostApi;
  String get hostAgent;

  /// Whether to ask at all.
  bool get hostWanted => true;

  @override
  void initState() {
    super.initState();
    ThisComputer.instance.addListener(_computerChanged);
    _hostTimer = Timer.periodic(const Duration(seconds: 45), (_) => askHost());
    askHost();
  }

  @override
  void dispose() {
    ThisComputer.instance.removeListener(_computerChanged);
    _hostTimer?.cancel();
    super.dispose();
  }

  void _computerChanged() {
    if (!mounted) return;
    setState(() {});
    askHost();
  }

  Future<void> askHost() async {
    if (!hostWanted) return;
    final turn = ++_hostTurn;
    try {
      final h = await hostApi.agentHost(hostAgent);
      if (mounted && turn == _hostTurn) setState(() => host = h);
    } on Exception {
      // An instance from before #885, or no network: nothing is said.
    }
  }
}

String _said(Object e) => e is ApiException ? e.message : '$e';

/// Moves the agent off the computer it works on, after asking what is to
/// become of its folders. Returns what went wrong, or null.
Future<String?> moveToCloud(
  BuildContext context,
  CoveyApi api, {
  required String agentId,
  required String name,
  required AgentHost host,
}) async {
  final pc = ThisComputer.instance;
  final here = pc.carries(agentId);
  final local = here ? pc.of(agentId).where((f) => f.onComputer).toList() : const <SharedFolder>[];
  try {
    if (here && local.isEmpty) {
      await pc.send(agentId, sync: false);
      return null;
    }
    final sync = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.t('computer.moveTitle', args: {'name': name})),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                here
                    ? context.t('computer.moveText', args: {'name': name})
                    : context.t('computer.moveAway', args: {'name': name, 'computer': host.name}),
              ),
              for (final f in local)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(f.name, style: context.type.titleSmall),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(context.t('modal.cancel'))),
          TextButton(
            key: const ValueKey('move-drop'),
            onPressed: () => Navigator.pop(context, false),
            child: Text(here ? context.t('computer.moveDrop') : context.t('computer.toCloud')),
          ),
          if (here)
            FilledButton(
              key: const ValueKey('move-sync'),
              onPressed: () => Navigator.pop(context, true),
              child: Text(context.t('computer.moveSync')),
            ),
        ],
      ),
    );
    if (sync == null) return null;
    here ? await pc.send(agentId, sync: sync) : await api.setAgentHost(agentId, null);
    return null;
  } on Exception catch (e) {
    return _said(e);
  }
}

/// Brings an agent to this computer. Returns what went wrong, or null: also
/// that the organisation has switched it off.
Future<String?> bringHere(BuildContext context, String agentId) async {
  final pc = ThisComputer.instance;
  if (!pc.allowed) return context.t('computer.keepOff');
  try {
    await pc.bring(agentId);
    return null;
  } on Exception catch (e) {
    return _said(e);
  }
}

/// An agent's bird, with a laptop at its foot where the agent works on
/// somebody's computer (#905): it stops when that one is closed.
class PlacedFace extends StatelessWidget {
  const PlacedFace({super.key, required this.agent, required this.state, required this.size});

  final Agent agent;
  final FaceState state;
  final double size;

  /// The same in words, for a row that speaks for itself; empty in the cloud.
  static String words(BuildContext context, Agent agent) => switch (agent.host) {
    null => '',
    final h when h.connected => context.t('computer.mark', args: {'computer': h.name}),
    final h => context.t('computer.markOff', args: {'computer': h.name}),
  };

  @override
  Widget build(BuildContext context) {
    final face = Face(slug: agent.slug, state: state, size: size);
    final h = agent.host;
    if (h == null) return face;
    final c = context.colors;
    final d = (size * 0.4).clamp(16.0, 24.0);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        face,
        PositionedDirectional(
          end: -2,
          bottom: -2,
          child: Tooltip(
            message: words(context, agent),
            child: Container(
              key: ValueKey('host:${agent.id}'),
              width: d,
              height: d,
              decoration: BoxDecoration(
                color: c.surface0,
                shape: BoxShape.circle,
                border: Border.all(color: c.hairline, width: 0.6),
              ),
              child: Icon(
                AppIcons.laptop.of(context),
                size: d * 0.66,
                color: h.connected ? c.textPrimary : c.textMuted,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Where a new agent is to work (#905): in the cloud, or on this computer,
/// with the folders it finds there. Takes effect at once. Nothing in an app
/// that cannot carry an agent.
class WherePicker extends StatefulWidget {
  const WherePicker({super.key, required this.api, required this.agent});

  final CoveyApi api;
  final AgentDetail agent;

  @override
  State<WherePicker> createState() => _WherePickerState();
}

class _WherePickerState extends State<WherePicker> {
  bool _busy = false;
  String? _error;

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
  }

  @override
  Widget build(BuildContext context) {
    if (!ThisComputer.able) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: ThisComputer.instance,
      builder: (context, _) {
        final pc = ThisComputer.instance;
        // An instance from before #885 never answers.
        if (!pc.ready) return const SizedBox.shrink();
        final a = widget.agent;
        final here = pc.carries(a.id) && !pc.moves(a.id);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(context.t('computer.where', args: {'name': a.displayName}), style: context.type.titleMedium),
            const SizedBox(height: 10),
            OptionCard(
              key: const ValueKey('where-cloud'),
              title: context.t('computer.inCloud'),
              text: context.t('computer.inCloudText'),
              selected: !here,
              onTap: _busy || !here
                  ? () {}
                  : () => _do(
                      () => moveToCloud(
                        context,
                        widget.api,
                        agentId: a.id,
                        name: a.displayName,
                        host: (id: '', name: pc.name, connected: true, mine: true),
                      ),
                    ),
            ),
            OptionCard(
              key: const ValueKey('where-here'),
              title: context.t('computer.onHere'),
              text: context.t('computer.onHereText'),
              selected: here,
              onTap: _busy || here ? () {} : () => _do(() => bringHere(context, a.id)),
            ),
            if (_error != null) SheetError(_error!),
            if (here) SharedFolders(agent: a),
            const SizedBox(height: 18),
          ],
        );
      },
    );
  }
}

/// The profile's word on where the agent works, and the way to change it for
/// whoever is responsible for it.
class RunsOn extends StatefulWidget {
  const RunsOn({
    super.key,
    required this.api,
    required this.agentId,
    required this.name,
    required this.mayMove,
    required this.host,
    required this.onChanged,
    this.runner = '',
  });

  final CoveyApi api;
  final String agentId;
  final String name;
  final bool mayMove;
  final AgentHost? host;
  final VoidCallback onChanged;

  /// The organisation's own host, where the level names it.
  final String runner;

  @override
  State<RunsOn> createState() => _RunsOnState();
}

class _RunsOnState extends State<RunsOn> {
  bool _busy = false;
  String? _error;

  Future<void> _do(Future<String?> Function() act) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    String? error;
    try {
      error = await act();
    } on Exception catch (e) {
      error = _said(e);
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
    });
    widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final h = widget.host;
    final pc = ThisComputer.instance;
    final moving = pc.moves(widget.agentId);
    final where = h == null
        ? (widget.runner.isEmpty ? context.t('computer.cloud') : widget.runner)
        : h.mine
        ? context.t('computer.mine', args: {'computer': h.name})
        : context.t('computer.someones', args: {'computer': h.name});
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          where,
          textAlign: TextAlign.end,
          style: context.type.bodyMedium?.copyWith(color: c.textPrimary),
        ),
        if (moving) Text(context.t('computer.moving'), textAlign: TextAlign.end, style: context.type.bodySmall),
        if (widget.mayMove && h != null && !moving)
          SheetLink(
            key: const ValueKey('to-cloud'),
            label: context.t('computer.toCloud'),
            quiet: true,
            onTap: _busy
                ? null
                : () =>
                      _do(() => moveToCloud(context, widget.api, agentId: widget.agentId, name: widget.name, host: h)),
          ),
        if (widget.mayMove && h == null && ThisComputer.able && pc.ready)
          SheetLink(
            key: const ValueKey('to-here'),
            label: context.t('computer.toHere'),
            quiet: true,
            onTap: _busy ? null : () => _do(() => bringHere(context, widget.agentId)),
          ),
        if (_error != null) SheetError(_error!),
      ],
    );
  }
}

/// Under the head of a conversation: this agent works on somebody's computer,
/// and whether that one is on. Nothing for any other agent.
class HostLine extends StatefulWidget {
  const HostLine({super.key, required this.api, required this.agentId, required this.name});

  final CoveyApi api;
  final String agentId;
  final String name;

  @override
  State<HostLine> createState() => _HostLineState();
}

class _HostLineState extends State<HostLine> with HostWatch {
  @override
  CoveyApi get hostApi => widget.api;
  @override
  String get hostAgent => widget.agentId;

  @override
  Widget build(BuildContext context) {
    final h = host;
    if (h == null) return const SizedBox.shrink();
    final c = context.colors;
    final args = {'name': widget.name, 'computer': h.name};
    final pc = ThisComputer.instance;
    final noDocker = pc.carries(widget.agentId) && pc.computer.state == 'no_docker';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(AppIcons.laptop.of(context), size: 16, color: h.connected ? c.textSecondary : c.textWait),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              noDocker
                  ? context.t('computer.docker')
                  : h.connected
                  ? context.t('computer.lineOn', args: args)
                  : context.t('computer.lineOff', args: args),
              style: context.type.bodySmall?.copyWith(color: h.connected ? c.textSecondary : c.textWait),
            ),
          ),
        ],
      ),
    );
  }
}

/// Whether files are being carried, or about to be: what is not yet known to
/// be in step and does not wait for anything.
bool isSyncing(HelperReport? r) => r == null || r.state == 'syncing' || r.state.isEmpty;

/// How a folder kept in step stands, in words.
String syncWords(BuildContext context, HelperReport? r) => switch (r?.state) {
  'ok' => context.t('computer.synced'),
  'waiting' => context.t('computer.waiting'),
  'missing' => context.t('computer.missing'),
  'emptied' => context.t('computer.emptied'),
  'too_large' => context.t('computer.tooLarge'),
  'error' => r!.error,
  _ when r != null && r.total > 0 => context.t('computer.syncingOf', args: {'done': r.done, 'total': r.total}),
  _ => context.t('computer.syncing'),
};

/// The folder with its state at its corner (#934): in step, being carried,
/// waiting, or in need of attention. The words stand beside it.
class SyncMark extends StatelessWidget {
  const SyncMark(this.report, {super.key});

  final HelperReport? report;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final (AppIcon? icon, Color color) = switch (report?.state) {
      'ok' => (AppIcons.picked, c.textSuccess),
      'waiting' => (AppIcons.clock, c.textSecondary),
      'missing' || 'emptied' || 'too_large' || 'error' => (AppIcons.warning, c.textDanger),
      _ => (null, c.accentSolid),
    };
    return ExcludeSemantics(
      child: SizedBox(
        width: 28,
        height: 26,
        child: Stack(
          children: [
            Icon(AppIcons.folder.of(context), size: 21, color: c.textSecondary),
            PositionedDirectional(
              end: 0,
              bottom: 0,
              child: DecoratedBox(
                decoration: BoxDecoration(color: c.surface1, shape: BoxShape.circle),
                child: Padding(
                  padding: const EdgeInsets.all(1),
                  child: icon == null
                      ? Padding(
                          padding: const EdgeInsets.all(1),
                          child: SizedBox.square(
                            dimension: 10,
                            child: CircularProgressIndicator(strokeWidth: 1.8, color: color),
                          ),
                        )
                      : Icon(icon.of(context), size: 12, color: color),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The folders of this computer an agent works with; elsewhere the word on
/// where they are shared.
class SharedFolders extends StatefulWidget {
  const SharedFolders({super.key, required this.agent, this.pick, this.measure});

  final AgentDetail agent;

  /// Replaced in a test.
  final Future<String?> Function()? pick;
  final Future<({int files, int bytes})> Function(String path)? measure;

  @override
  State<SharedFolders> createState() => _SharedFoldersState();
}

class _SharedFoldersState extends State<SharedFolders> {
  bool _busy = false;
  String? _error;

  String get _id => widget.agent.id;
  String get _name => widget.agent.displayName;

  Future<void> _do(Future<void> Function() act) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await act();
    } on Exception catch (e) {
      if (mounted) setState(() => _error = _said(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Shares a folder at once, to read and write: where it lies, or as a [copy]
  /// at covey. Either can be changed in the list.
  Future<void> _share({required bool copy}) => _do(() async {
    final picked = await (widget.pick ?? FilePicker.getDirectoryPath)();
    if (picked == null || !mounted) return;
    final pc = ThisComputer.instance;
    final at = await pc.look(_id, picked);
    if (!mounted) return;
    if (at.refusal != null) {
      setState(
        () => _error = at.refusal == FolderRefusal.place
            ? context.t('computer.refused')
            : context.t('computer.taken', args: {'name': _name}),
      );
      return;
    }
    if (copy) {
      final size = await (widget.measure ?? measureFolder)(at.path);
      if (!mounted) return;
      if (size.files > maxSyncFiles || size.bytes > maxSyncBytes) {
        setState(() => _error = context.t('computer.syncTooBig'));
        return;
      }
    }
    await pc.share(agentId: _id, agentName: _name, path: at.path, readOnly: false, onComputer: !copy);
  });

  String _state(BuildContext context, SharedFolder f) {
    final pc = ThisComputer.instance;
    if (f.removed) return context.t('computer.removing');
    if (f.onComputer) {
      return pc.carries(_id) ? context.t('computer.stays') : context.t('computer.elsewhere', args: {'name': _name});
    }
    return syncWords(context, pc.report(f.id));
  }

  @override
  Widget build(BuildContext context) {
    if (!ThisComputer.able) {
      return SheetCard(title: context.t('computer.title'), children: [SheetHint(context.t('computer.onDesktop'))]);
    }
    return ListenableBuilder(
      listenable: ThisComputer.instance,
      builder: (context, _) {
        final c = context.colors;
        final pc = ThisComputer.instance;
        final folders = pc.of(_id);
        final args = {'name': _name};
        return SheetCard(
          title: context.t('computer.title'),
          children: [
            if (folders.isEmpty) SheetHint(context.t('computer.none', args: args)),
            SheetRows([
              for (final f in folders)
                SheetLine(
                  key: ValueKey('share:${f.name}'),
                  leading: f.onComputer || f.removed
                      ? Icon(
                          (f.onComputer ? AppIcons.laptop : AppIcons.folder).of(context),
                          size: 20,
                          color: c.textSecondary,
                        )
                      : SyncMark(pc.report(f.id)),
                  title: f.name,
                  small: [
                    f.readOnly ? context.t('computer.readOnly') : context.t('computer.readWrite'),
                    _state(context, f),
                  ].join(' · '),
                  trailing: f.removed
                      ? null
                      : Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SheetIcon(
                              key: ValueKey('write:${f.name}'),
                              icon: f.readOnly ? AppIcons.edit : AppIcons.lock,
                              label: '${context.t(f.readOnly ? 'computer.readWrite' : 'computer.readOnly')}: ${f.name}',
                              onTap: _busy ? null : () => _do(() => pc.mayWrite(f, f.readOnly)),
                            ),
                            SheetIcon(
                              key: ValueKey('unshare:${f.name}'),
                              icon: AppIcons.close,
                              label: '${context.t('computer.unshare')}: ${f.name}',
                              onTap: _busy ? null : () => _do(() => pc.unshare(f)),
                            ),
                          ],
                        ),
                  below: _below(context, f),
                ),
            ]),
            if (folders.any((f) => f.onComputer) && pc.computer.state == 'no_docker')
              SheetError(context.t('computer.docker')),
            if (folders.any((f) => f.onComputer) && pc.computer.error.isNotEmpty) SheetError(pc.computer.error),
            if (_error != null) SheetError(_error!),
            if (pc.allowed)
              SheetLink(
                key: const ValueKey('share-folder'),
                label: context.t('computer.share'),
                quiet: true,
                onTap: _busy || !pc.ready ? null : () => _share(copy: false),
              ),
            SheetLink(
              key: const ValueKey('sync-folder'),
              label: context.t('computer.sync'),
              quiet: true,
              onTap: _busy || !pc.ready ? null : () => _share(copy: true),
            ),
            if (folders.any((f) => f.onComputer)) SheetHint(context.t('computer.hintLocal', args: args)),
            if (folders.any((f) => !f.onComputer && !f.removed)) SheetHint(context.t('computer.hintSync', args: args)),
          ],
        );
      },
    );
  }

  /// The time, and the day where it is not today.
  static String _when(BuildContext context, DateTime at) {
    final language = Strings.of(context).language;
    final now = DateTime.now();
    final today = at.year == now.year && at.month == now.month && at.day == now.day;
    return (today ? DateFormat.Hm(language) : DateFormat.MMMd(language).add_Hm()).format(at);
  }

  Widget? _below(BuildContext context, SharedFolder f) {
    final r = ThisComputer.instance.report(f.id);
    if (f.onComputer || f.removed) return null;
    final carrying = isSyncing(r);
    final inStep = r?.state == 'ok' && r!.at != null;
    if (!carrying && !inStep && (r == null || (r.conflicts.isEmpty && r.skipped == 0))) return null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (carrying)
          Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 8),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                key: ValueKey('sync-progress:${f.name}'),
                minHeight: 5,
                // How far it is once there is something to count.
                value: r != null && r.total > 0 ? r.done / r.total : null,
                backgroundColor: context.colors.fill2,
                color: context.colors.accentSolid,
              ),
            ),
          ),
        if (inStep)
          SheetHint(
            [
              context.t('agent.home.files', count: r.files),
              fmtBytes(r.bytes),
              context.t('computer.lastSynced', args: {'when': _when(context, r.at!)}),
            ].join(' · '),
          ),
        if (r != null && r.conflicts.isNotEmpty)
          SheetHint(context.t('computer.conflicts', args: {'names': r.conflicts.take(3).join(', ')})),
        if (r != null && r.skipped > 0) SheetHint(context.t('computer.skipped', args: {'n': r.skipped})),
      ],
    );
  }
}
