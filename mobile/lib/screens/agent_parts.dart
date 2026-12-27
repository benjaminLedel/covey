import 'package:flutter/material.dart';

import '../i18n.dart';
import '../icons.dart';
import '../theme.dart';

/// The space around a tab's content. The list runs on under the home
/// indicator and its last line comes to rest above it.
EdgeInsets sheetPadding(BuildContext context, {required double top}) =>
    EdgeInsets.fromLTRB(16, top, 16, 28 + MediaQuery.paddingOf(context).bottom);

/// The soft fill a section stands on. A material, so that a touch on what is
/// inside shows on it.
class SheetBox extends StatelessWidget {
  const SheetBox({super.key, required this.child, this.margin = EdgeInsets.zero, required this.padding});

  final Widget child;
  final EdgeInsets margin;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => Padding(
    padding: margin,
    child: Material(
      color: context.colors.surface2,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: padding,
        child: SizedBox(width: double.infinity, child: child),
      ),
    ),
  );
}

/// One section of the sheet: a softly filled card, its title, and at most one
/// thing to do beside it.
class SheetCard extends StatelessWidget {
  const SheetCard({super.key, required this.title, required this.children, this.action});

  final String title;
  final Widget? action;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      label: title,
      child: SheetBox(
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.fromLTRB(14, 4, 14, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Row(
                children: [
                  Expanded(child: Text(title, style: context.type.titleSmall)),
                  ?action,
                ],
              ),
            ),
            ...children,
          ],
        ),
      ),
    );
  }
}

/// A thing to do, written in ink: 44 pt to tap, no fill of its own.
class SheetLink extends StatelessWidget {
  const SheetLink({super.key, required this.label, required this.onTap, this.danger = false, this.quiet = false});

  final String label;
  final VoidCallback? onTap;
  final bool danger;
  final bool quiet;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return TextButton(
      onPressed: onTap,
      style: TextButton.styleFrom(
        minimumSize: const Size(44, 44),
        // Flush with the card's edge on the side it stands at.
        padding: quiet ? EdgeInsets.zero : const EdgeInsets.only(left: 12),
        alignment: quiet ? AlignmentDirectional.centerStart : AlignmentDirectional.centerEnd,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        foregroundColor: danger
            ? c.textDanger
            : quiet
            ? c.textSecondary
            : c.textPrimary,
        textStyle: context.type.labelMedium?.copyWith(fontWeight: quiet ? FontWeight.w500 : FontWeight.w600),
      ),
      child: Text(label),
    );
  }
}

/// The same as a mark, for what every line of a list offers: words on each of
/// them drown the names. The word is what a pointer and a screen reader get.
class SheetIcon extends StatelessWidget {
  const SheetIcon({super.key, required this.icon, required this.label, required this.onTap});

  final AppIcon icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => IconButton(
    onPressed: onTap,
    tooltip: label,
    constraints: const BoxConstraints(minWidth: 40, minHeight: 44),
    padding: EdgeInsets.zero,
    style: IconButton.styleFrom(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
    color: context.colors.textMuted,
    icon: Icon(icon.of(context), size: 19),
  );
}

class SheetHint extends StatelessWidget {
  const SheetHint(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) =>
      Text(text, style: context.type.bodySmall?.copyWith(color: context.colors.textSecondary));
}

/// A long description, cut to a few lines until somebody touches it.
class SheetMore extends StatefulWidget {
  const SheetMore(this.text, {super.key, this.lines = 4});

  final String text;
  final int lines;

  @override
  State<SheetMore> createState() => _SheetMoreState();
}

class _SheetMoreState extends State<SheetMore> {
  bool _open = false;

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: () => setState(() => _open = !_open),
    child: Text(
      widget.text,
      maxLines: _open ? null : widget.lines,
      overflow: _open ? null : TextOverflow.ellipsis,
      style: context.type.bodySmall?.copyWith(color: context.colors.textSecondary),
    ),
  );
}

class SheetLine {
  const SheetLine({
    required this.title,
    this.key,
    this.small,
    this.mono,
    this.leading,
    this.trailing,
    this.onTap,
    this.below,
  });

  final Key? key;
  final String title;
  final Widget? leading;
  final String? small;
  final String? mono;
  final Widget? trailing;
  final VoidCallback? onTap;

  /// Under the line: its text unfolded, or the form that changes it.
  final Widget? below;
}

/// The lines of one section, a hairline between them.
class SheetRows extends StatelessWidget {
  const SheetRows(this.rows, {super.key});

  final List<SheetLine> rows;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      children: [
        for (var i = 0; i < rows.length; i++) ...[
          if (i > 0) Divider(height: 0.6, color: c.hairline),
          InkWell(
            key: rows[i].key,
            onTap: rows[i].onTap,
            borderRadius: BorderRadius.circular(10),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Row(
                children: [
                  if (rows[i].leading != null) ...[rows[i].leading!, const SizedBox(width: 12)],
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(rows[i].title, style: context.type.bodyMedium?.copyWith(color: c.textPrimary)),
                          if (rows[i].small != null)
                            Text(rows[i].small!, style: context.type.bodySmall?.copyWith(color: c.textSecondary)),
                          if (rows[i].mono != null)
                            Text(
                              rows[i].mono!,
                              style: context.type.bodySmall?.copyWith(fontFamily: 'Menlo', fontSize: 12),
                            ),
                        ],
                      ),
                    ),
                  ),
                  if (rows[i].trailing != null) ...[const SizedBox(width: 8), rows[i].trailing!],
                ],
              ),
            ),
          ),
          if (rows[i].below != null) Padding(padding: const EdgeInsets.only(bottom: 12), child: rows[i].below),
        ],
      ],
    );
  }
}

/// A row of capsules, one of them open: the panel's tabs, and the views inside
/// one ([small]). It scrolls sideways where the labels need more than the row.
class CapsuleTabs<T extends Enum> extends StatefulWidget {
  const CapsuleTabs({
    super.key,
    required this.tabs,
    required this.selected,
    required this.onSelect,
    required this.name,
    this.small = false,
  });

  final List<(T, String)> tabs;
  final T selected;
  final ValueChanged<T> onSelect;

  /// What the capsules' keys start with.
  final String name;
  final bool small;

  @override
  State<CapsuleTabs<T>> createState() => _CapsuleTabsState<T>();
}

class _CapsuleTabsState<T extends Enum> extends State<CapsuleTabs<T>> {
  final _open = GlobalKey();

  @override
  void initState() {
    super.initState();
    _reveal();
  }

  @override
  void didUpdateWidget(CapsuleTabs<T> old) {
    super.didUpdateWidget(old);
    if (old.selected != widget.selected) _reveal();
  }

  /// The open capsule is brought into view: another part of the app may have
  /// chosen it while it stood outside the row.
  void _reveal() => WidgetsBinding.instance.addPostFrameCallback((_) {
    final at = _open.currentContext;
    if (at != null) {
      Scrollable.ensureVisible(at, alignment: 0.5, duration: const Duration(milliseconds: 160));
    }
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      // The row may reach the screen's edge; its last capsule does not.
      padding: EdgeInsets.only(right: widget.small ? 0 : 12),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (tab, label) in widget.tabs)
            Semantics(
              key: tab == widget.selected ? _open : null,
              button: true,
              selected: tab == widget.selected,
              child: InkWell(
                key: ValueKey('${widget.name}:${tab.name}'),
                onTap: () => widget.onSelect(tab),
                customBorder: const StadiumBorder(),
                // 44 pt to tap, a 34 pt capsule to look at.
                child: Padding(
                  padding: EdgeInsets.symmetric(vertical: widget.small ? 7 : 5, horizontal: 1),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    constraints: BoxConstraints(minHeight: widget.small ? 30 : 34),
                    padding: EdgeInsets.symmetric(horizontal: widget.small ? 12 : 14, vertical: 4),
                    decoration: BoxDecoration(
                      color: tab == widget.selected ? c.fill2 : Colors.transparent,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Center(
                      widthFactor: 1,
                      heightFactor: 1,
                      child: Text(
                        label,
                        style: (widget.small ? context.type.labelMedium : context.type.labelLarge)?.copyWith(
                          color: tab == widget.selected ? c.textPrimary : c.textSecondary,
                          fontWeight: tab == widget.selected ? FontWeight.w600 : FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Something opened inside a tab: the way back to the list it was opened
/// from. As a page the system's back gesture takes the same step, instead of
/// leaving the whole panel.
class SheetBack extends StatelessWidget {
  const SheetBack({super.key, required this.label, required this.onBack, this.actions = const [], this.shown = true});

  /// False leaves the actions alone in the row: there is nothing to go back to.
  final bool shown;

  final String label;
  final VoidCallback onBack;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => PopScope(
    // Beside the conversation the panel is no page: there is nothing to leave.
    canPop: !shown || (ModalRoute.of(context)?.isFirst ?? true),
    onPopInvokedWithResult: (left, _) {
      if (!left) onBack();
    },
    child: Row(
      children: [
        Expanded(
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: !shown
                ? null
                : TextButton.icon(
                    key: const ValueKey('sheet-back'),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(44, 44),
                      padding: const EdgeInsets.only(right: 12),
                      foregroundColor: context.colors.textSecondary,
                    ),
                    onPressed: onBack,
                    icon: RotatedBox(quarterTurns: 2, child: Icon(AppIcons.chevron.of(context), size: 15)),
                    label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
          ),
        ),
        ...actions,
      ],
    ),
  );
}

/// The two answers to a form inside a card.
class SheetButtons extends StatelessWidget {
  const SheetButtons({super.key, required this.save, required this.onSave, required this.onCancel});

  final String save;

  /// Null while there is nothing to save, or while it is being saved.
  final VoidCallback? onSave;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    const size = Size(44, 44);
    const pad = EdgeInsets.symmetric(horizontal: 20);
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          FilledButton(
            key: const ValueKey('sheet-save'),
            style: FilledButton.styleFrom(minimumSize: size, padding: pad),
            onPressed: onSave,
            child: Text(save),
          ),
          OutlinedButton(
            style: OutlinedButton.styleFrom(minimumSize: size, padding: pad),
            key: const ValueKey('sheet-cancel'),
            onPressed: onCancel,
            child: Text(context.t('modal.cancel')),
          ),
        ],
      ),
    );
  }
}

/// A field inside a card.
InputDecoration sheetField(BuildContext context, String hint) => InputDecoration(
  hintText: hint,
  isDense: true,
  hintStyle: context.type.bodyMedium?.copyWith(color: context.colors.textMuted),
  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
);

/// Something that failed, in the words of whoever refused it.
class SheetError extends StatelessWidget {
  const SheetError(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Text(text, style: context.type.bodySmall?.copyWith(color: context.colors.textDanger)),
    ),
  );
}

/// A word on a soft fill: a state, an origin, the name of an action.
class SheetBadge extends StatelessWidget {
  const SheetBadge(this.text, {super.key, this.tone, this.mono = false});

  final String text;
  final Color? tone;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(color: c.fill, borderRadius: BorderRadius.circular(99)),
      child: Text(
        text,
        style: context.type.labelSmall?.copyWith(
          color: tone ?? c.textPrimary,
          fontFamily: mono ? 'Menlo' : null,
          fontSize: mono ? 11 : null,
        ),
      ),
    );
  }
}

/// Program text as it stands: monospaced, on a fill, selectable.
class SheetCode extends StatelessWidget {
  const SheetCode(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: c.fill, borderRadius: BorderRadius.circular(10)),
      child: SelectableText(
        text,
        style: context.type.bodySmall?.copyWith(fontFamily: 'Menlo', fontSize: 12, height: 1.4, color: c.textPrimary),
      ),
    );
  }
}

/// Asks before something that cannot be taken back. True only on a yes. [no]
/// says what happens otherwise, where "cancel" could be read as the yes.
Future<bool> confirmDanger(
  BuildContext context, {
  required String title,
  String? text,
  required String yes,
  String? no,
}) async {
  final danger = context.colors.textDanger;
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: text == null ? null : Text(text),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(no ?? context.t('modal.cancel'))),
        TextButton(
          key: const ValueKey('confirm-yes'),
          style: TextButton.styleFrom(foregroundColor: danger),
          onPressed: () => Navigator.pop(context, true),
          child: Text(yes),
        ),
      ],
    ),
  );
  return ok ?? false;
}

/// Asks for one line of text; null when the person left it. [check] says what
/// is wrong with what was typed.
Future<String?> askText(
  BuildContext context, {
  required String title,
  required String label,
  String initial = '',
  String? Function(String)? check,
}) => showDialog<String>(
  context: context,
  builder: (_) => _AskText(title: title, label: label, initial: initial, check: check),
);

class _AskText extends StatefulWidget {
  const _AskText({required this.title, required this.label, required this.initial, this.check});

  final String title;
  final String label;
  final String initial;
  final String? Function(String)? check;

  @override
  State<_AskText> createState() => _AskTextState();
}

class _AskTextState extends State<_AskText> {
  late final _text = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final value = _text.text.trim();
    final wrong = value.isEmpty ? null : widget.check?.call(value);
    final ready = value.isNotEmpty && wrong == null && value != widget.initial;
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        key: const ValueKey('ask-text'),
        controller: _text,
        autofocus: true,
        autocorrect: false,
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) {
          if (ready) Navigator.pop(context, value);
        },
        decoration: InputDecoration(labelText: widget.label, errorText: wrong, errorMaxLines: 3),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(context.t('modal.cancel'))),
        TextButton(
          key: const ValueKey('ask-ok'),
          onPressed: ready ? () => Navigator.pop(context, value) : null,
          child: Text(context.t('modal.ok')),
        ),
      ],
    );
  }
}

/// A long text cut to a few lines, fading out at the cut.
class SheetClamp extends StatelessWidget {
  const SheetClamp({super.key, required this.clamp, required this.child});

  final bool clamp;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!clamp) return child;
    return ShaderMask(
      shaderCallback: (rect) => const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Colors.black, Colors.black, Colors.transparent],
        stops: [0, 0.7, 1],
      ).createShader(rect),
      blendMode: BlendMode.dstIn,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 150),
        child: ClipRect(
          child: SingleChildScrollView(physics: const NeverScrollableScrollPhysics(), child: child),
        ),
      ),
    );
  }
}

/// A config file's text with its paragraphs flowing: a line break inside a
/// paragraph is how the file was wrapped by whoever wrote it, not a break the
/// reader should see at some other width. Headings, list items, quotes,
/// tables and fenced code keep their lines.
String flowed(String markdown) {
  final out = <String>[];
  var fenced = false;
  var open = false;
  final own = RegExp(r'^\s*(#{1,6}\s|[-*+]\s|\d+[.)]\s|>|\|)');
  for (final line in markdown.replaceAll('\r\n', '\n').split('\n')) {
    if (line.trimLeft().startsWith('```')) {
      fenced = !fenced;
      out.add(line);
      open = false;
      continue;
    }
    if (fenced || line.trim().isEmpty || own.hasMatch(line)) {
      out.add(line);
      // A list item may run on into the next line; a heading may not.
      open = !fenced && RegExp(r'^\s*([-*+]|\d+[.)])\s').hasMatch(line);
      continue;
    }
    if (open ||
        (out.isNotEmpty &&
            out.last.trim().isNotEmpty &&
            !own.hasMatch(out.last) &&
            !out.last.trimLeft().startsWith('```'))) {
      out[out.length - 1] = '${out.last.trimRight()} ${line.trim()}';
    } else {
      out.add(line);
    }
    open = true;
  }
  return out.join('\n');
}
