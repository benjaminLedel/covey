import 'package:flutter/material.dart';

import 'theme.dart';

/// Around the body of a place (#886): the place's own bar names it already —
/// "Live, List, Org chart" —, so a page inside it leaves its title out and
/// keeps only its actions. A page pushed over the place is not inside it.
class PlaceHead extends InheritedWidget {
  const PlaceHead({super.key, required super.child});

  static bool of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<PlaceHead>() != null;

  @override
  bool updateShouldNotify(PlaceHead oldWidget) => false;
}

/// The bar of a place: its views as large titles, the open one in ink, and
/// the place's actions at the end. Where the titles do not fit they become
/// smaller together rather than being cut.
class PlaceBar extends StatelessWidget {
  const PlaceBar({
    super.key,
    required this.titles,
    this.selected = 0,
    this.onSelect,
    this.actions = const [],
    this.compact = false,
    this.roomy = false,
  });

  /// Each view's key and its name.
  final List<(String, String)> titles;
  final int selected;
  final ValueChanged<int>? onSelect;
  final List<Widget> actions;

  /// A list pane beside a detail: a size smaller.
  final bool compact;

  /// Beside a sidebar, at the top edge of a window: the titles keep the same
  /// distance from it as on the web.
  final bool roomy;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final style = compact ? context.type.headlineSmall : context.type.headlineMedium;
    Widget title(int i) {
      final on = i == selected;
      final text = AnimatedDefaultTextStyle(
        duration: const Duration(milliseconds: 160),
        style: style!.copyWith(color: on ? c.textPrimary : c.textMuted.withValues(alpha: 0.75)),
        child: Text(titles[i].$2, maxLines: 1, softWrap: false),
      );
      if (titles.length == 1) return Semantics(header: true, child: text);
      return Semantics(
        button: true,
        selected: on,
        child: InkWell(
          key: ValueKey('view:${titles[i].$1}'),
          borderRadius: BorderRadius.circular(10),
          onTap: on || onSelect == null ? null : () => onSelect!(i),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Center(widthFactor: 1, child: text),
          ),
        ),
      );
    }

    return Padding(
      padding: roomy ? const EdgeInsets.fromLTRB(16, 22, 16, 10) : const EdgeInsets.fromLTRB(16, 6, 12, 6),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Row(
          children: [
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: Row(
                  children: [
                    for (var i = 0; i < titles.length; i++) ...[if (i > 0) SizedBox(width: roomy ? 24 : 18), title(i)],
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),
            ...actions,
          ],
        ),
      ),
    );
  }
}
