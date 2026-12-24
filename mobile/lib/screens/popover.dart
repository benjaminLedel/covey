import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../i18n.dart';
import '../icons.dart';
import '../theme.dart';

/// A menu at the button that was pressed where the window is wide, a sheet on
/// a phone. Under the button in the window's upper half, over it in the lower.
Future<T?> showMenuAt<T>(BuildContext context, {Rect? at, required Widget menu, double width = 340}) {
  final window = MediaQuery.sizeOf(context);
  if (at == null || window.width < 600) {
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 12), child: menu),
      ),
    );
  }
  final left = math.max(12.0, math.min(at.left, window.width - width - 12));
  final over = at.center.dy > window.height / 2;
  // Under the button where there is room, otherwise from the top edge.
  final top = at.bottom + 8 + 420 < window.height ? at.bottom + 8 : math.max(12.0, window.height - 432);
  final bottom = window.height - at.top + 8;
  return showGeneralDialog<T>(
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
          alignment: Alignment(
            (at.center.dx / window.width) * 2 - 1,
            ((over ? at.top : at.bottom) / window.height) * 2 - 1,
          ),
          scale: Tween(begin: 0.96, end: 1.0).animate(curve),
          child: child,
        ),
      );
    },
    pageBuilder: (context, _, _) => Stack(
      children: [
        Positioned(
          left: left,
          top: over ? null : top,
          bottom: over ? bottom : null,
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
                constraints: BoxConstraints(maxHeight: window.height - (over ? bottom : top) - 12),
                child: SingleChildScrollView(padding: const EdgeInsets.all(12), child: menu),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

/// The rectangle of the widget [context] belongs to, where its menu opens —
/// measured in the overlay, which on the Mac is drawn at a scale of its own.
Rect? menuAnchor(BuildContext context) {
  final box = context.findRenderObject();
  final over = Navigator.of(context).overlay?.context.findRenderObject();
  return box is RenderBox && box.hasSize ? box.localToGlobal(Offset.zero, ancestor: over) & box.size : null;
}

/// One line of such a menu.
class MenuRow extends StatelessWidget {
  const MenuRow(
    this.icon,
    this.label,
    this.onTap, {
    super.key,
    this.detail = '',
    this.checked = false,
    this.selected = false,
    this.danger = false,
  });

  final AppIcon icon;
  final String label;

  /// A quiet second line.
  final String detail;

  /// The one of several that is in force: ticked, and told so aloud.
  final bool checked;

  /// The same where [icon] is the tick already.
  final bool selected;

  /// A step one does not take by accident.
  final bool danger;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final ink = danger
        ? context.colors.textDanger
        : selected
        ? context.colors.textPrimary
        : null;
    return Semantics(
      selected: checked || selected ? true : null,
      button: onTap != null,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 46),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Row(
              children: [
                SizedBox(
                  width: 28,
                  child: Icon(icon.of(context), size: 21, color: ink ?? context.colors.textSecondary),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: context.type.bodyLarge?.copyWith(
                          color: ink,
                          fontWeight: checked || selected ? FontWeight.w600 : null,
                        ),
                      ),
                      if (detail.isNotEmpty)
                        Text(detail, style: context.type.bodySmall?.copyWith(color: context.colors.textMuted)),
                    ],
                  ),
                ),
                if (checked) Icon(Icons.check_rounded, size: 20, color: context.colors.textPrimary),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
