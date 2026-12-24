import 'package:flutter/material.dart';

import '../i18n.dart';
import '../models.dart';
import '../theme.dart';

/// Messages that can be sent as they stand (#928).
enum Opener { help, progress }

/// Those that fit whatever the subject is, as in the web's conversation: how
/// far a running task is, and in an empty one what the agent can do. What could
/// follow an answer is written for that message and stands beside it (#933).
List<Opener> openersFor({required ThreadEntry? last, required bool running, required bool offered}) {
  if (offered) return const [];
  if (running) return const [Opener.progress];
  return last == null ? const [Opener.help] : const [];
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
