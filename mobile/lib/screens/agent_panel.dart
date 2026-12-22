import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../chrome.dart';
import '../face.dart';
import '../i18n.dart';
import '../icons.dart';
import '../live.dart';
import '../models.dart';
import '../theme.dart';
import 'agent_profile.dart';
import 'agent_tasks.dart';

enum AgentPanelTab { profile, tasks }

/// Everything about an agent, beside the conversation with it (#869, the
/// web's AgentPanel): the profile as one sheet, and its tasks.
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

  @override
  void initState() {
    super.initState();
    widget.tab.addListener(_changed);
    _load();
    // A stop, a wake or a finished task changes what the sheet says.
    _live = LiveEvents.instance.of({'task'}, agentId: widget.agentId).listen((_) => _load());
  }

  @override
  void dispose() {
    widget.tab.removeListener(_changed);
    _live?.cancel();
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
    // A seat with metadata only sees the profile, not the agent's work.
    final sees = a == null || AgentAccess.atLeast(a.access, 'view');
    final tab = sees ? widget.tab.value : AgentPanelTab.profile;
    final tabs = _Tabs(
      selected: tab,
      onSelect: (t) => widget.tab.value = t,
      tabs: [
        (AgentPanelTab.profile, context.t('agent.settings.profile')),
        if (sees) (AgentPanelTab.tasks, context.t('team.panel.aufgaben')),
      ],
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
      child: Scaffold(
        appBar: embedded
            // A pane further right: no traffic lights, no way back.
            ? AppBar(
                toolbarHeight: MacChrome.active ? MacChrome.height : kToolbarHeight,
                automaticallyImplyLeading: false,
                titleSpacing: 12,
                title: tabs,
                actions: close,
                flexibleSpace: const WindowDrag(),
              )
            : ChromeAppBar(title: tabs, titleSpacing: 0),
        body: SafeArea(
          // Beside the conversation the window's left edge is not this
          // column's.
          left: !embedded,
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
                    child: tab == AgentPanelTab.tasks
                        ? AgentTasks(key: ValueKey('tasks:${a.id}'), api: widget.api, me: widget.me, agent: a)
                        : AgentProfile(
                            key: ValueKey('profile:${a.id}'),
                            api: widget.api,
                            me: widget.me,
                            agent: a,
                            faceState: a.killed ? FaceState.killed : widget.faceState,
                            currentTask: widget.currentTask,
                            onTasks: () => widget.tab.value = AgentPanelTab.tasks,
                            onChanged: _load,
                          ),
                  ),
                ),
        ),
      ),
    );
  }
}

/// The panel's tabs: capsules in a row, the open one on the stronger fill.
class _Tabs extends StatelessWidget {
  const _Tabs({required this.tabs, required this.selected, required this.onSelect});

  final List<(AgentPanelTab, String)> tabs;
  final AgentPanelTab selected;
  final ValueChanged<AgentPanelTab> onSelect;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (tab, label) in tabs)
            Semantics(
              button: true,
              selected: tab == selected,
              child: InkWell(
                key: ValueKey('panel-tab:${tab.name}'),
                onTap: () => onSelect(tab),
                customBorder: const StadiumBorder(),
                // 44 pt to tap, a 34 pt capsule to look at.
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 1),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    constraints: const BoxConstraints(minHeight: 34),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                    decoration: BoxDecoration(
                      color: tab == selected ? c.fill2 : Colors.transparent,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Center(
                      widthFactor: 1,
                      heightFactor: 1,
                      child: Text(
                        label,
                        style: context.type.labelLarge?.copyWith(
                          color: tab == selected ? c.textPrimary : c.textSecondary,
                          fontWeight: tab == selected ? FontWeight.w600 : FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
