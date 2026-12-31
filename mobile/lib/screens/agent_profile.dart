import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../api.dart';
import '../api_logins.dart';
import '../api_mailbox.dart';
import '../api_notices.dart';
import '../api_wallet.dart';
import '../chat_text.dart';
import '../face.dart';
import '../format.dart';
import '../i18n.dart';
import '../icons.dart';
import '../level.dart';
import '../models.dart';
import '../setup.dart';
import '../theme.dart';
import 'agent_computer.dart';
import 'agent_parts.dart';
import 'bird_editor.dart';
import 'independence.dart';
import 'login_dialog.dart';
import 'mailbox_dialog.dart';
import 'notices.dart';
import 'wallet_dialog.dart';

// --- PLAYBOOKS.md as a list of ways of working ------------------------------
// A way of working is a section under a second-level heading. Fenced code is
// skipped, so a "## " inside an example does not split a section. Ported from
// web/src/team/AgentProfil.tsx; both write the same file.

typedef Section = ({String title, int from, int to});

List<Section> waysOfWorking(String text) {
  final lines = text.split('\n');
  final out = <Section>[];
  final heading = RegExp(r'^(#{1,2})\s+(.+?)\s*$');
  final fence = RegExp(r'^\s*(```|~~~)');
  var fenced = false;
  var open = -1;
  var title = '';
  void close(int at) {
    if (open >= 0) out.add((title: title, from: open, to: at));
    open = -1;
  }

  for (var i = 0; i < lines.length; i++) {
    if (fence.hasMatch(lines[i])) fenced = !fenced;
    if (fenced) continue;
    final m = heading.firstMatch(lines[i]);
    if (m == null) continue;
    close(i);
    if (m[1] == '##') {
      open = i;
      title = m[2]!;
    }
  }
  close(lines.length);
  return out;
}

String withoutSection(String text, Section s) {
  final lines = text.split('\n')..removeRange(s.from, s.to);
  return lines.join('\n').replaceAll(RegExp(r'\n{3,}'), '\n\n');
}

String withSection(String text, String title, String body) {
  final head = text.trim().isEmpty ? '# Playbooks' : text.trimRight();
  return '$head\n\n## ${title.trim()}\n\n${body.trim()}\n';
}

/// What stands under the heading of a way of working.
String sectionText(String text, Section s) => text.split('\n').sublist(s.from + 1, s.to).join('\n').trim();

/// The section rewritten where it stands; everything around it stays.
String withChangedSection(String text, Section s, String title, String body) => (text.split(
  '\n',
)..replaceRange(s.from, s.to, ['## ${title.trim()}', '', ...body.trim().split('\n'), ''])).join('\n');

/// The heading a file opens with repeats the section's title.
String _withoutTitle(String text) => text.replaceFirst(RegExp(r'^\s*#\s[^\n]*\n+'), '');

/// The agent on one sheet, in plain language (#869, the web's AgentProfil):
/// who it is, what it is told to do, how it works, what it reaches, what it
/// does by itself and what it may do. Each section is a view onto what
/// configures the agent — SOUL.md, PLAYBOOKS.md, ACCESS.md, HEARTBEAT.md, the
/// guard rails — and a change made here is a change to that file, saved as a
/// new version.
///
/// The brief and the ways of working are changed here; access, the schedule
/// and the guard rails are read here and changed on the web.
class AgentProfile extends StatefulWidget {
  const AgentProfile({
    super.key,
    required this.api,
    required this.me,
    required this.agent,
    required this.faceState,
    required this.onTasks,
    this.onOpen,
    required this.onChanged,
    this.currentTask,
  });

  final CoveyApi api;
  final Me me;
  final AgentDetail agent;
  final FaceState faceState;
  final String? currentTask;

  /// To the tasks tab.
  final VoidCallback onTasks;

  /// Opens what the agent knows (true: its memory) or can do (its tools).
  final void Function({required bool memory})? onOpen;

  /// The agent was woken, stopped or resumed: read it again.
  final Future<void> Function() onChanged;

  @override
  State<AgentProfile> createState() => _AgentProfileState();
}

enum _Editing { brief, way }

class _AgentProfileState extends State<AgentProfile> with HostWatch {
  @override
  CoveyApi get hostApi => widget.api;
  @override
  String get hostAgent => widget.agent.id;
  @override
  bool get hostWanted => _sees;

  AgentConfig? _config;
  bool _configRead = false;
  List<AgentSystem>? _systems;
  List<Heartbeat>? _beats;
  List<Guardrail>? _rules;

  /// Why the files, the schedule or the rules could not be read (#973): their
  /// sections then say so, and nothing about what is in them.
  String? _configFailed, _beatsFailed, _rulesFailed;
  String? _department;
  OrgChart? _chart;
  ({String runner, bool live})? _placement;
  bool _placementAsked = false;
  double? _cost;

  /// One thing is edited at a time: which, and what is typed into it.
  _Editing? _editing;
  final _text = TextEditingController();
  final _title = TextEditingController();

  /// The way of working being changed, by its first line; null: a new one.
  int? _way;

  /// The way of working whose text is unfolded for reading.
  int? _reading;
  bool _saving = false;

  /// The look being chosen; null while the stored one stands.
  BirdLook? _look;
  String? _lookError;
  String? _saveError;

  /// The row that asked "really remove?".
  String? _removing;
  bool _whole = false;
  String? _acting;

  AgentDetail get _a => widget.agent;
  bool get _sees => AgentAccess.atLeast(_a.access, 'view');
  bool get _may => AgentAccess.canManage(widget.me.role, _a.access);
  bool get _mayLogins => _logins != null && AgentAccess.canLogins(widget.me.role, _a.access);

  /// The logins it signs in with (#961); null until read, and on an instance
  /// without them.
  List<AgentLogin>? _logins;

  /// Where it is signed in (#980).
  List<AgentSession> _sessions = const [];

  /// What it may spend (#983); null until read, and on an instance without it.
  AgentWallet? _wallet;
  bool _allPurchases = false;

  /// Its mail address (#984); null until read, and on an instance without it.
  AgentMailbox? _mailbox;

  /// What it looks at by itself for this person (#986); null likewise.
  AgentNotices? _notices;

  @override
  void initState() {
    super.initState();
    LevelPref.level.addListener(_levelChanged);
    _text.addListener(_typed);
    _title.addListener(_typed);
    _load();
  }

  @override
  void dispose() {
    LevelPref.level.removeListener(_levelChanged);
    _text.dispose();
    _title.dispose();
    super.dispose();
  }

  void _typed() {
    if (mounted && _editing != null) setState(() {});
  }

  void _levelChanged() {
    if (!mounted) return;
    setState(() {});
    _askPlacement();
  }

  /// Each part on its own: a seat that may not read one of them still gets
  /// the others, and the sheet fills in as they arrive.
  void _load() {
    final api = widget.api;
    void into<T>(Future<T> read, void Function(T) set, [void Function(String why)? failed]) {
      read
          .then((v) {
            if (mounted) setState(() => set(v));
          })
          .catchError((Object e) {
            if (mounted && failed != null) setState(() => failed('$e'));
          });
    }

    into(api.departments(), (d) => _department = d.where((x) => x.id == _a.departmentId).firstOrNull?.name);
    into(api.orgChart(), (c) => _chart = c);
    if (_a.budgetUsd <= 0 || _a.budgetSpentUsd == null) into(api.agentCost(_a.id), (v) => _cost = v);
    if (!_sees) return;
    into(
      api.agentConfig(_a.id),
      (c) {
        _config = c;
        _configRead = true;
      },
      (why) {
        _configFailed = why;
        _configRead = true;
      },
    );
    into(api.agentSystems(_a.id), (s) => _systems = s);
    _readLogins();
    into(api.wallet(_a.id), (w) => _wallet = w);
    into(api.mailbox(_a.id), (m) => _mailbox = m);
    into(api.notices(_a.id), (n) => _notices = n);
    into(api.agentHeartbeats(_a.id), (h) => _beats = h, (why) => _beatsFailed = why);
    into(api.guardrails(), (r) => _rules = r, (why) => _rulesFailed = why);
    _askPlacement();
  }

  Future<void> _readLogins() async {
    if (!AgentAccess.canLogins(widget.me.role, _a.access)) return;
    try {
      final l = await widget.api.logins(_a.id);
      if (mounted) setState(() => _logins = l);
    } on Exception catch (_) {
      // An instance from before them: no section.
    }
    try {
      final s = await widget.api.sessions(_a.id);
      if (mounted) setState(() => _sessions = s);
    } on Exception catch (_) {
      // Likewise.
    }
  }

  Future<void> _enterLogin([AgentLogin? of]) async {
    final stored = await showLoginDialog(
      context,
      api: widget.api,
      agentId: _a.id,
      name: _a.displayName,
      site: of?.site ?? '',
      user: of?.username ?? '',
    );
    if (stored) await _readLogins();
  }

  Future<void> _removeLogin(String site) async {
    try {
      await widget.api.deleteLogin(_a.id, site);
    } on ApiException catch (e) {
      if (mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(e.message)));
    }
    await _readLogins();
  }

  Future<void> _readMailbox() async {
    try {
      final m = await widget.api.mailbox(_a.id);
      if (mounted) setState(() => _mailbox = m);
    } on Exception catch (_) {
      // What was read before stays.
    }
  }

  Future<void> _giveMailbox() async {
    final given = await showMailboxDialog(
      context,
      api: widget.api,
      agentId: _a.id,
      name: _a.displayName,
      domain: _mailbox?.domain ?? '',
    );
    if (given) await _readMailbox();
  }

  Future<void> _changeMailbox(Future<void> Function() change) async {
    try {
      await change();
    } on ApiException catch (e) {
      if (mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(e.message)));
    }
    await _readMailbox();
  }

  Future<void> _readWallet() async {
    try {
      final w = await widget.api.wallet(_a.id);
      if (mounted) setState(() => _wallet = w);
    } on Exception catch (_) {
      // What was read before stays.
    }
  }

  Future<void> _enterWallet() async {
    final stored = await showWalletDialog(
      context,
      api: widget.api,
      agentId: _a.id,
      name: _a.displayName,
      wallet: _wallet?.wallet,
    );
    if (stored) await _readWallet();
  }

  Future<void> _removeWallet() async {
    try {
      await widget.api.deleteWallet(_a.id);
    } on ApiException catch (e) {
      if (mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(e.message)));
    }
    await _readWallet();
  }

  Future<void> _signOut(String site) async {
    try {
      await widget.api.deleteSession(_a.id, site);
    } on ApiException catch (e) {
      if (mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(e.message)));
    }
    await _readLogins();
  }

  /// Where the agent runs is said on the technical level only, and asked
  /// for only there.
  void _askPlacement() {
    if (_placementAsked || !_sees || LevelPref.level.value != Level.tech) return;
    _placementAsked = true;
    widget.api
        .agentPlacement(_a.id)
        .then((p) {
          if (mounted) setState(() => _placement = p);
        })
        .catchError((Object _) {});
  }

  /// The bird, and the way to another one (#888). What is being chosen is
  /// drawn at once and stored on "save".
  List<Widget> _bird(BuildContext context) {
    final look = _look;
    if (look == null) {
      final face = Face(slug: _a.slug, state: widget.faceState, size: 104);
      if (!_may) return [Center(child: face)];
      void open() => setState(() {
        _look = birdLooks.value[_a.slug] ?? const BirdLook();
        _lookError = null;
      });
      return [
        Center(
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              GestureDetector(onTap: open, child: face),
              Positioned(
                right: -14,
                bottom: -8,
                child: IconButton(
                  key: const ValueKey('bird-change'),
                  tooltip: context.t('bird.change'),
                  onPressed: open,
                  icon: Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(color: context.colors.surface2, shape: BoxShape.circle),
                    child: Icon(AppIcons.edit.of(context), size: 16, color: context.colors.textSecondary),
                  ),
                ),
              ),
            ],
          ),
        ),
      ];
    }
    return [
      BirdStage(
        slug: _a.slug,
        look: look,
        size: 104,
        child: Column(
          children: [
            BirdEditor(slug: _a.slug, look: look, onChanged: (l) => setState(() => _look = l)),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              children: [
                TextButton(
                  key: const ValueKey('bird-shuffle'),
                  onPressed: () => setState(() => _look = BirdLook.random(look.resolved(_a.slug))),
                  child: Text(context.t('bird.shuffle')),
                ),
                TextButton(
                  key: const ValueKey('bird-reset'),
                  onPressed: look.isEmpty ? null : () => setState(() => _look = const BirdLook()),
                  child: Text(context.t('bird.reset')),
                ),
              ],
            ),
            if (_lookError != null) SheetError(_lookError!),
            SheetButtons(
              save: context.t('team.profil.speichern'),
              onSave: _saving ? null : () => _saveLook(look),
              onCancel: _saving ? null : () => setState(() => _look = null),
            ),
          ],
        ),
      ),
    ];
  }

  Future<void> _saveLook(BirdLook look) async {
    setState(() {
      _saving = true;
      _lookError = null;
    });
    try {
      final kept = await widget.api.setLook(_a.id, look);
      if (!mounted) return;
      if (!kept) return setState(() => _lookError = context.t('bird.oldServer'));
      setState(() => _look = null);
      await widget.onChanged();
    } on ApiException catch (e) {
      if (mounted) setState(() => _lookError = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _edit(_Editing what, [String start = '', String title = '', int? way]) {
    setState(() {
      _editing = what;
      _text.text = start;
      _title.text = title;
      _way = way;
      _reading = null;
      _saveError = null;
      _removing = null;
    });
  }

  /// Saves [changed] over the files as read: the whole set goes back, so no
  /// file is dropped by a change to another.
  Future<void> _save(Map<String, String> changed) async {
    final config = _config;
    if (config == null || _saving) return;
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      final saved = await widget.api.saveAgentConfig(_a.id, {...config.files, ...changed});
      if (!mounted) return;
      setState(() {
        _config = saved;
        _editing = null;
        _removing = null;
      });
      // The schedule and the access are read off the files.
      widget.api.agentHeartbeats(_a.id).then((h) {
        if (mounted) setState(() => _beats = h);
      }).ignore();
    } on ApiException catch (e) {
      if (mounted) setState(() => _saveError = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _act(String action) async {
    if (_acting != null) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _acting = action);
    try {
      await widget.api.agentAction(_a.id, action);
      await widget.onChanged();
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _acting = null);
    }
  }

  String _stateWord(BuildContext context) {
    if (!_a.hired) return context.t('dashboard.draftBadge');
    if (_a.killed) return context.t('status.killed');
    if (_a.wakeTrouble) return context.t('status.wakeFailed');
    final key = 'status.${_a.status}';
    final word = context.t(key);
    return word == key ? _a.status : word;
  }

  String _schedule(BuildContext context, Heartbeat hb) {
    final every = hb.everySeconds;
    if (every != null && every > 0) {
      return context.t('agent.heartbeat.schedule_interval', args: {'delta': fmtDelta(Duration(seconds: every))});
    }
    final next = hb.nextRun;
    final time = next == null ? (hb.dailyAt ?? '') : DateFormat.Hm(Strings.of(context).language).format(next);
    return context.t('agent.heartbeat.schedule_daily', args: {'time': time});
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final level = LevelPref.level.value;
    final name = _a.displayName;
    // A column, not a lazy list: the sheet is short, and a section that
    // grows or shrinks while it is edited must not move what is on screen.
    return SingleChildScrollView(
      padding: sheetPadding(context, top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Who this is: the bird large, the name, the state in words.
          ..._bird(context),
          const SizedBox(height: 10),
          Text(name, textAlign: TextAlign.center, style: context.type.headlineSmall),
          const SizedBox(height: 4),
          Text(
            _stateWord(context),
            textAlign: TextAlign.center,
            style: context.type.bodyMedium?.copyWith(color: _a.killed ? c.textDanger : c.textSecondary),
          ),
          if (widget.currentTask != null && widget.currentTask!.isNotEmpty && _sees) ...[
            const SizedBox(height: 10),
            Center(
              child: Material(
                color: c.fill,
                shape: const StadiumBorder(),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: const ValueKey('profile-task'),
                  onTap: widget.onTasks,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 36),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 6, 10, 6),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              widget.currentTask!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: context.type.labelMedium,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(AppIcons.chevron.of(context), size: 14, color: c.textMuted),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 16),
          _data(context, level),
          if (!_sees)
            SheetCard(
              title: context.t('access.metaTitle'),
              children: [Text(context.t('access.metaLead'), style: context.type.bodyMedium)],
            )
          else if (!_configRead)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(context.t('common.loading'), style: context.type.bodySmall),
            )
          else ...[
            _brief(context),
            _ways(context, name),
            _access(context, level, name),
            if (_mayLogins) _loginList(context, name),
            if (_notices case final n?)
              NoticesCard(
                api: widget.api,
                agentId: _a.id,
                name: name,
                value: n,
                onChanged: (v) => setState(() => _notices = v),
              ),
            if (_mailbox case final m?) _mailCard(context, name, m),
            if (_wallet case final w? when w.shown) _walletCard(context, name, w),
            _regular(context, name),
            if (widget.onOpen case final open?)
              SheetCard(
                title: context.t('place.knows', args: {'name': name}),
                children: [
                  SheetRows([
                    for (final (memory, label) in [
                      (true, context.t('agent.tabs.memory')),
                      (false, context.t('agent.tabs.toolsSkills')),
                    ])
                      SheetLine(
                        key: ValueKey(memory ? 'profile-memory' : 'profile-tools'),
                        title: label,
                        onTap: () => open(memory: memory),
                        trailing: Icon(AppIcons.chevron.of(context), size: 14, color: c.textMuted),
                      ),
                  ]),
                ],
              ),
            if (_saveError != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 10, 4, 0),
                child: Text(_saveError!, style: context.type.bodyMedium?.copyWith(color: c.textDanger)),
              ),
            if (_a.independence != null)
              IndependenceCard(api: widget.api, agent: _a, may: _may, onChanged: widget.onChanged),
            _rulesCard(context, name),
            if ((_config?.version ?? 0) > 0)
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
                child: Text(
                  context.t('team.profil.stand', args: {'v': _config!.version}),
                  style: context.type.bodySmall,
                ),
              ),
          ],
          _actions(context),
        ],
      ),
    );
  }

  /// Role, who answers for it, where it runs, what it thinks with, what it
  /// cost.
  Widget _data(BuildContext context, Level level) {
    final c = context.colors;
    final rows = <(String, Widget)>[];
    Widget word(String s) => Text(
      s,
      textAlign: TextAlign.end,
      style: context.type.bodyMedium?.copyWith(color: c.textPrimary),
    );

    final role = <String>{
      if (_a.jobTitle.isNotEmpty) _a.jobTitle,
      if ((_department ?? '').isNotEmpty) _department!,
    }.join(', ');
    if (role.isNotEmpty) rows.add((context.t('hire.role'), word(role)));
    // Who answers for it; nobody is said once the chart is there.
    final chart = _chart;
    if (chart != null && !widget.me.personal) {
      final owner = chart.humans.where((h) => h.id == _a.ownerId).firstOrNull;
      if (owner != null || _a.ownerId == null) {
        rows.add((
          context.t('team.profil.zustaendig'),
          word(
            owner == null
                ? context.t('team.profil.niemand')
                : (owner.displayName.isNotEmpty ? owner.displayName : owner.email),
          ),
        ));
      }
    }
    final placement = _placement;
    final away = host;
    if (away != null || (level == Level.tech && _sees)) {
      // Somebody's computer is said on every level: whether the agent
      // answers depends on it.
      rows.add((
        away == null && placement != null && !placement.live
            ? context.t('team.profil.liefAuf')
            : context.t('team.profil.laeuftAuf'),
        RunsOn(
          api: widget.api,
          agentId: _a.id,
          name: _a.displayName,
          mayMove: _may,
          host: away,
          runner: placement?.runner ?? '',
          onChanged: askHost,
        ),
      ));
    } else if (level == Level.tech && placement != null) {
      rows.add((
        placement.live ? context.t('team.profil.laeuftAuf') : context.t('team.profil.liefAuf'),
        word(placement.runner),
      ));
    }
    if (level.atLeast(Level.standard)) {
      final model = _a.model.isNotEmpty ? _a.model : context.t('team.profil.modellStandard');
      rows.add((
        context.t('team.profil.modell'),
        word(level == Level.tech && _a.runtime.isNotEmpty ? '${_a.runtime} · $model' : model),
      ));
    }
    final lang = Strings.of(context).language;
    final spent = _a.budgetSpentUsd;
    if (_a.budgetUsd > 0 && spent != null) {
      final share = (spent / _a.budgetUsd * 100).round().clamp(0, 100);
      rows.add((
        _a.budgetPeriod == 'month' ? context.t('team.profil.monat') : context.t('team.profil.budget'),
        // The sum above its meter: in a narrow column the two beside each
        // other broke the sum over two lines.
        Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              context.t('team.profil.von', args: {'spent': fmtUsd(spent, lang), 'cap': fmtUsd(_a.budgetUsd, lang)}),
              textAlign: TextAlign.end,
              style: context.type.bodyMedium?.copyWith(
                color: c.textPrimary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 6),
            Semantics(
              label: context.t('team.profil.anteil', args: {'n': share}),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(99),
                child: SizedBox(
                  width: 96,
                  height: 6,
                  child: LinearProgressIndicator(
                    value: share / 100,
                    backgroundColor: c.fill2,
                    valueColor: AlwaysStoppedAnimation(c.textPrimary),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 2),
          ],
        ),
      ));
    } else if (_cost != null) {
      rows.add((context.t('team.profil.bisher'), word(fmtUsd(_cost!, lang))));
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
      decoration: BoxDecoration(color: c.surface2, borderRadius: BorderRadius.circular(18)),
      child: Column(
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) Divider(height: 0.6, color: c.hairline),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 11),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(rows[i].$1, style: context.type.bodyMedium),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Align(alignment: AlignmentDirectional.centerEnd, child: rows[i].$2),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buttons(BuildContext context, {required bool ready, required VoidCallback onSave}) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        FilledButton(
          key: const ValueKey('profile-save'),
          style: FilledButton.styleFrom(
            minimumSize: const Size(44, 44),
            padding: const EdgeInsets.symmetric(horizontal: 20),
          ),
          onPressed: ready && !_saving ? onSave : null,
          child: Text(context.t('team.profil.speichern')),
        ),
        OutlinedButton(
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(44, 44),
            padding: const EdgeInsets.symmetric(horizontal: 20),
          ),
          onPressed: _saving ? null : () => setState(() => _editing = null),
          child: Text(context.t('team.abbrechen')),
        ),
      ],
    ),
  );

  InputDecoration _field(BuildContext context, String hint) => InputDecoration(
    hintText: hint,
    isDense: true,
    hintStyle: context.type.bodyMedium?.copyWith(color: context.colors.textMuted),
    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
  );

  /// Removing asks once, in the row itself.
  Widget _remove(BuildContext context, String key, VoidCallback run) => _removing == key
      ? SheetLink(
          label: context.t('team.profil.wirklich'),
          danger: true,
          onTap: _saving
              ? null
              : () {
                  setState(() => _removing = null);
                  run();
                },
        )
      : SheetIcon(
          icon: AppIcons.delete,
          label: context.t('conversation.remove'),
          onTap: () => setState(() => _removing = key),
        );

  /// In place of what could not be read.
  Widget _unread(BuildContext context, String why) => SheetHint(context.t('mobile.fehler', args: {'error': why}));

  Widget _brief(BuildContext context) {
    final c = context.colors;
    final soul = _config?.file('SOUL.md') ?? '';
    final editing = _editing == _Editing.brief;
    final small = context.type.bodyMedium!.copyWith(color: c.textPrimary);
    return SheetCard(
      title: context.t('team.profil.auftrag'),
      action: _may && !editing && _config != null
          ? SheetIcon(
              key: const ValueKey('brief-change'),
              icon: AppIcons.edit,
              label: context.t('team.profil.aendern'),
              onTap: () => _edit(_Editing.brief, soul),
            )
          : null,
      children: [
        if (editing) ...[
          Semantics(
            label: context.t('team.profil.auftrag'),
            child: TextField(
              key: const ValueKey('brief-field'),
              controller: _text,
              autofocus: true,
              minLines: 6,
              maxLines: 18,
              textCapitalization: TextCapitalization.sentences,
              style: small,
              decoration: _field(context, context.t('team.profil.auftrag')),
            ),
          ),
          _buttons(context, ready: _text.text != soul, onSave: () => _save({'SOUL.md': _text.text})),
        ] else if (soul.trim().isNotEmpty) ...[
          SheetClamp(
            clamp: !_whole && soul.length > 420,
            child: SelectionArea(
              child: ChatText(flowed(_withoutTitle(soul)), color: c.textPrimary, style: small),
            ),
          ),
          if (soul.length > 420)
            SheetLink(
              label: _whole ? context.t('team.profil.weniger') : context.t('team.profil.mehr'),
              quiet: true,
              onTap: () => setState(() => _whole = !_whole),
            ),
        ] else if (_configFailed case final why?)
          _unread(context, why)
        else
          SheetHint(context.t('team.profil.auftragLeer')),
      ],
    );
  }

  /// A way of working in two fields, a new one or one that is there.
  Widget _wayFields(BuildContext context, String name, {required bool changed, required VoidCallback onSave}) {
    final small = context.type.bodyMedium!.copyWith(color: context.colors.textPrimary);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          key: const ValueKey('way-title'),
          controller: _title,
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
          textInputAction: TextInputAction.next,
          style: small,
          decoration: _field(context, context.t('team.profil.wegTitel')),
        ),
        const SizedBox(height: 8),
        TextField(
          key: const ValueKey('way-text'),
          controller: _text,
          minLines: 4,
          maxLines: 12,
          textCapitalization: TextCapitalization.sentences,
          style: small,
          decoration: _field(context, context.t('team.profil.wegText', args: {'name': name})),
        ),
        _buttons(
          context,
          ready: changed && _title.text.trim().isNotEmpty && _text.text.trim().isNotEmpty,
          onSave: onSave,
        ),
      ],
    );
  }

  Widget _ways(BuildContext context, String name) {
    final c = context.colors;
    final playbooks = _config?.file('PLAYBOOKS.md') ?? '';
    final ways = waysOfWorking(playbooks);
    final editing = _editing == _Editing.way;
    final small = context.type.bodyMedium!.copyWith(color: c.textPrimary);
    return SheetCard(
      title: context.t('team.profil.arbeitsweisen'),
      action: _may && !editing && _config != null
          ? SheetLink(
              key: const ValueKey('way-add'),
              label: context.t('conversation.add'),
              onTap: () => _edit(_Editing.way),
            )
          : null,
      children: [
        if (ways.isNotEmpty)
          SheetRows([
            for (final w in ways)
              if (editing && _way == w.from)
                SheetLine(
                  title: w.title,
                  below: _wayFields(
                    context,
                    name,
                    changed: _title.text.trim() != w.title || _text.text.trim() != sectionText(playbooks, w),
                    onSave: () => _save({'PLAYBOOKS.md': withChangedSection(playbooks, w, _title.text, _text.text)}),
                  ),
                )
              else
                SheetLine(
                  key: ValueKey('way:${w.from}'),
                  title: w.title,
                  // The name unfolds what it says.
                  onTap: () => setState(() => _reading = _reading == w.from ? null : w.from),
                  trailing: _may
                      ? Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SheetIcon(
                              key: ValueKey('way-change:${w.from}'),
                              icon: AppIcons.edit,
                              label: context.t('team.profil.aendern'),
                              onTap: () => _edit(_Editing.way, sectionText(playbooks, w), w.title, w.from),
                            ),
                            _remove(
                              context,
                              'way:${w.from}',
                              () => _save({'PLAYBOOKS.md': withoutSection(playbooks, w)}),
                            ),
                          ],
                        )
                      : null,
                  below: _reading == w.from
                      ? Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: SelectionArea(
                            child: ChatText(flowed(sectionText(playbooks, w)), color: c.textPrimary, style: small),
                          ),
                        )
                      : null,
                ),
          ])
        else if (playbooks.trim().isNotEmpty)
          // A file without sections is shown as it is written.
          SheetClamp(
            clamp: playbooks.length > 420,
            child: ChatText(flowed(_withoutTitle(playbooks)), color: c.textPrimary, style: small),
          )
        else if (_configFailed case final why?)
          _unread(context, why)
        else if (!editing)
          SheetHint(context.t('team.profil.arbeitsweisenLeer')),
        if (editing && _way == null) ...[
          const SizedBox(height: 6),
          _wayFields(
            context,
            name,
            changed: true,
            onSave: () => _save({'PLAYBOOKS.md': withSection(playbooks, _title.text, _text.text)}),
          ),
        ],
      ],
    );
  }

  Widget _access(BuildContext context, Level level, String name) {
    final c = context.colors;
    final systems = _systems;
    // Where the list of systems is not readable, the file's own lines say
    // which ones are named.
    final named = systems != null
        ? [
            for (final s in systems)
              if (s.access) s,
          ]
        : [
            for (final m in RegExp(
              r'^\s*-?\s*system:\s*([^\s,]+)',
              multiLine: true,
            ).allMatches(_config?.file('ACCESS.md') ?? ''))
              AgentSystem(name: m[1]!, label: '', access: true),
          ];
    return SheetCard(
      title: context.t('team.profil.zugaenge'),
      children: [
        if (named.isNotEmpty)
          SheetRows([
            for (final s in named)
              SheetLine(
                title: s.label.isNotEmpty ? s.label : s.name,
                // The system's own name is a technical detail.
                mono: level == Level.tech && s.label.isNotEmpty && s.label != s.name ? s.name : null,
                trailing: level.atLeast(Level.standard) && s.scopes.isNotEmpty
                    ? ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 150),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                          decoration: BoxDecoration(color: c.fill, borderRadius: BorderRadius.circular(99)),
                          child: Text(
                            s.scopes.join(', '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.type.labelSmall?.copyWith(color: c.textPrimary),
                          ),
                        ),
                      )
                    : null,
              ),
          ])
        else if (_configFailed case final why? when systems == null)
          _unread(context, why)
        else
          SheetHint(context.t('team.profil.zugaengeLeer', args: {'name': name})),
        const SizedBox(height: 6),
        SheetHint(context.t('team.profil.zugaengeHinweis', args: {'name': name})),
      ],
    );
  }

  Widget _loginList(BuildContext context, String name) {
    final list = _logins ?? const <AgentLogin>[];
    return SheetCard(
      title: context.t('logins.title'),
      action: SheetIcon(
        key: const ValueKey('login-add'),
        icon: AppIcons.add,
        label: context.t('conversation.add'),
        onTap: _enterLogin,
      ),
      children: [
        if (list.isNotEmpty) ...[
          SheetRows([
            for (final l in list)
              SheetLine(
                key: ValueKey('login:${l.site}'),
                title: l.site,
                small: [
                  l.username,
                  if (l.code) context.t('logins.withCode'),
                  if (l.own) context.t('logins.own', args: {'name': name}),
                ].where((s) => s.isNotEmpty).join(' · '),
                onTap: () => _enterLogin(l),
                trailing: _remove(context, 'login:${l.site}', () => _removeLogin(l.site)),
              ),
          ]),
          const SizedBox(height: 6),
        ],
        SheetHint(
          list.isEmpty
              ? context.t('logins.empty', args: {'name': name})
              : context.t('logins.hint', args: {'name': name}),
        ),
        if (_sessions.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(
            context.t('logins.signedIn'),
            style: context.type.bodyMedium?.copyWith(fontWeight: FontWeight.w600, color: context.colors.textPrimary),
          ),
          const SizedBox(height: 6),
          SheetRows([
            for (final s in _sessions)
              SheetLine(
                key: ValueKey('session:${s.site}'),
                title: s.site,
                small: [
                  if (s.since != null)
                    context.t(
                      'logins.since',
                      args: {'date': DateFormat.yMMMd(Strings.of(context).language).format(s.since!)},
                    ),
                  if (s.by.isNotEmpty) context.t('logins.byPerson', args: {'person': s.by}),
                ].join(' · '),
                trailing: _remove(context, 'session:${s.site}', () => _signOut(s.site)),
              ),
          ]),
          const SizedBox(height: 6),
          SheetHint(context.t('logins.signedInHint', args: {'name': name})),
        ],
      ],
    );
  }

  Widget _mailCard(BuildContext context, String name, AgentMailbox of) {
    final language = Strings.of(context).language;
    final m = of.mailbox;
    final seen = m?.seenAt;
    return SheetCard(
      title: context.t('mailbox.title'),
      action: of.mayChange && m == null
          ? SheetIcon(
              key: const ValueKey('mailbox-add'),
              icon: AppIcons.add,
              label: context.t('mailbox.set'),
              onTap: _giveMailbox,
            )
          : null,
      children: [
        if (m == null)
          SheetHint(context.t(of.mayChange ? 'mailbox.empty' : 'mailbox.emptyOther', args: {'name': name}))
        else ...[
          SheetRows([
            SheetLine(
              key: const ValueKey('mailbox'),
              title: m.address,
              small: m.error.isNotEmpty
                  ? context.t('mailbox.failed', args: {'reason': m.error})
                  : seen == null
                  ? null
                  : context.t('mailbox.seen', args: {'time': DateFormat.yMd(language).add_Hm().format(seen)}),
              trailing: of.mayChange
                  ? _remove(context, 'mailbox', () => _changeMailbox(() => widget.api.deleteMailbox(_a.id)))
                  : null,
            ),
          ]),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            key: ValueKey('mailbox-wake-${m.wake}'),
            initialValue: m.wake,
            isExpanded: true,
            decoration: InputDecoration(labelText: context.t('mailbox.wake')),
            items: [
              DropdownMenuItem(value: 'known', child: Text(context.t('mailbox.wakeKnown'))),
              DropdownMenuItem(value: 'all', child: Text(context.t('mailbox.wakeAll'))),
              DropdownMenuItem(value: 'off', child: Text(context.t('mailbox.wakeOff'))),
            ],
            onChanged: of.mayChange
                ? (v) => v == null ? null : _changeMailbox(() => widget.api.wakeByMail(_a.id, v))
                : null,
          ),
          if (m.automatic && of.mayChange) ...[const SizedBox(height: 8), SheetHint(context.t('mailbox.offHint'))],
        ],
      ],
    );
  }

  Widget _walletCard(BuildContext context, String name, AgentWallet of) {
    final language = Strings.of(context).language;
    final w = of.wallet;
    final shown = _allPurchases ? of.purchases : of.purchases.take(5);
    return SheetCard(
      title: context.t('wallet.title'),
      action: of.mayChange && of.provider.isNotEmpty && w == null
          ? SheetIcon(
              key: const ValueKey('wallet-add'),
              icon: AppIcons.add,
              label: context.t('wallet.set'),
              onTap: _enterWallet,
            )
          : null,
      children: [
        if (w == null)
          SheetHint(context.t(of.mayChange ? 'wallet.empty' : 'wallet.emptyOther', args: {'name': name}))
        else
          SheetRows([
            SheetLine(
              key: const ValueKey('wallet'),
              title: context.t(
                'wallet.used',
                args: {'used': money(of.used, w.currency, language), 'limit': money(w.perMonth, w.currency, language)},
              ),
              small: [
                context.t('wallet.upTo', args: {'amount': money(w.perPurchase, w.currency, language)}),
                context.t(w.ask ? 'wallet.asks' : 'wallet.asksNot'),
                w.merchants.isEmpty ? context.t('wallet.anywhere') : w.merchants.join(', '),
              ].join(' · '),
              onTap: of.mayChange ? _enterWallet : null,
              trailing: of.mayChange ? _remove(context, 'wallet', _removeWallet) : null,
            ),
          ]),
        if (of.trial && w != null) ...[const SizedBox(height: 6), SheetHint(context.t('wallet.trial'))],
        if (of.purchases.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(
            context.t('wallet.statement'),
            style: context.type.bodyMedium?.copyWith(fontWeight: FontWeight.w600, color: context.colors.textPrimary),
          ),
          const SizedBox(height: 6),
          SheetRows([
            for (final p in shown)
              SheetLine(
                key: ValueKey('purchase:${p.id}'),
                title: p.purpose,
                small: [
                  p.site,
                  if (p.at != null) DateFormat.yMMMd(language).format(p.at!),
                  context.t('wallet.status.${p.status}'),
                  if (p.last4.isNotEmpty) '…${p.last4}',
                ].join(' · '),
                trailing: Text(money(p.amount, p.currency, language), style: context.type.bodyMedium),
              ),
          ]),
          if (shown.length < of.purchases.length)
            SheetLink(label: context.t('wallet.all'), onTap: () => setState(() => _allPurchases = true)),
        ],
      ],
    );
  }

  Widget _regular(BuildContext context, String name) {
    final beats = _beats;
    // Without the schedule's status, the file's entries by their line.
    final lines = beats == null
        ? [
            for (final l in (_config?.file('HEARTBEAT.md') ?? '').split('\n'))
              if (l.trimLeft().startsWith('- ')) l.trimLeft().substring(2).trim(),
          ]
        : const <String>[];
    return SheetCard(
      title: context.t('team.profil.regelmaessig'),
      children: [
        if (beats != null && beats.isNotEmpty)
          SheetRows([
            for (final hb in beats)
              SheetLine(
                title: hb.name,
                small: [
                  _schedule(context, hb),
                  if (hb.source == 'system') context.t('team.profil.vonCovey'),
                ].join(' · '),
              ),
          ])
        else if (lines.isNotEmpty)
          SheetRows([for (final l in lines) SheetLine(title: l)])
        else if (_beatsFailed ?? _configFailed case final why? when beats == null && _config == null)
          _unread(context, why)
        else
          SheetHint(context.t('team.profil.regelmaessigLeer', args: {'name': name})),
      ],
    );
  }

  Widget _rulesCard(BuildContext context, String name) {
    final c = context.colors;
    final holds = [
      for (final r in _rules ?? const <Guardrail>[])
        if (r.appliesTo(_a.id)) r,
    ];
    final asks = [
      for (final r in holds)
        if (r.ruleType == 'require_approval') r.pattern,
    ];
    final blocked = [
      for (final r in holds)
        if (r.ruleType.startsWith('deny')) r.pattern,
    ];
    Widget row(String term, Color tone, String text) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 104,
            child: Text(term, style: context.type.labelMedium?.copyWith(color: tone)),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text, style: context.type.bodySmall?.copyWith(color: c.textSecondary)),
          ),
        ],
      ),
    );
    if (_rules == null) {
      return SheetCard(
        title: context.t('team.profil.darf', args: {'name': name}),
        children: [if (_rulesFailed case final why?) _unread(context, why) else SheetHint(context.t('common.loading'))],
      );
    }
    return SheetCard(
      title: context.t('team.profil.darf', args: {'name': name}),
      children: [
        row(context.t('team.profil.darfAllein'), c.textSuccess, context.t('team.profil.darfAlleinText')),
        row(
          context.t('team.profil.fragtVorher'),
          c.textWait,
          asks.isNotEmpty ? asks.join(', ') : context.t('team.profil.fragtNichts'),
        ),
        row(
          context.t('team.profil.gesperrt'),
          c.textDanger,
          blocked.isNotEmpty ? blocked.join(', ') : context.t('team.profil.gesperrtNichts'),
        ),
      ],
    );
  }

  /// Wake, stop and resume — as far as this seat may, on every level.
  Widget _actions(BuildContext context) {
    final c = context.colors;
    // A draft has no first day: it is neither woken nor stopped.
    if (!_a.hired) return const SizedBox.shrink();
    final role = widget.me.role;
    final wake = AgentAccess.canManage(role, _a.access);
    final kill = AgentAccess.canKill(role, _a.access);
    if (!wake && !kill) return const SizedBox.shrink();
    final busy = _acting != null;
    ButtonStyle style({Color? fg}) => OutlinedButton.styleFrom(minimumSize: const Size(44, 46), foregroundColor: fg);
    return Padding(
      padding: const EdgeInsets.only(top: 18),
      child: Row(
        children: [
          if (wake)
            Expanded(
              child: OutlinedButton(
                key: const ValueKey('agent-wake'),
                style: style(),
                onPressed: busy ? null : () => _act('wake'),
                child: Text(context.t('agent.wake')),
              ),
            ),
          if (wake && kill) const SizedBox(width: 8),
          if (kill)
            Expanded(
              child: _a.killed
                  ? OutlinedButton(
                      key: const ValueKey('agent-resume'),
                      style: style(),
                      onPressed: busy ? null : () => _act('resume'),
                      child: Text(context.t('agent.resume')),
                    )
                  : OutlinedButton(
                      key: const ValueKey('agent-stop'),
                      style: style(fg: c.textDanger),
                      onPressed: busy ? null : () => _act('kill'),
                      child: Text(context.t('agent.stop')),
                    ),
            ),
        ],
      ),
    );
  }
}
