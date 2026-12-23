import 'package:flutter/material.dart';

import '../i18n.dart';
import '../screens/agent_parts.dart';
import 'infrastructure_runners.dart';
import 'infrastructure_runtimes.dart';
import 'infrastructure_workplaces.dart';
import 'kit.dart';

enum InfraTab { runtimes, workplaces, runners }

/// With what an agent thinks, in what it works, and where that runs.
class InfrastructurePage extends StatefulWidget {
  const InfrastructurePage(this.admin, {super.key});

  final Admin admin;

  @override
  State<InfrastructurePage> createState() => _InfrastructurePageState();
}

class _InfrastructurePageState extends State<InfrastructurePage> {
  InfraTab _tab = InfraTab.runtimes;
  int _generation = 0;

  @override
  Widget build(BuildContext context) => AdminPage(
    title: context.t('place.machines'),
    intro: context.t('infra.subtitle'),
    onRefresh: () async => setState(() => _generation++),
    children: [
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 6),
          CapsuleTabs<InfraTab>(
            name: 'infra',
            tabs: [
              (InfraTab.runtimes, context.t('infra.tabRuntimes')),
              (InfraTab.workplaces, context.t('infra.tabWorkplaces')),
              (InfraTab.runners, context.t('infra.tabRunners')),
            ],
            selected: _tab,
            onSelect: (t) => setState(() => _tab = t),
          ),
          KeyedSubtree(
            key: ValueKey((_tab, _generation)),
            child: switch (_tab) {
              InfraTab.runtimes => Runtimes(widget.admin),
              InfraTab.workplaces => Workplaces(widget.admin),
              InfraTab.runners => Runners(widget.admin),
            },
          ),
        ],
      ),
    ],
  );
}
