import 'package:flutter/material.dart';

import '../face.dart';
import '../i18n.dart';
import '../icons.dart';
import '../theme.dart';
import 'popover.dart';

enum PlusChoice { talk, agent, note, meeting, audio, review, suggestions }

/// What the + offers (#889): the two things somebody starts as tiles, what is
/// written down and what looks back as short rows. A menu at the button that
/// was pressed where the window is wide, a sheet on a phone.
Future<PlusChoice?> showPlusMenu(
  BuildContext context, {
  Rect? at,
  required bool talk,
  required bool agent,
  required bool audio,
}) {
  final menu = _PlusMenu(talk: talk, agent: agent, audio: audio);
  return showMenuAt<PlusChoice>(context, at: at, menu: menu);
}

class _PlusMenu extends StatelessWidget {
  const _PlusMenu({required this.talk, required this.agent, required this.audio});

  final bool talk, agent, audio;

  @override
  Widget build(BuildContext context) {
    void pick(PlusChoice c) => Navigator.pop(context, c);
    Widget heading(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(6, 14, 6, 4),
      child: Semantics(
        header: true,
        child: Text(text, style: context.type.labelMedium?.copyWith(color: context.colors.textSecondary)),
      ),
    );
    final tiles = [
      if (talk)
        _Tile(
          key: const ValueKey('new-conversation'),
          label: context.t('conversation.new'),
          // Two who talk to each other.
          picture: const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Face(slug: 'gruss-ada-2', size: 40),
              Face(
                slug: 'gruss-egon-6',
                size: 40,
                look: BirdLook(facing: 'left'),
              ),
            ],
          ),
          onTap: () => pick(PlusChoice.talk),
        ),
      if (agent)
        _Tile(
          key: const ValueKey('new-agent'),
          label: context.t('dashboard.createAgentBtn'),
          picture: const Face(slug: 'gruss-mira-6', size: 46, state: FaceState.waiting),
          onTap: () => pick(PlusChoice.agent),
        ),
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (tiles.isNotEmpty) ...[
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [for (final t in tiles) Expanded(child: t)],
            ),
          ),
          heading(context.t('plus.capture')),
        ],
        MenuRow(AppIcons.kindText, context.t('mobile.notizNeu'), () => pick(PlusChoice.note)),
        MenuRow(AppIcons.kindMeeting, context.t('mobile.meetingNeu'), () => pick(PlusChoice.meeting)),
        // A recording made elsewhere (#634), where the platform has a decoder.
        if (audio) MenuRow(AppIcons.kindVoice, context.t('mobile.audioDatei'), () => pick(PlusChoice.audio)),
        heading(context.t('plus.lookBack')),
        // The day's review (#368), and what an agent could take over (#370).
        MenuRow(AppIcons.clock, context.t('mobile.rueckblick'), () => pick(PlusChoice.review)),
        MenuRow(AppIcons.summary, context.t('mobile.vorschlaege'), () => pick(PlusChoice.suggestions)),
      ],
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({super.key, required this.label, required this.picture, required this.onTap});

  final String label;
  final Widget picture;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: context.colors.fill,
    borderRadius: BorderRadius.circular(16),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 14, 10, 12),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            ExcludeSemantics(
              child: SizedBox(height: 48, child: Center(child: picture)),
            ),
            const SizedBox(height: 8),
            Text(label, textAlign: TextAlign.center, style: context.type.titleSmall),
          ],
        ),
      ),
    ),
  );
}
