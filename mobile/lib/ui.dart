import 'dart:math' as math;
import 'dart:ui' show FontFeature, ImageFilter;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'chrome.dart';
import 'icons.dart';
import 'mark.dart';
import 'place.dart';
import 'theme.dart';
import 'tour.dart';

/// Room the floating capsule needs at the bottom of every space.
const capsuleClearance = 112.0;

/// A space: a large title with the iOS metrics — a 44 pt bar, the title
/// right under it, its subtitle a few points below — that hands over to a
/// small title in the bar once it has scrolled away. The Material large app
/// bar was tried first; its taller rows left the title floating ~30 pt low
/// and far from its own subtitle. [compact] drops the bar row where there is
/// nothing to put in it (the list pane of a wide window), so the title lines
/// up with the detail beside it.
class SpaceScroll extends StatefulWidget {
  const SpaceScroll({
    super.key,
    required this.title,
    required this.slivers,
    this.subtitle,
    this.actions = const [],
    this.onRefresh,
    this.bottomClearance = capsuleClearance,
    this.compact = false,
    this.search,
  });

  final String title;

  /// The search field under the title, where iOS puts it; it scrolls away
  /// with the title.
  final Widget? search;
  final String? subtitle;
  final List<Widget> actions;
  final List<Widget> slivers;
  final Future<void> Function()? onRefresh;
  final double bottomClearance;
  final bool compact;

  @override
  State<SpaceScroll> createState() => _SpaceScrollState();
}

class _SpaceScrollState extends State<SpaceScroll> {
  final _scroll = ScrollController();
  bool _scrolled = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      // The large title is gone once ~40 pt have scrolled under the bar.
      final scrolled = _scroll.offset > 40;
      if (scrolled != _scrolled) setState(() => _scrolled = scrolled);
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final top = MediaQuery.paddingOf(context).top;
    return LayoutBuilder(builder: (context, box) => _build(context, c, top, box.maxWidth));
  }

  /// A line of text is read, not scanned: where the pane is wider than this,
  /// the content keeps to a column in its middle (#869) — the inbox on a
  /// wide window.
  static const _column = 760.0;

  Widget _build(BuildContext context, CoveyColors c, double top, double width) {
    final side = width > _column ? (width - _column) / 2 : 0.0;
    // The edges the system keeps at the sides: a phone on its side, and a
    // foldable's outer display, whose status bar stands at the right (#869).
    // The bar above keeps clear of them by itself; the content has to be
    // told.
    final safe = MediaQuery.paddingOf(context);
    // In a place (#886) the content starts under the place's title instead,
    // and may be wider: birds and cards stand beside each other there.
    final placed = PlaceHead.of(context);
    final left = placed ? safe.left : math.max(side, safe.left);
    final right = math.max(placed ? width - 1100 : side, safe.right);
    Widget inColumn(Widget sliver) => left == 0 && right == 0
        ? sliver
        : SliverPadding(
            padding: EdgeInsets.only(left: left, right: right),
            sliver: sliver,
          );
    final named = InSidebar.of(context) || placed;
    final scroll = CustomScrollView(
      controller: _scroll,
      physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
      slivers: [
        if (!widget.compact && !placed)
          SliverAppBar(
            pinned: true,
            // On macOS the bar is the window's title bar (#356): as tall as
            // it, the signet right of the traffic lights, the empty parts
            // moving the window.
            toolbarHeight: MacChrome.active ? MacChrome.height : 44,
            backgroundColor: _scrolled ? c.surface0 : c.surface0.withValues(alpha: 0),
            centerTitle: true,
            flexibleSpace: const WindowDrag(),
            // The signet, top left, as the counterweight to the person on
            // the right: whichever space is open, this is covey.
            leadingWidth: 60 + LightsInset.of(context),
            leading: Padding(
              padding: EdgeInsets.only(left: 16 + LightsInset.of(context)),
              child: const Align(alignment: Alignment.centerLeft, child: CoveyMark(size: 30)),
            ),
            automaticallyImplyLeading: false,
            title: AnimatedOpacity(
              opacity: _scrolled ? 1 : 0,
              duration: const Duration(milliseconds: 180),
              child: Text(widget.title, style: context.type.titleMedium),
            ),
            actions: [...widget.actions, const SizedBox(width: 16)],
            bottom: PreferredSize(
              preferredSize: const Size.fromHeight(0.6),
              child: AnimatedOpacity(
                opacity: _scrolled ? 1 : 0,
                duration: const Duration(milliseconds: 180),
                child: Divider(height: 0.6, color: c.hairline),
              ),
            ),
          ),
        if (!named)
          inColumn(
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(16, widget.compact ? top + 18 : 2, 16, 0),
                child: Text(widget.title, style: context.type.headlineMedium),
              ),
            ),
          ),
        if (widget.subtitle != null && (placed || !named))
          inColumn(
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(16, placed ? 0 : 6, 16, 0),
                child: Text(widget.subtitle!, style: context.type.bodyLarge?.copyWith(color: c.textMuted)),
              ),
            ),
          ),
        if (widget.search != null)
          inColumn(
            SliverToBoxAdapter(
              child: Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 0), child: widget.search),
            ),
          ),
        for (final sliver in widget.slivers) inColumn(sliver),
        SliverToBoxAdapter(child: SizedBox(height: widget.bottomClearance)),
      ],
    );
    return widget.onRefresh == null
        ? scroll
        : RefreshIndicator(onRefresh: widget.onRefresh!, edgeOffset: top + 44, child: scroll);
  }
}

/// The body of a page that stands on its own - the settings, a list opened from
/// them: clear of the edges the system takes at the sides (a foldable's status
/// bar stands at the right), and a column where the window is wide.
class PageColumn extends StatelessWidget {
  const PageColumn({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    bottom: false,
    child: Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 640), child: child),
    ),
  );
}

/// A count drawn from others, and whether it is of things waiting for the
/// person: those are orange, what is merely unread is ink.
class DerivedCount extends ChangeNotifier implements ValueListenable<int> {
  DerivedCount(List<Listenable> sources, this._value, this._waits) {
    Listenable.merge(sources).addListener(notifyListeners);
  }

  final int Function() _value;
  final bool Function() _waits;

  @override
  int get value => _value();
  bool get waits => _waits();
}

/// Around a space that stands in the sidebar, under the places: the sidebar
/// names the place already, so the space leaves its title out, and its groups
/// reach nearer to the sidebar's edge.
class InSidebar extends InheritedWidget {
  const InSidebar({super.key, required super.child});

  static bool of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<InSidebar>() != null;

  @override
  bool updateShouldNotify(InSidebar oldWidget) => false;
}

/// A section title inside a space: more room above than below, so it
/// belongs to what follows.
class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key, this.trailing, this.oneLine = false});

  final String text;
  final Widget? trailing;

  /// Keep the title on one line, shrinking it a little where the room is
  /// short, instead of breaking it inside a word (#485). For one-word titles;
  /// a long name still wraps where this is off.
  final bool oneLine;

  @override
  Widget build(BuildContext context) {
    // Under the places in the sidebar a title is a label, not a heading.
    // In a place (#886) the large word is the place's own.
    final small = InSidebar.of(context) || PlaceHead.of(context);
    final style = small
        ? context.type.labelLarge?.copyWith(color: context.colors.textMuted, fontWeight: FontWeight.w600)
        : context.type.titleLarge;
    return Padding(
      padding: small ? const EdgeInsets.fromLTRB(18, 18, 16, 6) : const EdgeInsets.fromLTRB(16, 26, 16, 10),
      child: Row(
        children: [
          Expanded(
            child: oneLine
                ? FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(text, style: style, maxLines: 1, softWrap: false),
                  )
                : Text(text, style: style),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// An inset group: softly filled rows on the white page, one rounded body,
/// hairlines between the rows that start where the text starts.
class InsetGroup extends StatelessWidget {
  const InsetGroup({super.key, required this.children, this.dividerIndent = 64});

  final List<Widget> children;
  final double dividerIndent;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: InSidebar.of(context) ? 8 : 16),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: ColoredBox(
          color: c.surface2,
          child: Column(
            children: [
              for (var i = 0; i < children.length; i++) ...[
                if (i > 0) Divider(height: 0.6, indent: dividerIndent),
                children[i],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// One row of an inset group.
class GroupRow extends StatelessWidget {
  const GroupRow({
    super.key,
    this.leading,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.tabularSubtitle = false,
  });

  final Widget? leading;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;

  /// Times and durations in the subtitle line up in tabular figures.
  final bool tabularSubtitle;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 62),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              if (leading != null) ...[SizedBox(width: 36, child: Center(child: leading)), const SizedBox(width: 14)],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.type.titleMedium),
                    if (subtitle != null && subtitle!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tabularSubtitle
                            ? context.type.bodyMedium?.copyWith(fontFeatures: const [FontFeature.tabularFigures()])
                            : context.type.bodyMedium,
                      ),
                    ],
                  ],
                ),
              ),
              if (trailing != null) ...[const SizedBox(width: 10), trailing!],
            ],
          ),
        ),
      ),
    );
  }
}

/// Frosted glass, only on controls that float over content moving under them
/// — the capsule, the +, the dictation button. The effect says "above", not
/// "pretty". No rim: the shadow and the fill tell it from the page.
class Glass extends StatelessWidget {
  const Glass({super.key, required this.child, this.radius = 999});

  final Widget child;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [BoxShadow(color: c.shadow, blurRadius: 28, offset: const Offset(0, 10))],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
          child: DecoratedBox(
            decoration: BoxDecoration(color: c.glass, borderRadius: BorderRadius.circular(radius)),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// The floating capsule between the spaces, and the round + beside it — the
/// iOS 26 tab bar with its accessory. With a single space there is nothing
/// to switch between, and only the + remains.
class SpaceCapsule extends StatelessWidget {
  const SpaceCapsule({
    super.key,
    required this.spaces,
    required this.selected,
    required this.onSelect,
    this.onAdd,
    this.addLabel = '',
    this.anker = const [],
    this.badges = const [],
    this.waiting = const {},
    this.labels = true,
  });

  /// Whether the chosen space carries its name. In a column beside a detail
  /// (#869) there is no room for it; the title above says where one is.
  final bool labels;

  final List<({IconData icon, String label})> spaces;

  /// The space whose count is of things waiting for the person; its badge is
  /// the one orange. Every other count is ink.
  final Set<int> waiting;

  /// A count per space, by index (#748); null or zero: none.
  final List<ValueListenable<int>?> badges;

  /// The tour's name for each space, by index (#402); null: none.
  final List<String?> anker;
  final int selected;
  final ValueChanged<int> onSelect;

  /// The plus beside the capsule; null where the place's bar has it.
  final VoidCallback? onAdd;
  final String addLabel;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final n = math.max(1, spaces.length);
      // The capsule's padding, and the plus with its gap where there is one.
      final room = math.max(0.0, box.maxWidth - 10 - (onAdd == null ? 0 : 68));
      return _row(context, math.min(room / n, labels ? 78 : 56));
    },
  );

  Widget _row(BuildContext context, double each) {
    final c = context.colors;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (spaces.length > 1) ...[
          Glass(
            child: Padding(
              padding: const EdgeInsets.all(5),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < spaces.length; i++)
                    _mitAnker(
                      i < anker.length ? anker[i] : null,
                      _CapsuleItem(
                        icon: spaces[i].icon,
                        label: spaces[i].label,
                        selected: i == selected,
                        badge: i < badges.length ? badges[i] : null,
                        waiting: waiting.contains(i),
                        named: labels,
                        width: each,
                        onTap: () => onSelect(i),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (onAdd != null) const SizedBox(width: 10),
        ],
        if (onAdd != null)
          TourAnker(
            id: 'plus',
            child: Semantics(
              button: true,
              label: addLabel,
              child: Glass(
                child: SizedBox.square(
                  dimension: 58,
                  child: IconButton(
                    onPressed: onAdd,
                    tooltip: addLabel,
                    icon: Icon(AppIcons.add.of(context), size: 30, color: c.textAccent),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Wraps a child in the tour's anchor when it has a name.
Widget _mitAnker(String? id, Widget child) => id == null ? child : TourAnker(id: id, child: child);

class _CapsuleItem extends StatelessWidget {
  const _CapsuleItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    required this.width,
    this.badge,
    this.waiting = false,
    this.named = true,
  });

  final double width;

  /// The name under the icon, as in a system tab bar. In a column beside a
  /// detail there is no room for five; the bar above says where one is.
  final bool named;
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final ValueListenable<int>? badge;
  final bool waiting;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final fg = selected ? c.textPrimary : c.textMuted;
    final glyph = badge == null
        ? Icon(icon, size: 21, color: fg)
        : ValueListenableBuilder<int>(
            valueListenable: badge!,
            builder: (context, n, _) => Badge(
              isLabelVisible: n > 0,
              label: Text(n > 99 ? '99+' : '$n'),
              backgroundColor: (badge is DerivedCount ? (badge! as DerivedCount).waits : waiting)
                  ? c.fillWait
                  : c.accentSolid,
              textColor: (badge is DerivedCount ? (badge! as DerivedCount).waits : waiting) ? c.onWait : c.onAccent,
              child: Icon(icon, size: 21, color: fg),
            ),
          );
    return Semantics(
      selected: selected,
      button: true,
      label: label,
      excludeSemantics: true,
      child: Tooltip(
        message: named ? '' : label,
        child: GestureDetector(
          onTap: onTap,
          behavior: HitTestBehavior.opaque,
          // The width follows the window at once; only the colour glides.
          child: SizedBox(
            width: width,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
              height: named ? 52 : 48,
              padding: const EdgeInsets.symmetric(horizontal: 4),
              decoration: BoxDecoration(
                color: selected ? c.fill2 : Colors.transparent,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  glyph,
                  if (named) ...[
                    const SizedBox(height: 3),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      // A tab bar's labels keep their size, as the system's do;
                      // the name is read out and stands in the bar above.
                      child: Text(
                        label,
                        maxLines: 1,
                        textScaler: TextScaler.noScaling,
                        style: context.type.labelSmall?.copyWith(
                          color: fg,
                          fontSize: 10.5,
                          height: 1.1,
                          fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A quiet empty state: a sentence, not an illustration.
class EmptyNote extends StatelessWidget {
  const EmptyNote(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
    child: Text(text, style: context.type.bodyLarge?.copyWith(color: context.colors.textMuted)),
  );
}

/// A search field: a quiet filled capsule, the magnifier, a clear button once
/// there is something to clear.
class SearchField extends StatefulWidget {
  const SearchField({super.key, required this.hint, required this.onChanged});

  final String hint;
  final ValueChanged<String> onChanged;

  @override
  State<SearchField> createState() => _SearchFieldState();
}

class _SearchFieldState extends State<SearchField> {
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return TextField(
      controller: _text,
      onChanged: (v) {
        setState(() {});
        widget.onChanged(v);
      },
      textInputAction: TextInputAction.search,
      style: context.type.bodyLarge,
      decoration: InputDecoration(
        isDense: true,
        hintText: widget.hint,
        filled: true,
        fillColor: c.fill,
        prefixIcon: Icon(AppIcons.search.of(context), size: 20, color: c.textMuted),
        suffixIcon: _text.text.isEmpty
            ? null
            : IconButton(
                icon: Icon(AppIcons.clear.of(context), size: 18, color: c.textMuted),
                onPressed: () {
                  _text.clear();
                  setState(() {});
                  widget.onChanged('');
                },
              ),
        contentPadding: const EdgeInsets.symmetric(vertical: 11),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
      ),
    );
  }
}

/// A group's mark where a person has a face: a circle with the group sign.
class GroupMark extends StatelessWidget {
  const GroupMark({super.key, this.size = 36});

  final double size;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: c.fill2, shape: BoxShape.circle),
      child: Icon(AppIcons.kindMeeting.of(context), size: size * 0.52, color: c.textSecondary),
    );
  }
}
