import 'dart:async';

import 'package:flutter/material.dart';

import '../admin/kit.dart' show Admin;
import '../admin/templates_forms.dart' show BundleImportPage, slugify;
import '../api.dart';
import '../chrome.dart';
import '../face.dart';
import '../i18n.dart';
import '../icons.dart';
import '../level.dart';
import '../models.dart';
import '../setup.dart';
import '../theme.dart';
import 'agent_computer.dart';
import 'agent_parts.dart';
import 'bird_editor.dart';
import 'onboarding.dart' show OptionCard;

enum _Step { role, who, start }

/// A new colleague, in the manner of the first start (#889, the web's
/// pages/NewAgent.tsx): what it is to do, who it is, the first task. The job in
/// one's own words comes first, the ready-made roles under it (#894). The agent
/// exists from the second page on, as a draft; hiring it is the last button
/// and says so. Pops with the agent, or with nothing where none came of it.
class NewAgentScreen extends StatefulWidget {
  const NewAgentScreen({super.key, required this.admin});

  final Admin admin;

  @override
  State<NewAgentScreen> createState() => _NewAgentScreenState();
}

class _NewAgentScreenState extends State<NewAgentScreen> {
  /// The pick that is no template: the job in one's own words.
  static const _own = 'own';

  CoveyApi get _api => widget.admin.api;

  _Step _step = _Step.role;
  bool _busy = false;
  String? _error;
  final _scroll = ScrollController();

  List<AgentTemplate>? _roles;
  String _pick = _own;
  final _job = TextEditingController();

  final _name = TextEditingController();
  final _slug = TextEditingController();
  BirdLook _look = BirdLook.random();

  /// The bird of the description, kept while a role with its own is chosen.
  late BirdLook _ownLook = _look;

  AgentDetail? _agent;
  List<String> _missing = const [];
  final _task = TextEditingController();

  @override
  void initState() {
    super.initState();
    for (final f in [_job, _name, _slug, _task]) {
      f.addListener(_changed);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _loadRoles();
    });
  }

  @override
  void dispose() {
    for (final f in [_job, _name, _slug, _task]) {
      f.dispose();
    }
    _scroll.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  String get _language => Strings.of(context).language;

  Future<void> _loadRoles() async {
    try {
      final all = await _api.templates(_language);
      // The People department comes into being through the setup.
      if (mounted) setState(() => _roles = all.where((t) => t.bird != 'people').toList());
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _roles = const [];
          _error = e.message;
        });
      }
    }
  }

  /// What the agent is for: the role's words, or one's own.
  String get _work => _roles?.where((t) => t.id == _pick).firstOrNull?.work ?? _job.text.trim();

  /// The last name proposed, and for which work.
  String _rolled = '';
  String? _rolledFor;

  /// A name to start from, whose bird fits the work (#901). One that was typed
  /// meanwhile stays.
  Future<void> _roll() async {
    final before = _name.text;
    final work = _rolledFor = _work;
    try {
      final n = await _api.rollName(_language, work: work);
      if (!mounted || _name.text != before) return;
      _rolled = n.name;
      _name.text = n.name;
      _slug.text = n.slug;
    } on ApiException {
      // Then the name is typed.
    }
  }

  /// On to the name: a new one where the work changed and nobody typed one.
  void _toWho() {
    if (_name.text == _rolled && _rolledFor != _work) unawaited(_roll());
    _go(_Step.who);
  }

  void _choose(String id) {
    if (id == _pick) return;
    if (id != _own) FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      if (_pick == _own) _ownLook = _look;
      _pick = id;
      _look = _roles?.where((t) => t.id == id).firstOrNull?.look ?? _ownLook;
    });
  }

  void _go(_Step step) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _step = step;
      _error = null;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> _run(Future<void> Function() act) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await act();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _create() {
    final name = _name.text.trim();
    final soul = '# $name\n\n## ${context.t('dashboard.guided.configRole')}\n${_job.text.trim()}\n';
    return _run(() async {
      final made = await _api.newAgent(
        template: _roles?.where((t) => t.id == _pick).firstOrNull,
        name: name,
        slug: _slug.text.trim(),
        look: _look,
        soul: soul,
      );
      if (!mounted) return;
      _agent = made.agent;
      // That it is a draft is what the page says anyway.
      _missing = made.warnings.where((w) => !w.startsWith('the agent was created as a draft')).toList();
      _go(_Step.start);
    });
  }

  Future<void> _start() => _run(() async {
    final agent = _agent!;
    if (!agent.hired) await _api.hire(agent.id);
    final c = await _api.openDirect(MemberRef('agent', agent.id));
    await _api.postConversationMessage(c.id, _task.text.trim());
    if (mounted) Navigator.of(context).pop(agent);
  });

  /// Out of the way: with the draft where there is one.
  void _leave() => Navigator.of(context).pop(_agent);

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final (String label, VoidCallback? act) = switch (_step) {
      _Step.role => (context.t('setup.next'), _pick == _own && _job.text.trim().isEmpty ? null : _toWho),
      _Step.who => (
        context.t(_busy ? 'setup.people.creating' : 'setup.agent.next'),
        _name.text.trim().isEmpty || _slug.text.trim().isEmpty ? null : _create,
      ),
      _Step.start => (context.t('setup.task.hireGo'), _task.text.trim().isEmpty ? null : _start),
    };
    final at = _step.index;
    final position = context.t(
      'setup.step',
      args: {
        'n': at + 1,
        'total': _Step.values.length,
        'name': switch (_step) {
          _Step.role => context.t('newAgent.stepRole'),
          _Step.who => context.t('newAgent.stepWho'),
          _Step.start => context.t('newAgent.stepStart'),
        },
      },
    );
    return PopScope(
      // The system's back goes a page back while nothing exists yet, and
      // hands the draft over once it does.
      canPop: _step == _Step.role,
      onPopInvokedWithResult: (popped, _) {
        if (popped || _busy) return;
        _step == _Step.who ? _go(_Step.role) : _leave();
      },
      child: Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              if (MacChrome.active) WindowDrag(child: SizedBox(height: MacChrome.height)),
              Expanded(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: Column(
                      children: [
                        Padding(
                          padding: EdgeInsets.fromLTRB(_step == _Step.who ? 6 : 20, 8, 8, 0),
                          child: Row(
                            children: [
                              if (_step == _Step.who)
                                IconButton(
                                  key: const ValueKey('new-agent-back'),
                                  tooltip: context.t('setup.back'),
                                  onPressed: _busy ? null : () => _go(_Step.role),
                                  icon: RotatedBox(
                                    quarterTurns: 2,
                                    child: Icon(AppIcons.chevron.of(context), size: 18),
                                  ),
                                ),
                              Semantics(
                                label: position,
                                child: Row(
                                  spacing: 6,
                                  children: [
                                    for (var i = 0; i < _Step.values.length; i++)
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
                              const Spacer(),
                              TextButton(
                                key: const ValueKey('new-agent-leave'),
                                style: TextButton.styleFrom(
                                  foregroundColor: c.textSecondary,
                                  minimumSize: const Size(44, 44),
                                ),
                                onPressed: _busy ? null : _leave,
                                child: Text(context.t(_agent == null ? 'modal.cancel' : 'newAgent.draft')),
                              ),
                            ],
                          ),
                        ),
                        Expanded(
                          child: ListView(
                            key: ValueKey(_step),
                            controller: _scroll,
                            padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
                            children: [
                              ...switch (_step) {
                                _Step.role => _role(context),
                                _Step.who => _who(context),
                                _Step.start => _first(context),
                              },
                            ],
                          ),
                        ),
                        // In sight whatever the page is scrolled to.
                        if (_error != null)
                          Padding(padding: const EdgeInsets.symmetric(horizontal: 20), child: SheetError(_error!)),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                          child: SizedBox(
                            width: double.infinity,
                            child: FilledButton(
                              key: const ValueKey('new-agent-next'),
                              style: FilledButton.styleFrom(minimumSize: const Size(96, 50)),
                              onPressed: _busy ? null : act,
                              child: Text(label, textAlign: TextAlign.center),
                            ),
                          ),
                        ),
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
  }

  Widget _title(BuildContext context, String text, [String lead = '']) => Padding(
    padding: const EdgeInsets.only(bottom: 18),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(header: true, child: Text(text, style: context.type.headlineMedium)),
        if (lead.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(lead, style: context.type.bodyLarge?.copyWith(color: context.colors.textSecondary)),
        ],
      ],
    ),
  );

  /// The job in one's own words: a sheet ready to write on, the bird looking
  /// over its edge.
  Widget _brief(BuildContext context) {
    final c = context.colors;
    final own = _pick == _own;
    final look = own ? _look : _ownLook;
    final round = OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none);
    return AnimatedContainer(
      duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 300),
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 12),
      decoration: BoxDecoration(
        color: own ? Color.alphaBlend(look.resolved('covey').tone.withValues(alpha: 0.24), c.surface0) : c.surface2,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Column(
        children: [
          ExcludeSemantics(
            child: Face(
              slug: 'covey',
              look: look,
              size: 84,
              state: !own
                  ? FaceState.sleeping
                  : _job.text.trim().isEmpty
                  ? FaceState.waiting
                  : FaceState.thinking,
            ),
          ),
          Semantics(
            label: context.t('dashboard.guided.roleLabel'),
            child: TextField(
              key: const ValueKey('new-agent-job'),
              controller: _job,
              // On a phone the keyboard would cover the roles.
              autofocus: MediaQuery.sizeOf(context).width >= 600,
              minLines: 5,
              maxLines: 12,
              textCapitalization: TextCapitalization.sentences,
              style: context.type.bodyLarge?.copyWith(color: own ? null : c.textSecondary),
              onTap: () => _choose(_own),
              onChanged: (_) => _choose(_own),
              decoration: InputDecoration(
                hintText: context.t('newAgent.example', args: {'text': context.t('dashboard.guided.rolePlaceholder')}),
                hintStyle: context.type.bodyLarge?.copyWith(color: c.textMuted),
                hintMaxLines: 8,
                filled: true,
                fillColor: c.surface0,
                contentPadding: const EdgeInsets.all(16),
                border: round,
                enabledBorder: round,
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _role(BuildContext context) {
    FaceState awake(String id) => _pick == id ? FaceState.working : FaceState.sleeping;
    final cards = [
      for (final t in _roles ?? const <AgentTemplate>[])
        OptionCard(
          key: ValueKey('role:${t.id}'),
          title: t.name,
          text: t.description,
          selected: _pick == t.id,
          bird: Face(slug: t.bird, look: t.look, size: 46, state: awake(t.id)),
          onTap: () => _choose(t.id),
        ),
    ];
    return [
      _title(context, context.t('newAgent.title'), context.t('newAgent.lead')),
      _brief(context),
      if (cards.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 24, 2, 12),
          child: Text(context.t('newAgent.ready'), style: context.type.titleMedium),
        )
      else
        const SizedBox(height: 16),
      if (_roles == null)
        SheetHint(context.t('common.loading'))
      else
        // Two beside each other where there is room, each as high as it needs.
        LayoutBuilder(
          builder: (context, box) {
            if (box.maxWidth < 560) return Column(children: cards);
            Widget column(int from) =>
                Expanded(child: Column(children: [for (var i = from; i < cards.length; i += 2) cards[i]]));
            return Row(crossAxisAlignment: CrossAxisAlignment.start, spacing: 8, children: [column(0), column(1)]);
          },
        ),
      const SizedBox(height: 6),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: SheetLink(
          key: const ValueKey('new-agent-file'),
          label: context.t('newAgent.file'),
          quiet: true,
          onTap: () => Navigator.of(
            context,
          ).pushReplacement(MaterialPageRoute<void>(builder: (_) => BundleImportPage(widget.admin))),
        ),
      ),
    ];
  }

  List<Widget> _who(BuildContext context) => [
    _title(context, context.t('newAgent.who')),
    BirdStage(
      slug: _slug.text,
      look: _look,
      child: Column(
        children: [
          BirdEditor(slug: _slug.text, look: _look, onChanged: (l) => setState(() => _look = l)),
          const SizedBox(height: 4),
          TextButton(
            key: const ValueKey('bird-shuffle'),
            onPressed: () => setState(() => _look = BirdLook.random(_look)),
            child: Text(context.t('bird.shuffle')),
          ),
        ],
      ),
    ),
    const SizedBox(height: 18),
    TextField(
      key: const ValueKey('new-agent-name'),
      controller: _name,
      textCapitalization: TextCapitalization.words,
      autocorrect: false,
      onChanged: (v) => _slug.text = slugify(v),
      decoration: InputDecoration(
        labelText: context.t('newAgent.name'),
        suffixIcon: IconButton(
          key: const ValueKey('new-agent-roll'),
          tooltip: context.t('dashboard.rollDice'),
          icon: Icon(AppIcons.dice.of(context), size: 20),
          onPressed: _roll,
        ),
      ),
    ),
    // The slug is technical — until it is what stands in the way.
    if (LevelPref.level.value == Level.tech || _error != null) ...[
      const SizedBox(height: 12),
      TextField(
        key: const ValueKey('new-agent-slug'),
        controller: _slug,
        autocorrect: false,
        enableSuggestions: false,
        decoration: InputDecoration(labelText: context.t('templates.slug')),
      ),
    ],
    Padding(padding: const EdgeInsets.symmetric(vertical: 10), child: SheetHint(context.t('newAgent.whoLead'))),
  ];

  List<Widget> _first(BuildContext context) {
    final agent = _agent!;
    return [
      _title(context, context.t('setup.task.ready', args: {'agent': agent.displayName})),
      BirdStage(slug: agent.slug, look: _look, size: 116),
      const SizedBox(height: 18),
      if (_missing.isNotEmpty) ...[
        SheetCard(title: context.t('newAgent.missing'), children: [for (final w in _missing) SheetHint(w)]),
        const SizedBox(height: 18),
      ],
      WherePicker(api: _api, agent: agent),
      Text(context.t('setup.task.question'), style: context.type.titleMedium),
      const SizedBox(height: 10),
      for (final idea in [context.t('setup.task.other1'), context.t('setup.task.other2')])
        OptionCard(title: idea, selected: _task.text == idea, onTap: () => _task.text = idea),
      const SizedBox(height: 6),
      TextField(
        key: const ValueKey('new-agent-task'),
        controller: _task,
        minLines: 1,
        maxLines: 5,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(labelText: context.t('setup.task.own')),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: SheetHint(context.t('setup.task.draft', args: {'agent': agent.displayName})),
      ),
    ];
  }
}
