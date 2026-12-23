import 'dart:async';

import 'package:flutter/material.dart';

import '../admin/kit.dart';
import '../admin/targets_setup.dart';
import '../api.dart';
import '../chrome.dart';
import '../face.dart';
import '../i18n.dart';
import '../icons.dart';
import '../level.dart';
import '../light.dart';
import '../live.dart';
import '../models.dart';
import '../theme.dart';
import 'agent_activity.dart';
import 'agent_browser.dart';
import 'agent_files.dart';
import 'agent_memory.dart';
import 'agent_parts.dart';
import 'agent_profile.dart';
import 'agent_tasks.dart';
import 'agent_terminal.dart';
import 'agent_tools.dart';

/// The tabs, in their order. [memory] and [tools] have none of their own: they
/// are opened from the profile and lead back to it (#886).
enum AgentPanelTab { profile, tasks, browser, files, memory, tools, terminal, activity }

/// Everything about an agent, beside the conversation with it (#869, the
/// web's AgentPanel): the profile as one sheet, its tasks, and since
/// #873 its workplace, memory, tools and activity.
///
/// The conversation decides where it stands. With room, it is a column to
/// the right of the messages ([onClose] set: a close control, no way back);
/// without, a page pushed over them, which the system's back gesture leaves.
class AgentPanel extends StatefulWidget {
  const AgentPanel({
    super.key,
    required this.api,
    required this.me,
    required this.agentId,
    required this.name,
    required this.slug,
    required this.faceState,
    required this.tab,
    this.currentTask,
    this.onClose,
    this.onAgent,
  });

  final CoveyApi api;
  final Me me;
  final String agentId;

  /// What the conversation already knows, shown until the agent is read.
  final String name;
  final String slug;
  final FaceState faceState;

  /// Which tab is open. The conversation owns it, so a tap on a task there
  /// turns the open panel to its tasks.
  final ValueNotifier<AgentPanelTab> tab;

  /// What the agent is working on right now, as the conversation knows it.
  final String? currentTask;

  /// Set where the panel stands beside the conversation: closes the column.
  final VoidCallback? onClose;

  /// Told whenever the agent was read — after a stop or a resume too, so the
  /// conversation's composer follows.
  final ValueChanged<AgentDetail>? onAgent;

  @override
  State<AgentPanel> createState() => _AgentPanelState();
}

class _AgentPanelState extends State<AgentPanel> {
  AgentDetail? _agent;
  Object? _error;
  StreamSubscription<void>? _live;

  /// The task the activity is narrowed to, set from the tasks tab.
  final _recording = ValueNotifier<TaskFilter?>(null);

  @override
  void initState() {
    super.initState();
    widget.tab.addListener(_changed);
    LevelPref.level.addListener(_changed);
    _load();
    // A stop, a wake or a finished task changes what the sheet says.
    _live = LiveEvents.instance.of({'task'}, agentId: widget.agentId).listen((_) => _load());
  }

  @override
  void dispose() {
    widget.tab.removeListener(_changed);
    LevelPref.level.removeListener(_changed);
    _live?.cancel();
    _recording.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    try {
      final a = await widget.api.agent(widget.agentId);
      if (!mounted) return;
      setState(() {
        _agent = a;
        _error = null;
      });
      widget.onAgent?.call(a);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final a = _agent;
    // The web's conditions (web/src/team/AgentPanel.tsx): a seat with metadata
    // only sees the profile, not the agent's work.
    final sees = a == null || AgentAccess.atLeast(a.access, 'view');
    final tabs = [
      (AgentPanelTab.profile, context.t('agent.settings.profile')),
      if (sees) (AgentPanelTab.tasks, context.t('team.panel.aufgaben')),
      if (sees) (AgentPanelTab.browser, context.t('liveBrowser.tab')),
      if (sees && a != null && AgentAccess.canFiles(widget.me.role, a.access))
        (AgentPanelTab.files, context.t('agent.tabs.files')),
      if (sees && LevelPref.level.value == Level.tech) (AgentPanelTab.terminal, context.t('place.terminal')),
      if (sees) (AgentPanelTab.activity, context.t('team.panel.aktivitaet')),
    ];
    final wanted = widget.tab.value;
    final inside = sees && (wanted == AgentPanelTab.memory || wanted == AgentPanelTab.tools);
    final tab = inside || tabs.any((t) => t.$1 == wanted) ? wanted : AgentPanelTab.profile;
    final row = CapsuleTabs(
      name: 'panel-tab',
      selected: inside ? AgentPanelTab.profile : tab,
      onSelect: (t) {
        // Chosen by hand, the activity is everything the agent did.
        if (t == AgentPanelTab.activity) _recording.value = null;
        widget.tab.value = t;
      },
      tabs: tabs,
    );
    final embedded = widget.onClose != null;
    final close = embedded
        ? [
            IconButton(
              key: const ValueKey('panel-close'),
              tooltip: context.t('team.panel.schliessen'),
              icon: Icon(AppIcons.close.of(context), size: 20),
              onPressed: widget.onClose,
            ),
            const SizedBox(width: 8),
          ]
        : null;
    return Semantics(
      container: true,
      label: context.t('team.panel.titel', args: {'name': a?.displayName ?? widget.name}),
      child: PlumageLight(
        tint: widget.slug.isEmpty ? null : faceTone(widget.slug),
        child: Scaffold(
          appBar: embedded
              // A pane further right: no traffic lights, no way back.
              ? AppBar(
                  toolbarHeight: MacChrome.active ? MacChrome.height : kToolbarHeight,
                  automaticallyImplyLeading: false,
                  titleSpacing: 12,
                  title: row,
                  actions: close,
                  flexibleSpace: const WindowDrag(),
                )
              : ChromeAppBar(title: row, titleSpacing: 0),
          body: SafeArea(
            // Beside the conversation the window's left edge is not this
            // column's.
            left: !embedded,
            // The lists end above the home indicator themselves
            // ([sheetPadding]), so that they pass under it while scrolling.
            bottom: false,
            child: a == null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        _error == null
                            ? context.t('common.loading')
                            : context.t('mobile.fehler', args: {'error': '$_error'}),
                        textAlign: TextAlign.center,
                        style: context.type.bodyMedium?.copyWith(color: _error == null ? null : c.textDanger),
                      ),
                    ),
                  )
                // As a page on a wide window - a tablet, a foldable's inner
                // display - the sheet keeps to a column: a row whose label and
                // value stand 700 points apart is not read as one.
                : Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 620),
                      child: inside ? _inside(context, tab, a) : _tab(tab, a),
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  /// A part of the profile on its own, under the way back to it.
  Widget _inside(BuildContext context, AgentPanelTab tab, AgentDetail a) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 2, 12, 0),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            key: const ValueKey('panel-profile'),
            style: TextButton.styleFrom(minimumSize: const Size(44, 40)),
            onPressed: () => widget.tab.value = AgentPanelTab.profile,
            icon: RotatedBox(quarterTurns: 2, child: Icon(AppIcons.chevron.of(context), size: 14)),
            label: Text(context.t('agent.settings.profile')),
          ),
        ),
      ),
      Expanded(child: _tab(tab, a)),
    ],
  );

  Widget _tab(AgentPanelTab tab, AgentDetail a) {
    final key = ValueKey('${tab.name}:${a.id}');
    final manage = AgentAccess.canManage(widget.me.role, a.access);
    return switch (tab) {
      AgentPanelTab.profile => AgentProfile(
        key: key,
        api: widget.api,
        me: widget.me,
        agent: a,
        faceState: a.killed ? FaceState.killed : widget.faceState,
        currentTask: widget.currentTask,
        onTasks: () => widget.tab.value = AgentPanelTab.tasks,
        onOpen: ({required memory}) => widget.tab.value = memory ? AgentPanelTab.memory : AgentPanelTab.tools,
        onChanged: _load,
      ),
      AgentPanelTab.tasks => AgentTasks(
        key: key,
        api: widget.api,
        me: widget.me,
        agent: a,
        onRecording: (task, title) {
          _recording.value = (id: task.id, title: title);
          widget.tab.value = AgentPanelTab.activity;
        },
      ),
      AgentPanelTab.files => AgentFiles(key: key, api: widget.api, agent: a, mayWrite: manage),
      AgentPanelTab.memory => AgentMemory(key: key, api: widget.api, agentId: a.id, mayWrite: manage),
      AgentPanelTab.tools => AgentTools(
        key: key,
        api: widget.api,
        agentId: a.id,
        mayManage: manage,
        mayAssign: AgentAccess.canSecrets(widget.me.role, a.access, a.visibility),
        maySetUp: widget.me.role == 'org_admin' || widget.me.role == 'security',
        onSetUp: widget.me.isSecurity
            ? (system) => openAdminPage<void>(context, TargetSetupPage((api: widget.api, me: widget.me), system))
            : null,
      ),
      AgentPanelTab.terminal => AgentTerminal(key: key, api: widget.api, agent: a),
      AgentPanelTab.browser => AgentBrowser(
        key: key,
        api: widget.api,
        me: widget.me,
        agent: a,
        active: true,
        mayGive: manage,
      ),
      AgentPanelTab.activity => AgentActivity(key: key, api: widget.api, me: widget.me, agent: a, filter: _recording),
    };
  }
}
