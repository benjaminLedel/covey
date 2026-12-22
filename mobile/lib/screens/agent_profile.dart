import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../api.dart';
import '../chat_text.dart';
import '../face.dart';
import '../format.dart';
import '../i18n.dart';
import '../icons.dart';
import '../level.dart';
import '../models.dart';
import '../theme.dart';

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

  /// The agent was woken, stopped or resumed: read it again.
  final Future<void> Function() onChanged;

  @override
  State<AgentProfile> createState() => _AgentProfileState();
}

enum _Editing { brief, way }

class _AgentProfileState extends State<AgentProfile> {
  AgentConfig? _config;
  bool _configRead = false;
  List<AgentSystem>? _systems;
  List<Heartbeat>? _beats;
  List<Guardrail>? _rules;
  String? _department;
  OrgChart? _chart;
  ({String runner, bool live})? _placement;
  bool _placementAsked = false;
  double? _cost;

  /// One thing is edited at a time: which, and what is typed into it.
  _Editing? _editing;
  final _text = TextEditingController();
  final _title = TextEditingController();
  bool _saving = false;
  String? _saveError;

  /// The row that asked "really remove?".
  String? _removing;
  bool _whole = false;
  String? _acting;

  AgentDetail get _a => widget.agent;
  bool get _sees => AgentAccess.atLeast(_a.access, 'view');
  bool get _may => AgentAccess.canManage(widget.me.role, _a.access);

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
    void into<T>(Future<T> read, void Function(T) set) {
      read
          .then((v) {
            if (mounted) setState(() => set(v));
          })
          .catchError((Object _) {});
    }

    into(api.departments(), (d) => _department = d.where((x) => x.id == _a.departmentId).firstOrNull?.name);
    into(api.orgChart(), (c) => _chart = c);
    if (_a.budgetUsd <= 0 || _a.budgetSpentUsd == null) into(api.agentCost(_a.id), (v) => _cost = v);
    if (!_sees) return;
    api.agentConfig(_a.id).then<AgentConfig?>((c) => c).catchError((Object _) => null).then((c) {
      if (mounted) {
        setState(() {
          _config = c;
          _configRead = true;
        });
      }
    });
    into(api.agentSystems(_a.id), (s) => _systems = s);
    into(api.agentHeartbeats(_a.id), (h) => _beats = h);
    into(api.guardrails(), (r) => _rules = r);
    _askPlacement();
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

  void _edit(_Editing what, [String start = '']) {
    setState(() {
      _editing = what;
      _text.text = start;
      _title.clear();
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
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Who this is: the bird large, the name, the state in words.
          Center(
            child: Face(slug: _a.slug, state: widget.faceState, size: 104),
          ),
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
            _Card(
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
            _regular(context, name),
            if (_saveError != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 10, 4, 0),
                child: Text(_saveError!, style: context.type.bodyMedium?.copyWith(color: c.textDanger)),
              ),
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
    if (chart != null) {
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
    if (level == Level.tech && placement != null) {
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
      ? _Link(
          label: context.t('team.profil.wirklich'),
          danger: true,
          onTap: _saving
              ? null
              : () {
                  setState(() => _removing = null);
                  run();
                },
        )
      : _Link(label: context.t('conversation.remove'), onTap: () => setState(() => _removing = key));

  Widget _brief(BuildContext context) {
    final c = context.colors;
    final soul = _config?.file('SOUL.md') ?? '';
    final editing = _editing == _Editing.brief;
    final small = context.type.bodyMedium!.copyWith(color: c.textPrimary);
    return _Card(
      title: context.t('team.profil.auftrag'),
      action: _may && !editing
          ? _Link(
              key: const ValueKey('brief-change'),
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
          _Clamp(
            clamp: !_whole && soul.length > 420,
            child: SelectionArea(
              child: ChatText(flowed(_withoutTitle(soul)), color: c.textPrimary, style: small),
            ),
          ),
          if (soul.length > 420)
            _Link(
              label: _whole ? context.t('team.profil.weniger') : context.t('team.profil.mehr'),
              quiet: true,
              onTap: () => setState(() => _whole = !_whole),
            ),
        ] else
          _Hint(context.t('team.profil.auftragLeer')),
      ],
    );
  }

  Widget _ways(BuildContext context, String name) {
    final c = context.colors;
    final playbooks = _config?.file('PLAYBOOKS.md') ?? '';
    final ways = waysOfWorking(playbooks);
    final editing = _editing == _Editing.way;
    final small = context.type.bodyMedium!.copyWith(color: c.textPrimary);
    return _Card(
      title: context.t('team.profil.arbeitsweisen'),
      action: _may && !editing
          ? _Link(
              key: const ValueKey('way-add'),
              label: context.t('conversation.add'),
              onTap: () => _edit(_Editing.way),
            )
          : null,
      children: [
        if (ways.isNotEmpty)
          _Rows([
            for (final w in ways)
              _RowLine(
                title: w.title,
                trailing: _may
                    ? _remove(context, 'way:${w.from}', () => _save({'PLAYBOOKS.md': withoutSection(playbooks, w)}))
                    : null,
              ),
          ])
        else if (playbooks.trim().isNotEmpty)
          // A file without sections is shown as it is written.
          _Clamp(
            clamp: playbooks.length > 420,
            child: ChatText(flowed(_withoutTitle(playbooks)), color: c.textPrimary, style: small),
          )
        else if (!editing)
          _Hint(context.t('team.profil.arbeitsweisenLeer')),
        if (editing) ...[
          const SizedBox(height: 6),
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
            ready: _title.text.trim().isNotEmpty && _text.text.trim().isNotEmpty,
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
    return _Card(
      title: context.t('team.profil.zugaenge'),
      children: [
        if (named.isNotEmpty)
          _Rows([
            for (final s in named)
              _RowLine(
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
        else
          _Hint(context.t('team.profil.zugaengeLeer', args: {'name': name})),
        const SizedBox(height: 6),
        _Hint(context.t('team.profil.zugaengeHinweis', args: {'name': name})),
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
    return _Card(
      title: context.t('team.profil.regelmaessig'),
      children: [
        if (beats != null && beats.isNotEmpty)
          _Rows([
            for (final hb in beats)
              _RowLine(
                title: hb.name,
                small: [
                  _schedule(context, hb),
                  if (hb.source == 'system') context.t('team.profil.vonCovey'),
                ].join(' · '),
              ),
          ])
        else if (lines.isNotEmpty)
          _Rows([for (final l in lines) _RowLine(title: l)])
        else
          _Hint(context.t('team.profil.regelmaessigLeer', args: {'name': name})),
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
    return _Card(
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

/// One section of the sheet: a softly filled card, its title, and at most one
/// thing to do beside it.
class _Card extends StatelessWidget {
  const _Card({required this.title, required this.children, this.action});

  final String title;
  final Widget? action;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      container: true,
      label: title,
      child: Container(
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.fromLTRB(14, 4, 14, 14),
        decoration: BoxDecoration(color: c.surface2, borderRadius: BorderRadius.circular(18)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Row(
                children: [
                  Expanded(child: Text(title, style: context.type.titleSmall)),
                  ?action,
                ],
              ),
            ),
            ...children,
          ],
        ),
      ),
    );
  }
}

/// A thing to do, written in ink: 44 pt to tap, no fill of its own.
class _Link extends StatelessWidget {
  const _Link({super.key, required this.label, required this.onTap, this.danger = false, this.quiet = false});

  final String label;
  final VoidCallback? onTap;
  final bool danger;
  final bool quiet;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return TextButton(
      onPressed: onTap,
      style: TextButton.styleFrom(
        minimumSize: const Size(44, 44),
        // Flush with the card's edge on the side it stands at.
        padding: quiet ? EdgeInsets.zero : const EdgeInsets.only(left: 12),
        alignment: quiet ? AlignmentDirectional.centerStart : AlignmentDirectional.centerEnd,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        foregroundColor: danger
            ? c.textDanger
            : quiet
            ? c.textSecondary
            : c.textPrimary,
        textStyle: context.type.labelMedium?.copyWith(fontWeight: quiet ? FontWeight.w500 : FontWeight.w600),
      ),
      child: Text(label),
    );
  }
}

class _Hint extends StatelessWidget {
  const _Hint(this.text);

  final String text;

  @override
  Widget build(BuildContext context) =>
      Text(text, style: context.type.bodySmall?.copyWith(color: context.colors.textSecondary));
}

class _RowLine {
  const _RowLine({required this.title, this.small, this.mono, this.trailing});

  final String title;
  final String? small;
  final String? mono;
  final Widget? trailing;
}

/// The lines of one section, a hairline between them.
class _Rows extends StatelessWidget {
  const _Rows(this.rows);

  final List<_RowLine> rows;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      children: [
        for (var i = 0; i < rows.length; i++) ...[
          if (i > 0) Divider(height: 0.6, color: c.hairline),
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Row(
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(rows[i].title, style: context.type.bodyMedium?.copyWith(color: c.textPrimary)),
                        if (rows[i].small != null)
                          Text(rows[i].small!, style: context.type.bodySmall?.copyWith(color: c.textSecondary)),
                        if (rows[i].mono != null)
                          Text(
                            rows[i].mono!,
                            style: context.type.bodySmall?.copyWith(fontFamily: 'Menlo', fontSize: 12),
                          ),
                      ],
                    ),
                  ),
                ),
                if (rows[i].trailing != null) ...[const SizedBox(width: 8), rows[i].trailing!],
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// A long text cut to a few lines, fading out at the cut.
class _Clamp extends StatelessWidget {
  const _Clamp({required this.clamp, required this.child});

  final bool clamp;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!clamp) return child;
    return ShaderMask(
      shaderCallback: (rect) => const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Colors.black, Colors.black, Colors.transparent],
        stops: [0, 0.7, 1],
      ).createShader(rect),
      blendMode: BlendMode.dstIn,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 150),
        child: ClipRect(
          child: SingleChildScrollView(physics: const NeverScrollableScrollPhysics(), child: child),
        ),
      ),
    );
  }
}

/// A config file's text with its paragraphs flowing: a line break inside a
/// paragraph is how the file was wrapped by whoever wrote it, not a break the
/// reader should see at some other width. Headings, list items, quotes,
/// tables and fenced code keep their lines.
String flowed(String markdown) {
  final out = <String>[];
  var fenced = false;
  var open = false;
  final own = RegExp(r'^\s*(#{1,6}\s|[-*+]\s|\d+[.)]\s|>|\|)');
  for (final line in markdown.replaceAll('\r\n', '\n').split('\n')) {
    if (line.trimLeft().startsWith('```')) {
      fenced = !fenced;
      out.add(line);
      open = false;
      continue;
    }
    if (fenced || line.trim().isEmpty || own.hasMatch(line)) {
      out.add(line);
      // A list item may run on into the next line; a heading may not.
      open = !fenced && RegExp(r'^\s*([-*+]|\d+[.)])\s').hasMatch(line);
      continue;
    }
    if (open || (out.isNotEmpty && out.last.trim().isNotEmpty && !own.hasMatch(out.last) && !out.last.trimLeft().startsWith('```'))) {
      out[out.length - 1] = '${out.last.trimRight()} ${line.trim()}';
    } else {
      out.add(line);
    }
    open = true;
  }
  return out.join('\n');
}
