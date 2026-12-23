import 'package:flutter/material.dart';

import '../i18n.dart';
import '../models.dart';
import '../theme.dart';

/// Messages that can be sent as they stand (#928).
enum Opener { help, next, progress, summary }

/// Those that fit the moment, as in the web's conversation: how far a running
/// task is, what a result comes to, how to begin. Beside answers the agent
/// offers itself there are none.
List<Opener> openersFor({required ThreadEntry? last, required bool running, required bool offered}) {
  if (offered) return const [];
  if (running) return const [Opener.progress];
  return switch (last?.kind) {
    null => const [Opener.help, Opener.next],
    'result' => const [Opener.summary, Opener.next],
    'answer' || 'note' => const [Opener.next],
    _ => const [],
  };
}

/// The openers over the composer. A tap sends the words.
class Openers extends StatelessWidget {
  const Openers({super.key, required this.openers, required this.onSend});

  final List<Opener> openers;
  final ValueChanged<String>? onSend;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      container: true,
      label: context.t('chat.suggestions'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 2),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final o in openers)
              FilledButton(
                key: ValueKey('opener:${o.name}'),
                onPressed: onSend == null ? null : () => onSend!(context.t('chat.suggest.${o.name}')),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(44, 40),
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  backgroundColor: c.surface2,
                  foregroundColor: c.textPrimary,
                  shape: const StadiumBorder(),
                ),
                child: Text(context.t('chat.suggest.${o.name}')),
              ),
          ],
        ),
      ),
    );
  }
}
