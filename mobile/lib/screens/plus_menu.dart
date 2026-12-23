import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../face.dart';
import '../i18n.dart';
import '../icons.dart';
import '../theme.dart';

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
  final window = MediaQuery.sizeOf(context);
  if (at == null || window.width < 600) {
    return showModalBottomSheet<PlusChoice>(
      context: context,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 12), child: menu),
      ),
    );
  }
  const width = 340.0;
  final left = math.max(12.0, math.min(at.left, window.width - width - 12));
  // Under the button where there is room, otherwise from the top edge.
  final top = at.bottom + 8 + 420 < window.height ? at.bottom + 8 : math.max(12.0, window.height - 432);
  return showGeneralDialog<PlusChoice>(
    context: context,
    barrierDismissible: true,
    barrierLabel: context.t('modal.cancel'),
    barrierColor: Colors.transparent,
    transitionDuration: (MediaQuery.maybeDisableAnimationsOf(context) ?? false)
        ? Duration.zero
        : const Duration(milliseconds: 140),
    transitionBuilder: (context, a, _, child) {
      final curve = CurvedAnimation(parent: a, curve: Curves.easeOut);
      return FadeTransition(
        opacity: curve,
        child: ScaleTransition(
          alignment: Alignment((at.center.dx / window.width) * 2 - 1, (at.bottom / window.height) * 2 - 1),
          scale: Tween(begin: 0.96, end: 1.0).animate(curve),
          child: child,
        ),
      );
    },
    pageBuilder: (context, _, _) => Stack(
      children: [
        Positioned(
          left: left,
          top: top,
          width: width,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              boxShadow: [BoxShadow(color: context.colors.shadow, blurRadius: 36, offset: const Offset(0, 12))],
            ),
            child: Material(
              color: context.colors.surface0,
              borderRadius: BorderRadius.circular(20),
              clipBehavior: Clip.antiAlias,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: window.height - top - 12),
                child: SingleChildScrollView(padding: const EdgeInsets.all(12), child: menu),
              ),
            ),
          ),
        ),
      ],
    ),
  );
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
        _Row(AppIcons.kindText, context.t('mobile.notizNeu'), () => pick(PlusChoice.note)),
        _Row(AppIcons.kindMeeting, context.t('mobile.meetingNeu'), () => pick(PlusChoice.meeting)),
        // A recording made elsewhere (#634), where the platform has a decoder.
        if (audio) _Row(AppIcons.kindVoice, context.t('mobile.audioDatei'), () => pick(PlusChoice.audio)),
        heading(context.t('plus.lookBack')),
        // The day's review (#368), and what an agent could take over (#370).
        _Row(AppIcons.clock, context.t('mobile.rueckblick'), () => pick(PlusChoice.review)),
        _Row(AppIcons.summary, context.t('mobile.vorschlaege'), () => pick(PlusChoice.suggestions)),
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

class _Row extends StatelessWidget {
  const _Row(this.icon, this.label, this.onTap);

  final AppIcon icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    borderRadius: BorderRadius.circular(12),
    onTap: onTap,
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 46),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Row(
          children: [
            SizedBox(width: 28, child: Icon(icon.of(context), size: 21, color: context.colors.textSecondary)),
            const SizedBox(width: 12),
            Expanded(child: Text(label, style: context.type.bodyLarge)),
          ],
        ),
      ),
    ),
  );
}
