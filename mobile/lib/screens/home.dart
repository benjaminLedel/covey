import 'dart:async';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../activity.dart';
import '../admin/areas.dart';
import '../admin/kit.dart' show Admin;
import '../admin/org.dart';
import '../admin/skills.dart';
import '../admin/workflows.dart';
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
import '../place.dart';
import '../prefs.dart';
import '../profile.dart';
import '../push.dart';
import '../roster.dart';
import '../setup.dart';
import '../mark.dart';
import '../models.dart';
import '../theme.dart';
import '../ui.dart';
import '../workspace.dart';
import 'new_agent.dart';
import 'notes.dart';
import 'onboarding.dart';
import 'help.dart';
import 'person_menu.dart';
import 'plus_menu.dart';
import 'popover.dart';
import 'review.dart';
import 'search.dart';
import 'suggestions.dart';
import 'settings.dart';
import 'inbox_space.dart';
import 'live_place.dart';
import 'pages_place.dart';
import 'tasks_place.dart';
import 'team_space.dart';
import 'thread.dart';
import '../tour.dart';

/// The places (#886), divided as in the design draft: the team, the
/// conversations, the tasks, the knowledge and the administration — some of
/// them with several views, switched in the title. On a phone a floating
/// capsule goes between them; on a wide window it is a sidebar that holds the
/// conversations under the places, or the administration unfolded, and what
/// is opened stands beside it (#334). Without the team surface only the notes
/// remain: the app is a notetaker then, not a notice about a setting (#336).
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.api,
    required this.onDisconnect,
    this.profiles = const [],
    this.active,
    this.onSwitch,
    this.onAddOrganisation,
    this.onConnectAll,
  });

  final CoveyApi api;
  final VoidCallback onDisconnect;

  /// The connections saved on this device, the active one, and the ways to
  /// switch and to pair another organisation (#417) — for the settings.
  final List<Profile> profiles;
  final Profile? active;
  final ValueChanged<Profile>? onSwitch;
  final VoidCallback? onAddOrganisation;

  /// Connects every organisation still missing, in one step (#897).
  final VoidCallback? onConnectAll;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

enum Place { team, talks, tasks, knowledge, admin }

/// The views of the places, in the order their titles stand.
enum PlaceView {
  live(Place.team),
  list(Place.team),
  org(Place.team),
  talks(Place.talks),
  tasks(Place.tasks),
  flows(Place.tasks),
  pages(Place.knowledge),
  notes(Place.knowledge),
  skills(Place.knowledge),
  admin(Place.admin);

  const PlaceView(this.place);
  final Place place;
}

/// What can stand open beside a list, one of each kind.
enum _Kind { thread, note, area }

class _HomeScreenState extends State<HomeScreen> {
  /// How the notes are shown (#373); on a wide window the table and the
  /// board take the width.
  NotesView _notesView = NotesView.list;

  Place _place = Place.team;

  /// The view each place was left on.
  final _views = <Place, PlaceView>{
    Place.team: PlaceView.live,
    Place.talks: PlaceView.talks,
    Place.tasks: PlaceView.tasks,
    Place.knowledge: PlaceView.pages,
    Place.admin: PlaceView.admin,
  };

  /// The views built so far: each is built when it is first looked at and
  /// kept from then on. The live view and the conversations are there from the
  /// start, since they count what waits and what is unread.
  final _seen = {PlaceView.live, PlaceView.talks};

  PlaceView get _view => _views[_place]!;

  late final Roster _roster = Roster(widget.api);

  /// The sidebar folded to a rail of icons, as the person left it.
  bool _folded = false;
  static const _foldedKey = 'sidebar.folded';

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
  AppLifecycleListener? _back;
  DateTime _levelAt = DateTime.now();
  Object? _meError;
  final _notes = GlobalKey<NotesScreenState>();
  final _talks = GlobalKey<TeamSpaceState>();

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
  /// What the page shows, where there is no pane.
  final _onPage = ValueNotifier<Widget>(const SizedBox.shrink());

  final _threadSlot = GlobalKey(debugLabel: 'thread');
  final _noteSlot = GlobalKey(debugLabel: 'note');
  final _areaSlot = GlobalKey(debugLabel: 'area');
  final _spacesSlot = GlobalKey(debugLabel: 'spaces');

  bool get _team => _me?.teamSurface ?? false;

  /// The kind of thing the open view opens beside itself; null: none.
  _Kind? get _kind => switch (_view) {
    PlaceView.talks => _Kind.thread,
    PlaceView.notes => _Kind.note,
    PlaceView.admin => _Kind.area,
    _ => null,
  };

  Widget? _opened(_Kind? k) => switch (k) {
    null => null,
    _Kind.note => _note,
    _Kind.area => _areaPage,
    _Kind.thread => _thread,
  };

  GlobalKey _slot(_Kind k) => switch (k) {
    _Kind.note => _noteSlot,
    _Kind.area => _areaSlot,
    _Kind.thread => _threadSlot,
  };

  /// The open area is the one the pane started on, not one the person chose:
  /// it does not become a page where there is no pane.
  bool _areaByItself = false;

  /// The same for the conversation the pane started on (#890).
  bool _threadByItself = false;

  void _openArea(AdminArea a, {bool byItself = false}) => setState(() {
    _area = a;
    _areaByItself = byItself;
    _areaPage = KeyedSubtree(key: ValueKey('area:${a.name}'), child: a.page((api: widget.api, me: _me!)));
  });

  void _select(Place p) => setState(() {
    _place = p;
    _seen.add(_view);
  });

  void _look(PlaceView v) => setState(() {
    _views[v.place] = v;
    _place = v.place;
    _seen.add(v);
  });

  void _fold(bool folded) {
    setState(() => _folded = folded);
    unawaited(Prefs.instance.write(_foldedKey, folded ? '1' : ''));
  }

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
    final kind = _kind;
    final d = _opened(kind);
    return d == null ? null : KeyedSubtree(key: _slot(kind!), child: d);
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
    // The administration beside its list opens on its first place.
    if (pane && kind == _Kind.area && detail == null) {
      final first = adminGroups(_me!, LevelPref.level.value).firstOrNull?.$2.first;
      if (first != null) return _openArea(first, byItself: true);
    }
    // Beside its list, the conversations open on the one on top: whoever
    // waits, then the newest.
    if (pane && kind == _Kind.thread && detail == null) {
      if (_talks.currentState?.openFirst() ?? false) {
        _threadByItself = true;
        return;
      }
    }
    if (!pane && kind == _Kind.thread && detail != null && _threadByItself) {
      return setState(() => _thread = null);
    }
    if (!pane && kind == _Kind.area && detail != null && _areaByItself) {
      return setState(() {
        _area = null;
        _areaPage = null;
      });
    }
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
    _paged = detail;
    _onPage.value = KeyedSubtree(key: _slot(kind!), child: detail);
    // A page that stands takes the next detail in (#939). A second page beside
    // it would hold the slot's key twice while the first one leaves.
    if (_page?.isActive ?? false) return setState(() {});
    final page = MaterialPageRoute<void>(
      builder: (_) => ValueListenableBuilder(valueListenable: _onPage, builder: (_, shown, _) => shown),
    );
    _page = page;
    nav.push(page).then((_) {
      // Left by the person: nothing is open any more. Taken away by
      // [_settle], the detail lives on in its pane.
      if (_page != page || !mounted) return;
      final left = _paged;
      setState(() {
        _page = null;
        _paged = null;
        if (identical(_note, left)) _note = null;
        if (identical(_thread, left)) _thread = null;
        if (identical(_areaPage, left)) {
          _areaPage = null;
          _area = null;
        }
      });
    });
    setState(() {});
  }

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_searchKey);
    _back = AppLifecycleListener(onResume: _syncLevel);
    Prefs.instance.read(_foldedKey).then((v) {
      if (mounted && v == '1') setState(() => _folded = true);
    }, onError: (Object _) {});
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
      ..cancelLabel = context.t('mobile.diktatVerwerfen')
      ..doneLabel = context.t('mobile.diktatUebernehmen')
      ..loading = context.t('mobile.sprachmodellLaedt', args: {'pct': '…'});
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_searchKey);
    _back?.dispose();
    if (DictateAnywhere.supported) unawaited(DictateAnywhere.instance.detach());
    if (ActivityRecorder.supported) unawaited(ActivityRecorder.instance.detach());
    if (_team) _roster.dispose();
    _onPage.dispose();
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

  /// The level as it was changed in the web or on another device meanwhile
  /// (#931), when the app comes back to the front; a window that is clicked
  /// to and fro asks at most twice a minute.
  Future<void> _syncLevel() async {
    if (_me == null || _first || DateTime.now().difference(_levelAt) < const Duration(seconds: 30)) return;
    _levelAt = DateTime.now();
    try {
      await LevelPref.sync(widget.api, await widget.api.me());
    } catch (_) {
      // Without a connection the device's copy stands.
    }
  }

  Future<void> _loadMe() async {
    try {
      final me = await widget.api.me();
      // What the account chose elsewhere applies here (#931).
      await LevelPref.sync(widget.api, me);
      // The first start (#873): how much somebody wants to see, unless they
      // said so before, and for whoever may, the steps an organisation still
      // lacks.
      final asks = me.teamSurface && !await LevelPref.chosen();
      final setup = asks && !me.personal && maySetUp(me.role) ? await openSetup(widget.api) : null;
      if (!mounted) return;
      setState(() {
        _me = me;
        if (!me.teamSurface) {
          _place = Place.knowledge;
          _views[Place.knowledge] = PlaceView.notes;
          _seen.add(PlaceView.notes);
        }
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
        _views[Place.knowledge] = PlaceView.notes;
        _place = Place.knowledge;
      } else {
        _thread = detail;
        _threadByItself = false;
        _place = Place.talks;
      }
    });
  }

  void _openThread(String agentId, String name, String slug, FaceState state, {ThreadEntry? seek}) => _show(
    ThreadScreen(
      key: ValueKey('thread:$agentId'),
      api: widget.api,
      agentId: agentId,
      agentName: name,
      agentSlug: slug,
      faceState: state,
      me: _me!,
      seek: seek,
      roster: _roster,
      onFound: _openFound,
    ),
    note: false,
  );

  bool _searching = false;

  /// The search over everything (#927), from the magnifier or the keyboard.
  Future<void> _search() async {
    if (_searching || !(_me?.teamSurface ?? false)) return;
    _searching = true;
    final found = await openSearch(context, api: widget.api, roster: _roster, meId: _me!.id);
    _searching = false;
    if (found != null && mounted) _openFound(found);
  }

  void _openFound(Found found) {
    final c = found.conversation;
    if (c != null) return _openConversation(c);
    final a = found.agent!;
    _openThread(
      a.id,
      a.displayName,
      a.slug,
      faceStateOf(killed: a.killed, status: a.status),
      seek: found.line,
    );
  }

  /// ⌘K (Ctrl+K) and the slash, as in the web; the slash not while typing.
  bool _searchKey(KeyEvent e) {
    if (e is! KeyDownEvent || !mounted || !(ModalRoute.of(context)?.isCurrent ?? false)) return false;
    if (_me == null || _setup != null || _first) return false;
    final keys = HardwareKeyboard.instance;
    final command = keys.isMetaPressed || keys.isControlPressed;
    final typing = FocusManager.instance.primaryFocus?.context?.findAncestorStateOfType<EditableTextState>() != null;
    if (!(command && e.logicalKey == LogicalKeyboardKey.keyK) && !(e.character == '/' && !command && !typing)) {
      return false;
    }
    unawaited(_search());
    return true;
  }

  /// A conversation that is not an agent's thread (#440): a group, or a
  /// direct one with a colleague.
  void _openConversation(Conversation c) => _show(
    ThreadScreen.conversation(
      key: ValueKey('conversation:${c.id}'),
      api: widget.api,
      conversation: c,
      me: _me!,
      roster: _roster,
      onFound: _openFound,
    ),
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

  bool get _mayCreate => _team;

  /// A new colleague, page by page (#889); it ends in the conversation.
  Future<void> _createAgent() async {
    final agent = await Navigator.of(
      context,
    ).push(MaterialPageRoute<AgentDetail>(builder: (_) => NewAgentScreen(admin: (api: widget.api, me: _me!))));
    if (agent != null && mounted) _openThread(agent.id, agent.displayName, agent.slug, FaceState.working);
  }

  /// The +, pressed on [button]: a conversation, a new colleague, or one of
  /// the ways to capture. What is captured lands in the notes, and the app
  /// goes there to show it.
  Future<void> _capture([BuildContext? button]) async {
    final kind = await showPlusMenu(
      context,
      at: button == null ? null : menuAnchor(button),
      talk: _team && (_me?.canChat ?? false),
      agent: _mayCreate,
      audio: PlatformAudioFileDecoder.supported,
    );
    if (kind == null || !mounted) return;
    if (kind == PlusChoice.agent) return _createAgent();
    if (kind == PlusChoice.talk) {
      await _talks.currentState?.start();
      return;
    }
    _look(PlaceView.notes);
    void reload() => _notes.currentState?.reload();
    if (kind == PlusChoice.suggestions) {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => SuggestionsScreen(api: widget.api, canHire: _me?.canWrite ?? false),
        ),
      );
      return;
    }
    if (kind == PlusChoice.review) {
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
    if (kind == PlusChoice.note) {
      // A new note is the same page as an open one, empty; it comes into
      // being with its first words (#343).
      _show(NotePage(key: UniqueKey(), api: widget.api, onChanged: reload), note: true);
      return;
    }
    Widget? screen;
    if (kind == PlusChoice.audio) {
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
    _look(PlaceView.notes);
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
    final mayUnfold = width >= roomy && MediaQuery.sizeOf(context).height >= roomyHeight;
    final isRoomy = mayUnfold && !_folded && me.teamSurface;
    WidgetsBinding.instance.addPostFrameCallback((_) => _settle());
    _AccountButton person({required bool row}) => _AccountButton(
      me: me,
      api: widget.api,
      onDisconnect: widget.onDisconnect,
      onChanged: (m) => setState(() => _me = m),
      onTour: _tour,
      onSetup: _resumeSetup,
      onUsage: () {
        _select(Place.admin);
        _openArea(AdminArea.workspace);
      },
      profiles: widget.profiles,
      active: widget.active,
      onSwitch: widget.onSwitch,
      onAddOrganisation: widget.onAddOrganisation,
      onConnectAll: widget.onConnectAll,
      row: row,
    );
    final account = TourAnker(
      id: 'person',
      child: person(row: isRoomy),
    );
    final clearance = isWide || !me.teamSurface ? 24.0 : capsuleClearance;
    final hasPane = _kind != null && _hasPane(width, note: _kind == _Kind.note);

    // The conversations: a view like the others, or the list under the places
    // in the sidebar, whichever place is open.
    final talks = TeamSpace(
      key: _talks,
      api: widget.api,
      me: me,
      onOpen: _openThread,
      onOpenConversation: _openConversation,
      onReady: () {
        if (mounted && _place == Place.talks) setState(() {});
      },
      // Beside the list, the open one is marked in it.
      open: hasPane && _place == Place.talks ? _thread?.key : null,
      bottomClearance: clearance,
      compact: true,
      onSearch: isRoomy ? _search : null,
    );
    // A page of the administration that stands as a view: clear of the
    // floating capsule.
    Widget page(Widget Function(Admin a) of) => Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          padding: MediaQuery.paddingOf(
            context,
          ).copyWith(top: 0, bottom: isWide ? MediaQuery.paddingOf(context).bottom : capsuleClearance),
        ),
        child: of((api: widget.api, me: me)),
      ),
    );
    Widget view(PlaceView v) => switch (v) {
      PlaceView.live => LivePlace(
        api: widget.api,
        me: me,
        roster: _roster,
        onOpen: _openThread,
        bottomClearance: clearance,
      ),
      PlaceView.list => TeamList(me: me, roster: _roster, onOpen: _openThread, bottomClearance: clearance),
      PlaceView.org => page(OrgPage.new),
      PlaceView.talks => isRoomy ? const SizedBox.shrink() : talks,
      PlaceView.tasks => TasksPlace(
        api: widget.api,
        me: me,
        roster: _roster,
        onOpen: _openThread,
        bottomClearance: clearance,
      ),
      PlaceView.flows => page(WorkflowsPage.new),
      PlaceView.pages => PagesPlace(api: widget.api, me: me, roster: _roster, bottomClearance: clearance),
      PlaceView.notes => NotesScreen(
        key: _notes,
        api: widget.api,
        onOpen: _openNote,
        bottomClearance: me.teamSurface ? clearance : capsuleClearance,
        compact: true,
        onViewChanged: (v) => setState(() => _notesView = v),
      ),
      PlaceView.skills => page(SkillsPage.new),
      PlaceView.admin => AdminSpace(
        api: widget.api,
        me: me,
        onOpen: _openArea,
        head: isWide ? null : person(row: true),
        open: hasPane ? _area : null,
        bottomClearance: clearance,
        compact: true,
      ),
    };
    final offered = [
      for (final v in me.teamSurface ? PlaceView.values : const [PlaceView.notes])
        // A workspace (#948) has nobody to chart, no workflows between
        // departments and no skill library.
        if (!me.personal || !const {PlaceView.org, PlaceView.flows, PlaceView.skills}.contains(v)) v,
    ];
    final body = PlaceHead(
      key: _spacesSlot,
      // Its own context: what a column took off the edges stays off.
      child: Builder(
        builder: (context) => MediaQuery.removePadding(
          context: context,
          removeTop: true,
          child: IndexedStack(
            index: math.max(0, offered.indexOf(_view)),
            sizing: StackFit.expand,
            children: [
              for (final v in offered)
                KeyedSubtree(
                  key: ValueKey(v),
                  child: v == _view || _seen.contains(v) ? view(v) : const SizedBox.shrink(),
                ),
            ],
          ),
        ),
      ),
    );

    final siblings = [
      for (final v in offered)
        if (v.place == _place) v,
    ];
    String name(PlaceView v) => context.t(switch (v) {
      PlaceView.live => 'place.live',
      PlaceView.list => 'place.list',
      PlaceView.org => 'place.org',
      PlaceView.talks => 'conversation.title',
      PlaceView.tasks => 'place.tasks',
      PlaceView.flows => 'place.flows',
      PlaceView.pages => 'place.pages',
      PlaceView.notes => 'mobile.notizen',
      PlaceView.skills => 'place.skills',
      PlaceView.admin => me.personal ? 'place.settings' : 'team.verwaltung',
    });
    // The place's bar, over [below]; on the Mac it moves the window too.
    Widget headed(Widget below, {bool compact = false}) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Stack(
          children: [
            const Positioned.fill(child: WindowDrag()),
            SafeArea(
              bottom: false,
              child: Builder(
                builder: (context) => Padding(
                  padding: EdgeInsets.only(left: LightsInset.of(context)),
                  child: PlaceBar(
                    compact: compact,
                    roomy: isWide,
                    titles: [for (final v in siblings) (v.name, name(v))],
                    selected: siblings.indexOf(_view),
                    onSelect: (i) => _look(siblings[i]),
                    actions: isWide
                        ? [
                            if (_place == Place.team && _mayCreate)
                              FilledButton(
                                key: const ValueKey('create-agent'),
                                style: FilledButton.styleFrom(minimumSize: const Size(44, 40)),
                                onPressed: () => unawaited(_createAgent()),
                                child: Text(context.t('dashboard.createAgentBtn')),
                              ),
                          ]
                        : [
                            if (me.teamSurface)
                              IconButton(
                                key: const ValueKey('search'),
                                tooltip: context.t('team.suche'),
                                icon: Icon(AppIcons.search.of(context), size: 23),
                                onPressed: _search,
                              ),
                            if (me.teamSurface)
                              TourAnker(
                                id: 'plus',
                                child: Builder(
                                  builder: (button) => IconButton(
                                    key: const ValueKey('plus'),
                                    tooltip: context.t(_place == Place.talks ? 'conversation.new' : 'mobile.neu'),
                                    icon: Icon(AppIcons.add.of(context), size: 26),
                                    onPressed: () => _place == Place.talks
                                        ? unawaited(_talks.currentState?.start())
                                        : _capture(button),
                                  ),
                                ),
                              ),
                            const SizedBox(width: 4),
                            account,
                          ],
                  ),
                ),
              ),
            ),
          ],
        ),
        // Beside a sidebar it stands above everything right of it.
        if (me.personal && !isWide) WorkspaceNotice(api: widget.api),
        Expanded(child: below),
      ],
    );

    // While a page still shows the detail it is not also in a pane: one
    // place in the tree at a time.
    final detail = _page == null ? _placedDetail : null;
    final places = <({Place place, IconData icon, String label, ValueListenable<int>? badge, bool waiting})>[
      if (me.teamSurface) ...[
        (
          place: Place.team,
          icon: AppIcons.team.of(context),
          label: context.t('team.workspace'),
          badge: teamCount,
          waiting: true,
        ),
        (
          place: Place.talks,
          icon: AppIcons.chat.of(context),
          label: context.t('conversation.title'),
          badge: talksCount,
          waiting: false,
        ),
        (
          place: Place.tasks,
          icon: AppIcons.checked.of(context),
          label: context.t('place.tasks'),
          badge: null,
          waiting: false,
        ),
      ],
      (
        place: Place.knowledge,
        icon: (me.teamSurface ? AppIcons.book : AppIcons.notes).of(context),
        label: context.t(me.teamSurface ? 'place.knowledge' : 'mobile.notizen'),
        badge: null,
        waiting: false,
      ),
      if (me.teamSurface)
        (
          place: Place.admin,
          icon: AppIcons.gear.of(context),
          label: context.t(me.personal ? 'place.settings' : 'team.verwaltung'),
          badge: null,
          waiting: false,
        ),
    ];
    // What the tour points at (#402), in the order of `places`.
    final anker = [
      for (final p in places)
        switch (p.place) {
          Place.team => 'team',
          Place.talks => 'talks',
          Place.tasks => 'tasks',
          Place.knowledge => 'notes',
          Place.admin => 'admin',
        },
    ];
    final selected = math.max(0, places.indexWhere((p) => p.place == _place));

    // Beside a sidebar that holds the list, the detail has the rest. The views
    // stay built behind it.
    final Widget main;
    if (isRoomy && (_place == Place.talks || _place == Place.admin)) {
      main = Stack(
        fit: StackFit.expand,
        children: [
          Offstage(child: body),
          _pane(detail ?? _Nothing(kind: _kind!)),
        ],
      );
    } else if (hasPane) {
      // The table and the board of the notes take the width (#373); an open
      // note stands beside them.
      final takesWidth = _kind == _Kind.note && _notesView != NotesView.list;
      final list = Stack(children: [body, if (!isWide) _capsule(context, places, selected, anker, labels: false)]);
      main = LayoutBuilder(
        builder: (context, box) {
          Widget row(Widget first) => Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: takesWidth
                ? [
                    Expanded(child: _pane(first, last: detail == null)),
                    if (detail != null) ...[
                      const VerticalDivider(width: 0.6),
                      SizedBox(width: math.min(560, box.maxWidth * 0.55), child: _pane(detail)),
                    ],
                  ]
                : [
                    // The list gives way before the thread does (#376).
                    SizedBox(
                      width: (box.maxWidth * (isWide ? 0.36 : 0.42)).clamp(280, 380),
                      child: isWide
                          ? _pane(first, last: false)
                          : MediaQuery.removePadding(context: context, removeRight: true, child: first),
                    ),
                    const VerticalDivider(width: 0.6),
                    Expanded(child: _pane(detail ?? _Nothing(kind: _kind!))),
                  ],
          );
          // The views of the knowledge are switched over list and note alike.
          return _kind == _Kind.note
              ? headed(MediaQuery.removePadding(context: context, removeTop: true, child: row(list)))
              : row(headed(list, compact: true));
        },
      );
    } else {
      main = Stack(
        children: [
          Positioned.fill(
            // Beside a sidebar the page and its heading keep the web's distance.
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: isWide ? 10 : 0),
              child: headed(body),
            ),
          ),
          // The detail between two layouts: held, unseen, for the frame until
          // [_settle] has moved it to its page.
          if (detail != null) Offstage(child: detail),
          if (!isWide) _capsule(context, places, selected, anker, labels: true),
        ],
      );
    }
    if (!isWide) return Scaffold(body: main);

    return Scaffold(
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Sidebar(
            spaces: [for (final p in places) (icon: p.icon, label: p.label, badge: p.badge, waiting: p.waiting)],
            selected: selected,
            onSelect: (i) => _select(places[i].place),
            onAdd: _capture,
            onSearch: me.teamSurface ? _search : null,
            searchBelow: isRoomy && _place != Place.admin,
            account: account,
            anker: anker,
            // As wide as the web's.
            width: isRoomy ? (width * 0.23).clamp(264.0, 304.0) : null,
            onFold: mayUnfold && me.teamSurface ? () => _fold(!_folded) : null,
            nested: _place == Place.admin ? AdminNav(me: me, open: _area, onOpen: _openArea) : null,
            list: isRoomy ? talks : null,
          ),
          const VerticalDivider(width: 0.6),
          // The panes right of the sidebar are clear of the traffic lights.
          Expanded(
            child: MediaQuery.removePadding(
              context: context,
              removeLeft: true,
              child: LightsInset(
                left: 0,
                child: me.personal
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SafeArea(bottom: false, child: WorkspaceNotice(api: widget.api)),
                          Expanded(child: main),
                        ],
                      )
                    : main,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _capsule(
    BuildContext context,
    List<({Place place, IconData icon, String label, ValueListenable<int>? badge, bool waiting})> places,
    int selected,
    List<String> anker, {
    required bool labels,
  }) => Positioned(
    left: labels ? 12 : 8,
    right: labels ? 12 : 8,
    bottom: 0,
    child: SafeArea(
      minimum: const EdgeInsets.only(bottom: 12),
      child: SpaceCapsule(
        spaces: [for (final p in places) (icon: p.icon, label: p.label)],
        selected: selected,
        onSelect: (i) => _select(places[i].place),
        // Among five places the plus stands in the bar above.
        onAdd: places.length > 1 ? null : _capture,
        addLabel: context.t('mobile.neu'),
        anker: anker,
        badges: [for (final p in places) p.badge],
        waiting: {
          for (final (i, p) in places.indexed)
            if (p.waiting) i,
        },
        labels: labels,
      ),
    ),
  );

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

/// The person, as initials in a circle at the top right or as a row at the
/// sidebar's foot: the menu with the organisations (#895) and the way into the
/// settings (#349).
class _AccountButton extends StatelessWidget {
  const _AccountButton({
    required this.me,
    required this.api,
    required this.onDisconnect,
    required this.onChanged,
    required this.onTour,
    required this.onSetup,
    required this.onUsage,
    this.profiles = const [],
    this.active,
    this.onSwitch,
    this.onAddOrganisation,
    this.onConnectAll,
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
  final VoidCallback onUsage;
  final List<Profile> profiles;
  final Profile? active;
  final ValueChanged<Profile>? onSwitch;
  final VoidCallback? onAddOrganisation;

  /// Connects every organisation still missing, in one step (#897).
  final VoidCallback? onConnectAll;

  /// The menu, as on the web (#895). Without a saved connection there is
  /// nothing to switch, and the settings open at once.
  Future<void> _open(BuildContext context) async {
    final to = onSwitch;
    if (to == null || profiles.isEmpty) return _settings(context);
    final choice = await showPersonMenu(
      context,
      at: menuAnchor(context),
      api: api,
      me: me,
      profiles: profiles,
      active: active,
    );
    if (choice == null || !context.mounted) return;
    if (choice.to case final p?) return to(p);
    switch (choice.go) {
      case PersonGo.connect:
        onConnectAll?.call();
      case PersonGo.help:
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => HelpScreen(api: api, onTour: me.teamSurface ? onTour : null),
          ),
        );
      case PersonGo.leave:
        if (await confirmDisconnect(context)) onDisconnect();
      case PersonGo.settings || null:
        _settings(context);
    }
  }

  void _settings(BuildContext context, {String area = 'account'}) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => SettingsScreen(
        api: api,
        me: me,
        onDisconnect: onDisconnect,
        onChanged: onChanged,
        onTour: onTour,
        onSetup: onSetup,
        onUsage: onUsage,
        profiles: profiles,
        active: active,
        onSwitch: onSwitch,
        onAddOrganisation: onAddOrganisation,
        onConnectAll: onConnectAll,
        area: area,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (row) {
      final organisation = me.personal ? context.t('personal.title') : active?.label ?? '';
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
    this.onSearch,
    this.searchBelow = false,
    this.anker = const [],
    this.width,
    this.list,
    this.nested,
    this.onFold,
  });

  final double? width;

  /// The conversations, under the places.
  final Widget? list;

  /// The administration unfolded under its entry; the conversations rest
  /// meanwhile.
  final Widget? nested;

  /// Folds the sidebar to a rail and back; null where the window decides.
  final VoidCallback? onFold;

  final List<({IconData icon, String label, ValueListenable<int>? badge, bool waiting})> spaces;

  /// The tour's name for each space, by index (#402); null: none.
  final List<String?> anker;
  final int selected;
  final ValueChanged<int> onSelect;

  /// With the button it was pressed on: the menu opens there.
  final ValueChanged<BuildContext> onAdd;
  final VoidCallback? onSearch;

  /// The conversations have the magnifier at their head; it is not shown
  /// twice (#936).
  final bool searchBelow;
  final Widget account;

  Widget _search(BuildContext context, {double size = 44}) => _RailItem(
    key: const ValueKey('search'),
    icon: AppIcons.search.of(context),
    label: context.t('team.suche'),
    selected: false,
    size: size,
    onTap: onSearch!,
  );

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
            _head(context),
            for (var i = 0; i < spaces.length; i++)
              Padding(padding: const EdgeInsets.fromLTRB(10, 0, 10, 2), child: _item(i, named: true)),
            SizedBox(height: nested == null ? 8 : 0),
            if (nested == null) const Divider(height: 0.6),
            Expanded(
              child: MediaQuery.removePadding(
                context: context,
                removeLeft: true,
                removeTop: true,
                removeRight: true,
                removeBottom: true,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Offstage(
                      offstage: nested != null,
                      child: InSidebar(child: l ?? const SizedBox()),
                    ),
                    ?nested,
                  ],
                ),
              ),
            ),
            const Divider(height: 0.6),
            Padding(padding: const EdgeInsets.fromLTRB(10, 8, 10, 10), child: account),
          ],
        ),
      ),
    );
  }

  /// The mark, the name, and what folds and adds. On macOS a row of its own
  /// close under the traffic lights, not under the whole bar they sit in.
  Widget _head(BuildContext context) {
    final mac = MacChrome.active;
    final row = Row(
      children: [
        // Lets the pointer through: the empty part of the band behind it moves
        // the window.
        Expanded(
          child: IgnorePointer(
            child: Row(
              children: [
                const CoveyMark(size: 28),
                const SizedBox(width: 9),
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      'covey',
                      style: context.type.titleLarge?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.5),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (onSearch != null && !searchBelow) _search(context, size: 40),
        if (onFold != null) _foldButton(context, folded: false),
        TourAnker(id: 'plus', child: _plus(context, size: 40)),
      ],
    );
    if (!mac) return Padding(padding: const EdgeInsets.fromLTRB(20, 12, 10, 8), child: row);
    // Beside the buttons, not around them: the band's double click would hold
    // back every tap on them.
    return Stack(
      children: [
        const Positioned.fill(child: WindowDrag()),
        Padding(padding: EdgeInsets.fromLTRB(20, MacChrome.lightsBottom + 10, 10, 8), child: row),
      ],
    );
  }

  Widget _plus(BuildContext context, {double size = 44}) => Builder(
    builder: (button) => _RailItem(
      icon: AppIcons.add.of(context),
      label: context.t('mobile.neu'),
      selected: false,
      accent: true,
      size: size,
      onTap: () => onAdd(button),
    ),
  );

  Widget _foldButton(BuildContext context, {required bool folded}) => IconButton(
    key: const ValueKey('sidebar-fold'),
    tooltip: context.t(folded ? 'place.showSidebar' : 'place.hideSidebar'),
    icon: Icon(AppIcons.sidebar.of(context), size: 20, color: context.colors.textMuted),
    onPressed: onFold,
  );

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
              // In a low window (a phone on its side) the places scroll; the
              // person's own picture stays in sight.
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      if (onSearch != null) Padding(padding: const EdgeInsets.only(bottom: 6), child: _search(context)),
                      for (var i = 0; i < spaces.length; i++)
                        Padding(padding: const EdgeInsets.only(bottom: 6), child: _item(i, named: false)),
                      const SizedBox(height: 6),
                      TourAnker(id: 'plus', child: _plus(context)),
                    ],
                  ),
                ),
              ),
              if (onFold != null) _foldButton(context, folded: true),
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
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.badge,
    this.accent = false,
    this.waiting = false,
    this.named = false,
    this.size = 44,
  });

  /// The side of the square, without the name.
  final double size;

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
  bool get _waits => switch (badge) {
    final DerivedCount d => d.waits,
    _ => waiting,
  };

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
                        color: _waits ? c.fillWait : c.accentSolid,
                        borderRadius: BorderRadius.circular(11),
                      ),
                      child: Text(
                        n > 99 ? '99+' : '$n',
                        style: context.type.labelSmall?.copyWith(color: _waits ? c.onWait : c.onAccent, height: 1),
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
          dimension: size,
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
                            color: _waits ? c.fillWait : c.accentSolid,
                            borderRadius: BorderRadius.circular(9),
                            border: Border.all(color: c.surface2, width: 2),
                          ),
                          child: Text(
                            n > 99 ? '99+' : '$n',
                            style: context.type.labelSmall?.copyWith(
                              color: _waits ? c.onWait : c.onAccent,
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
