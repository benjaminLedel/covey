import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../i18n.dart';
import '../live.dart';
import '../models.dart';
import '../steps.dart';
import '../theme.dart';
import 'agent_parts.dart';

/// The commands an agent ran and what came back (#886), read off its
/// recording: a terminal to look into, not one to type in. It stands on the
/// technical level only.
class AgentTerminal extends StatefulWidget {
  const AgentTerminal({super.key, required this.api, required this.agent});

  final CoveyApi api;
  final AgentDetail agent;

  @override
  State<AgentTerminal> createState() => _AgentTerminalState();
}

class _AgentTerminalState extends State<AgentTerminal> {
  final _scroll = ScrollController();
  List<ShellRun>? _runs;
  String? _error;
  StreamSubscription<void>? _live;

  @override
  void initState() {
    super.initState();
    _load();
    _live = LiveEvents.instance.of({'recording', 'task'}, agentId: widget.agent.id).listen((_) => _load());
  }

  @override
  void dispose() {
    _live?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final events = await widget.api.recording(widget.agent.id);
      if (!mounted) return;
      // The newest stands at the end; whoever reads further up stays there.
      final atEnd = !_scroll.hasClients || _scroll.position.extentAfter < 40;
      setState(() {
        _runs = shellRuns(events ?? const []);
        _error = null;
      });
      if (atEnd) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
        });
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final runs = _runs;
    final mono = context.type.bodySmall?.copyWith(
      fontFamily: 'Menlo',
      fontFamilyFallback: const ['monospace'],
      height: 1.5,
      color: c.textPrimary,
    );
    return SingleChildScrollView(
      controller: _scroll,
      padding: sheetPadding(context, top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SheetHint(context.t('place.terminalHint', args: {'name': widget.agent.displayName})),
          const SizedBox(height: 10),
          if (_error != null) SheetError(_error!),
          if (runs == null)
            SheetHint(context.t('common.loading'))
          else if (runs.isEmpty)
            SheetHint(context.t('place.terminalEmpty'))
          else
            SheetBox(
              padding: const EdgeInsets.all(14),
              child: SelectionArea(
                child: Text.rich(
                  TextSpan(
                    children: [
                      for (final (i, r) in runs.indexed) ...[
                        TextSpan(
                          text: '${i > 0 ? '\n' : ''}\$ ${r.command}\n',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        if (r.output.isNotEmpty)
                          TextSpan(
                            text: '${r.output.trimRight()}\n',
                            style: TextStyle(color: r.failed ? c.textDanger : c.textSecondary),
                          ),
                      ],
                    ],
                  ),
                  style: mono,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
