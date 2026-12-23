import 'dart:async';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../activity.dart';
import '../admin/areas.dart';
import '../anywhere.dart';
import '../api.dart';
import '../audio_file.dart';
import '../live.dart';
import '../chrome.dart';
import '../face.dart';
import '../i18n.dart';
import '../icons.dart';
import '../level.dart';
import '../photo.dart';
import '../profile.dart';
import '../push.dart';
import '../setup.dart';
import '../mark.dart';
import '../models.dart';
import '../theme.dart';
import '../ui.dart';
import 'notes.dart';
import 'onboarding.dart';
import 'review.dart';
import 'suggestions.dart';
import 'settings.dart';
import 'inbox_space.dart';
import 'team_space.dart';
import 'thread.dart';
import '../tour.dart';

/// The spaces — Inbox, Team and Notes — and a floating capsule between them,
/// with the + for capturing beside it (the iOS 26 tab bar and its accessory).
/// The inbox (#794) comes first: what waits for the person, and nothing
/// else. Without the team surface only Notes remains: the app is a notetaker then,
/// not a notice about a setting (#336). On a wide window the capsule becomes
/// a sidebar, the way Arc keeps its spaces, and what is opened stands beside
/// the list (#334).
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.api,
    required this.onDisconnect,
    this.profiles = const [],
    this.active,
    this.onSwitch,
    this.onAddOrganisation,
  });

  final CoveyApi api;
  final VoidCallback onDisconnect;

  /// The connections saved on this device, the active one, and the ways to
  /// switch and to pair another organisation (#417) — for the settings.
  final List<Profile> profiles;
  final Profile? active;
  final ValueChanged<Profile>? onSwitch;
  final VoidCallback? onAddOrganisation;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

/// What can stand open beside a list, one of each kind.
enum _Kind { thread, note, area }

class _HomeScreenState extends State<HomeScreen> {
  /// How the notes are shown (#373); on a wide window the table and the
  /// board take the width.
  NotesView _notesView = NotesView.list;

  int _space = 0;

  /// Whether the person picked a space, or something took them to one: the
  /// first read of the inbox then no longer decides where the app opens.
  bool _placed = false;
  Me? _me;

  /// The first start's questions stand before the app; [_setup] is set where
  /// the organisation still lacks something this seat may provide.
  bool _first = false;
  SetupState? _setup;

  /// The setup again, asked for in the settings: at what is still open.
  void _resumeSetup(SetupState state) => setState(() {
    _setup = state;
    _resumed = true;
  });
  bool _resumed = false;
  AppLifecycleListener? _lifecycle;
  Object? _meError;
  final _notes = GlobalKey<NotesScreenState>();

  /// What is open, one per kind (#403): the conversation belongs to Team,
  /// the note to Notes. A single one for both kept the conversation beside
  /// the notes after a switch. Where the window has a pane for it, it stands
  /// there; where it has none, it is a page pushed over the list (#869).
  Widget? _thread, _note;

  /// The open place of the administration (#884).
  AdminArea? _area;
  Widget? _areaPage;

  /// The page that shows the detail where it has no pane, and what it shows.
  Route<void>? _page;
  Widget? _paged;

  /// One place in the tree for each of the two and for the spaces, whichever
  /// layout holds them: a conversation keeps its draft and its place when
  /// the window changes width under it — a phone unfolded, a window dragged
  /// (#869).
  final _threadSlot = GlobalKey(debugLabel: 'thread');
  final _noteSlot = GlobalKey(debugLabel: 'note');
  final _areaSlot = GlobalKey(debugLabel: 'area');
  final _spacesSlot = GlobalKey(debugLabel: 'spaces');

  /// Where Notes stands among the spaces: last, after the inbox (#794) and
  /// Team. Without the team surface the app is the notetaker
  /// (#336): notes alone.
  int get _notesIndex => (_me?.teamSurface ?? false) ? 2 : 0;

  /// Where the administration stands: last, with the team surface only — a
  /// notetaker has nothing to administer.
  int get _adminIndex => (_me?.teamSurface ?? false) ? 3 : -1;

  _Kind get _kind => _space == _notesIndex ? _Kind.note : (_space == _adminIndex ? _Kind.area : _Kind.thread);

  Widget? _opened(_Kind k) => switch (k) {
    _Kind.note => _note,
    _Kind.area => _areaPage,
    _Kind.thread => _thread,
  };

  GlobalKey _slot(_Kind k) => switch (k) {
    _Kind.note => _noteSlot,
    _Kind.area => _areaSlot,
    _Kind.thread => _threadSlot,
  };

  void _openArea(AdminArea a) => setState(() {
    _area = a;
    _areaPage = KeyedSubtree(key: ValueKey('area:${a.name}'), child: a.page((api: widget.api, me: _me!)));
  });

  /// Where Team stands: after the inbox.
  static const _teamIndex = 1;

  /// The first read of the inbox decides where the app opens (#794): on the
  /// inbox when something waits, otherwise on Team — unless the person has
  /// gone somewhere meanwhile.
  void _inboxRead(int open) {
    if (_placed || !mounted) return;
    _placed = true;
    if (open == 0 && _space == 0) setState(() => _space = _teamIndex);
  }

  void _select(int i) => setState(() {
    _placed = true;
    _space = i;
  });

  /// From this width the spaces become a sidebar and the detail stands beside
  /// the list: a desktop window, a tablet in landscape.
  static const wide = 920.0;

  /// From this width the sidebar names the places and holds the list under
  /// them, as in the web (#878) — where the window is high enough for both.
  /// Narrower, it is a rail of icons beside the list.
  static const roomy = 1120.0;
  static const roomyHeight = 600.0;

  /// From this width the list and the detail stand side by side, without the
  /// sidebar (#869): a foldable phone's inner display in portrait (669 pt), a
  /// tablet sharing its screen, a narrow window. Below it there is one
  /// column, as on a phone — a foldable's outer display (466 pt) included.
  static const medium = 600.0;

  /// Whether the window has a pane for the open detail. The notes' table and
  /// board take a medium window whole; a note then opens as a page.
  bool _hasPane(double width, {required bool note}) {
    if (width >= wide) return true;
    if (width < medium) return false;
    return !(note && _notesView != NotesView.list);
  }

  /// The open detail in its slot.
  Widget? get _placedDetail {
    final d = _opened(_kind);
    return d == null ? null : KeyedSubtree(key: _slot(_kind), child: d);
  }

  /// Brings the page in step with the window: none where the detail has a
  /// pane, the open detail where it has not. Runs after a frame, since a
  /// route cannot be pushed while one is being built.
  void _settle() {
    if (!mounted) return;
    final kind = _kind;
    final detail = _opened(kind);
    final pane = _hasPane(MediaQuery.sizeOf(context).width, note: kind == _Kind.note);
    final nav = Navigator.of(context);
    if (pane || detail == null) {
      final page = _page;
      if (page == null) return;
      _page = null;
      _paged = null;
      if (page.isActive) nav.removeRoute(page);
      // The pane was held back while the page still showed the detail.
      setState(() {});
      return;
    }
    if (_page != null && identical(_paged, detail)) return;
    final old = _page;
    final slot = _slot(kind);
    final page = MaterialPageRoute<void>(
      builder: (_) => KeyedSubtree(key: slot, child: detail),
    );
    _page = page;
    _paged = detail;
    nav.push(page).then((_) {
      // Left by the person: nothing is open any more. Taken away by
      // [_settle], the detail lives on in its pane.
      if (_page != page || !mounted) return;
      setState(() {
        _page = null;
        _paged = null;
        if (identical(_note, detail)) _note = null;
        if (identical(_thread, detail)) _thread = null;
        if (identical(_areaPage, detail)) {
          _areaPage = null;
          _area = null;
        }
      });
    });
    if (old != null && old.isActive) nav.removeRoute(old);
    setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _loadMe();
    // The event stream runs while the app is in the foreground (#447).
    if (LiveEvents.closesInBackground) _lifecycle = LiveEvents.instance.followLifecycle();
    // Dictate anywhere (#355) follows the instance the app is signed in to.
    if (DictateAnywhere.supported) unawaited(DictateAnywhere.instance.attach(widget.api));
    // The activity log (#363) too; its menu-bar item can ask for the review.
    if (ActivityRecorder.supported) {
      ActivityRecorder.instance.onReviewRequested = _reviewFromMenu;
      unawaited(ActivityRecorder.instance.attach(widget.api));
    }
  }

  /// The day's review, asked for in the menu bar: the window comes forward
  /// and opens the note.
  Future<void> _reviewFromMenu() async {
    final messenger = ScaffoldMessenger.of(context);
    final lang = Strings.of(context).language;
    final title = context.t(
      'mobile.aktivRueckblickTitel',
      args: {'date': DateFormat.yMMMMd(lang).format(DateTime.now())},
    );
    await MacChrome.activate();
    try {
      final note = await ActivityRecorder.instance.review(lang: lang, title: title);
      if (!mounted) return;
      _openNote(note, false, () => _notes.currentState?.reload());
      _notes.currentState?.reload();
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The panel speaks the app's language.
    ActivityRecorder.instance.strings = {
      'title': context.t('mobile.aktivMenue'),
      'paused': context.t('mobile.aktivPausiert'),
      'pause': context.t('mobile.aktivPause'),
      'resume': context.t('mobile.aktivFortsetzen'),
      'review': context.t('mobile.aktivRueckblick'),
      'off': context.t('mobile.aktivAus'),
    };
    DictateAnywhere.instance
      ..listening = context.t('mobile.hoertZu')
      ..cleaning = context.t('mobile.raeumtAuf')
      ..loading = context.t('mobile.sprachmodellLaedt', args: {'pct': '…'});
  }

  @override
  void dispose() {
    if (DictateAnywhere.supported) unawaited(DictateAnywhere.instance.detach());
    if (ActivityRecorder.supported) unawaited(ActivityRecorder.instance.detach());
    _lifecycle?.dispose();
    LiveEvents.instance.stopFor(widget.api);
    super.dispose();
  }

  /// Shows the tour (#402), once the home screen it points at stands.
  void _tour() {
    if (mounted) unawaited(zeigeTour(context));
  }

  /// The tour, the first time this device sees the team (#402).
  Future<void> _tourOnce() async {
    if (!(_me?.teamSurface ?? false) || await tourGesehen()) return;
    // A callback after the next frame, and that frame asked for: an idle
    // screen draws none of its own, and the tour would wait for a touch.
    WidgetsBinding.instance.addPostFrameCallback((_) => _tour());
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// The first start is over: the app, and in it the conversation with the
  /// colleague somebody just gave a task. The tour then waits for the next
  /// start; it would stand over the answer.
  Future<void> _begin(SetupEnd? end) async {
    setState(() {
      _first = false;
      _setup = null;
      _resumed = false;
    });
    if (_me case final me?) _notices(me);
    if (end == null) return _tourOnce();
    try {
      final me = await widget.api.me();
      if (mounted) setState(() => _me = me);
    } on ApiException {
      // The name it knew stands until the next start.
    }
    final agent = end.agent;
    if (agent == null) return _tourOnce();
    if (mounted) _openThread(agent.id, agent.displayName, agent.slug, FaceState.working);
  }

  /// Notifications need a conversation to be about (#379).
  void _notices(Me me) {
    if (mounted && me.teamSurface) unawaited(PushNotices.instance.start(widget.api, Strings.of(context)));
  }

  Future<void> _loadMe() async {
    try {
      final me = await widget.api.me();
      // The first start on this device (#873): how much somebody wants to see,
      // and for whoever may, the steps an organisation still lacks.
      final asks = me.teamSurface && !await LevelPref.chosen();
      final setup = asks && maySetUp(me.role) ? await openSetup(widget.api) : null;
      if (!mounted) return;
      setState(() {
        _me = me;
        _first = asks;
        _setup = setup;
      });
      if (!asks) await _tourOnce();
      if (mounted && me.teamSurface) {
        // The instance's events, for every screen that shows what changes
        // (#419).
        LiveEvents.instance.start(widget.api);
        // The system's question about notifications waits until the first
        // start's own are answered; it would stand over them.
        if (!asks) _notices(me);
      }
    } catch (e) {
      if (mounted) setState(() => _meError = e);
    }
  }

  /// Opens a conversation or a note, in that kind's space: beside the list
  /// where the window has a pane, as a page where it has none ([_settle]).
  void _show(Widget detail, {required bool note}) {
    setState(() {
      if (note) {
        _note = detail;
        _placed = true;
        _space = _notesIndex;
      } else {
        _thread = detail;
        // A conversation opened from the notes belongs to Team.
        if (_space >= _notesIndex && (_me?.teamSurface ?? false)) _space = _teamIndex;
      }
    });
  }

  void _openThread(String agentId, String name, String slug, FaceState state) => _show(
    ThreadScreen(
      key: ValueKey('thread:$agentId'),
      api: widget.api,
      agentId: agentId,
      agentName: name,
      agentSlug: slug,
      faceState: state,
      me: _me!,
    ),
    note: false,
  );

  /// A conversation that is not an agent's thread (#440): a group, or a
  /// direct one with a colleague.
  void _openConversation(Conversation c) => _show(
    ThreadScreen.conversation(key: ValueKey('conversation:${c.id}'), api: widget.api, conversation: c, me: _me!),
    note: false,
  );

  void _openNote(Note note, bool canSummarize, VoidCallback changed) => _show(
    NotePage(
      key: ValueKey('note:${note.id}'),
      api: widget.api,
      note: note,
      canSummarize: canSummarize,
      onChanged: () {
        changed();
        // A note deleted beside the list leaves an empty pane, not a ghost.
        if (_note?.key == ValueKey('note:${note.id}')) setState(() => _note = null);
      },
    ),
    note: true,
  );

  /// The +: a sheet with the two ways to capture. What is captured lands in
  /// Notes, and the app goes there to show it.
  Future<void> _capture(int notesIndex) async {
    final kind = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: InsetGroup(
            children: [
              GroupRow(
                leading: const KindMark(kind: 'text'),
                title: context.t('mobile.notizNeu'),
                subtitle: context.t('mobile.notizHinweis'),
                onTap: () => Navigator.pop(context, 'note'),
              ),
              GroupRow(
                leading: const KindMark(kind: 'meeting'),
                title: context.t('mobile.meetingNeu'),
                subtitle: context.t('mobile.meetingHinweis'),
                onTap: () => Navigator.pop(context, 'meeting'),
              ),
              // A recording made elsewhere (#634), where the platform has a
              // decoder for it.
              if (PlatformAudioFileDecoder.supported)
                GroupRow(
                  leading: Icon(AppIcons.file.of(context), color: context.colors.textAccent),
                  title: context.t('mobile.audioDatei'),
                  subtitle: context.t('mobile.audioDateiHinweis'),
                  onTap: () => Navigator.pop(context, 'audio'),
                ),
              // The day's review (#368), from what the Mac recorded — also on
              // the phone, since the activity lives on the instance.
              GroupRow(
                leading: Icon(AppIcons.summary.of(context), color: context.colors.textAccent),
                title: context.t('mobile.rueckblick'),
                subtitle: context.t('mobile.rueckblickZeile'),
                onTap: () => Navigator.pop(context, 'review'),
              ),
              // What an agent could take over, from two weeks of activity
              // (#370).
              GroupRow(
                leading: Icon(AppIcons.team.of(context), color: context.colors.textAccent),
                title: context.t('mobile.vorschlaege'),
                subtitle: context.t('mobile.vorschlaegeZeile'),
                onTap: () => Navigator.pop(context, 'suggestions'),
              ),
            ],
          ),
        ),
      ),
    );
    if (kind == null || !mounted) return;
    _select(notesIndex);
    void reload() => _notes.currentState?.reload();
    if (kind == 'suggestions') {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => SuggestionsScreen(api: widget.api, canHire: _me?.canWrite ?? false),
        ),
      );
      return;
    }
    if (kind == 'review') {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (routeContext) => ReviewScreen(
            api: widget.api,
            onOpen: (note) {
              Navigator.of(routeContext).pop();
              reload();
              _openNote(note, _notes.currentState?.canSummarize ?? false, reload);
            },
          ),
        ),
      );
      return;
    }
    if (kind == 'note') {
      // A new note is the same page as an open one, empty; it comes into
      // being with its first words (#343).
      _show(NotePage(key: UniqueKey(), api: widget.api, onChanged: reload), note: true);
      return;
    }
    Widget? screen;
    if (kind == 'audio') {
      // Audio only; on iOS and Android the picker hands over a copy, which
      // the screen removes when it is done with it.
      final picked = (await FilePicker.pickFiles(type: FileType.audio)).firstOrNull;
      final path = picked?.path;
      if (picked == null || path == null || !mounted) return;
      screen = AudioFileScreen(api: widget.api, path: path, name: picked.name);
    }
    final saved = await Navigator.of(
      context,
    ).push<Note>(MaterialPageRoute(builder: (_) => screen ?? MeetingScreen(api: widget.api)));
    if (saved == null || !mounted) return;
    setState(() => _space = notesIndex);
    await _notes.currentState?.reload();
    if (!mounted) return;
    _openNote(saved, _notes.currentState?.canSummarize ?? false, () => _notes.currentState?.reload());
  }

  @override
  Widget build(BuildContext context) {
    final me = _me;
    if (me == null) {
      return Scaffold(
        body: Center(
          child: _meError == null
              ? Text(context.t('common.loading'))
              : _Failure(
                  error: _meError!,
                  onRetry: () {
                    setState(() => _meError = null);
                    _loadMe();
                  },
                  onDisconnect: widget.onDisconnect,
                ),
        ),
      );
    }
    if (_setup case final setup?) {
      return SetupScreen(api: widget.api, me: me, state: setup, first: !_resumed, onEnd: _begin);
    }
    if (_first) return LevelScreen(onChosen: () => _begin(null));
    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= wide;
    final isRoomy = width >= roomy && MediaQuery.sizeOf(context).height >= roomyHeight;
    final isMedium = !isWide && width >= medium;
    WidgetsBinding.instance.addPostFrameCallback((_) => _settle());
    final account = TourAnker(
      id: 'person',
      child: _AccountButton(
        me: me,
        api: widget.api,
        onDisconnect: widget.onDisconnect,
        onChanged: (m) => setState(() => _me = m),
        onTour: _tour,
        onSetup: _resumeSetup,
        profiles: widget.profiles,
        active: widget.active,
        onSwitch: widget.onSwitch,
        onAddOrganisation: widget.onAddOrganisation,
        row: isRoomy,
      ),
    );
    final actions = isWide ? const <Widget>[] : [account];
    final spaces = <({IconData icon, String label, Widget body})>[
      // Everything that waits for the person (#794): the agents' approvals
      // and open points, the workflows' approvals (#748) and the
      // applications (#792), first among the spaces.
      if (me.teamSurface)
        (
          icon: AppIcons.inbox.of(context),
          label: context.t('mobile.eingang'),
          body: InboxSpace(
            api: widget.api,
            me: me,
            onOpen: _openThread,
            onRead: _inboxRead,
            actions: actions,
            bottomClearance: isWide ? 24 : capsuleClearance,
            compact: isWide,
          ),
        ),
      if (me.teamSurface)
        (
          icon: AppIcons.team.of(context),
          label: context.t('team.workspace'),
          body: TeamSpace(
            api: widget.api,
            me: me,
            onOpen: _openThread,
            onOpenConversation: _openConversation,
            // Beside the list, the open one is marked in it.
            open: isWide || isMedium ? _thread?.key : null,
            actions: actions,
            bottomClearance: isWide ? 24 : capsuleClearance,
            compact: isWide,
          ),
        ),
      (
        icon: AppIcons.notes.of(context),
        label: context.t('mobile.notizen'),
        body: NotesScreen(
          key: _notes,
          api: widget.api,
          onOpen: _openNote,
          actions: actions,
          bottomClearance: isWide ? 24 : capsuleClearance,
          compact: isWide,
          onViewChanged: (v) => setState(() => _notesView = v),
        ),
      ),
      // What the web calls the administration (#884), last.
      if (me.teamSurface)
        (
          icon: AppIcons.sliders.of(context),
          label: context.t('team.verwaltung'),
          body: AdminSpace(
            api: widget.api,
            me: me,
            onOpen: _openArea,
            open: isWide || isMedium ? _area : null,
            actions: actions,
            bottomClearance: isWide ? 24 : capsuleClearance,
            compact: isWide,
          ),
        ),
    ];
    final space = _space.clamp(0, spaces.length - 1);
    final notesIndex = _notesIndex;
    final body = IndexedStack(key: _spacesSlot, index: space, children: [for (final s in spaces) s.body]);
    // While a page still shows the detail it is not also in a pane: one
    // place in the tree at a time.
    final detail = _page == null ? _placedDetail : null;
    final capsule = [for (final s in spaces) (icon: s.icon, label: s.label)];
    // What the tour points at (#402), in the order of `spaces`.
    final anker = <String?>[
      if (me.teamSurface) 'inbox',
      if (me.teamSurface) 'team',
      'notes',
      if (me.teamSurface) 'admin',
    ];
    final inboxIndex = me.teamSurface ? 0 : -1;
    final teamIndex = me.teamSurface ? _teamIndex : -1;
    // The inbox counts what waits (#794), Team what is unread (#393).
    ValueListenable<int>? badge(int i) => i == inboxIndex
        ? inboxOpen
        : i == teamIndex
        ? unreadTotal
        : null;

    // The inbox takes the width, and so do the table and the board of the
    // notes (#373); an open thread or note stands beside them.
    final takesWidth = (space == notesIndex && _notesView != NotesView.list) || space == inboxIndex;
    _Sidebar sidebar({double? width, Widget? list}) => _Sidebar(
      spaces: [
        for (var i = 0; i < spaces.length; i++)
          (icon: spaces[i].icon, label: spaces[i].label, badge: badge(i), waiting: i == inboxIndex),
      ],
      selected: space,
      onSelect: _select,
      onAdd: () => _capture(notesIndex),
      account: account,
      anker: anker,
      width: width,
      list: list,
    );

    if (isRoomy) {
      // As wide as the web's.
      final side = (width * 0.23).clamp(264.0, 304.0);
      final beside = math.min(560.0, (width - side) * 0.55);
      return Scaffold(
        body: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            sidebar(width: side, list: takesWidth ? null : body),
            const VerticalDivider(width: 0.6),
            if (takesWidth) ...[
              Expanded(child: _pane(body, last: detail == null)),
              if (detail != null) ...[const VerticalDivider(width: 0.6), SizedBox(width: beside, child: _pane(detail))],
            ] else
              Expanded(child: _pane(detail ?? _Nothing(kind: _kind))),
          ],
        ),
      );
    }

    if (isWide) {
      return Scaffold(
        body: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            sidebar(),
            const VerticalDivider(width: 0.6),
            // The panes right of the sidebar are clear of the traffic lights.
            if (takesWidth) ...[
              Expanded(child: _pane(body, last: detail == null)),
              if (detail != null) ...[const VerticalDivider(width: 0.6), SizedBox(width: 560, child: _pane(detail))],
            ] else ...[
              // The list gives way before the thread does (#376).
              SizedBox(
                width: ((MediaQuery.sizeOf(context).width - 232) * 0.4).clamp(280, 400),
                child: _pane(body, last: false),
              ),
              const VerticalDivider(width: 0.6),
              Expanded(child: _pane(detail ?? _Nothing(kind: _kind))),
            ],
          ],
        ),
      );
    }

    Widget capsuleAt({required bool labels}) => Positioned(
      left: 16,
      right: 16,
      bottom: 0,
      child: SafeArea(
        minimum: const EdgeInsets.only(bottom: 12),
        child: SpaceCapsule(
          spaces: capsule,
          selected: space,
          onSelect: _select,
          onAdd: () => _capture(notesIndex),
          addLabel: context.t('mobile.neu'),
          anker: anker,
          badges: [for (var i = 0; i < spaces.length; i++) badge(i)],
          waiting: inboxIndex,
          labels: labels,
        ),
      ),
    );
    // The detail between two layouts: held, unseen, for the frame until
    // [_settle] has moved it to its page.
    final held = detail == null ? null : Offstage(child: detail);

    if (isMedium && _hasPane(width, note: space == notesIndex)) {
      // The list as wide as a phone's, the detail in the rest: on a 669 pt
      // display 281 and 388.
      final list = (width * 0.42).clamp(280.0, 360.0);
      return Scaffold(
        body: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: list,
              child: MediaQuery.removePadding(
                context: context,
                removeRight: true,
                child: Stack(children: [body, capsuleAt(labels: false)]),
              ),
            ),
            const VerticalDivider(width: 0.6),
            Expanded(child: _pane(detail ?? _Nothing(kind: _kind))),
          ],
        ),
      );
    }

    return Scaffold(body: Stack(children: [body, ?held, capsuleAt(labels: true)]));
  }

  /// A pane right of the first one: clear of the traffic lights, and of the
  /// screen's left edge, which is not its own. Nor is the right edge, unless
  /// it is the [last]: a foldable's status bar stands there, and a list that
  /// kept clear of it from the middle of the screen lost 84 points for nothing.
  Widget _pane(Widget child, {bool last = true}) => MediaQuery.removePadding(
    context: context,
    removeLeft: true,
    removeRight: !last,
    child: LightsInset(left: 0, child: child),
  );
}

/// The pane with nothing open in it.
class _Nothing extends StatelessWidget {
  const _Nothing({required this.kind});

  /// What the list beside it holds: the sentence names what to pick.
  final _Kind kind;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: context.colors.surface0,
    child: SafeArea(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            context.t(switch (kind) {
              _Kind.note => 'mobile.notizWaehlen',
              _Kind.area => 'mobile.bereichWaehlen',
              _Kind.thread => 'mobile.waehlen',
            }),
            textAlign: TextAlign.center,
            style: context.type.bodyLarge?.copyWith(color: context.colors.textMuted),
          ),
        ),
      ),
    ),
  );
}

/// The person, as initials in a circle at the top right: the way into the
/// settings (#349) — who is signed in where, speech recognition, the way out.
class _AccountButton extends StatelessWidget {
  const _AccountButton({
    required this.me,
    required this.api,
    required this.onDisconnect,
    required this.onChanged,
    required this.onTour,
    required this.onSetup,
    this.profiles = const [],
    this.active,
    this.onSwitch,
    this.onAddOrganisation,
    this.row = false,
  });

  /// With name and organisation beside the photo: the wide sidebar.
  final bool row;

  final Me me;
  final CoveyApi api;
  final VoidCallback onDisconnect;

  /// The seat after a change made in the settings — a new photo (#377).
  final ValueChanged<Me> onChanged;
  final VoidCallback onTour;
  final ValueChanged<SetupState> onSetup;
  final List<Profile> profiles;
  final Profile? active;
  final ValueChanged<Profile>? onSwitch;
  final VoidCallback? onAddOrganisation;

  void _open(BuildContext context) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => SettingsScreen(
        api: api,
        me: me,
        onDisconnect: onDisconnect,
        onChanged: onChanged,
        onTour: onTour,
        onSetup: onSetup,
        profiles: profiles,
        active: active,
        onSwitch: onSwitch,
        onAddOrganisation: onAddOrganisation,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (row) {
      final organisation = active?.label ?? '';
      return Semantics(
        button: true,
        label: '${me.displayName}, ${context.t('nav.userMenu')}',
        excludeSemantics: true,
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => _open(context),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(
                children: [
                  PersonPhoto(api: api, humanId: me.id, photoId: me.photoId, name: me.displayName),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          me.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.type.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                        ),
                        if (organisation.isNotEmpty)
                          Text(
                            organisation,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.type.bodySmall?.copyWith(color: context.colors.textMuted),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    // A 36 pt circle in a 44 pt target (ios.md): the photo, or the monogram.
    return Semantics(
      button: true,
      label: context.t('nav.userMenu'),
      child: InkResponse(
        onTap: () => _open(context),
        radius: 24,
        child: SizedBox.square(
          dimension: 44,
          child: Center(
            child: PersonPhoto(api: api, humanId: me.id, photoId: me.photoId, name: me.displayName),
          ),
        ),
      ),
    );
  }
}

/// The spaces on a wide window, in two forms: a rail of icons, with the person
/// at its foot; and given a [width], one sidebar as in the web (#878) — the
/// mark with its name and the +, the spaces by name, the [list] of the open
/// one, the person.
class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.spaces,
    required this.selected,
    required this.onSelect,
    required this.onAdd,
    required this.account,
    this.anker = const [],
    this.width,
    this.list,
  });

  final double? width;
  final Widget? list;

  final List<({IconData icon, String label, ValueListenable<int>? badge, bool waiting})> spaces;

  /// The tour's name for each space, by index (#402); null: none.
  final List<String?> anker;
  final int selected;
  final ValueChanged<int> onSelect;
  final VoidCallback onAdd;
  final Widget account;

  TourAnker _item(int i, {required bool named}) => TourAnker(
    id: (i < anker.length ? anker[i] : null) ?? 'space-$i',
    child: _RailItem(
      icon: spaces[i].icon,
      label: spaces[i].label,
      selected: i == selected,
      badge: spaces[i].badge,
      waiting: spaces[i].waiting,
      named: named,
      onTap: () => onSelect(i),
    ),
  );

  Widget _open(BuildContext context, double width) {
    final c = context.colors;
    final l = list;
    return Container(
      width: width,
      color: c.surface2,
      child: SafeArea(
        right: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (MacChrome.active) WindowDrag(child: SizedBox(height: MacChrome.height)) else const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 10, 10),
              child: Row(
                children: [
                  const CoveyMark(size: 28),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      'covey',
                      style: context.type.titleLarge?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.6),
                    ),
                  ),
                  TourAnker(
                    id: 'plus',
                    child: _RailItem(
                      icon: AppIcons.add.of(context),
                      label: context.t('mobile.neu'),
                      selected: false,
                      accent: true,
                      onTap: onAdd,
                    ),
                  ),
                ],
              ),
            ),
            for (var i = 0; i < spaces.length; i++)
              Padding(padding: const EdgeInsets.fromLTRB(10, 0, 10, 2), child: _item(i, named: true)),
            const SizedBox(height: 8),
            if (l != null) const Divider(height: 0.6),
            Expanded(
              child: l == null
                  ? const SizedBox()
                  : MediaQuery.removePadding(
                      context: context,
                      removeLeft: true,
                      removeTop: true,
                      removeRight: true,
                      removeBottom: true,
                      child: InSidebar(child: l),
                    ),
            ),
            const Divider(height: 0.6),
            Padding(padding: const EdgeInsets.fromLTRB(10, 8, 10, 10), child: account),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final open = this.width;
    if (open != null) return _open(context, open);
    final c = context.colors;
    // As narrow as the window allows (#393): on macOS the traffic lights sit
    // in the rail's top band, so it is at least as wide as they are.
    final width = MacChrome.active ? math.max(72.0, MacChrome.lightsRight) : 72.0;
    return Container(
      width: width,
      color: c.surface2,
      child: SafeArea(
        right: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(0, MacChrome.active ? 0 : 14, 0, 14),
          child: Column(
            children: [
              // The traffic lights' band (#356): it moves the window, as the
              // title bar did.
              if (MacChrome.active)
                WindowDrag(
                  child: SizedBox(height: MacChrome.height, width: width),
                ),
              const Padding(padding: EdgeInsets.only(bottom: 18), child: CoveyMark(size: 30)),
              for (var i = 0; i < spaces.length; i++)
                Padding(padding: const EdgeInsets.only(bottom: 6), child: _item(i, named: false)),
              const SizedBox(height: 6),
              TourAnker(
                id: 'plus',
                child: _RailItem(
                  icon: AppIcons.add.of(context),
                  label: context.t('mobile.neu'),
                  selected: false,
                  accent: true,
                  onTap: onAdd,
                ),
              ),
              const Spacer(),
              account,
            ],
          ),
        ),
      ),
    );
  }
}

/// One place in the rail: an icon in a rounded square, its name as tooltip
/// and for screen readers, and a count where there is one.
class _RailItem extends StatelessWidget {
  const _RailItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.badge,
    this.accent = false,
    this.waiting = false,
    this.named = false,
  });

  /// The name beside the icon and the count at the end of the row.
  final bool named;

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final ValueListenable<int>? badge;
  final bool accent;

  /// The count is of things waiting for the person: the one orange.
  final bool waiting;

  Widget _row(BuildContext context) {
    final c = context.colors;
    Widget row(int n) => Semantics(
      button: true,
      selected: selected,
      label: n > 0 ? '$label, $n' : label,
      excludeSemantics: true,
      child: Material(
        color: selected ? c.fill2 : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 11),
              child: Row(
                children: [
                  Icon(icon, size: 21, color: selected ? c.textPrimary : c.textMuted),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.type.bodyLarge?.copyWith(
                        fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                        color: selected ? c.textPrimary : c.textSecondary,
                      ),
                    ),
                  ),
                  if (n > 0)
                    Container(
                      constraints: const BoxConstraints(minWidth: 22, minHeight: 22),
                      padding: const EdgeInsets.symmetric(horizontal: 7),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: waiting ? c.fillWait : c.accentSolid,
                        borderRadius: BorderRadius.circular(11),
                      ),
                      child: Text(
                        n > 99 ? '99+' : '$n',
                        style: context.type.labelSmall?.copyWith(color: waiting ? c.onWait : c.onAccent, height: 1),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    final b = badge;
    return b == null ? row(0) : ValueListenableBuilder<int>(valueListenable: b, builder: (_, n, _) => row(n));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    if (named) return _row(context);
    final square = Material(
      color: selected ? c.fill2 : (accent ? c.fill : Colors.transparent),
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: SizedBox.square(
          dimension: 44,
          child: Icon(icon, size: 22, color: accent ? c.textAccent : (selected ? c.textPrimary : c.textMuted)),
        ),
      ),
    );
    final b = badge;
    return Tooltip(
      message: label,
      waitDuration: const Duration(milliseconds: 400),
      child: Semantics(
        button: true,
        selected: selected,
        label: label,
        excludeSemantics: true,
        child: b == null
            ? square
            : ValueListenableBuilder<int>(
                valueListenable: b,
                builder: (context, n, child) => Stack(
                  clipBehavior: Clip.none,
                  children: [
                    child!,
                    if (n > 0)
                      Positioned(
                        top: -3,
                        right: -3,
                        child: Container(
                          constraints: const BoxConstraints(minWidth: 18),
                          height: 18,
                          padding: const EdgeInsets.symmetric(horizontal: 5),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: waiting ? c.fillWait : c.accentSolid,
                            borderRadius: BorderRadius.circular(9),
                            border: Border.all(color: c.surface2, width: 2),
                          ),
                          child: Text(
                            n > 99 ? '99+' : '$n',
                            style: context.type.labelSmall?.copyWith(
                              color: waiting ? c.onWait : c.onAccent,
                              fontSize: 10,
                              height: 1,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                child: square,
              ),
      ),
    );
  }
}

class _Failure extends StatelessWidget {
  const _Failure({required this.error, required this.onRetry, required this.onDisconnect});

  final Object error;
  final VoidCallback onRetry;
  final VoidCallback onDisconnect;

  @override
  Widget build(BuildContext context) {
    // A key that no longer works — revoked in the web interface — is the one
    // failure that retrying cannot fix.
    final revoked = error is ApiException && (error as ApiException).status == 401;
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            revoked ? context.t('mobile.schluesselAbgelehnt') : context.t('mobile.fehler', args: {'error': '$error'}),
            textAlign: TextAlign.center,
            style: context.type.bodyLarge,
          ),
          const SizedBox(height: 16),
          if (!revoked) OutlinedButton(onPressed: onRetry, child: Text(context.t('mobile.erneut'))),
          TextButton(onPressed: onDisconnect, child: Text(context.t('mobile.trennen'))),
        ],
      ),
    );
  }
}
