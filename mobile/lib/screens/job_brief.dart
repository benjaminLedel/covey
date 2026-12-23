import 'package:flutter/material.dart';

import '../face.dart';
import '../i18n.dart';
import '../theme.dart';

/// The described job as the agent's brief, the SOUL.md it starts with.
String briefOf(Strings strings, String name, String job) =>
    '# $name\n\n## ${strings.t('dashboard.guided.configRole')}\n${job.trim()}\n';

/// The job in one's own words (#894): a sheet ready to write on, the bird
/// looking over its edge. Asleep while a ready-made role is chosen.
class JobBrief extends StatelessWidget {
  const JobBrief({
    super.key,
    required this.controller,
    required this.on,
    required this.look,
    required this.onWrite,
    this.autofocus = false,
  });

  final TextEditingController controller;
  final bool on;
  final BirdLook look;

  /// The sheet was tapped or written on.
  final VoidCallback onWrite;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final round = OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none);
    return AnimatedContainer(
      duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 300),
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 12),
      decoration: BoxDecoration(
        color: on ? Color.alphaBlend(look.resolved('covey').tone.withValues(alpha: 0.24), c.surface0) : c.surface2,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Column(
        children: [
          ExcludeSemantics(
            child: Face(
              slug: 'covey',
              look: look,
              size: 84,
              state: !on
                  ? FaceState.sleeping
                  : controller.text.trim().isEmpty
                  ? FaceState.waiting
                  : FaceState.thinking,
            ),
          ),
          Semantics(
            label: context.t('dashboard.guided.roleLabel'),
            child: TextField(
              key: const ValueKey('new-agent-job'),
              controller: controller,
              autofocus: autofocus,
              minLines: 5,
              maxLines: 12,
              textCapitalization: TextCapitalization.sentences,
              style: context.type.bodyLarge?.copyWith(color: on ? null : c.textSecondary),
              onTap: onWrite,
              onChanged: (_) => onWrite(),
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
}
