import 'package:flutter/material.dart';

import '../api.dart';
import '../face.dart';
import '../i18n.dart';
import '../icons.dart';
import '../level.dart';
import '../models.dart';
import '../setup.dart';
import '../theme.dart';
import 'agent_computer.dart';
import 'job_brief.dart';
import 'agent_parts.dart';
import 'agent_tools.dart';

/// Where the setup ended: with [agent], somebody was just given a task.
typedef SetupEnd = ({AgentDetail? agent});

/// The catalogue's words for the three levels, spelt out for
/// tool/sync_locales.dart.
List<(Level, String, String)> levelTexts(BuildContext context) => [
  (Level.simple, context.t('level.simple'), context.t('level.simpleText')),
  (Level.standard, context.t('level.standard'), context.t('level.standardText')),
  (Level.tech, context.t('level.tech'), context.t('level.techText')),
];

/// The one question of the first start (#873, the web's LevelScreen): how much
/// of an agent's work somebody wants to see. Asked once per device.
class LevelScreen extends StatelessWidget {
  const LevelScreen({super.key, required this.onChosen});

  final VoidCallback onChosen;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Flock(),
                const SizedBox(height: 28),
                Semantics(
                  header: true,
                  child: Text(
                    context.t('level.title'),
                    textAlign: TextAlign.center,
                    style: context.type.headlineMedium,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  context.t('level.hint'),
                  textAlign: TextAlign.center,
                  style: context.type.bodyMedium?.copyWith(color: context.colors.textSecondary),
                ),
                const SizedBox(height: 22),
                for (final (level, title, text) in levelTexts(context))
                  OptionCard(
                    key: ValueKey('first-level:${level.name}'),
                    title: title,
                    text: text,
                    onTap: () async {
                      await LevelPref.set(level);
                      onChosen();
                    },
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

/// The four birds of the web's first page, awake. For the eye only.
class Flock extends StatelessWidget {
  const Flock({super.key});

  @override
  Widget build(BuildContext context) => const ExcludeSemantics(
    child: FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        spacing: 10,
        children: [
          Face(slug: 'gruss-runa-3', size: 56),
          Face(slug: 'gruss-egon-6', size: 78, state: FaceState.thinking),
          Face(slug: 'gruss-ada-2', size: 92, state: FaceState.waiting),
          Face(slug: 'gruss-mira-6', size: 70),
        ],
      ),
    ),
  );
}

/// One answer to a question of the first start: the whole card is the control.
class OptionCard extends StatelessWidget {
  const OptionCard({super.key, required this.title, this.text = '', this.selected, this.bird, required this.onTap});

  final String title;
  final String text;

  /// Null where a tap is the answer itself and nothing stays chosen.
  final bool? selected;
  final Widget? bird;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final on = selected ?? false;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Opacity(
        opacity: onTap == null ? 0.5 : 1,
        child: Semantics(
          button: true,
          selected: selected,
          child: Material(
            color: on ? c.fill2 : c.surface2,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: BorderSide(color: on ? c.textPrimary : Colors.transparent, width: 1.5),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 60),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  child: Row(
                    children: [
                      if (bird != null) ...[ExcludeSemantics(child: bird), const SizedBox(width: 14)],
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(title, style: context.type.titleMedium),
                            if (text.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                // A long description opens with the choice.
                                child: Text(
                                  text.replaceAll('`', ''),
                                  maxLines: on ? null : 3,
                                  overflow: on ? null : TextOverflow.ellipsis,
                                  style: context.type.bodyMedium?.copyWith(color: c.textSecondary),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

enum _Step { you, model, org, agent, access, task }

/// The setup, one question a page (#873, the web's pages/Setup.tsx), in the
/// order the product needs the answers. Everything after the first page can be
/// skipped, and the way out is always in sight.
class SetupScreen extends StatefulWidget {
  const SetupScreen({
    super.key,
    required this.api,
    required this.me,
    required this.state,
    required this.onEnd,
    this.first = false,
  });

  final CoveyApi api;
  final Me me;
  final SetupState state;

  /// The first start on this device: it begins with the person. Otherwise at
  /// the first thing that is still open.
  final bool first;
  final ValueChanged<SetupEnd> onEnd;

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  /// The People department has a way into being of its own, so its template is
  /// not offered a second time.
  static const _people = 'people';

  late SetupState _state = widget.state;
  late _Step _step = widget.first
      ? _Step.you
      : !_state.engineDone
      ? _Step.model
      : !_state.orgDone
      ? _Step.org
      : !_state.peopleDone
      ? _Step.agent
      : _Step.you;

  bool _busy = false;
  String? _error;
  final _scroll = ScrollController();

  late final _name = TextEditingController(text: widget.me.displayName);
  Level _level = LevelPref.level.value;

  late String _engine = _state.engines.firstOrNull?.name ?? '';
  String _kind = '';
  final _value = TextEditingController();

  late final _orgName = TextEditingController(text: _state.orgName);
  late final _orgText = TextEditingController(text: _state.orgDescription);

  List<AgentTemplate> _templates = const [];

  /// [_own] for the described job (#906), [_people] or a template's id; null
  /// until somebody writes or picks.
  String? _pick;
  bool _onboard = true;
  static const _own = 'own';
  final _job = TextEditingController();
  final _look = BirdLook.random();

  /// The colleague this setup is about: made here, or there before.
  AgentDetail? _agent;
  bool _made = false;
  final _task = TextEditingController();

  List<TextEditingController> get _fields => [_name, _value, _orgName, _orgText, _job, _task];

  @override
  void initState() {
    super.initState();
    for (final f in _fields) {
      f.addListener(_changed);
    }
    if (_state.peopleId.isNotEmpty) {
      widget.api.agent(_state.peopleId).then((a) {
        if (mounted && _agent == null) setState(() => _agent = a);
      }, onError: (Object _) {});
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.api.templates(Strings.of(context).language).then((list) {
        if (mounted) setState(() => _templates = list.where((t) => t.bird != _people).toList());
      }, onError: (Object _) {});
    });
  }

  @override
  void dispose() {
    for (final f in _fields) {
      f.dispose();
    }
    _scroll.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _go(_Step step) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _step = step;
      _error = null;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  /// Does what the page is for and goes on. What the server refuses stays on
  /// the page, in its words.
  Future<void> _run(Future<void> Function() act, VoidCallback then) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await act();
      if (mounted) then();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refresh() async {
    final s = await widget.api.setupState();
    if (mounted) setState(() => _state = s);
  }

  /// The level is kept by whichever door somebody leaves: a way out that
  /// stored nothing would lead straight back here at the next start.
  Future<void> _leave({bool close = false}) async {
    await LevelPref.set(_level);
    if (!close) return widget.onEnd((agent: null));
    await _run(widget.api.closeSetup, () => widget.onEnd((agent: null)));
  }

  /// The People department works in covey itself, and without a colleague there
  /// is nobody to connect (#917).
  List<_Step> get _steps => [
    for (final s in _Step.values)
      if (s != _Step.access || _agent != null && _agent!.slug != _people) s,
  ];

  void _next() => _go(_steps[_steps.indexOf(_step) + 1]);

  EngineCredential? get _credential {
    final all = _state.engines.where((e) => e.name == _engine).firstOrNull?.credentials ?? const [];
    return all.where((c) => c.kind == _kind).firstOrNull ?? all.firstOrNull;
  }

  /// The colleague as described, under a name that fits the work.
  Future<AgentDetail> _describe(String language) async {
    final strings = Strings.of(context);
    final job = _job.text.trim();
    final n = await widget.api.rollName(language, work: job);
    final made = await widget.api.newAgent(
      name: n.name,
      slug: n.slug,
      look: _look,
      soul: briefOf(strings, n.name, job),
    );
    return made.agent;
  }

  Future<void> _start() async {
    final agent = _agent!;
    await _run(() async {
      // Hiring is a person's act, and the button says so.
      if (!agent.hired) await widget.api.hire(agent.id);
      final c = await widget.api.openDirect(MemberRef('agent', agent.id));
      await widget.api.postConversationMessage(c.id, _task.text.trim());
      await LevelPref.set(_level);
    }, () => widget.onEnd((agent: agent)));
  }

  @override
  Widget build(BuildContext context) {
    final t = Strings.of(context).t;
    final c = context.colors;
    final language = Strings.of(context).language;
    final agent = _agent;
    // One thing to do on each page, and a way past it where it can wait.
    final (String label, VoidCallback? act, VoidCallback? skip) = switch (_step) {
      _Step.you => (
        t('setup.next'),
        () => _run(() async {
          final name = _name.text.trim();
          if (name.isNotEmpty && name != widget.me.displayName) await widget.api.setMyName(name);
          await LevelPref.set(_level);
        }, () => _go(_Step.model)),
        null,
      ),
      _Step.model when _state.engineDone => (t('setup.next'), () => _go(_Step.org), null),
      _Step.model => (
        _busy ? t('setup.engine.checking') : t('setup.model.next'),
        _value.text.trim().isEmpty
            ? null
            : () => _run(() async {
                await widget.api.setupEngine(engine: _engine, kind: _credential?.kind ?? '', value: _value.text.trim());
                _value.clear();
                await _refresh();
              }, () => _go(_Step.org)),
        () => _go(_Step.org),
      ),
      _Step.org => (
        _busy ? t('setup.saving') : t('setup.org.next'),
        () => _run(() async {
          await widget.api.setupOrg(name: _orgName.text.trim(), description: _orgText.text.trim());
          await _refresh();
        }, () => _go(_Step.agent)),
        () => _go(_Step.agent),
      ),
      _Step.agent when agent != null && _pick == null => (t('setup.next'), _next, null),
      _Step.agent => (
        _busy ? t('setup.people.creating') : t('setup.agent.next'),
        _pick == null || _pick == _own && _job.text.trim().isEmpty
            ? null
            : () => _run(() async {
                final made = _pick == _people
                    ? await widget.api.setupPeople(language: language, onboard: _onboard)
                    : _pick == _own
                    ? await _describe(language)
                    : await widget.api.draftFrom(_templates.firstWhere((v) => v.id == _pick), language);
                _agent = made;
                _made = true;
                _pick = null;
                await _refresh();
              }, _next),
        _next,
      ),
      _Step.access => (t('setup.next'), _next, null),
      _Step.task when agent == null => (t('setup.finish'), _leave, null),
      _Step.task => (
        agent!.hired ? t('setup.task.go') : t('setup.task.hireGo'),
        _task.text.trim().isEmpty ? null : _start,
        _leave,
      ),
    };
    final steps = _steps;
    final at = steps.indexOf(_step);
    final position = t(
      'setup.step',
      args: {
        'n': at + 1,
        'total': steps.length,
        'name': switch (_step) {
          _Step.you => t('setup.steps.you'),
          _Step.model => t('setup.steps.model'),
          _Step.org => t('setup.steps.org'),
          _Step.agent => t('setup.steps.agent'),
          _Step.access => t('newAgent.stepAccess'),
          _Step.task => t('setup.steps.task'),
        },
      },
    );
    final quiet = TextButton.styleFrom(foregroundColor: c.textSecondary, minimumSize: const Size(44, 44));
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: Column(
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(at > 0 ? 6 : 20, 8, 8, 0),
                  child: Row(
                    children: [
                      if (at > 0)
                        IconButton(
                          key: const ValueKey('setup-back'),
                          tooltip: t('setup.back'),
                          onPressed: _busy ? null : () => _go(steps[at - 1]),
                          icon: RotatedBox(quarterTurns: 2, child: Icon(AppIcons.chevron.of(context), size: 18)),
                        ),
                      Expanded(
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: Semantics(
                            label: position,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              spacing: 6,
                              children: [
                                for (var i = 0; i < steps.length; i++)
                                  AnimatedContainer(
                                    duration: const Duration(milliseconds: 200),
                                    width: i == at ? 20 : 7,
                                    height: 7,
                                    decoration: BoxDecoration(
                                      color: i <= at ? c.textPrimary : c.fill2,
                                      borderRadius: BorderRadius.circular(9),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      TextButton(
                        key: const ValueKey('setup-later'),
                        style: quiet,
                        onPressed: _busy ? null : _leave,
                        child: Text(_state.done == 3 ? t('setup.finish') : t('setup.later')),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView(
                    key: ValueKey(_step),
                    controller: _scroll,
                    padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
                    children: [
                      ...switch (_step) {
                        _Step.you => _you(context),
                        _Step.model => _model(context),
                        _Step.org => _org(context),
                        _Step.agent => _colleague(context),
                        _Step.access => _access(context),
                        _Step.task => _firstTask(context),
                      },
                      if (_error != null) SheetError(_error!),
                      // End it as it stands: a step somebody does without
                      // should not keep the setup open for ever.
                      if (_state.open)
                        Padding(
                          padding: const EdgeInsets.only(top: 16),
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: TextButton(
                              key: const ValueKey('setup-close'),
                              style: quiet.copyWith(padding: const WidgetStatePropertyAll(EdgeInsets.zero)),
                              onPressed: _busy ? null : () => _leave(close: true),
                              child: Text(t('setup.close')),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      FilledButton(
                        key: const ValueKey('setup-next'),
                        style: FilledButton.styleFrom(minimumSize: const Size(96, 50)),
                        onPressed: _busy ? null : act,
                        child: Text(label, textAlign: TextAlign.center),
                      ),
                      if (skip != null)
                        TextButton(
                          key: const ValueKey('setup-skip'),
                          style: quiet,
                          onPressed: _busy ? null : skip,
                          child: Text(_step == _Step.task ? t('setup.task.skip') : t('setup.skip')),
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

  Widget _title(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Semantics(header: true, child: Text(text, style: context.type.headlineMedium)),
  );

  Widget _lead(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.only(bottom: 18),
    child: Text(text, style: context.type.bodyLarge?.copyWith(color: context.colors.textSecondary)),
  );

  Widget _small(BuildContext context, String text) =>
      Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: SheetHint(text));

  List<Widget> _you(BuildContext context) => [
    _title(context, context.t('setup.you.title')),
    const SizedBox(height: 12),
    TextField(
      key: const ValueKey('setup-name'),
      controller: _name,
      textCapitalization: TextCapitalization.words,
      autofillHints: const [AutofillHints.name],
      decoration: InputDecoration(labelText: context.t('setup.you.name')),
    ),
    const SizedBox(height: 26),
    Text(context.t('level.title'), style: context.type.titleMedium),
    const SizedBox(height: 10),
    for (final (level, title, text) in levelTexts(context))
      OptionCard(
        key: ValueKey('setup-level:${level.name}'),
        title: title,
        text: text,
        selected: _level == level,
        onTap: () => setState(() => _level = level),
      ),
    _small(context, context.t('setup.you.hint')),
  ];

  List<Widget> _model(BuildContext context) {
    final credential = _credential;
    final kinds = _state.engines.where((e) => e.name == _engine).firstOrNull?.credentials ?? const <EngineCredential>[];
    return [
      _title(context, context.t('setup.model.title')),
      _lead(context, context.t('setup.engine.hint')),
      if (_state.engineDone)
        Text(context.t('setup.engine.done'), style: context.type.bodyLarge)
      else ...[
        for (final e in _state.engines)
          OptionCard(
            key: ValueKey('engine:${e.name}'),
            title: e.label.isEmpty ? e.name : e.label,
            selected: e.name == _engine,
            onTap: () => setState(() {
              _engine = e.name;
              _kind = '';
            }),
          ),
        if (kinds.length > 1) ...[
          const SizedBox(height: 14),
          Text(context.t('setup.engine.kind'), style: context.type.titleMedium),
          const SizedBox(height: 10),
          for (final k in kinds)
            OptionCard(
              key: ValueKey('credential:${k.kind}'),
              title: k.label,
              selected: k == credential,
              onTap: () => setState(() => _kind = k.kind),
            ),
        ],
        const SizedBox(height: 14),
        // Never shown, never suggested, never learnt by the keyboard: it goes
        // to the server and is not kept here.
        TextField(
          key: const ValueKey('setup-value'),
          controller: _value,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(labelText: credential?.label ?? context.t('setup.engine.value')),
        ),
        _small(context, context.t('setup.engine.valueHint', args: {'key': credential?.secret ?? ''})),
      ],
    ];
  }

  List<Widget> _org(BuildContext context) => [
    _title(context, context.t('setup.org.title')),
    _lead(context, context.t('setup.org.hint')),
    TextField(
      key: const ValueKey('setup-org'),
      controller: _orgName,
      decoration: InputDecoration(labelText: context.t('setup.org.name')),
    ),
    const SizedBox(height: 12),
    TextField(
      key: const ValueKey('setup-org-text'),
      controller: _orgText,
      minLines: 5,
      maxLines: 12,
      textCapitalization: TextCapitalization.sentences,
      decoration: InputDecoration(
        labelText: context.t('setup.org.description'),
        hintText: context.t('setup.org.placeholder'),
        alignLabelWithHint: true,
      ),
    ),
  ];

  List<Widget> _colleague(BuildContext context) {
    final agent = _agent;
    // The grant the People department comes with is an administrator's.
    final mayPeople = widget.me.role == 'org_admin';
    final picked = _templates.where((v) => v.id == _pick).firstOrNull;
    FaceState awake(bool on) => on ? FaceState.working : FaceState.sleeping;
    return [
      _title(context, context.t('setup.agent.title')),
      _lead(context, context.t('setup.agent.lead')),
      if (_made && agent != null)
        _meet(context, agent.slug, context.t('setup.agent.meet', args: {'name': agent.displayName}), [
          if (agent.jobTitle.isNotEmpty) agent.jobTitle,
          context.t('setup.agent.draftNote'),
        ])
      else ...[
        JobBrief(
          controller: _job,
          on: _pick == _own || _pick == null && !_state.peopleDone,
          look: _look,
          onWrite: () => setState(() => _pick = _job.text.trim().isEmpty ? null : _own),
        ),
        if (_pick == _own) _small(context, context.t('setup.agent.draftNote')),
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 24, 2, 12),
          child: Text(context.t('newAgent.ready'), style: context.type.titleMedium),
        ),
        OptionCard(
          key: const ValueKey('pick:people'),
          title: context.t('setup.agent.people'),
          text: _state.peopleDone
              ? context.t('setup.agent.exists')
              : mayPeople
              ? context.t('setup.people.hint')
              : context.t('setup.agent.peopleAdmin'),
          selected: _state.peopleDone ? _pick == null : _pick == _people,
          bird: Face(slug: _people, size: 46, state: awake(_state.peopleDone || _pick == _people)),
          onTap: _state.peopleDone
              ? () => setState(() => _pick = null)
              : mayPeople
              ? () => setState(() => _pick = _people)
              : null,
        ),
        if (_pick == _people) ...[
          _meet(context, _people, context.t('setup.people.title'), [
            context.t('setup.people.lead'),
            if (!_state.llmAvailable) context.t('setup.people.noLLM'),
          ]),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: Text(context.t('setup.people.onboard'), style: context.type.bodyMedium),
            value: _onboard,
            onChanged: (v) => setState(() => _onboard = v),
          ),
        ],
        for (final v in _templates) ...[
          OptionCard(
            key: ValueKey('pick:${v.id}'),
            title: v.name,
            text: v.description,
            selected: _pick == v.id,
            bird: Face(slug: v.bird, size: 46, state: awake(_pick == v.id)),
            onTap: () => setState(() => _pick = v.id),
          ),
          if (v == picked) _meet(context, v.bird, v.name, [context.t('setup.agent.draftNote')]),
        ],
      ],
    ];
  }

  List<Widget> _access(BuildContext context) => [
    _title(context, context.t('newAgent.access', args: {'name': _agent!.displayName})),
    _lead(context, context.t('newAgent.accessLead')),
    SystemsPicker(api: widget.api, me: widget.me, agentId: _agent!.id),
    const SizedBox(height: 18),
    WherePicker(api: widget.api, agent: _agent!),
  ];

  List<Widget> _firstTask(BuildContext context) {
    final agent = _agent;
    if (agent == null) {
      return [_title(context, context.t('setup.task.none')), _lead(context, context.t('setup.task.noneText'))];
    }
    final ideas = agent.slug == _people
        ? [context.t('setup.task.people1'), context.t('setup.task.people2')]
        : [context.t('setup.task.other1'), context.t('setup.task.other2')];
    return [
      _meet(context, agent.slug, context.t('setup.task.ready', args: {'agent': agent.displayName}), [
        context.t('setup.task.question'),
      ]),
      const SizedBox(height: 12),
      for (final idea in ideas)
        OptionCard(
          title: idea,
          text: context.t('setup.task.suggestion'),
          selected: _task.text == idea,
          onTap: () => _task.text = idea,
        ),
      const SizedBox(height: 6),
      TextField(
        key: const ValueKey('setup-task'),
        controller: _task,
        minLines: 1,
        maxLines: 5,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(labelText: context.t('setup.task.own')),
      ),
      if (!agent.hired) _small(context, context.t('setup.task.draft', args: {'agent': agent.displayName})),
      if (!_state.engineDone) _small(context, context.t('setup.task.noModel')),
    ];
  }

  /// A colleague introduces itself: the bird, its name, a sentence or two.
  Widget _meet(BuildContext context, String slug, String title, List<String> lines) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 10),
    child: Row(
      children: [
        ExcludeSemantics(
          child: Face(slug: slug, size: 84, state: FaceState.waiting),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: context.type.titleLarge),
              for (final l in lines)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(l, style: context.type.bodyMedium?.copyWith(color: context.colors.textSecondary)),
                ),
            ],
          ),
        ),
      ],
    ),
  );
}
