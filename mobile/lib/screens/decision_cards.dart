import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../agent_work.dart';
import '../api.dart';
import '../api_wallet.dart';
import '../chat_text.dart';
import '../enter_sends.dart';
import '../i18n.dart';
import '../icons.dart';
import '../live.dart';
import '../models.dart';
import '../theme.dart';
import 'agent_parts.dart';

// What waits for a person's decision, decided where it is shown (#622):
// an approval (spec/06), an open point of a review (spec/21), a
// configuration proposal drafted from the chat (#491) and a workflow's
// approval step (#564). The cards call the routes the web's cards call,
// with the same verbs, so that deciding here is deciding there.
//
// Which buttons a card offers follows the seat's role from /auth/me and the
// flags the server sends; the server checks again, and its 403 is final —
// the card then says so and offers nothing more.

/// The roles the decide routes take (internal/httpapi/server.go: manage and
/// security); `platform_admin` is the old name of `org_admin`.
const _decidingRoles = {'org_admin', 'platform_admin', 'agent_owner', 'security'};

/// Who may accept a proposal that touches ACCESS.md or EGRESS.md.
const _restrictedRoles = {'org_admin', 'platform_admin', 'security'};

bool mayDecide(Me me) => _decidingRoles.contains(me.role);

/// Whether this seat may decide this approval: the server's word where it
/// sent one (FR-004), otherwise the role.
bool mayDecideEntry(Me me, InboxEntry e) => e.canDecide ?? mayDecide(me);

/// Controlling decides costs, nothing else (as the web's inbox): it sees the
/// approvals, not the open points of a review. A question (#797) the server
/// lists is one this seat may answer, whatever its role.
bool showsEntry(Me me, InboxEntry e) => e.type == 'approval' || e.type == 'question' || me.role != 'controlling';

/// What a failed decision says. A 403 is the instance refusing this seat; a
/// 409 on an open point is a configuration that changed since the draft —
/// it has to be rewritten or discarded — unless it was decided meanwhile.
String decisionError(Strings s, Object e, {bool improvement = false}) {
  if (e is! ApiException) return '$e';
  if (e.status == 403) return s.t('mobile.darfNichtEntscheiden');
  if (e.status == 409) {
    if (improvement && !e.message.contains('already')) return s.t('improvements.blockedConflict');
    return s.t('mobile.schonEntschieden');
  }
  return e.message;
}

/// The open approvals and open points about one agent, as cards above the
/// input of its conversation — the web's "Waiting for you" (#391). A
/// proposal that stands in the conversation as its own card ([inThread]) is
/// not shown a second time. Draws nothing while nothing waits.
class DecisionPanel extends StatefulWidget {
  const DecisionPanel({
    super.key,
    required this.api,
    required this.me,
    required this.agentId,
    this.inThread = const {},
    this.onDecided,
    this.otherwise,
  });

  /// Stands here while nothing waits.
  final Widget? otherwise;

  final CoveyApi api;
  final Me me;
  final String agentId;
  final Set<String> inThread;

  /// Told after a decision went through: the agent wakes, and the thread has
  /// something new to read.
  final VoidCallback? onDecided;

  @override
  State<DecisionPanel> createState() => _DecisionPanelState();
}

class _DecisionPanelState extends State<DecisionPanel> {
  List<InboxEntry> _open = const [];
  StreamSubscription<void>? _live;
  Timer? _poll;
  var _reads = 0;

  @override
  void initState() {
    super.initState();
    _load();
    _live = LiveEvents.instance.of({'approval', 'task', 'chat'}, agentId: widget.agentId).listen((_) => _load());
    _poll = Timer.periodic(const Duration(minutes: 1), (_) => _load());
  }

  @override
  void dispose() {
    _live?.cancel();
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final read = ++_reads;
    try {
      final page = await widget.api.waitingFor(widget.agentId);
      if (mounted && read == _reads) setState(() => _open = page.items.where((e) => e.pending).toList());
    } catch (_) {
      // The conversation stands without the cards; the next look asks again.
    }
  }

  void _decided(InboxEntry e) {
    setState(() => _open = _open.where((x) => x.id != e.id).toList());
    widget.onDecided?.call();
    unawaited(_load());
  }

  @override
  Widget build(BuildContext context) {
    // An open question stands in the thread as the agent's question already.
    final shown = _open
        .where((e) => e.type != 'question' && showsEntry(widget.me, e) && !widget.inThread.contains(e.id))
        .toList();
    if (shown.isEmpty) return widget.otherwise ?? const SizedBox.shrink();
    final c = context.colors;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.45),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: c.hairline)),
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(left: 4, bottom: 6),
                    child: Text(context.t('team.wartet'), style: context.type.titleSmall),
                  ),
                  for (final e in shown)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: e.type == 'approval' && e.approval != null
                          ? ApprovalCard(
                              key: ValueKey('approval:${e.id}'),
                              api: widget.api,
                              me: widget.me,
                              entry: e,
                              onDecided: () => _decided(e),
                            )
                          : e.item != null
                          ? ReviewPointCard(
                              key: ValueKey('item:${e.id}'),
                              api: widget.api,
                              me: widget.me,
                              entry: e,
                              onDecided: () => _decided(e),
                            )
                          : PlainEntryCard(entry: e),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Around a card that stands outside its conversation (#886): it names the
/// agent that waits, and offers the way to the conversation.
class WaitingOn extends InheritedWidget {
  const WaitingOn({super.key, required this.name, this.onOpen, required super.child});

  final String name;
  final VoidCallback? onOpen;

  static WaitingOn? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<WaitingOn>();

  @override
  bool updateShouldNotify(WaitingOn old) => name != old.name || onOpen != old.onOpen;
}

/// The frame every decision card shares: the orange line that says what waits
/// or who, and a title under it.
class _Frame extends StatelessWidget {
  const _Frame({required this.kind, required this.title, required this.children, this.buttons = const []});

  final String kind;
  final String title;
  final List<Widget> children;

  /// One primary, one secondary, spaced and big enough for a thumb; the way
  /// to the conversation joins them.
  final List<Widget> buttons;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final on = WaitingOn.of(context);
    final row = [
      ...buttons,
      if (on?.onOpen case final open?)
        TextButton(
          onPressed: open,
          style: TextButton.styleFrom(
            minimumSize: const Size(44, 40),
            padding: const EdgeInsets.symmetric(horizontal: 2),
            foregroundColor: c.textPrimary,
          ),
          child: Text(context.t('place.toConversation')),
        ),
    ];
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 13, 16, 14),
      decoration: BoxDecoration(color: c.surface2, borderRadius: BorderRadius.circular(18)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              // The dot is the signal: this one waits for the person.
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(color: c.signal, shape: BoxShape.circle),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  on == null ? kind : context.t('place.waitsFor', args: {'name': on.name}),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.type.labelMedium?.copyWith(color: c.textWait),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(title, style: context.type.titleMedium),
          ...children,
          if (row.isNotEmpty) _buttons(context, row),
        ],
      ),
    );
  }
}

/// What an action would be called with. Plain values stand as rows; anything
/// nested keeps the exact form it is sent in.
class _Params extends StatelessWidget {
  const _Params(this.params);

  final Object? params;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final p = params;
    final flat = p is Map && p.values.every((v) => v is String || v is num || v is bool);
    if (flat && p.isEmpty) return const SizedBox.shrink();
    if (flat) {
      return SelectionArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final MapEntry(:key, :value) in p.entries)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: '$key: ',
                        style: TextStyle(color: c.textMuted),
                      ),
                      TextSpan(text: '$value'),
                    ],
                  ),
                  style: context.type.bodyMedium?.copyWith(color: c.textPrimary),
                ),
              ),
          ],
        ),
      );
    }
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: c.fill, borderRadius: BorderRadius.circular(10)),
      child: SelectableText(
        const JsonEncoder.withIndent('  ').convert(p),
        style: context.type.bodySmall?.copyWith(fontFamily: 'monospace'),
      ),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note(this.text, {this.danger = false});

  final String text;
  final bool danger;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Text(
      text,
      style: context.type.bodySmall?.copyWith(color: danger ? context.colors.textDanger : context.colors.textSecondary),
    ),
  );
}

/// An agent's open question (#797), answered in place: the task, the question
/// in full, and a field whose text goes to POST /tasks/{id}/reply. The thread
/// with the context is one tap away on the agent's line above the card.
class QuestionCard extends StatefulWidget {
  const QuestionCard({
    super.key,
    required this.api,
    required this.entry,
    required this.onAnswered,
    this.canDiscard = true,
  });

  /// Whether this seat may end the task behind the question (#891): the
  /// server's word where it sent one. The server checks again.
  final bool canDiscard;

  final CoveyApi api;
  final InboxEntry entry;
  final VoidCallback onAnswered;

  @override
  State<QuestionCard> createState() => _QuestionCardState();
}

class _QuestionCardState extends State<QuestionCard> {
  final _text = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _text.text.trim();
    final q = widget.entry.question;
    if (text.isEmpty || _busy || q == null) return;
    final strings = Strings.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.api.reply(q.taskId.isNotEmpty ? q.taskId : widget.entry.id, text);
      if (!mounted) return;
      widget.onAnswered();
    } catch (e) {
      if (!mounted) return;
      setState(
        () => _error = e is ApiException && e.status == 403
            ? strings.t('mobile.darfNichtAntworten')
            : e is ApiException
            ? e.message
            : '$e',
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Ends the task behind the question without an answer (#891).
  Future<void> _discard() async {
    final q = widget.entry.question;
    if (q == null || _busy) return;
    final strings = Strings.of(context);
    var title = q.taskTitle.isNotEmpty ? q.taskTitle : widget.entry.title;
    if (title.characters.length > 80) title = '${title.characters.take(80)}…';
    final yes = await confirmDanger(
      context,
      title: strings.t('agent.backlog.discardConfirm', args: {'title': title}),
      text: strings.t('inbox.discardLead'),
      yes: strings.t('agent.backlog.discard'),
    );
    if (!yes || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.api.cancelTask(q.taskId.isNotEmpty ? q.taskId : widget.entry.id);
      if (mounted) widget.onAnswered();
    } catch (e) {
      if (mounted) setState(() => _error = decisionError(strings, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final q = widget.entry.question;
    return _Frame(
      buttons: [
        if (widget.canDiscard && q != null)
          OutlinedButton(
            key: ValueKey('question-discard:${widget.entry.id}'),
            style: _secondary(context),
            onPressed: _busy ? null : _discard,
            child: Text(context.t('agent.backlog.discard')),
          ),
      ],
      kind: context.t('inbox.type.question'),
      title: q?.taskTitle.isNotEmpty == true ? q!.taskTitle : widget.entry.title,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: _Folded(child: ChatText(q?.text ?? '', color: c.textPrimary)),
        ),
        const SizedBox(height: 10),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: EnterSends(
                controller: _text,
                onSend: _busy || _text.text.trim().isEmpty ? null : _send,
                child: TextField(
                  key: ValueKey('question-reply:${widget.entry.id}'),
                  controller: _text,
                  enabled: !_busy,
                  minLines: 1,
                  maxLines: 5,
                  textCapitalization: TextCapitalization.sentences,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(hintText: context.t('chat.placeholderAnswer'), isDense: true),
                ),
              ),
            ),
            const SizedBox(width: 8),
            SizedBox.square(
              dimension: 44,
              child: IconButton.filled(
                key: ValueKey('question-send:${widget.entry.id}'),
                onPressed: _busy || _text.text.trim().isEmpty ? null : _send,
                style: IconButton.styleFrom(backgroundColor: c.accentSolid, foregroundColor: c.onAccent),
                icon: _busy
                    ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : Icon(AppIcons.send.of(context)),
                tooltip: context.t('chat.answer'),
              ),
            ),
          ],
        ),
        if (_error != null) _Note(_error!, danger: true),
      ],
    );
  }
}

/// A long text cut to a few lines until somebody asks for the rest (#891).
/// What fits stands as it is, without a button.
class _Folded extends StatefulWidget {
  const _Folded({required this.child});

  final Widget child;

  @override
  State<_Folded> createState() => _FoldedState();
}

class _FoldedState extends State<_Folded> {
  static const _height = 116.0;
  bool _long = false;
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    // Larger type gets the same number of lines, not the same height.
    final height = MediaQuery.textScalerOf(context).scale(_height);
    final cut = _long && !_all;
    final text = NotificationListener<ScrollMetricsNotification>(
      onNotification: (n) {
        final long = n.metrics.maxScrollExtent > 0;
        if (!_all && long != _long) setState(() => _long = long);
        return true;
      },
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: _all ? double.infinity : height),
        child: SingleChildScrollView(
          primary: false,
          physics: const NeverScrollableScrollPhysics(),
          child: widget.child,
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (r) => LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.black, Colors.black, cut ? Colors.transparent : Colors.black],
            stops: const [0, 0.6, 1],
          ).createShader(r),
          child: text,
        ),
        if (_long)
          TextButton(
            onPressed: () => setState(() => _all = !_all),
            style: TextButton.styleFrom(
              minimumSize: const Size(44, 40),
              padding: EdgeInsets.zero,
              foregroundColor: context.colors.textMuted,
            ),
            child: Text(context.t(_all ? 'team.profil.weniger' : 'team.profil.mehr')),
          ),
      ],
    );
  }
}

/// An entry the app has no card for (a kind newer than the app): its title,
/// and the web decides.
class PlainEntryCard extends StatelessWidget {
  const PlainEntryCard({super.key, required this.entry});

  final InboxEntry entry;

  @override
  Widget build(BuildContext context) =>
      _Frame(kind: context.t('inbox.type.${entry.type}'), title: entry.title, children: const []);
}

Widget _buttons(BuildContext context, List<Widget> buttons) => Padding(
  padding: const EdgeInsets.only(top: 10),
  child: Wrap(spacing: 8, runSpacing: 8, children: buttons),
);

ButtonStyle _primary(BuildContext context) => FilledButton.styleFrom(
  minimumSize: const Size(44, 40),
  padding: const EdgeInsets.symmetric(horizontal: 16),
  shape: const StadiumBorder(),
);

ButtonStyle _secondary(BuildContext context) => OutlinedButton.styleFrom(
  minimumSize: const Size(44, 40),
  padding: const EdgeInsets.symmetric(horizontal: 16),
  shape: const StadiumBorder(),
);

/// Runs one decision for a card: busy while it runs, the error as the card
/// says it, and a 403 that ends the card's offer for good.
mixin _Deciding<T extends StatefulWidget> on State<T> {
  bool busy = false;
  String? error;
  bool refused = false;

  Future<bool> decide(Future<void> Function() call, {bool improvement = false}) async {
    final strings = Strings.of(context);
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await call();
      return true;
    } catch (e) {
      if (mounted) {
        setState(() {
          error = decisionError(strings, e, improvement: improvement);
          refused = e is ApiException && e.status == 403;
        });
      }
      return false;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }
}

/// An approval: here an agent waits. The action stands with its parameters,
/// not a summary — exactly this is what gets approved. A single passage of
/// prose may be corrected in place; approving then approves that version
/// (spec/24).
class ApprovalCard extends StatefulWidget {
  const ApprovalCard({super.key, required this.api, required this.me, required this.entry, required this.onDecided});

  final CoveyApi api;
  final Me me;
  final InboxEntry entry;
  final VoidCallback onDecided;

  @override
  State<ApprovalCard> createState() => _ApprovalCardState();
}

class _ApprovalCardState extends State<ApprovalCard> with _Deciding {
  late final _purchase = purchaseOf(widget.entry.approval!.action, widget.entry.approval!.params);
  late final String _prose = _purchase == null ? loneProse(widget.entry.approval!.params) : '';
  TextEditingController? _edit;

  @override
  void dispose() {
    _edit?.dispose();
    super.dispose();
  }

  bool get _changed {
    final t = _edit?.text.trim() ?? '';
    return t.isNotEmpty && t != _prose.trim();
  }

  Future<void> _decide(bool approve) async {
    final text = approve && _changed ? _edit!.text : null;
    if (await decide(() => widget.api.decideApproval(widget.entry.approval!.id, approve, text: text))) {
      widget.onDecided();
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.entry.approval!;
    final may = mayDecideEntry(widget.me, widget.entry) && !refused;
    final editing = _edit != null;
    return _Frame(
      kind: context.t(_purchase == null ? 'inbox.type.approval' : 'wallet.purchase'),
      buttons: !may
          ? const []
          : [
              FilledButton(
                style: _primary(context),
                onPressed: busy ? null : () => _decide(true),
                child: Text(context.t(_changed ? 'approvals.approveCorrected' : 'approvals.approve')),
              ),
              OutlinedButton(
                style: _secondary(context),
                onPressed: busy ? null : () => _decide(false),
                child: Text(context.t('approvals.deny')),
              ),
              if (_prose.isNotEmpty && !editing)
                TextButton(
                  onPressed: busy ? null : () => setState(() => _edit = TextEditingController(text: _prose)),
                  child: Text(context.t('mobile.textKorrigieren')),
                ),
            ],
      title: switch (_purchase) {
        final p? => context.t(
          'wallet.at',
          args: {'amount': purchaseAmount(p, Strings.of(context).language), 'site': p.site},
        ),
        null => widget.entry.title.isNotEmpty ? widget.entry.title : a.action,
      },
      children: [
        _Note(context.t('inbox.agentWaiting')),
        const SizedBox(height: 8),
        if (editing) ...[
          TextField(
            key: const ValueKey('approval-text'),
            controller: _edit,
            minLines: 3,
            maxLines: 10,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(isDense: true),
          ),
          _Note(context.t('approvals.editHint')),
        ] else if (_purchase case final p?) ...[
          _Params({
            context.t('wallet.amount'): purchaseAmount(p, Strings.of(context).language),
            context.t('wallet.shop'): p.site,
            context.t('wallet.purpose', args: {'name': widget.entry.agentName}): p.purpose,
          }),
          _Note(context.t('wallet.cardHint')),
        ] else
          _Params(a.params),
        if (!may && error == null) _Note(context.t('mobile.darfNichtEntscheiden')),
        if (error != null) _Note(error!, danger: true),
      ],
    );
  }
}

/// The one piece of prose in an action's parameters, or nothing — exactly
/// one string of twenty words or more, as the web decides it, so the field a
/// reviewer corrects is unambiguous.
String loneProse(Object? params) {
  final found = <String>[];
  void walk(Object? x) {
    if (x is String) {
      if (x.trim().split(RegExp(r'\s+')).length >= 20) found.add(x);
    } else if (x is List) {
      x.forEach(walk);
    } else if (x is Map) {
      x.values.forEach(walk);
    }
  }

  walk(params);
  return found.length == 1 ? found.single : '';
}

/// An open point of a review: proposal, finding, issue or tool request.
/// Accepting a proposal writes a configuration version; anything else is
/// marked done. Rejecting keeps the note as the reason.
class ReviewPointCard extends StatefulWidget {
  const ReviewPointCard({super.key, required this.api, required this.me, required this.entry, required this.onDecided});

  final CoveyApi api;
  final Me me;
  final InboxEntry entry;
  final VoidCallback onDecided;

  @override
  State<ReviewPointCard> createState() => _ReviewPointCardState();
}

class _ReviewPointCardState extends State<ReviewPointCard> with _Deciding {
  final _note = TextEditingController();

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _decide(bool accept) async {
    final item = widget.entry.item!;
    if (await decide(() => widget.api.decideImprovement(item.id, accept, note: _note.text.trim()), improvement: true)) {
      widget.onDecided();
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.entry.item!;
    final conflict = item.conflicts.isNotEmpty;
    final may = mayDecide(widget.me) && !refused;
    final mayAccept = may && !conflict && (!item.needsSecurity || _restrictedRoles.contains(widget.me.role));
    return _Frame(
      kind: context.t('inbox.type.${item.kind}'),
      title: widget.entry.title,
      children: [
        if (item.rationale.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: ChatText(item.rationale, color: context.colors.textPrimary),
          ),
        if (item.link.isNotEmpty) _Note(item.link),
        if (item.needsSecurity) _Note(context.t('improvements.needsSecurity')),
        if (conflict)
          _Note(context.t('improvements.conflict', args: {'files': item.conflicts.join(', ')}), danger: true),
        if (may) ...[
          const SizedBox(height: 10),
          TextField(
            controller: _note,
            decoration: InputDecoration(hintText: context.t('improvements.notePlaceholder'), isDense: true),
          ),
          _buttons(context, [
            FilledButton(
              style: _primary(context),
              onPressed: busy || !mayAccept ? null : () => _decide(true),
              child: Text(context.t(item.kind == 'proposal' ? 'improvements.accept' : 'improvements.done')),
            ),
            OutlinedButton(
              style: _secondary(context),
              onPressed: busy ? null : () => _decide(false),
              child: Text(context.t('improvements.reject')),
            ),
          ]),
          if (!mayAccept) _Note(context.t(conflict ? 'improvements.blockedConflict' : 'improvements.blockedSecurity')),
        ] else if (error == null)
          _Note(context.t('mobile.darfNichtEntscheiden')),
        if (error != null) _Note(error!, danger: true),
      ],
    );
  }
}

/// A configuration proposal in the conversation it was drafted in (#491):
/// what changes and why, a line when it widens access, Accept and Decline
/// for whoever may decide — the server says who ([ProposalCard.canDecide],
/// [ProposalCard.canAccept]) — and "waits for …" for everybody else; once
/// decided, who and when.
class ProposalCardView extends StatefulWidget {
  const ProposalCardView({super.key, required this.api, required this.card, this.onDecided});

  final CoveyApi api;
  final ProposalCard card;
  final VoidCallback? onDecided;

  @override
  State<ProposalCardView> createState() => _ProposalCardViewState();
}

class _ProposalCardViewState extends State<ProposalCardView> with _Deciding {
  /// Decided here, before the conversation's next read brings the card
  /// anew.
  String? _decided;

  Future<void> _decide(bool accept) async {
    if (await decide(() => widget.api.decideImprovement(widget.card.id, accept), improvement: true)) {
      if (mounted) setState(() => _decided = accept ? 'accepted' : 'rejected');
      widget.onDecided?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.card;
    final status = p.pending && _decided != null ? _decided! : p.status;
    final conflict = p.conflicts.isNotEmpty;
    final lang = Strings.of(context).language;
    final when = p.decidedAt == null ? '' : DateFormat.yMMMd(lang).add_Hm().format(p.decidedAt!);
    return _Frame(
      kind: context.t('chatProposal.label'),
      title: p.title,
      children: [
        if (p.rationale.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: ChatText(p.rationale, color: context.colors.textPrimary),
          ),
        if (p.widens.isNotEmpty) _Note(context.t('chatProposal.widens', args: {'files': p.widens.join(', ')})),
        if (conflict && status == 'pending')
          _Note(context.t('improvements.conflict', args: {'files': p.conflicts.join(', ')}), danger: true),
        if (status != 'pending')
          _Note(
            context.t(
              status == 'accepted' ? 'chatProposal.acceptedBy' : 'chatProposal.declinedBy',
              args: {'name': p.decidedBy.isEmpty ? '…' : p.decidedBy, 'when': when},
            ),
          )
        else if (p.canDecide && !refused) ...[
          _buttons(context, [
            FilledButton(
              style: _primary(context),
              onPressed: busy || !p.canAccept ? null : () => _decide(true),
              child: Text(context.t('chatProposal.accept')),
            ),
            OutlinedButton(
              style: _secondary(context),
              onPressed: busy ? null : () => _decide(false),
              child: Text(context.t('chatProposal.decline')),
            ),
          ]),
          if (!p.canAccept)
            _Note(context.t(conflict ? 'improvements.blockedConflict' : 'improvements.blockedSecurity')),
        ] else if (error == null)
          _Note(
            p.approvers.isEmpty
                ? context.t('chatProposal.waiting')
                : context.t('chatProposal.waitingFor', args: {'names': p.approvers.join(', ')}),
          ),
        if (error != null) _Note(error!, danger: true),
      ],
    );
  }
}

/// A workflow's approval step put to the person (#564), in the app's
/// inbox (#748, #794): the case, the question, the step and since when
/// it waits, then one button per option. GET /workflows/mine lists only the
/// steps that name the person, so the buttons are offered; the server still
/// checks. Once decided the card says what was chosen until the list is read
/// again ([decided]).
class WorkflowDecisionCard extends StatefulWidget {
  const WorkflowDecisionCard({
    super.key,
    required this.api,
    required this.decision,
    this.decided,
    this.onDecided,
    this.showWorkflow = false,
  });

  final CoveyApi api;
  final WorkflowDecision decision;

  /// Names the workflow in the card's top line: in the inbox (#794) the
  /// approvals of all workflows share one group.
  final bool showWorkflow;
  final String? decided;
  final ValueChanged<String>? onDecided;

  @override
  State<WorkflowDecisionCard> createState() => _WorkflowDecisionCardState();
}

class _WorkflowDecisionCardState extends State<WorkflowDecisionCard> with _Deciding {
  Future<void> _decide(String option) async {
    final d = widget.decision;
    if (await decide(() => widget.api.decideWorkflow(d.workflow, d.run, option))) {
      widget.onDecided?.call(option);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final d = widget.decision;
    final question = d.question.isNotEmpty ? d.question : (d.title.isNotEmpty ? d.title : d.caseRef);
    final workflow = d.name.isEmpty ? d.workflow : d.name;
    final caseLine = [
      if (widget.showWorkflow && workflow.isNotEmpty) workflow,
      if (d.caseRef.isNotEmpty) d.caseRef,
      if (d.title.isNotEmpty && d.title != question) d.title,
    ].join(' · ');
    final since = d.since;
    final chosen = widget.decided;
    return AnimatedOpacity(
      duration: const Duration(milliseconds: 200),
      opacity: chosen == null ? 1 : 0.6,
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        decoration: BoxDecoration(color: c.surface2, borderRadius: BorderRadius.circular(18)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (caseLine.isNotEmpty || since != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        caseLine,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.type.labelMedium?.copyWith(color: c.textSecondary),
                      ),
                    ),
                    if (since != null)
                      Flexible(
                        child: Text(
                          context.t('mobile.freigabeSeit', args: {'when': _since(context, since)}),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.type.labelSmall?.copyWith(
                            color: c.textMuted,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            Text(question, style: context.type.titleMedium),
            if (d.step.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  context.t('mobile.freigabeSchritt', args: {'step': d.step}),
                  style: context.type.bodySmall?.copyWith(color: c.textSecondary),
                ),
              ),
            if (chosen != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Row(
                  children: [
                    Icon(Icons.check_rounded, size: 18, color: c.textAccent),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        context.t('workflows.chat.decidedAs', args: {'choice': chosen}),
                        style: context.type.bodyMedium,
                      ),
                    ),
                  ],
                ),
              )
            else if (!refused && d.options.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                // Two options share the row in equal parts — big targets for
                // a thumb; more wrap at their natural width, so no label is
                // cut.
                child: d.options.length <= 2
                    ? Row(
                        children: [
                          for (var i = 0; i < d.options.length; i++) ...[
                            if (i > 0) const SizedBox(width: 8),
                            Expanded(
                              child: OutlinedButton(
                                style: _secondary(context),
                                onPressed: busy ? null : () => _decide(d.options[i]),
                                child: Text(d.options[i], maxLines: 1, overflow: TextOverflow.ellipsis),
                              ),
                            ),
                          ],
                        ],
                      )
                    : Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final o in d.options)
                            OutlinedButton(
                              style: _secondary(context),
                              onPressed: busy ? null : () => _decide(o),
                              child: Text(o),
                            ),
                        ],
                      ),
              ),
            if (error != null) _Note(error!, danger: true),
          ],
        ),
      ),
    );
  }
}

/// Today the time, this week the weekday, before that the date — as the
/// chat lists say when (#747).
String _since(BuildContext context, DateTime at) {
  final lang = Strings.of(context).language;
  final local = at.toLocal();
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  if (!local.isBefore(today)) return DateFormat.Hm(lang).format(local);
  if (!local.isBefore(today.subtract(const Duration(days: 6)))) return DateFormat.E(lang).format(local);
  return DateFormat.MMMd(lang).format(local);
}
