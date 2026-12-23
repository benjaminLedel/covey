import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../agent_work.dart';
import '../api.dart';
import '../chat_text.dart';
import '../feed.dart';
import '../format.dart';
import '../i18n.dart';
import '../icons.dart';
import '../models.dart';
import '../theme.dart';
import 'agent_parts.dart';
import 'agent_record.dart';

enum ActivityView { recording, record }

enum _Reading { feed, raw }

/// One task the activity is narrowed to.
typedef TaskFilter = ({String id, String title});

/// What the agent did, as the platform wrote it down (#873, the web's
/// activity tab): the recording, and beside it the work record for the seats
/// that may read it.
class AgentActivity extends StatefulWidget {
  const AgentActivity({super.key, required this.api, required this.me, required this.agent, required this.filter});

  final CoveyApi api;
  final Me me;
  final AgentDetail agent;

  /// Set by a task's "recording of this task"; null is everything.
  final ValueNotifier<TaskFilter?> filter;

  @override
  State<AgentActivity> createState() => _AgentActivityState();
}

class _AgentActivityState extends State<AgentActivity> {
  /// The server sends the newest this many; a full answer has older ones.
  static const _window = 500;

  ActivityView _view = ActivityView.recording;
  _Reading _reading = _Reading.feed;
  List<RecordingEvent>? _events;
  ({String runner, bool live})? _placement;
  String? _error;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    widget.filter.addListener(_refilter);
    _load();
    _poll = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_view == ActivityView.recording) _load();
    });
  }

  @override
  void dispose() {
    widget.filter.removeListener(_refilter);
    _poll?.cancel();
    super.dispose();
  }

  void _refilter() {
    setState(() {
      _events = null;
      _view = ActivityView.recording;
    });
    _load();
  }

  Future<void> _load() async {
    final filter = widget.filter.value;
    try {
      final events = await widget.api.recording(widget.agent.id, taskId: filter?.id);
      if (!mounted || widget.filter.value != filter) return;
      setState(() {
        _events = events ?? const [];
        _error = null;
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
      return;
    }
    try {
      final at = await widget.api.agentPlacement(widget.agent.id);
      if (mounted) setState(() => _placement = at);
    } on ApiException {
      // The recording stands without the machine.
    }
  }

  @override
  Widget build(BuildContext context) {
    final record = AgentAccess.canRecord(widget.me.role, widget.agent.access);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (record)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 2, 14, 0),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: CapsuleTabs(
                name: 'activity',
                small: true,
                selected: _view,
                onSelect: (v) => setState(() => _view = v),
                tabs: [
                  (ActivityView.recording, context.t('agent.tabs.recording')),
                  (ActivityView.record, context.t('agent.tabs.record')),
                ],
              ),
            ),
          ),
        Expanded(
          child: record && _view == ActivityView.record
              ? AgentRecord(api: widget.api, agentId: widget.agent.id)
              : _recording(context),
        ),
      ],
    );
  }

  Widget _recording(BuildContext context) {
    final c = context.colors;
    final events = _events;
    final filter = widget.filter.value;
    final at = _placement;
    final feed = events == null || _reading == _Reading.raw
        ? const <FeedItem>[]
        : buildFeed(events, Strings.of(context));
    final raw = events == null || _reading == _Reading.feed ? const <RecordingEvent>[] : events.reversed.toList();
    final head = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            CapsuleTabs(
              name: 'recording',
              small: true,
              selected: _reading,
              onSelect: (r) => setState(() => _reading = r),
              tabs: [
                (_Reading.feed, context.t('agent.recording.readableView')),
                (_Reading.raw, context.t('agent.recording.rawView')),
              ],
            ),
            const SizedBox(width: 10),
            if (at != null)
              Expanded(
                child: Text(
                  '${at.live ? context.t('agent.recording.runsOn') : context.t('agent.recording.ranOn')} ${at.runner}',
                  textAlign: TextAlign.end,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.type.bodySmall?.copyWith(color: c.textSecondary),
                ),
              ),
          ],
        ),
        if (filter != null)
          Row(
            children: [
              Expanded(
                child: Text(
                  context.t('agent.recording.taskFilter', args: {'title': filter.title}),
                  style: context.type.bodyMedium?.copyWith(fontWeight: FontWeight.w600, color: c.textPrimary),
                ),
              ),
              SheetLink(
                key: const ValueKey('recording-all'),
                label: context.t('agent.recording.allEvents'),
                onTap: () => widget.filter.value = null,
              ),
            ],
          ),
        if (_error != null) SheetError(_error!),
        if (events == null && _error == null)
          Padding(padding: const EdgeInsets.symmetric(vertical: 16), child: SheetHint(context.t('common.loading'))),
        if (events != null && events.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: SheetHint(
              filter == null ? context.t('agent.recording.emptyAll') : context.t('agent.recording.emptyFiltered'),
            ),
          ),
      ],
    );
    final rows = _reading == _Reading.feed ? feed.length : raw.length;
    // The feed can be hundreds of entries long: built as it is scrolled to.
    return ListView.builder(
      padding: sheetPadding(context, top: 4),
      itemCount: rows + 2,
      itemBuilder: (context, i) {
        if (i == 0) return head;
        if (i == rows + 1) {
          return events != null && events.length >= _window
              ? Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: SheetHint(context.t('activity.truncatedFeed', args: {'count': events.length})),
                )
              : const SizedBox.shrink();
        }
        return _reading == _Reading.feed
            ? FeedItemView(key: ValueKey(feed[i - 1].key), item: feed[i - 1], api: widget.api)
            : _RawEvent(key: ValueKey(raw[i - 1].id), event: raw[i - 1]);
      },
    );
  }
}

/// One entry of the feed.
class FeedItemView extends StatelessWidget {
  const FeedItemView({super.key, required this.item, required this.api});

  final FeedItem item;
  final CoveyApi api;

  static IconData _icon(BuildContext context, FeedIcon icon) => switch (icon) {
    FeedIcon.bolt => AppIcons.bolt,
    FeedIcon.moon => AppIcons.moon,
    FeedIcon.check => AppIcons.done,
    FeedIcon.shield => AppIcons.shield,
    FeedIcon.key => AppIcons.key,
    FeedIcon.clock => AppIcons.clock,
    FeedIcon.x => AppIcons.close,
    FeedIcon.flag => AppIcons.flag,
    FeedIcon.info => AppIcons.info,
    FeedIcon.box => AppIcons.box,
    FeedIcon.file => AppIcons.file,
    FeedIcon.save => AppIcons.save,
  }.of(context);

  static Color _tone(CoveyColors c, FeedTone tone) => switch (tone) {
    FeedTone.plain => c.textSecondary,
    FeedTone.muted => c.textMuted,
    FeedTone.ok => c.textSuccess,
    FeedTone.warn => c.textWait,
    FeedTone.danger => c.textDanger,
  };

  Widget _time(BuildContext context, String time) => Text(
    time,
    style: context.type.labelSmall?.copyWith(
      color: context.colors.textMuted,
      fontFeatures: const [FontFeature.tabularFigures()],
    ),
  );

  /// An icon, a sentence, the time.
  Widget _line(BuildContext context, IconData icon, Color tone, String text, String time) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2, right: 10),
          child: Icon(icon, size: 15, color: tone),
        ),
        Expanded(
          child: Text(text, style: context.type.bodySmall?.copyWith(color: tone)),
        ),
        const SizedBox(width: 10),
        Padding(padding: const EdgeInsets.only(top: 1), child: _time(context, time)),
      ],
    ),
  );

  Widget _gate(BuildContext context, FeedLine l) => _line(
    context,
    _icon(context, l.icon),
    _tone(context.colors, l.tone),
    l.count > 1 ? '${l.text} (×${l.count})' : l.text,
    l.time,
  );

  Widget _box(BuildContext context, List<Widget> children) => SheetBox(
    margin: const EdgeInsets.symmetric(vertical: 6),
    padding: const EdgeInsets.all(14),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
  );

  Widget _head(BuildContext context, String title, String meta, String time, {Color? tone}) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: context.type.titleSmall?.copyWith(color: tone)),
            if (meta.isNotEmpty)
              Text(meta, style: context.type.bodySmall?.copyWith(color: context.colors.textSecondary)),
          ],
        ),
      ),
      const SizedBox(width: 10),
      _time(context, time),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final voice = context.type.bodyMedium!.copyWith(color: c.textPrimary);
    switch (item) {
      case FeedDay(:final time):
        return Padding(
          padding: const EdgeInsets.only(top: 18, bottom: 6),
          child: Semantics(header: true, child: Text(time, style: context.type.titleSmall)),
        );
      case final FeedLine line:
        return _gate(context, line);
      case final FeedTurn turn:
        return _box(context, [
          _time(context, turn.time),
          for (final v in turn.voice)
            Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 4),
              child: SelectionArea(
                child: ChatText(v, color: c.textPrimary, style: voice),
              ),
            ),
          for (final r in turn.rows)
            if (r is ToolCall)
              _ToolRow(key: ValueKey(r.key), call: r, api: api)
            else if (r is FeedLine)
              _gate(context, r),
        ]);
      case FeedParked(:final title, :final text, :final time):
        return _box(context, [
          _head(context, title, '', time, tone: c.textWait),
          const SizedBox(height: 4),
          Text(text, style: voice),
        ]);
      case FeedResult(:final ok, :final text, :final meta, :final time):
        return _box(context, [
          _head(
            context,
            ok ? context.t('activity.result') : context.t('activity.failed'),
            meta,
            time,
            tone: ok ? c.textSuccess : c.textDanger,
          ),
          const SizedBox(height: 6),
          SelectionArea(
            child: ChatText(clip(text, 1200), color: c.textPrimary, style: voice),
          ),
        ]);
      case final FeedPhase phase:
        return _phase(context, phase);
      case final FeedSubRun run:
        return _Unfold(
          title: context.t('activity.subAgentTitle', args: {'dir': run.dir}),
          badge: run.running
              ? SheetBadge(context.t('activity.subAgentRunning'), tone: c.textSecondary)
              : run.failed
              ? SheetBadge(context.t('activity.toolError'), tone: c.textDanger)
              : SheetBadge(context.t('activity.toolOk'), tone: c.textSuccess),
          detail: [if (run.task.isNotEmpty) '„${clip(run.task, 220)}“', if (run.meta.isNotEmpty) run.meta].join('\n'),
          boxed: true,
          body: (context) => [for (final it in run.items) FeedItemView(key: ValueKey(it.key), item: it, api: api)],
        );
    }
  }

  Widget _phase(BuildContext context, FeedPhase p) {
    final c = context.colors;
    String? text(String suffix) {
      final key = 'activity.phase.${p.phase}$suffix';
      final s = context.t(key);
      return s == key ? null : s;
    }

    final label = text(p.done ? 'Done' : '') ?? p.phase;
    if (p.error.isNotEmpty) {
      return _box(context, [
        _head(context, text('Failed') ?? label, '', p.time, tone: c.textDanger),
        const SizedBox(height: 4),
        Text(p.error, style: context.type.bodySmall?.copyWith(color: c.textPrimary)),
      ]);
    }
    final bytes = p.bytes;
    final count = p.count;
    final numbers = [
      if (p.detail.isNotEmpty) p.detail,
      if (bytes != null) p.bytesTotal != null ? '${fmtBytes(bytes)} / ${fmtBytes(p.bytesTotal!)}' : fmtBytes(bytes),
      if (count != null)
        p.countTotal != null
            ? context.t('activity.phase.filesOf', args: {'count': count, 'total': p.countTotal})
            : context.t('activity.phase.files', args: {'count': count}),
      if (p.ms != null) fmtDelta(Duration(milliseconds: p.ms!)),
    ].join(' · ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _line(
          context,
          _icon(context, p.phase.startsWith('home_sync') ? FeedIcon.save : FeedIcon.box),
          p.done ? c.textMuted : c.textSecondary,
          numbers.isEmpty ? label : '$label · $numbers',
          p.time,
        ),
        if (!p.done)
          Padding(
            padding: const EdgeInsets.only(left: 25, bottom: 6),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: p.share,
                minHeight: 4,
                color: c.textPrimary,
                backgroundColor: c.fill,
              ),
            ),
          ),
      ],
    );
  }
}

/// A line that opens: its body is built only then.
class _Unfold extends StatefulWidget {
  const _Unfold({
    required this.title,
    required this.badge,
    required this.detail,
    required this.body,
    this.boxed = false,
    this.initiallyOpen = false,
  });

  final String title;
  final Widget badge;
  final String detail;
  final List<Widget> Function(BuildContext) body;
  final bool boxed;
  final bool initiallyOpen;

  @override
  State<_Unfold> createState() => _UnfoldState();
}

class _UnfoldState extends State<_Unfold> {
  late bool _open = widget.initiallyOpen;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final head = Semantics(
      button: true,
      expanded: _open,
      child: InkWell(
        onTap: () => setState(() => _open = !_open),
        borderRadius: BorderRadius.circular(10),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Row(
            children: [
              AnimatedRotation(
                turns: _open ? 0.25 : 0,
                duration: const Duration(milliseconds: 150),
                child: Icon(AppIcons.chevron.of(context), size: 14, color: c.textMuted),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.title,
                        style: context.type.bodySmall?.copyWith(color: c.textPrimary, fontWeight: FontWeight.w600),
                      ),
                      if (widget.detail.isNotEmpty)
                        Text(
                          widget.detail,
                          maxLines: widget.boxed ? 6 : 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.type.bodySmall?.copyWith(color: c.textSecondary),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              widget.badge,
            ],
          ),
        ),
      ),
    );
    final all = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [head, if (_open) ...widget.body(context)],
    );
    if (!widget.boxed) return all;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
      decoration: BoxDecoration(
        border: Border.all(color: c.hairline),
        borderRadius: BorderRadius.circular(18),
      ),
      child: all,
    );
  }
}

class _ToolRow extends StatelessWidget {
  const _ToolRow({super.key, required this.call, required this.api});

  final ToolCall call;
  final CoveyApi api;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final elapsed = call.elapsedSeconds;
    final result = call.result;
    final shot = call.screenshot;
    Widget label(String text) => Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Text(text, style: context.type.labelSmall?.copyWith(color: c.textSecondary)),
    );
    return _Unfold(
      title: call.name,
      detail: clip(call.detail.replaceAll('\n', ' '), 160),
      // A picture is what the action was for.
      initiallyOpen: shot != null,
      badge: call.pending
          ? SheetBadge(
              elapsed == null
                  ? context.t('activity.toolPending')
                  : context.t('activity.toolRunningFor', args: {'time': fmtDelta(Duration(seconds: elapsed))}),
              tone: c.textSecondary,
            )
          : call.failed
          ? SheetBadge(context.t('activity.toolError'), tone: c.textDanger)
          : SheetBadge(context.t('activity.toolOk'), tone: c.textSuccess),
      body: (context) => [
        if (shot != null) ...[label(context.t('activity.screenshot')), _Screenshot(api: api, id: shot)],
        if (call.input != null) ...[
          label(context.t('activity.toolCall')),
          SheetCode(clip(const JsonEncoder.withIndent('  ').convert(call.input), 2000)),
        ],
        if (result != null) ...[
          label(call.failed ? context.t('activity.toolError') : context.t('activity.toolResult')),
          SheetCode(clip(result, 2000)),
        ],
      ],
    );
  }
}

/// A picture of the recording, fetched with the key.
class _Screenshot extends StatefulWidget {
  const _Screenshot({required this.api, required this.id});

  final CoveyApi api;
  final String id;

  @override
  State<_Screenshot> createState() => _ScreenshotState();
}

class _ScreenshotState extends State<_Screenshot> {
  late final Future<Uint8List> _bytes = widget.api.recordingBlob(widget.id);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: FutureBuilder(
      future: _bytes,
      builder: (context, at) {
        final data = at.data;
        if (data != null) {
          return ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Image.memory(data, semanticLabel: context.t('activity.screenshot')),
          );
        }
        return SheetHint(at.hasError ? '${at.error}' : context.t('common.loading'));
      },
    ),
  );
}

/// One event as it was recorded: its kind and time, and the payload once it
/// is opened. Nothing is left out here, whatever the feed makes of it.
class _RawEvent extends StatelessWidget {
  const _RawEvent({super.key, required this.event});

  final RecordingEvent event;

  @override
  Widget build(BuildContext context) {
    final at = event.at;
    return _Unfold(
      title: [event.kind, if (event.payload['type'] is String) event.payload['type']].join(' · '),
      detail: clip(jsonEncode(event.payload), 160),
      badge: Text(
        at == null ? '' : DateFormat.Hms(Strings.of(context).language).format(at),
        style: context.type.labelSmall?.copyWith(
          color: context.colors.textMuted,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
      body: (context) => [SheetCode(const JsonEncoder.withIndent('  ').convert(event.payload))],
    );
  }
}
