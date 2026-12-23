import 'package:flutter/material.dart';

import '../face.dart';
import '../i18n.dart';
import '../theme.dart';

/// Choosing a bird (#888): eight plumages, four builds, two directions — the
/// web's BirdEditor. The choices are drawn, each in what is already chosen,
/// and named for whoever does not see them. The bird itself stands above,
/// drawn by the caller.
class BirdEditor extends StatelessWidget {
  const BirdEditor({super.key, required this.slug, required this.look, required this.onChanged});

  final String slug;
  final BirdLook look;
  final ValueChanged<BirdLook> onChanged;

  /// Spelt out for tool/sync_locales.dart.
  static Map<String, String> _names(BuildContext context) => {
    'yellow': context.t('bird.yellow'),
    'blue': context.t('bird.blue'),
    'green': context.t('bird.green'),
    'violet': context.t('bird.violet'),
    'coral': context.t('bird.coral'),
    'rose': context.t('bird.rose'),
    'teal': context.t('bird.teal'),
    'orange': context.t('bird.orange'),
    'round': context.t('bird.round'),
    'egg': context.t('bird.egg'),
    'broad': context.t('bird.broad'),
    'tall': context.t('bird.tall'),
    'right': context.t('bird.right'),
    'left': context.t('bird.left'),
  };

  @override
  Widget build(BuildContext context) {
    final now = look.resolved(slug);
    final names = _names(context);
    Widget shape(String name, BirdLook as, bool on) => _Choice(
      key: ValueKey('bird:$name'),
      name: names[name]!,
      on: on,
      onTap: () => onChanged(as),
      child: Container(
        width: 54,
        height: 54,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: on ? context.colors.fill2 : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Face(slug: slug, look: as, size: 42),
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          label: context.t('bird.plumage'),
          container: true,
          explicitChildNodes: true,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              // All eight in one row, closer together on a narrow phone.
              for (final p in BirdLook.plumages)
                Flexible(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 46),
                    child: _Choice(
                      key: ValueKey('bird:$p'),
                      name: names[p]!,
                      on: now.plumage == p,
                      onTap: () => onChanged(now.copyWith(plumage: p)),
                      child: SizedBox(
                        height: 44,
                        child: Center(
                          child: Container(
                            width: 36,
                            height: 36,
                            padding: const EdgeInsets.all(4),
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: now.plumage == p ? context.colors.textPrimary : Colors.transparent,
                                width: 2,
                              ),
                            ),
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: BirdLook(plumage: p).tone,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 18,
          runSpacing: 6,
          children: [
            Semantics(
              label: context.t('bird.build'),
              container: true,
              explicitChildNodes: true,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [for (final b in BirdLook.builds) shape(b, now.copyWith(build: b), now.build == b)],
              ),
            ),
            Semantics(
              label: context.t('bird.facing'),
              container: true,
              explicitChildNodes: true,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final f in BirdLook.facings.reversed) shape(f, now.copyWith(facing: f), now.facing == f),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _Choice extends StatelessWidget {
  const _Choice({super.key, required this.name, required this.on, required this.onTap, required this.child});

  final String name;
  final bool on;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    inMutuallyExclusiveGroup: true,
    checked: on,
    label: name,
    excludeSemantics: true,
    onTap: onTap,
    child: Tooltip(
      message: name,
      child: InkWell(borderRadius: BorderRadius.circular(22), onTap: onTap, child: child),
    ),
  );
}

/// The bird on the ground of its own plumage.
class BirdStage extends StatelessWidget {
  const BirdStage({super.key, required this.slug, required this.look, this.size = 140, this.child});

  final String slug;
  final BirdLook look;
  final double size;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return AnimatedContainer(
      duration: still ? Duration.zero : const Duration(milliseconds: 300),
      padding: const EdgeInsets.fromLTRB(12, 22, 12, 16),
      decoration: BoxDecoration(
        color: Color.alphaBlend(look.resolved(slug).tone.withValues(alpha: 0.24), context.colors.surface0),
        borderRadius: BorderRadius.circular(24),
      ),
      // The editor's ink splashes need a material above the ground.
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          children: [
            ExcludeSemantics(
              child: Face(slug: slug, look: look, size: size, state: FaceState.waiting),
            ),
            if (child != null) ...[const SizedBox(height: 14), child!],
          ],
        ),
      ),
    );
  }
}
