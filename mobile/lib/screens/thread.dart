import 'dart:math' as math;
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../chat_files.dart';
import '../chat_text.dart';
import '../chrome.dart';
import '../api.dart';
import '../call/call.dart';
import '../call/call_view.dart';
import '../light.dart';
import '../live.dart';
import '../diagnostics.dart';
import '../drafts.dart';
import '../face.dart';
import '../i18n.dart';
import '../icons.dart';
import '../level.dart';
import '../mention.dart';
import '../models.dart';
import '../push.dart';
import '../photo.dart';
import '../roster.dart';
import '../theme.dart';
import '../enter_sends.dart';
import '../steps.dart';
import '../ui.dart';
import 'agent_computer.dart';
import 'agent_panel.dart';
import 'account_dialog.dart';
import 'details_dialog.dart';
import 'login_dialog.dart';
import 'moderation.dart';
import 'notices.dart';
import 'decision_cards.dart';
import 'openers.dart';
import 'popover.dart';
import 'search.dart';

/// One agent, the conversation with it — or, since #440, any conversation:
/// a group, or a direct one with a colleague ([ThreadScreen.conversation]).
///
/// The compose box does what the web's does: a new message hands work over,
/// and an answer goes to the question it answers — chosen at the question,
/// not guessed from whichever task happens to be parked. Two intentions, two
/// places, the same rule as the web shell (#298).
///
/// A conversation reads through the conversation API and, once it has its
/// first page, only what came after the newest message it holds (#447) —
/// an open conversation that did not move costs a 304, not a page. Its
/// speakers are its members, each named at what they said; the direct
/// conversation with one agent stays the agent's thread, as on the web,
/// because it carries the agent's work around it.
///
/// Everybody speaks from the left, under their face and name, as on the web
/// (#869): no bubbles, the person's own lines among the others. How much of
/// an agent's work shows is the person's [Level], and everything about the
/// agent — its profile, its tasks — opens from the head: beside the
/// conversation where this screen is at least [panelBesideWidth] wide, as a
/// page pushed over it where it is not.
class ThreadScreen extends StatefulWidget {
  const ThreadScreen({
    super.key,
    required this.api,
    required this.agentId,
    required this.agentName,
    required this.me,
    this.agentSlug = '',
    this.faceState = FaceState.working,
    this.pick,
    this.seek,
    this.roster,
    this.onFound,
  }) : conversation = null;

  const ThreadScreen.conversation({
    super.key,
    required this.api,
    required Conversation this.conversation,
    required this.me,
    this.roster,
    this.onFound,
  }) : agentId = '',
       agentName = '',
       agentSlug = '',
       faceState = FaceState.working,
       pick = null,
       seek = null;

  /// From this width on the agent's panel stands beside the conversation.
  /// The screen measures itself: a pane of a wide window counts as what it
  /// is given, not as the window.
  static const panelBesideWidth = 760.0;

  /// The conversation this screen reads; null for an agent's thread.
  final Conversation? conversation;

  /// Swapped in tests, so attaching needs no file dialog.
  final Future<List<Attachment>> Function(AttachSource source)? pick;

  /// The line to stand at when it opens: one the search found (#927).
  final ThreadEntry? seek;

  /// Who the search knows, and where it leads when it finds something
  /// elsewhere; a screen that stands by itself reads and opens on its own.
  final Roster? roster;
  final void Function(Found found)? onFound;

  final CoveyApi api;
  final String agentId;
  final String agentName;

  /// For the face in the header (#337); without a slug there is none.
  final String agentSlug;
  final FaceState faceState;
  final Me me;

  @override
  State<ThreadScreen> createState() => _ThreadScreenState();
}

class _ThreadScreenState extends State<ThreadScreen> {
  /// The agent as the panel last read it: a stop or a resume made there
  /// shows in the conversation at once, not at the list's next look.
  AgentDetail? _agentNow;

  bool get _stopped => _agentNow?.killed ?? widget.faceState == FaceState.killed;

  FaceState get _face {
    final a = _agentNow;
    if (a == null) return widget.faceState;
    if (a.killed) return FaceState.killed;
    return widget.faceState == FaceState.killed ? FaceState.working : widget.faceState;
  }

  bool get _isConversation => widget.conversation != null;

  /// The panel is the agent's: a group or a colleague has none.
  bool get _hasPanel => !_isConversation && widget.agentId.isNotEmpty;

  /// Which tab of the panel is open, and whether this screen is wide enough
  /// to carry it beside the conversation (set at each layout).
  final _panelTab = ValueNotifier(AgentPanelTab.profile);
  bool _beside = false;

  /// The steps of the agent's work, read off its recording; null until read
  /// and where this seat may not read it — then no line stands for them.
  StepsIndex? _steps;
  String _stepsFor = '';

  /// Where the agent runs, said on the technical level.
  ({String runner, bool live})? _placement;
  bool _placementAsked = false;

  /// The conversation as last read: members and title. Starts as what the
  /// list handed over.
  late Conversation? _conv = widget.conversation;
  DateTime _convAt = DateTime(0);

  /// The conversation's messages held so far, oldest first, and whether
  /// there are older ones than the first.
  final _messages = <ConversationMessage>[];
  bool _older = false;
  bool _loadingOlder = false;

  /// Where this thread's unsent text is kept (#621): the screen goes when
  /// the person looks elsewhere, the draft stays.
  String get _draftKey => _isConversation ? Drafts.conversation(widget.conversation!.id) : Drafts.agent(widget.agentId);

  late final _text = TextEditingController(text: Drafts.instance.read(_draftKey));
  final _scroll = ScrollController();
  Thread? _thread;
  Object? _error;
  ThreadEntry? _answering;
  final _files = <Attachment>[];
  bool _sending = false;
  Timer? _poll;
  StreamSubscription<void>? _live;

  /// What a notification of this thread would open (#481).
  late final String _target = _isConversation ? PushNotices.targetOf(widget.conversation!) : widget.agentId;

  @override
  void initState() {
    super.initState();
    PushNotices.instance.shown(_target);
    _text.addListener(_keepDraft);
    _load();
    unawaited(_readBlocks());
    // No event stream yet: while the thread is open it asks again. The web
    // gets the same news over SSE; a phone that holds a stream open in the
    // background is a battery question for a later slice.
    // This agent's events from the instance (#419): a message answered, a
    // task moved, the triage thinking. The timer is the net under it.
    _live =
        (_isConversation
                ? LiveEvents.instance.of({'chat'}, conversationId: widget.conversation!.id)
                : LiveEvents.instance.of({'chat', 'task'}, agentId: widget.agentId))
            .listen((_) => _load());
    _poll = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!LiveEvents.instance.connected) _load();
    });
    CallSettings.enabled.addListener(_callSettingChanged);
    PanelPref.open.addListener(_callSettingChanged);
    LevelPref.changes.addListener(_levelChanged);
    _askPlacement();
  }

  /// Until the agent has been read the server decides alone.
  bool get _mayLogins {
    final a = _agentNow;
    return a == null || AgentAccess.canLogins(widget.me.role, a.access);
  }

  Future<void> _enterLogin(String site) async {
    final stored = await showLoginDialog(
      context,
      api: widget.api,
      agentId: widget.agentId,
      name: widget.agentName,
      site: site,
    );
    if (stored && mounted) _load();
  }

  Future<void> _shareDetails(ThreadEntry e) async {
    final shared = await showDetailsDialog(
      context,
      api: widget.api,
      name: e.speaker.isEmpty ? widget.agentName : e.speaker,
      taskId: e.taskId!,
      wish: e.details,
    );
    if (shared && mounted) _load();
  }

  Future<void> _connectAccount(ThreadEntry e) async {
    final shared = await showAccountDialog(
      context,
      api: widget.api,
      provider: e.connect,
      agent: (
        id: e.speakerId.isEmpty ? widget.agentId : e.speakerId,
        name: e.speaker.isEmpty ? widget.agentName : e.speaker,
      ),
    );
    if (shared && mounted) _load();
  }

  /// A level that shows more reads what it shows.
  void _levelChanged() {
    if (!mounted) return;
    setState(() {});
    _askPlacement();
    final th = _thread;
    if (th != null) _readSteps(th);
  }

  void _askPlacement() {
    if (_placementAsked || !_hasPanel || LevelPref.inChat != Level.tech) return;
    _placementAsked = true;
    widget.api
        .agentPlacement(widget.agentId)
        .then((p) {
          if (mounted) setState(() => _placement = p);
        })
        .catchError((Object _) {});
  }

  /// Reads the agent's recording for the steps of the tasks in this thread —
  /// once per set of tasks, and again while one of them runs. Not on the
  /// simple level, which shows none, and not for a thread without work.
  Future<void> _readSteps(Thread th) async {
    if (!_hasPanel || !LevelPref.inChat.atLeast(Level.standard)) return;
    final tasks = {
      for (final e in th.entries)
        if (e.taskId != null && (e.kind != 'message' || e.taskState == 'in_progress')) e.taskId!,
    };
    if (tasks.isEmpty) return;
    final running = th.entries.last.taskState == 'in_progress';
    final key = tasks.join(',');
    if (key == _stepsFor && !running) return;
    _stepsFor = key;
    try {
      final events = await widget.api.recording(widget.agentId);
      if (mounted) setState(() => _steps = events == null ? null : StepsIndex(events));
    } on ApiException {
      // This seat may not read the recording: no line for the steps.
      if (mounted) setState(() => _steps = null);
    }
  }

  /// Opens the agent's panel on [tab]: beside the conversation where there
  /// is room, as a page where there is not.
  void _showPanel(AgentPanelTab tab) {
    if (!_hasPanel) return;
    _panelTab.value = tab;
    if (_beside) {
      if (!PanelPref.open.value) PanelPref.set(true);
      return;
    }
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => _panel(embedded: false)));
  }

  void _togglePanel() {
    if (_beside && PanelPref.open.value) {
      PanelPref.set(false);
    } else {
      _showPanel(AgentPanelTab.profile);
    }
  }

  Widget _panel({required bool embedded}) {
    final running = _thread?.running;
    return AgentPanel(
      key: ValueKey('panel:${widget.agentId}'),
      api: widget.api,
      me: widget.me,
      agentId: widget.agentId,
      name: widget.agentName,
      slug: widget.agentSlug,
      faceState: _face,
      tab: _panelTab,
      currentTask: running == null
          ? null
          : running.redacted
          ? Strings.of(context).t('agent.backlog.redactedTitle')
          : running.title,
      onClose: embedded ? () => PanelPref.set(false) : null,
      onAgent: (a) {
        if (mounted) setState(() => _agentNow = a);
      },
    );
  }

  /// The composer's text as it went off, while it is on its way (#972).
  String? _outgoing;

  void _keepDraft() => Drafts.instance.write(_draftKey, _unsent(_text.text));

  /// What of [now] is not on its way: typed behind the message being sent,
  /// or in its place.
  String _unsent(String now) {
    final out = _outgoing;
    return out == null || !now.startsWith(out) ? now : now.substring(out.length).trimLeft();
  }

  void _callSettingChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    PushNotices.instance.hidden(_target);
    CallSettings.enabled.removeListener(_callSettingChanged);
    PanelPref.open.removeListener(_callSettingChanged);
    LevelPref.changes.removeListener(_levelChanged);
    _panelTab.dispose();
    _poll?.cancel();
    _live?.cancel();
    _text.removeListener(_keepDraft);
    _text.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// The reads started so far. Several run at once — the instance's
  /// `thinking` and `said` events, the minute timer — and a response to an
  /// earlier one can arrive after the response to a later one. Only the
  /// newest read sets the screen (#536); an older response would put the
  /// conversation back to before the answer that the notification already
  /// announced.
  var _reads = 0;

  /// Whom the person has blocked (#1033); null until read, and where the
  /// instance knows neither blocks nor reports.
  Set<String>? _blocks;

  /// What is held of the conversation no longer counts: the next read starts
  /// from the newest page.
  bool _reread = false;

  Future<void> _readBlocks() async {
    final b = await widget.api.blocks();
    if (mounted) setState(() => _blocks = b);
  }

  /// The other person of a direct conversation, null with an agent or a group.
  ConversationMember? get _person {
    final o = _conv?.other(widget.me.id);
    return o != null && o.human ? o : null;
  }

  Future<void> _setBlocked(String human, bool on) async {
    try {
      await widget.api.setBlocked(human, on);
      await _afterBlock();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  /// What is held was read before the change: read it again.
  Future<void> _afterBlock() async {
    _reread = true;
    await Future.wait([_readBlocks(), _load()]);
  }

  Future<void> _report(ThreadEntry e) async {
    final conversation = _conv?.id ?? _thread?.conversationId ?? '';
    final blocked = await showReport(context, widget.api, (
      conversation: conversation,
      message: e.messageId,
      name: e.speaker.isEmpty ? widget.agentName : e.speaker,
      human: e.speakerHuman,
    ), personal: widget.me.personal);
    if (blocked && mounted) await _afterBlock();
  }

  bool _mayReport(ThreadEntry e) =>
      _blocks != null &&
      !e.fromPerson &&
      !e.blocked &&
      e.messageId.isNotEmpty &&
      (_isConversation || (_thread?.conversationId ?? '').isNotEmpty);

  Future<void> _load() async {
    final read = ++_reads;
    try {
      final th = _isConversation ? await _loadConversation() : await widget.api.thread(widget.agentId);
      if (!mounted || read != _reads) return;
      _markRead(th);
      setState(() {
        _thread = th;
        _error = null;
        // The question may have been answered elsewhere in the meantime.
        if (_answering != null && !th.entries.any((e) => e.id == _answering!.id && e.isOpenQuestion)) {
          _answering = null;
        }
      });
      unawaited(_readSteps(th));
      _standAtSought(th);
    } catch (e) {
      if (mounted && read == _reads) setState(() => _error = e);
    }
  }

  /// The line the search found, until it was shown once.
  late ThreadEntry? _seek = widget.seek;
  ThreadEntry? _sought;
  final _soughtKey = GlobalKey();

  bool _finding = false;

  /// The search as a pop-up over the window (#939), with this colleague
  /// marked: what it finds is shown in its place here. Taking the mark off
  /// leads to the search over everybody, and so elsewhere. A conversation
  /// between people is searched in what stands on the screen.
  Future<void> _find() async {
    if (_finding) return;
    setState(() => _finding = true);
    final roster = widget.roster ?? Roster(widget.api);
    final conv = _conv;
    Found? found;
    try {
      found = await openSearch(
        context,
        api: widget.api,
        roster: roster,
        meId: widget.me.id,
        marked: _isConversation
            ? null
            : roster.agent(widget.agentId) ??
                  Agent(
                    id: widget.agentId,
                    slug: widget.agentSlug,
                    displayName: widget.agentName,
                    jobTitle: '',
                    status: widget.faceState == FaceState.sleeping ? 'sleeping' : '',
                    departmentId: null,
                    killed: _stopped,
                  ),
        within: conv == null ? null : (talk: conv, lines: _thread?.entries ?? const []),
      );
    } finally {
      if (widget.roster == null) roster.dispose();
      if (mounted) setState(() => _finding = false);
    }
    if (found == null || !mounted) return;
    final line = found.line;
    final here = _isConversation ? found.conversation?.id == conv?.id : found.agent?.id == widget.agentId;
    if (here) {
      _seek = line;
      if (_thread case final th?) _standAtSought(th);
      return;
    }
    if (widget.onFound case final go?) return go(found);
    final a = found.agent;
    unawaited(
      Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(
          builder: (_) => a == null
              ? ThreadScreen.conversation(api: widget.api, conversation: found!.conversation!, me: widget.me)
              : ThreadScreen(
                  api: widget.api,
                  agentId: a.id,
                  agentName: a.displayName,
                  agentSlug: a.slug,
                  faceState: faceStateOf(killed: a.killed, status: a.status),
                  me: widget.me,
                  seek: line,
                ),
        ),
      ),
    );
  }

  @override
  void didUpdateWidget(ThreadScreen old) {
    super.didUpdateWidget(old);
    if (widget.seek == null || identical(widget.seek, old.seek)) return;
    _seek = widget.seek;
    if (_thread case final th?) _standAtSought(th);
  }

  /// Scrolls to the line sought and marks it. The search looks further back
  /// than the thread is read: a line from before that is put in front of it,
  /// so what was found can always be seen.
  void _standAtSought(Thread th) {
    final sought = _seek;
    if (sought == null) return;
    _seek = null;
    setState(() {
      _sought =
          th.entries.where((e) => e.kind == sought.kind && e.at == sought.at && e.text == sought.text).firstOrNull ??
          sought;
    });
    unawaited(_scrollToSought());
  }

  Future<void> _scrollToSought() async {
    // The list builds only what is near: page back until the line is there.
    for (var i = 0; i < 60; i++) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      final line = _soughtKey.currentContext;
      if (line != null && line.mounted) {
        return Scrollable.ensureVisible(line, alignment: 0.5, duration: const Duration(milliseconds: 160));
      }
      if (!_scroll.hasClients) continue;
      final p = _scroll.position;
      if (p.pixels >= p.maxScrollExtent) return;
      _scroll.jumpTo(math.min(p.pixels + p.viewportDimension * 0.8, p.maxScrollExtent));
    }
  }

  /// A conversation's read: the members now and then (a group changes
  /// while it is open), the newest page the first time, and afterwards only
  /// what came after the newest message held — page by page while the
  /// instance says there is more.
  Future<Thread> _loadConversation() async {
    final id = widget.conversation!.id;
    if (DateTime.now().difference(_convAt) > const Duration(seconds: 30)) {
      _conv = await widget.api.conversation(id);
      _convAt = DateTime.now();
    }
    var pending = false;
    if (_messages.isEmpty || _reread) {
      final page = await widget.api.conversationMessages(id);
      _reread = false;
      _messages.clear();
      _merge(page.messages);
      _older = page.more;
      pending = page.pending;
    } else {
      for (var i = 0; i < 20; i++) {
        final page = await widget.api.conversationMessages(id, after: _messages.last.id);
        _merge(page.messages);
        pending = page.pending;
        if (!page.more || page.messages.isEmpty) break;
      }
    }
    return _asThread(pending);
  }

  /// Takes messages in by their id: a delta overlaps what is held, and a
  /// message just sent is held before the next read brings it.
  void _merge(Iterable<ConversationMessage> incoming) {
    final known = {for (final m in _messages) m.id};
    for (final m in incoming) {
      if (known.add(m.id)) _messages.add(m);
    }
    _messages.sort((a, b) => (a.createdAt ?? DateTime(0)).compareTo(b.createdAt ?? DateTime(0)));
  }

  Thread _asThread(bool pending) {
    final members = {for (final m in _conv?.members ?? const <ConversationMember>[]) '${m.kind}:${m.id}': m};
    return Thread(
      entries: [
        for (final m in _messages)
          ThreadEntry.fromMessage(m, meId: widget.me.id, slug: members['${m.authorKind}:${m.authorId}']?.slug ?? ''),
      ],
      pending: pending,
    );
  }

  /// The page before the oldest message held.
  Future<void> _loadOlder() async {
    if (_loadingOlder || _messages.isEmpty) return;
    setState(() => _loadingOlder = true);
    try {
      final page = await widget.api.conversationMessages(widget.conversation!.id, before: _messages.first);
      _merge(page.messages);
      if (mounted) {
        setState(() {
          _older = page.more;
          _thread = _asThread(_thread?.pending ?? false);
        });
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _loadingOlder = false);
    }
  }

  DateTime? _readUpTo;

  /// What is on the screen has been read (#378): up to the newest entry
  /// shown, not up to now — an answer arriving meanwhile stays unread.
  void _markRead(Thread th) {
    final newest = th.entries
        .map((e) => e.at)
        .nonNulls
        .fold<DateTime?>(null, (a, b) => a == null || b.isAfter(a) ? b : a);
    if (newest == null || (_readUpTo != null && !newest.isAfter(_readUpTo!))) return;
    _readUpTo = newest;
    final mark = _isConversation
        ? widget.api.markConversationRead(widget.conversation!.id, newest)
        : widget.api.markThreadRead(widget.agentId, newest);
    mark
        .then<void>((_) {
          threadsRead.value++;
        })
        .catchError((Object e) {
          diag('thread', 'not marked read: $e');
        });
  }

  /// Picks photos, videos or files to go with the next message (#340). They
  /// travel with the message itself (#586), in an agent's thread as in a
  /// conversation. What would cross the server's limits is not taken: the
  /// person hears it now, not after the upload.
  Future<void> _attach() async {
    final strings = Strings.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final source = await chooseAttachSource(context);
    if (source == null) return;
    final List<Attachment> picked;
    try {
      picked = await (widget.pick ?? pickAttachments)(source);
    } on PlatformException catch (e) {
      diag('thread', 'attach: ${e.code} ${e.message}');
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            e.code == 'camera_access_denied'
                ? strings.t('mobile.kameraVerweigert')
                : strings.t('mobile.fehler', args: {'error': e.message ?? e.code}),
          ),
        ),
      );
      return;
    }
    if (picked.isEmpty || !mounted) return;
    final limit = attachmentLimit(strings, [..._files, ...picked]);
    if (limit != null) {
      messenger.showSnackBar(SnackBar(content: Text(limit)));
      return;
    }
    setState(() => _files.addAll(picked));
  }

  /// Sends what stands in the composer — or [quick], one of the answers the
  /// agent offered (#903), to the question [to] or as a message; the
  /// composer then keeps what it holds.
  Future<void> _send({String? quick, ThreadEntry? to}) async {
    final text = quick ?? _text.text.trim();
    final q = quick == null ? _answering : to;
    // Files alone are a message too (#586). An answer to a question is text
    // only — the reply route takes no files — and the files held stay for
    // the next message.
    final files = q == null && quick == null ? List<Attachment>.of(_files) : const <Attachment>[];
    if ((text.isEmpty && files.isEmpty) || _sending) return;
    final messenger = ScaffoldMessenger.of(context);
    final strings = Strings.of(context);
    final t = strings.t;
    final limit = attachmentLimit(strings, files);
    if (limit != null) {
      messenger.showSnackBar(SnackBar(content: Text(limit)));
      return;
    }
    setState(() => _sending = true);
    if (quick == null) {
      _outgoing = _text.text;
      _keepDraft();
    }
    try {
      if (q != null) {
        final r = await widget.api.reply(q.taskId!, text);
        // The answer stands in the conversation the question went to
        // (#620); held at once, as a message just sent is.
        final answer = r.message;
        if (_isConversation && answer != null && answer.conversationId == widget.conversation!.id) {
          _merge([answer]);
        }
        // Not an error, and not retried: nobody was waiting (spec/27).
        if (!r.woken && messenger.mounted) messenger.showSnackBar(SnackBar(content: Text(t('mobile.nichtGeweckt'))));
      } else if (_isConversation) {
        final sent = await widget.api.postConversationMessage(widget.conversation!.id, text, files: files);
        _merge([sent]);
      } else {
        await widget.api.send(widget.agentId, text, files: files);
      }
      if (!mounted) return;
      if (quick == null) {
        final rest = _unsent(_text.text);
        _outgoing = null;
        if (rest != _text.text) {
          _text.value = TextEditingValue(
            text: rest,
            selection: TextSelection.collapsed(offset: rest.length),
          );
        }
      }
      setState(() {
        if (_answering?.id == q?.id) _answering = null;
        _files.removeWhere(files.contains);
      });
      await _load();
    } on ApiException catch (e) {
      // Not sent: it is a draft again, before whatever was typed since.
      final back = _outgoing;
      _outgoing = null;
      if (mounted) {
        _keepDraft();
      } else if (back != null) {
        final since = Drafts.instance.read(_draftKey);
        Drafts.instance.write(_draftKey, since.isEmpty ? back : '$back\n$since');
      }
      // The instance decides what a role may do; the app says what it heard.
      // A 403 has two causes on this route, and they need different words:
      // the organisation has the team surface off, or the role may not write.
      // In a conversation a 403 says its own reason — the organisation's
      // reach, a group's rules (#440) — and is shown as it is.
      final text = e.status != 403
          ? e.message
          : e.message.contains('team surface')
          ? t('mobile.teamAusKurz')
          : _isConversation
          ? e.message
          : t('chat.readOnly');
      if (messenger.mounted) messenger.showSnackBar(SnackBar(content: Text(text)));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  /// Whether this thread offers a call (#494): the direct conversation with
  /// an agent that is not stopped, on the Mac, with the trial switched on.
  bool get _canCall =>
      !_isConversation &&
      !_stopped &&
      widget.me.teamSurface &&
      widget.agentId.isNotEmpty &&
      CallSettings.supported &&
      CallSettings.enabled.value;

  void _call() {
    if (!_canCall) return;
    CallScreen.open(
      context,
      api: widget.api,
      agentId: widget.agentId,
      agentName: widget.agentName,
      agentSlug: widget.agentSlug,
    );
  }

  static const _leastPanel = 320.0;
  static const _leastConversation = 360.0;

  @override
  Widget build(BuildContext context) {
    // The screen measures itself: where it is wide enough the agent's panel
    // stands beside the conversation, in a column of its own.
    return LayoutBuilder(
      builder: (context, box) {
        _beside = _hasPanel && box.maxWidth >= ThreadScreen.panelBesideWidth;
        final open = _beside && PanelPref.open.value;
        final conversation = PlumageLight(
          tint: !_isConversation && widget.agentSlug.isNotEmpty ? faceTone(widget.agentSlug) : null,
          fade: open ? LightFade.both : LightFade.start,
          child: _conversation(context, panelOpen: open),
        );
        if (!open) return conversation;
        final panel = _panel(embedded: true);
        return ValueListenableBuilder<double?>(
          valueListenable: PanelPref.width,
          builder: (context, drawn, panel) {
            // Any share the person likes, as long as both can be read.
            final most = math.max(_leastPanel, box.maxWidth - _leastConversation);
            final width = (drawn ?? (box.maxWidth * 0.4).clamp(360.0, 400.0)).clamp(_leastPanel, most);
            return Stack(
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: conversation),
                    VerticalDivider(width: 0.6, thickness: 0.6, color: context.colors.hairline),
                    SizedBox(width: width, child: panel),
                  ],
                ),
                Positioned(
                  right: width - _PanelGrip.width / 2,
                  top: 0,
                  bottom: 0,
                  child: _PanelGrip(
                    onDrag: (dx) => PanelPref.width.value = (width - dx).clamp(_leastPanel, most),
                    onReset: () => PanelPref.width.value = null,
                  ),
                ),
              ],
            );
          },
          child: panel,
        );
      },
    );
  }

  Widget _conversation(BuildContext context, {required bool panelOpen}) {
    final c = context.colors;
    final th = _thread;
    final level = LevelPref.inChat;
    // Newest at the bottom, where the thumb and the compose box are: the list
    // is drawn reversed.
    final entries = th?.entries.reversed.toList() ?? <ThreadEntry>[];
    if (_sought case final s? when th != null) {
      final i = entries.indexWhere((e) => e.kind == s.kind && e.at == s.at && e.text == s.text);
      if (i < 0) {
        entries.add(s);
      } else {
        entries[i] = s;
      }
    }
    final open = ThreadEntry.openQuestions(th?.entries ?? const []);
    final conv = _conv;
    final meId = widget.me.id;
    final agents = conv?.active.where((m) => m.agent).toList() ?? const <ConversationMember>[];
    // Who is thinking while a message waits for its decision: the agent of
    // the thread, or in a conversation the one agent in it.
    final (thinkerName, thinkerSlug) = !_isConversation
        ? (widget.agentName, widget.agentSlug)
        : agents.length == 1
        ? (agents.single.name, agents.single.slug)
        : ('', '');
    final older = _isConversation && _older && entries.isNotEmpty;
    // The agent works on what stands last in the thread: the task says so.
    final runningTask = !_isConversation && entries.isNotEmpty && entries.first.taskState == 'in_progress'
        ? entries.first.taskId
        : null;
    final working = th != null && (th.pending || runningTask != null);
    // The steps of a piece of work stand at the first thing the agent wrote
    // about it — none on the simple level, and none where the recording is
    // not readable.
    final steps = level.atLeast(Level.standard) ? _steps : null;
    final answered = <String>{};
    final stepsAt = <String>{};
    for (final e in th?.entries ?? const <ThreadEntry>[]) {
      if (e.taskId == null || e.kind == 'message' || !answered.add(e.taskId!)) continue;
      stepsAt.add(e.id);
    }
    final stateWord = context.t(switch (_face) {
      FaceState.killed => 'status.killed',
      FaceState.sleeping => 'status.sleeping',
      // Asking or thinking, it is at work: the bird shows which.
      FaceState.working || FaceState.waiting || FaceState.thinking => 'status.working',
    });
    final placement = _placement;
    final panelLabel = context.t(panelOpen ? 'team.panel.schliessen' : 'team.panel.zeigen');
    final scaffold = Scaffold(
      appBar: ChromeAppBar(
        actions: [
          if (_canCall)
            IconButton(
              key: const ValueKey('call'),
              tooltip: context.t('call.button', args: {'name': widget.agentName}),
              icon: Icon(AppIcons.call.of(context)),
              onPressed: _call,
            ),
          if (_isConversation || widget.agentId.isNotEmpty)
            IconButton(
              key: const ValueKey('find-toggle'),
              tooltip: context.t('team.imVerlaufSuchen'),
              isSelected: _finding,
              style: _finding ? IconButton.styleFrom(backgroundColor: c.fill2) : null,
              icon: Icon(AppIcons.search.of(context)),
              onPressed: _find,
            ),
          if (_person case final p? when _blocks != null)
            Builder(
              builder: (context) => IconButton(
                key: const ValueKey('person-menu'),
                tooltip: context.t('conversation.more'),
                icon: Icon(AppIcons.more.of(context)),
                onPressed: () => showMenuAt<void>(
                  context,
                  at: menuAnchor(context),
                  menu: Builder(
                    builder: (context) => MenuRow(
                      AppIcons.block,
                      context.t(_blocks!.contains(p.id) ? 'report.unblock' : 'report.block'),
                      () {
                        Navigator.pop(context);
                        unawaited(_setBlocked(p.id, !_blocks!.contains(p.id)));
                      },
                      key: const ValueKey('block'),
                      danger: !_blocks!.contains(p.id),
                    ),
                  ),
                ),
              ),
            ),
          // The agent's profile and tasks: beside the conversation where
          // there is room, a page where there is not.
          if (_hasPanel)
            IconButton(
              key: const ValueKey('panel-toggle'),
              tooltip: panelLabel,
              isSelected: panelOpen,
              icon: Icon(AppIcons.panel.of(context)),
              onPressed: _togglePanel,
            ),
          const SizedBox(width: 8),
        ],
        // Beside a back control the face follows it directly; without one
        // (the detail pane of a wide window) it keeps the content margin.
        titleSpacing: (ModalRoute.of(context)?.canPop ?? false) ? 0 : 16,
        title: _isConversation
            ? _ConversationHead(api: widget.api, conversation: conv!, meId: meId)
            : _AgentHead(
                name: widget.agentName,
                slug: widget.agentSlug,
                face: _face,
                // The state in words under the name, as a messenger says
                // "online": the face shows it, the word says it. Where the
                // agent runs is a technical line.
                line: [
                  stateWord,
                  if (level == Level.tech && placement != null && placement.live)
                    context.t('conversation.runsOn', args: {'where': placement.runner}),
                ].join(' · '),
                tooltip: _hasPanel ? context.t(panelOpen ? 'team.panel.schliessen' : 'team.panel.oeffnen') : null,
                onTap: _hasPanel ? _togglePanel : null,
              ),
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (_hasPanel) HostLine(api: widget.api, agentId: widget.agentId, name: widget.agentName),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  context.t('mobile.fehler', args: {'error': '$_error'}),
                  style: context.type.bodyMedium?.copyWith(color: c.textDanger),
                ),
              ),
            Expanded(
              child: th == null
                  ? Center(child: Text(context.t('common.loading')))
                  : entries.isEmpty
                  ? (_isConversation
                        ? _EmptyConversation(hint: conv!.group && agents.isNotEmpty)
                        : _Empty(name: widget.agentName, slug: widget.agentSlug, state: _face))
                  : LayoutBuilder(
                      // A reading width on a wide pane, centred (#397).
                      builder: (context, box) {
                        final side = ((box.maxWidth - 760) / 2).clamp(16.0, double.infinity);
                        return ListView.builder(
                          controller: _scroll,
                          reverse: true,
                          padding: EdgeInsets.fromLTRB(side, 12, side, 8),
                          itemCount: entries.length + (working ? 1 : 0) + (older ? 1 : 0),
                          itemBuilder: (context, i) {
                            if (working && i == 0) {
                              return _Working(
                                name: thinkerName,
                                slug: thinkerSlug,
                                // Without the steps, the word says that work is
                                // going on.
                                steps: steps != null && runningTask != null && !answered.contains(runningTask)
                                    ? StepsView(
                                        key: ValueKey('steps-view:$runningTask'),
                                        api: widget.api,
                                        agentId: widget.agentId,
                                        taskId: runningTask,
                                        known: steps.of(runningTask),
                                        running: true,
                                        level: level,
                                      )
                                    : null,
                              );
                            }
                            // The oldest end of the list: the page before it,
                            // on request.
                            if (older && i == entries.length + (working ? 1 : 0)) {
                              return Padding(
                                padding: const EdgeInsets.symmetric(vertical: 8),
                                child: Center(
                                  child: TextButton(
                                    onPressed: _loadingOlder ? null : _loadOlder,
                                    child: Text(context.t('conversation.older')),
                                  ),
                                ),
                              );
                            }
                            final k = i - (working ? 1 : 0);
                            final e = entries[k];
                            // entries is newest-first; the line before this one
                            // in time is the next one in the list.
                            final earlier = k + 1 < entries.length ? entries[k + 1] : null;
                            final newDay = earlier == null || !_sameDay(earlier.at, e.at);
                            // Work that came from elsewhere — a webhook, the
                            // schedule, a colleague — is what the agent was
                            // told, not what it said: a quiet line that unfolds.
                            final order = _isOrder(e);
                            // The task a line belongs to is named once, where
                            // the run of its lines starts.
                            final taskLine =
                                !order &&
                                e.taskTitle.isNotEmpty &&
                                e.kind != 'message' &&
                                (earlier == null || earlier.taskId != e.taskId || earlier.fromPerson);
                            // A run (#397): the same speaker again within five
                            // minutes, same day, in plain conversation. Only its
                            // first entry carries the face and the head.
                            bool plain(ThreadEntry x) =>
                                (x.kind == 'message' || x.kind == 'answer' || x.kind == 'note') && !_isOrder(x);
                            final continues =
                                earlier != null &&
                                !newDay &&
                                !taskLine &&
                                plain(e) &&
                                plain(earlier) &&
                                earlier.author == e.author &&
                                e.at != null &&
                                earlier.at != null &&
                                e.at!.difference(earlier.at!) < const Duration(minutes: 5);
                            final (speaker, avatar) = _speakerOf(e);
                            Widget line = order
                                ? _Order(entry: e, level: level)
                                : _Entry(
                                    api: widget.api,
                                    entry: e,
                                    first: !continues,
                                    name: speaker,
                                    avatar: avatar,
                                    selected: open.contains(e) && _answering?.id == e.id,
                                    onDecided: _load,
                                    onReport: _mayReport(e) ? () => _report(e) : null,
                                    onUnblock: e.blocked ? () => _setBlocked(e.speakerId, false) : null,
                                    onAnswer: open.contains(e) && widget.me.teamSurface && !_stopped
                                        ? () => setState(() => _answering = _answering?.id == e.id ? null : e)
                                        : null,
                                    onBrowser: e.browser && open.contains(e) && _hasPanel
                                        ? () => _showPanel(AgentPanelTab.browser)
                                        : null,
                                    onLogin: e.login.isNotEmpty && open.contains(e) && _hasPanel && _mayLogins
                                        ? () => _enterLogin(e.login)
                                        : null,
                                    onDetails:
                                        e.details.isNotEmpty &&
                                            e.taskId != null &&
                                            e.detailsFor == widget.me.id &&
                                            open.contains(e)
                                        ? () => _shareDetails(e)
                                        : null,
                                    onConnect: e.connect.isNotEmpty && e.connectFor == widget.me.id && open.contains(e)
                                        ? () => _connectAccount(e)
                                        : null,
                                    muting: e.notices.isEmpty || (_conv?.group ?? false)
                                        ? null
                                        : MuteNotices(
                                            key: ValueKey('mute:${e.id}'),
                                            api: widget.api,
                                            agentId: e.speakerId.isEmpty ? widget.agentId : e.speakerId,
                                            name: e.speaker.isEmpty ? widget.agentName : e.speaker,
                                            notices: e.notices,
                                          ),
                                    // Beside an open question, and beside the last
                                    // thing said when that asks; in a group a
                                    // plain message would not say whom it is for.
                                    onSuggestion: !widget.me.teamSurface || _stopped || _sending
                                        ? null
                                        : open.contains(e)
                                        ? (s) => _send(quick: s, to: e)
                                        : k == 0 && !e.fromPerson && e.kind != 'question' && !(_conv?.group ?? false)
                                        ? (s) => _send(quick: s)
                                        : null,
                                  );
                            if (identical(e, _sought)) {
                              line = DecoratedBox(
                                key: _soughtKey,
                                decoration: BoxDecoration(color: c.fill, borderRadius: BorderRadius.circular(14)),
                                child: line,
                              );
                            }
                            final showSteps = steps != null && e.taskId != null && stepsAt.contains(e.id);
                            if (!taskLine && !showSteps && (!newDay || e.at == null)) return line;
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (newDay && e.at != null) _DaySeparator(at: e.at!),
                                if (taskLine)
                                  _TaskLine(
                                    text: '${e.taskTitle} · ${context.t('status.${e.taskState}')}',
                                    onTap: _hasPanel ? () => _showPanel(AgentPanelTab.tasks) : null,
                                  ),
                                if (showSteps)
                                  Padding(
                                    padding: const EdgeInsets.only(left: _gutter),
                                    child: StepsView(
                                      key: ValueKey('steps-view:${e.taskId}'),
                                      api: widget.api,
                                      agentId: widget.agentId,
                                      taskId: e.taskId!,
                                      known: steps.of(e.taskId!),
                                      running: e.taskState == 'in_progress',
                                      level: level,
                                    ),
                                  ),
                                line,
                              ],
                            );
                          },
                        );
                      },
                    ),
            ),
            // What waits for the person's decision about this agent, with
            // its buttons, above the input (#622).
            if (!_isConversation && widget.agentId.isNotEmpty)
              DecisionPanel(
                // What fits the moment, sent with one tap (#928); gone while
                // something of one's own is being written.
                otherwise: switch (_openers(th, open)) {
                  [] => null,
                  final openers => ValueListenableBuilder(
                    valueListenable: _text,
                    builder: (context, text, _) => text.text.trim().isEmpty
                        ? Openers(
                            openers: openers,
                            onSend: _sending ? null : (s) => _send(quick: s),
                          )
                        : const SizedBox.shrink(),
                  ),
                },
                api: widget.api,
                me: widget.me,
                agentId: widget.agentId,
                inThread: {for (final e in entries) ?e.proposal?.id},
                onDecided: _load,
              ),
            // A stopped agent takes no messages (#414): the server refuses
            // them, and the composer gives way to a sentence saying why.
            if (_stopped)
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 18),
                  child: Text(
                    context.t('team.gestopptHinweis', args: {'name': widget.agentName}),
                    textAlign: TextAlign.center,
                    style: context.type.bodyMedium?.copyWith(color: context.colors.textDanger),
                  ),
                ),
              )
            else if (_person case final p? when _blocks?.contains(p.id) ?? false)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                child: BlockedLine(
                  context.t('report.blockedHere', args: {'name': p.name}),
                  onUnblock: () => _setBlocked(p.id, false),
                  centred: true,
                ),
              )
            else
              _Composer(
                controller: _text,
                mentions: conv == null ? const [] : mentionCandidates(conv, meId),
                // "Message <name>", as the web's field says it. A group with
                // agents keeps the sentence that says how to address one.
                hint: _isConversation && conv!.group && agents.isNotEmpty
                    ? context.t('conversation.placeholderGroup')
                    : _hintTo(context, _isConversation ? conv!.name(meId) : widget.agentName),
                answering: _answering,
                sending: _sending,
                // An instance from before #944 can have conversations switched
                // off and refuses a new message then.
                enabled: widget.me.teamSurface,
                onCancelAnswer: () => setState(() => _answering = null),
                onSend: _send,
                files: _files,
                // An answer goes to a question and carries no files.
                onAttach: _answering != null ? null : _attach,
                onRemove: (f) => setState(() => _files.remove(f)),
                tint: !_isConversation && widget.agentSlug.isNotEmpty ? faceTone(widget.agentSlug) : null,
              ),
          ],
        ),
      ),
    );
    if (!_canCall) return scaffold;
    // ⌘⇧C calls, as the button does.
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.keyC, meta: true, shift: true): _call},
      child: scaffold,
    );
  }

  List<Opener> _openers(Thread? th, Set<ThreadEntry> open) {
    if (th == null || _isConversation || !widget.me.teamSurface || _stopped || _files.isNotEmpty) return const [];
    // The People department begins with a description of whom one needs.
    if (_answering != null || widget.agentSlug == 'people') return const [];
    final last = th.entries.lastOrNull;
    return openersFor(
      last: last,
      running: th.pending || last?.taskState == 'in_progress' || (last?.kind == 'message' && last?.taskState == 'open'),
      offered: open.isNotEmpty || (last?.suggestions.isNotEmpty ?? false),
    );
  }

  /// "Message Theo"; without a name to say, the plain sentence.
  static String _hintTo(BuildContext context, String name) => name.trim().isEmpty || name == '…'
      ? context.t('conversation.placeholder')
      : context.t('chat.placeholderTo', args: {'name': name});

  /// Whether a line is work handed to the agent from elsewhere: a message in
  /// its thread that no person wrote in the chat.
  bool _isOrder(ThreadEntry e) => !_isConversation && e.kind == 'message' && !e.fromPerson;

  /// Who said a line, and their picture: an agent's bird, a person's photo
  /// or monogram. The person's own lines stand like everybody's — under
  /// their name, on the left.
  (String, Widget) _speakerOf(ThreadEntry e) {
    const size = _Entry.avatarSize;
    final me = widget.me;
    final myName = me.displayName.isNotEmpty ? me.displayName : me.email;
    if (!_isConversation) {
      if (e.fromPerson) {
        // `chat:<mail>` names who wrote it; a colleague's line in the same
        // thread carries their address.
        final who = e.author.substring(e.author.indexOf(':') + 1);
        final mine = who.isEmpty || who == me.email;
        final name = mine ? myName : who;
        return (
          name,
          PersonPhoto(
            api: mine ? widget.api : null,
            humanId: mine ? me.id : who,
            photoId: mine ? me.photoId : null,
            name: name,
            size: size,
          ),
        );
      }
      return (
        widget.agentName,
        widget.agentSlug.isEmpty
            ? PersonPhoto(api: null, humanId: widget.agentId, photoId: null, name: widget.agentName, size: size)
            : Face(slug: widget.agentSlug, state: _face, size: size),
      );
    }
    if (e.speakerHuman) {
      final mine = e.mine ?? false;
      final name = e.speaker.isNotEmpty ? e.speaker : (mine ? myName : '');
      return (
        name,
        PersonPhoto(api: widget.api, humanId: e.speakerId, photoId: mine ? me.photoId : null, name: name, size: size),
      );
    }
    return (
      e.speaker,
      e.speakerSlug.isNotEmpty
          ? Face(slug: e.speakerSlug, size: size)
          : PersonPhoto(api: null, humanId: e.speakerId, photoId: null, name: e.speaker, size: size),
    );
  }
}

/// The column the faces stand in, and the gap to what is said: every line
/// of the conversation starts at the same edge.
const _gutter = _Entry.avatarSize + 10;

/// An agent's thread's header: the bird, the name, the state in words. Where
/// the agent has a panel, the whole of it opens that.
class _AgentHead extends StatelessWidget {
  const _AgentHead({
    required this.name,
    required this.slug,
    required this.face,
    required this.line,
    this.tooltip,
    this.onTap,
  });

  final String name;
  final String slug;
  final FaceState face;
  final String line;
  final String? tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final head = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (slug.isNotEmpty) ...[Face(slug: slug, state: face, size: 34), const SizedBox(width: 12)],
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.type.titleMedium),
              Text(line, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.type.labelSmall),
            ],
          ),
        ),
      ],
    );
    if (onTap == null) return head;
    return Tooltip(
      message: tooltip ?? '',
      child: Semantics(
        button: true,
        child: InkWell(
          key: const ValueKey('thread-head'),
          onTap: onTap,
          borderRadius: BorderRadius.circular(14),
          child: Padding(padding: const EdgeInsets.fromLTRB(4, 4, 12, 4), child: head),
        ),
      ),
    );
  }
}

/// The agent is at it: its bird thinking, a sentence, and — where the level
/// shows them — the steps of what runs.
class _Working extends StatelessWidget {
  const _Working({required this.name, required this.slug, this.steps});

  final String name;
  final String slug;
  final Widget? steps;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: _Entry.avatarSize,
            child: slug.isEmpty
                ? null
                : Center(
                    child: Face(slug: slug, state: FaceState.thinking, size: 28),
                  ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 5),
                  child: Text(
                    name.isEmpty ? '…' : '$name ${context.t('team.arbeitetGerade')}',
                    style: context.type.bodySmall,
                  ),
                ),
                ?steps,
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A conversation's header (#440): a group's mark, its name and how many
/// are in it; a colleague's monogram, name and address.
class _ConversationHead extends StatelessWidget {
  const _ConversationHead({required this.api, required this.conversation, required this.meId});

  final CoveyApi api;
  final Conversation conversation;
  final String meId;

  @override
  Widget build(BuildContext context) {
    final c = conversation;
    final other = c.other(meId);
    final line = c.group
        ? context.t('conversation.membersCount', args: {'count': c.active.length})
        : (other?.email ?? '');
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (c.group)
          const GroupMark(size: 34)
        else if (other != null && other.agent && other.slug.isNotEmpty)
          Face(slug: other.slug, size: 34)
        else if (other != null)
          PersonPhoto(api: api, humanId: other.id, photoId: null, name: other.name, size: 34),
        const SizedBox(width: 12),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(c.name(meId), overflow: TextOverflow.ellipsis, style: context.type.titleMedium),
              if (line.isNotEmpty) Text(line, overflow: TextOverflow.ellipsis, style: context.type.labelSmall),
            ],
          ),
        ),
      ],
    );
  }
}

/// A conversation nobody has said anything in yet; in a group with agents,
/// how one addresses them.
class _EmptyConversation extends StatelessWidget {
  const _EmptyConversation({required this.hint});

  final bool hint;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(context.t('conversation.emptyThread'), textAlign: TextAlign.center, style: context.type.titleLarge),
            if (hint) ...[
              const SizedBox(height: 8),
              Text(context.t('conversation.agentHint'), textAlign: TextAlign.center, style: context.type.bodyMedium),
            ],
          ],
        ),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.name, required this.slug, required this.state});

  final String name;
  final String slug;
  final FaceState state;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (slug.isNotEmpty) ...[Face(slug: slug, state: state, size: 72), const SizedBox(height: 18)],
            Text(
              context.t('team.leerTitel', args: {'name': name}),
              textAlign: TextAlign.center,
              style: context.type.titleLarge,
            ),
            const SizedBox(height: 8),
            Text(context.t('team.leerText'), textAlign: TextAlign.center, style: context.type.bodyMedium),
          ],
        ),
      ),
    );
  }
}

bool _sameDay(DateTime? a, DateTime? b) =>
    a != null && b != null && a.year == b.year && a.month == b.month && a.day == b.day;

/// Where the day changes (#397): today, yesterday, or the date.
class _DaySeparator extends StatelessWidget {
  const _DaySeparator({required this.at});

  final DateTime at;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final now = DateTime.now();
    final label = _sameDay(at, now)
        ? context.t('mobile.heute')
        : _sameDay(at, now.subtract(const Duration(days: 1)))
        ? context.t('team.gestern')
        : DateFormat.yMMMMd(Strings.of(context).language).format(at);
    return Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 6),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
          decoration: BoxDecoration(
            color: c.textPrimary.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(99),
          ),
          child: Text(label, style: context.type.labelSmall?.copyWith(color: c.textSecondary)),
        ),
      ),
    );
  }
}

/// The task a run of lines belongs to, in words — its state is said, not
/// only coloured. Under the speakers' column; a tap leads to the tasks.
class _TaskLine extends StatelessWidget {
  const _TaskLine({required this.text, this.onTap});

  final String text;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final label = Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: context.type.labelSmall?.copyWith(color: context.colors.textSecondary),
    );
    return Padding(
      padding: const EdgeInsets.only(left: _gutter, top: 14),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: onTap == null
            ? label
            : Semantics(
                button: true,
                child: InkWell(
                  onTap: onTap,
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: label),
                ),
              ),
      ),
    );
  }
}

/// What kind of line this is, where that means something. A question is the
/// one thing that waits for the person: its dot and its word are the orange,
/// and nothing else of it is.
class _KindMark extends StatelessWidget {
  const _KindMark({required this.label, required this.kind});

  final String label;

  /// `wait` (a question, a proposal), `result` or `error`.
  final String kind;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final (bg, fg) = switch (kind) {
      'wait' => (c.bgWait, c.textWait),
      'result' => (c.textSuccess.withValues(alpha: 0.12), c.textSuccess),
      _ => (c.textDanger.withValues(alpha: 0.1), c.textDanger),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(99)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (kind == 'wait') ...[
            Container(
              key: const ValueKey('wait-dot'),
              width: 6,
              height: 6,
              decoration: BoxDecoration(color: c.signal, shape: BoxShape.circle),
            ),
            const SizedBox(width: 5),
          ],
          Text(
            label,
            style: context.type.labelSmall?.copyWith(color: fg, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}

/// One contribution to the conversation (the web's `.tm-blase`): on the left
/// under its author — the face, the name, the time — whoever wrote it. No
/// bubble: what is said is plain text on the page. A question and an error
/// are the two that stand on a card, because they are a moment the
/// conversation is about.
class _Entry extends StatelessWidget {
  const _Entry({
    required this.api,
    required this.entry,
    required this.selected,
    required this.first,
    required this.name,
    required this.avatar,
    this.onAnswer,
    this.onSuggestion,
    this.onBrowser,
    this.onLogin,
    this.onDetails,
    this.onConnect,
    this.muting,
    this.onDecided,
    this.onReport,
    this.onUnblock,
  });

  static const avatarSize = 36.0;

  final CoveyApi api;
  final ThreadEntry entry;

  /// Told when a proposal's card was decided (#622).
  final VoidCallback? onDecided;

  /// Reports the message, and takes back the block its text is hidden by
  /// (#1033).
  final VoidCallback? onReport;
  final VoidCallback? onUnblock;

  /// The question an answer is being written to.
  final bool selected;
  final VoidCallback? onAnswer;

  /// Sends one of the answers the agent offered (#903); null where none can
  /// be given.
  final ValueChanged<String>? onSuggestion;

  /// To the agent's browser, where the open question asks for a person there
  /// (#959).
  final VoidCallback? onBrowser;

  /// To the form for the login the open question asks for (#961).
  final VoidCallback? onLogin;

  /// To the form for the person's own details (#962).
  final VoidCallback? onDetails;
  final VoidCallback? onConnect;

  /// Below what the agent said unasked (#986): not again.
  final Widget? muting;

  /// Whether this line opens a run (#397): it carries the face and the head;
  /// the lines after it follow closely, in the same column.
  final bool first;

  /// Who said it, and their picture.
  final String name;
  final Widget avatar;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final question = entry.kind == 'question';
    final error = entry.kind == 'error';
    final result = entry.kind == 'result';
    // A configuration change drafted from the chat (#491): a card with its
    // decision (#622); the diff stays the web's.
    final proposal = entry.kind == 'config_proposal';
    final card = proposal && entry.proposal != null
        ? ProposalCardView(api: api, card: entry.proposal!, onDecided: onDecided)
        : null;
    final emoji = emojiOnly(entry.text) && !question;
    final time = entry.at == null ? '' : DateFormat.Hm(Strings.of(context).language).format(entry.at!);
    final (kindLabel, kind) = question
        ? (context.t('chat.kind.question'), 'wait')
        // A told result reads as what it is, a message (#411).
        : result && entry.said.isEmpty
        ? (context.t('chat.kind.result'), 'result')
        : error
        ? (context.t('chat.kind.error'), 'error')
        : proposal && card == null
        ? (context.t('chatProposal.label'), 'wait')
        : (null, '');

    // The head of a run: who speaks, the kind where it means something, and
    // when.
    final head = !first
        ? null
        : Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Row(
              children: [
                Flexible(
                  child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.type.titleSmall),
                ),
                if (kindLabel != null) ...[const SizedBox(width: 8), _KindMark(label: kindLabel, kind: kind)],
                const SizedBox(width: 8),
                Text(
                  time,
                  style: context.type.labelSmall?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                ),
              ],
            ),
          );

    final said = entry.said.isNotEmpty ? entry.said : entry.text;
    // A message of files alone has no text to draw (#586).
    final hasText = entry.said.isNotEmpty || entry.text.trim().isNotEmpty || entry.files.isEmpty;
    Widget? text = emoji
        ? Text(entry.text.trim(), style: const TextStyle(fontSize: 38, height: 1.15))
        : hasText
        // Ink, whatever the kind: the mark says what it is.
        ? ChatText(said, color: c.textPrimary)
        : null;
    // The question is the moment it is about: the agent stands still. It and
    // an error stand on a quiet card; everything else is plain speech.
    if (text != null && (question || error) && !emoji) {
      text = Container(
        key: ValueKey('card:${entry.id}'),
        margin: const EdgeInsets.only(top: 4),
        constraints: const BoxConstraints(maxWidth: 560),
        padding: const EdgeInsets.fromLTRB(16, 13, 16, 14),
        decoration: BoxDecoration(
          color: error
              ? c.textDanger.withValues(alpha: 0.08)
              : selected
              ? c.surface1
              : c.surface2,
          borderRadius: BorderRadius.circular(16),
        ),
        child: text,
      );
    }

    final content = entry.blocked && onUnblock != null
        ? BlockedLine(context.t('report.hidden'), onUnblock: onUnblock!)
        : card != null
        ? SelectionArea(child: card)
        : SelectionArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                ?text,
                if (entry.files.isNotEmpty) MessageFiles(api: api, files: entry.files),
                // The report the sentence was told from, one tap away (#411).
                if (entry.said.isNotEmpty) _Report(entry.text),
              ],
            ),
          );

    return Padding(
      padding: EdgeInsets.only(top: first ? 16 : 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // The column stays where no face is drawn, so a run lines up under
          // its speaker's name instead of sliding under the face.
          SizedBox(
            width: avatarSize,
            child: first ? Padding(padding: const EdgeInsets.only(top: 2), child: avatar) : null,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                ?head,
                content,
                if (onSuggestion != null && entry.suggestions.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Semantics(
                    container: true,
                    label: context.t('chat.suggestions'),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final s in entry.suggestions)
                          FilledButton(
                            key: ValueKey('suggestion:$s'),
                            onPressed: () => onSuggestion!(s),
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(44, 40),
                              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                              backgroundColor: c.surface2,
                              foregroundColor: c.textPrimary,
                              shape: const StadiumBorder(),
                            ),
                            child: Text(s),
                          ),
                      ],
                    ),
                  ),
                ],
                ?muting,
                // The open question carries the way to its answer, and to the
                // agent's browser where the step is there.
                if (onBrowser != null ||
                    onLogin != null ||
                    onDetails != null ||
                    onConnect != null ||
                    onAnswer != null) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final (key, label, onTap, main) in [
                        ('to-browser', context.t('chat.toBrowser'), onBrowser, true),
                        ('enter-login', context.t('logins.enter'), onLogin, true),
                        ('share-details', context.t('details.enter'), onDetails, true),
                        ('connect-account', context.t('connect.button'), onConnect, true),
                        (
                          'answer',
                          context.t('chat.answer'),
                          onAnswer,
                          onBrowser == null && onLogin == null && onDetails == null && onConnect == null,
                        ),
                      ])
                        if (onTap != null)
                          FilledButton(
                            key: ValueKey(key),
                            onPressed: onTap,
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(44, 40),
                              padding: const EdgeInsets.symmetric(horizontal: 18),
                              backgroundColor: main ? c.fillWait : c.fill,
                              foregroundColor: main ? c.onWait : c.textPrimary,
                              shape: const StadiumBorder(),
                            ),
                            child: Text(label),
                          ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          if (onReport != null) ReportButton(key: ValueKey('report:${entry.messageId}'), onTap: onReport!),
        ],
      ),
    );
  }
}

/// Work handed to the agent from elsewhere (the web's `.tm-auftrag`): a
/// webhook, the schedule, a colleague. It is what the agent was told, not
/// what it said, so it is no line of speech but a quiet note that unfolds —
/// its source, its title, the time.
class _Order extends StatefulWidget {
  const _Order({required this.entry, required this.level});

  final ThreadEntry entry;
  final Level level;

  @override
  State<_Order> createState() => _OrderState();
}

class _OrderState extends State<_Order> {
  var _open = false;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final e = widget.entry;
    // Where the work came from is a technical label: the plain word on the
    // simple level, the source on the standard one, the whole origin on the
    // technical.
    final source = e.author.split(':').first;
    final label = switch (widget.level) {
      Level.simple => context.t('team.auftrag'),
      Level.tech => e.author,
      Level.standard => source.isEmpty || source == 'agent' ? context.t('team.auftrag') : source,
    };
    final time = e.at == null ? '' : DateFormat.Hm(Strings.of(context).language).format(e.at!);
    final title = e.taskTitle.isNotEmpty ? e.taskTitle : e.text.trim().split('\n').first;
    return Padding(
      padding: const EdgeInsets.only(left: _gutter, top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            button: true,
            expanded: _open,
            child: InkWell(
              onTap: () => setState(() => _open = !_open),
              borderRadius: BorderRadius.circular(8),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 36),
                child: Row(
                  children: [
                    AnimatedRotation(
                      turns: _open ? 0.25 : 0,
                      duration: const Duration(milliseconds: 150),
                      child: Icon(AppIcons.chevron.of(context), size: 14, color: c.textMuted),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      label,
                      style: context.type.labelSmall?.copyWith(
                        color: c.textSecondary,
                        fontWeight: FontWeight.w600,
                        fontFamily: widget.level == Level.tech ? 'Menlo' : null,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.type.bodySmall?.copyWith(color: c.textSecondary),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      time,
                      style: context.type.labelSmall?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (_open)
            Container(
              margin: const EdgeInsets.only(top: 4),
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
              decoration: BoxDecoration(color: c.surface2, borderRadius: BorderRadius.circular(12)),
              child: SelectionArea(
                child: ChatText(e.text, color: c.textSecondary, style: context.type.bodyMedium),
              ),
            ),
        ],
      ),
    );
  }
}

/// The compose box: a filled rounded rectangle, the + for what goes with the
/// message on the left, the field, and the send button on the right — tinted
/// in the plumage of the agent the conversation belongs to, ink where it
/// belongs to no single one. Above it — when an answer is being written —
/// the question it answers.
class _Composer extends StatelessWidget {
  const _Composer({
    required this.controller,
    required this.answering,
    required this.sending,
    required this.enabled,
    required this.onCancelAnswer,
    required this.onSend,
    required this.files,
    required this.onAttach,
    required this.onRemove,
    this.mentions = const [],
    this.hint,
    this.tint,
  });

  final TextEditingController controller;

  /// The plumage of the agent this conversation is with; null in a group or
  /// with a person, where the send button is ink.
  final Color? tint;

  /// Who "@" offers (#440): a group's other members; empty elsewhere.
  final List<MentionCandidate> mentions;

  /// The field's hint where it is not the agent thread's.
  final String? hint;
  final ThreadEntry? answering;
  final bool sending;
  final bool enabled;
  final VoidCallback onCancelAnswer;
  final VoidCallback onSend;
  final List<Attachment> files;

  /// Null where nothing can be attached: the button is not drawn.
  final VoidCallback? onAttach;
  final ValueChanged<Attachment> onRemove;

  /// Puts the handle in for the "@…" the caret stands in.
  void _mention(MentionCandidate k) {
    final v = controller.value;
    final open = openMention(v.text, v.selection.baseOffset);
    if (open == null) return;
    final out = insertMention(v.text, v.selection.baseOffset, open.start, k.handle);
    controller.value = TextEditingValue(
      text: out.text,
      selection: TextSelection.collapsed(offset: out.caret),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (answering != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 0, 4),
              child: Row(
                children: [
                  // The mark is the orange; the sentence is ink.
                  Icon(AppIcons.reply.of(context), size: 16, color: c.textWait),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      context.t('chat.answering', args: {'title': answering!.taskTitle}),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.type.labelMedium?.copyWith(color: c.textSecondary),
                    ),
                  ),
                  IconButton(
                    onPressed: onCancelAnswer,
                    icon: Icon(AppIcons.close.of(context), size: 18),
                    tooltip: context.t('team.abbrechen'),
                  ),
                ],
              ),
            ),
          // "@" in a group: the members that match what follows it, a tap
          // puts the handle in.
          if (mentions.isNotEmpty)
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: controller,
              builder: (context, v, _) {
                final open = v.selection.isCollapsed ? openMention(v.text, v.selection.baseOffset) : null;
                final hits = open == null ? const <MentionCandidate>[] : mentionMatches(mentions, open.query);
                if (hits.isEmpty) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Semantics(
                    container: true,
                    label: context.t('conversation.mentionList'),
                    child: Material(
                      color: c.surface2,
                      borderRadius: BorderRadius.circular(18),
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final k in hits)
                            InkWell(
                              onTap: () => _mention(k),
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(minHeight: 44),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                                  child: Row(
                                    children: [
                                      if (k.member.agent && k.member.slug.isNotEmpty)
                                        Face(slug: k.member.slug, size: 24)
                                      else
                                        PersonPhoto(
                                          api: null,
                                          humanId: k.member.id,
                                          photoId: null,
                                          name: k.name,
                                          size: 24,
                                        ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Text(
                                          k.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: context.type.bodyLarge,
                                        ),
                                      ),
                                      Text('@${k.handle}', style: context.type.labelSmall),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          // What goes with the message, removable until it is sent.
          if (files.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final f in files)
                    InputChip(
                      label: Text(f.name, overflow: TextOverflow.ellipsis),
                      avatar: Icon(AppIcons.attach.of(context), size: 16),
                      onDeleted: () => onRemove(f),
                      deleteButtonTooltipMessage: context.t('team.anhangEntfernen', args: {'name': f.name}),
                      backgroundColor: c.fill,
                      side: BorderSide.none,
                      shape: const StadiumBorder(),
                    ),
                ],
              ),
            ),
          DecoratedBox(
            decoration: BoxDecoration(color: c.fill, borderRadius: BorderRadius.circular(14)),
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (onAttach != null)
                    SizedBox.square(
                      dimension: 44,
                      child: IconButton(
                        onPressed: enabled && !sending ? onAttach : null,
                        icon: Icon(AppIcons.add.of(context), color: c.textSecondary),
                        tooltip: context.t('team.anhaengen'),
                      ),
                    )
                  else
                    const SizedBox(width: 12),
                  Expanded(
                    child: EnterSends(
                      controller: controller,
                      onSend: enabled && !sending ? onSend : null,
                      child: TextField(
                        controller: controller,
                        enabled: enabled,
                        minLines: 1,
                        maxLines: 6,
                        textCapitalization: TextCapitalization.sentences,
                        style: context.type.bodyLarge,
                        decoration: InputDecoration(
                          filled: false,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          disabledBorder: InputBorder.none,
                          contentPadding: const EdgeInsets.fromLTRB(2, 11, 8, 11),
                          hintText: !enabled
                              ? context.t('mobile.teamAusKurz')
                              : answering != null
                              ? context.t('chat.placeholderAnswer')
                              : hint ?? context.t('chat.placeholder'),
                        ),
                      ),
                    ),
                  ),
                  SizedBox.square(
                    dimension: 44,
                    child: IconButton.filled(
                      onPressed: enabled && !sending ? onSend : null,
                      style: IconButton.styleFrom(
                        backgroundColor: tint ?? c.accentSolid,
                        foregroundColor: tint == null ? c.onAccent : CoveyColors.onPlumage,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      icon: Icon(AppIcons.send.of(context)),
                      tooltip: answering != null ? context.t('chat.answer') : context.t('chat.send'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The report under a told result (#411): closed until tapped, so the
/// conversation reads as one, and nobody has to take the sentence on trust.
class _Report extends StatefulWidget {
  const _Report(this.text);
  final String text;

  @override
  State<_Report> createState() => _ReportState();
}

class _ReportState extends State<_Report> {
  var _open = false;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 6),
        Semantics(
          button: true,
          expanded: _open,
          child: InkWell(
            onTap: () => setState(() => _open = !_open),
            borderRadius: BorderRadius.circular(6),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedRotation(
                    turns: _open ? 0.25 : 0,
                    duration: const Duration(milliseconds: 150),
                    child: Icon(Icons.chevron_right_rounded, size: 18, color: c.textMuted),
                  ),
                  Text(context.t('chat.bericht'), style: context.type.labelMedium?.copyWith(color: c.textMuted)),
                ],
              ),
            ),
          ),
        ),
        if (_open)
          Container(
            margin: const EdgeInsets.only(top: 6),
            padding: const EdgeInsets.only(left: 10),
            decoration: BoxDecoration(
              border: Border(left: BorderSide(color: c.borderStrong, width: 2)),
            ),
            child: ChatText(widget.text, color: c.textSecondary),
          ),
      ],
    );
  }
}

/// The handle between the conversation and the agent's panel (#883): drawn, it
/// moves the edge; a double tap puts it back. It stays visible, and is as wide
/// as a finger needs without taking a column of its own.
class _PanelGrip extends StatefulWidget {
  const _PanelGrip({required this.onDrag, required this.onReset});

  static const width = 24.0;

  final ValueChanged<double> onDrag;
  final VoidCallback onReset;

  @override
  State<_PanelGrip> createState() => _PanelGripState();
}

class _PanelGripState extends State<_PanelGrip> {
  bool _held = false;

  void _end() {
    setState(() => _held = false);
    PanelPref.keepWidth().ignore();
  }

  void _step(double dx) {
    widget.onDrag(dx);
    PanelPref.keepWidth().ignore();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: context.t('team.panel.breite'),
    slider: true,
    onIncrease: () => _step(-24),
    onDecrease: () => _step(24),
    child: MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      child: GestureDetector(
        key: const ValueKey('panel-grip'),
        behavior: HitTestBehavior.translucent,
        onHorizontalDragStart: (_) => setState(() => _held = true),
        onHorizontalDragUpdate: (d) => widget.onDrag(d.delta.dx),
        onHorizontalDragEnd: (_) => _end(),
        onHorizontalDragCancel: _end,
        onDoubleTap: () {
          widget.onReset();
          PanelPref.keepWidth().ignore();
        },
        child: SizedBox(
          width: _PanelGrip.width,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: 4,
              height: _held ? 64 : 40,
              decoration: BoxDecoration(
                color: _held ? context.colors.textSecondary : context.colors.textMuted.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
