import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../api.dart';
import '../i18n.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';

// The small parts the administration pages of members, organisation,
// infrastructure and platform share beside the sheet's own.

/// A list answer, read defensively: null and foreign shapes are an empty list.
List<Map<String, dynamic>> rows(Object? v) => [
  if (v is List)
    for (final e in v)
      if (e is Map) e.cast<String, dynamic>(),
];

Map<String, dynamic> object(Object? v) => v is Map ? v.cast<String, dynamic>() : <String, dynamic>{};

String str(Object? v) => v is String ? v : '';

num numOf(Object? v) => v is num ? v : 0;

List<String> strings(Object? v) => [
  if (v is List)
    for (final e in v)
      if (e is String) e,
];

/// [read], or null where the instance refuses or does not know it: for a
/// section that is simply not there then.
Future<Object?> optional(Future<dynamic> Function() read) async {
  try {
    return await read();
  } on ApiException {
    return null;
  }
}

/// A day, or a moment with [time], in the person's language.
String when(BuildContext context, Object? iso, {bool time = false}) {
  final at = DateTime.tryParse(str(iso))?.toLocal();
  if (at == null) return '';
  final lang = Strings.of(context).language;
  try {
    final f = DateFormat.yMd(lang);
    return (time ? f.add_Hm() : f).format(at);
  } catch (_) {
    return at.toString().substring(0, time ? 16 : 10);
  }
}

/// Something read from the instance and drawn: loading, the refusal in the
/// server's words, or the data. [reload] reads again and keeps what stands
/// there until the new answer is in.
class Loaded<T> extends StatefulWidget {
  const Loaded({super.key, required this.read, required this.builder, this.every, this.denied});

  final Future<T> Function() read;
  final Widget Function(BuildContext context, T data, Future<void> Function() reload) builder;

  /// Read again this often, for what only holds while it is fresh.
  final Duration? every;

  /// Said instead of the server's words when the first read is refused.
  final String Function(BuildContext context)? denied;

  @override
  State<Loaded<T>> createState() => _LoadedState<T>();
}

class _LoadedState<T> extends State<Loaded<T>> {
  T? _data;
  bool _has = false;
  ApiException? _error;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _reload();
    if (widget.every case final every?) _timer = Timer.periodic(every, (_) => _reload());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _reload() async {
    try {
      final data = await widget.read();
      if (mounted) {
        setState(() {
          _data = data;
          _has = true;
          _error = null;
        });
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    final denied = error?.status == 403 && !_has ? widget.denied : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (error != null)
          denied != null
              ? Padding(padding: const EdgeInsets.only(top: 10), child: SheetHint(denied(context)))
              : SheetError(error.message),
        if (_has)
          widget.builder(context, _data as T, _reload)
        else if (error == null)
          Padding(padding: const EdgeInsets.only(top: 10), child: SheetHint(context.t('common.loading'))),
      ],
    );
  }
}

/// One card's changes: its buttons rest while one is under way, and a refusal
/// stands in that card rather than at the top of a long page.
mixin Acting<T extends StatefulWidget> on State<T> {
  bool busy = false;
  String? failure;

  Future<bool> act(Future<void> Function() change) async {
    if (busy) return false;
    setState(() {
      busy = true;
      failure = null;
    });
    var ok = false;
    try {
      await change();
      ok = true;
    } on ApiException catch (e) {
      if (mounted) failure = e.message;
    } finally {
      if (mounted) setState(() => busy = false);
    }
    return ok;
  }

  Widget get failureLine => failure == null ? const SizedBox.shrink() : SheetError(failure!);
}

/// A label over a control.
class Labelled extends StatelessWidget {
  const Labelled(this.label, this.child, {super.key, this.hint});

  final String label;
  final Widget child;
  final String? hint;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (label.isNotEmpty) ...[
          Text(label, style: context.type.labelMedium?.copyWith(color: context.colors.textSecondary)),
          const SizedBox(height: 4),
        ],
        child,
        if (hint != null && hint!.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: SheetHint(hint!)),
      ],
    ),
  );
}

class AdminInput extends StatelessWidget {
  const AdminInput({
    super.key,
    required this.label,
    required this.controller,
    this.hint = '',
    this.help,
    this.obscure = false,
    this.lines = 1,
    this.number = false,
    this.mono = false,
    this.readOnly = false,
    this.maxLength,
    this.onChanged,
  });

  final String label;
  final TextEditingController controller;
  final String hint;
  final String? help;
  final bool obscure;
  final int lines;
  final bool number;
  final bool mono;
  final bool readOnly;
  final int? maxLength;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) => Labelled(
    label,
    Semantics(
      label: label,
      child: TextField(
        controller: controller,
        obscureText: obscure,
        readOnly: readOnly,
        autocorrect: false,
        enableSuggestions: !obscure,
        autofillHints: const [],
        minLines: lines,
        maxLines: lines == 1 ? 1 : lines + 4,
        maxLength: maxLength,
        keyboardType: number ? const TextInputType.numberWithOptions(decimal: true) : null,
        style: context.type.bodyMedium?.copyWith(color: context.colors.textPrimary, fontFamily: mono ? 'Menlo' : null),
        decoration: sheetField(context, hint).copyWith(counterText: ''),
        onChanged: onChanged,
      ),
    ),
    hint: help,
  );
}

class AdminSelect<T> extends StatelessWidget {
  const AdminSelect({
    super.key,
    required this.label,
    required this.value,
    required this.items,
    this.onChanged,
    this.help,
  });

  final String label;
  final T value;
  final List<(T, String)> items;

  /// Null where the person may only read it.
  final ValueChanged<T>? onChanged;
  final String? help;

  @override
  Widget build(BuildContext context) => Labelled(
    label,
    InputDecorator(
      decoration: sheetField(context, '').copyWith(contentPadding: const EdgeInsets.symmetric(horizontal: 12)),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: value,
          isExpanded: true,
          borderRadius: BorderRadius.circular(12),
          style: context.type.bodyMedium?.copyWith(color: context.colors.textPrimary),
          items: [
            for (final (v, text) in items)
              DropdownMenuItem(
                value: v,
                child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            // A value this app does not know is still shown as what it is.
            if (!items.any((i) => i.$1 == value)) DropdownMenuItem(value: value, child: Text('$value')),
          ],
          onChanged: onChanged == null
              ? null
              : (v) {
                  if (v is T && v != value) onChanged!(v);
                },
        ),
      ),
    ),
    hint: help,
  );
}

/// Choices with a sentence each, the chosen one ticked.
class AdminChoices extends StatelessWidget {
  const AdminChoices({super.key, required this.choices, required this.value, required this.onChanged, this.current});

  final List<(String, String, String)> choices;
  final String value;
  final String? current;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      children: [
        for (final (v, label, desc) in choices)
          Semantics(
            button: true,
            selected: v == value,
            child: InkWell(
              key: ValueKey('choice:$v'),
              borderRadius: BorderRadius.circular(10),
              onTap: () => onChanged(v),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Icon(
                        v == value ? Icons.radio_button_checked_rounded : Icons.radio_button_unchecked_rounded,
                        size: 20,
                        color: v == value ? c.textPrimary : c.textMuted,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              v == current ? '$label · ${context.t('person.current')}' : label,
                              style: context.type.bodyMedium?.copyWith(color: c.textPrimary),
                            ),
                            if (desc.isNotEmpty) SheetHint(desc),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// A switch with its name and what it does.
class AdminSwitch extends StatelessWidget {
  const AdminSwitch({super.key, required this.title, required this.value, required this.onChanged, this.text = ''});

  final String title;
  final String text;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => SwitchListTile.adaptive(
    contentPadding: EdgeInsets.zero,
    dense: true,
    title: Text(title, style: context.type.bodyMedium?.copyWith(color: context.colors.textPrimary)),
    subtitle: text.isEmpty ? null : SheetHint(text),
    value: value,
    onChanged: onChanged,
  );
}

/// A state as a small dot; the word for it stands in the line beside it.
class Dot extends StatelessWidget {
  const Dot(this.color, {super.key});

  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: 8,
    height: 8,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}

/// A step the app's key may not take: the server's own words, and the address
/// to sign in at.
class BrowserStep extends StatelessWidget {
  const BrowserStep({super.key, required this.words, required this.address});

  /// What the server answers a key with (internal/httpapi).
  static const sessionOnly =
      'an API key cannot do this — sign in in the browser (a key must not be able to mint or replace itself)';
  static const password = 'an API key cannot change the password — sign in in the browser';

  final String words;
  final Uri address;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [SheetHint(words), CopyLine('$address')]),
  );
}

/// A line to take elsewhere: selectable, with a mark that copies it.
class CopyLine extends StatelessWidget {
  const CopyLine(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(child: SheetCode(text)),
      IconButton(
        tooltip: context.t('platform.copy'),
        constraints: const BoxConstraints(minWidth: 40, minHeight: 44),
        icon: Icon(Icons.copy_rounded, size: 18, color: context.colors.textMuted),
        onPressed: () => Clipboard.setData(ClipboardData(text: text)),
      ),
    ],
  );
}

/// The card's one main thing to do.
class MainButton extends StatelessWidget {
  const MainButton({super.key, required this.label, required this.onPressed, this.quiet = false});

  final String label;
  final VoidCallback? onPressed;
  final bool quiet;

  @override
  Widget build(BuildContext context) {
    final style = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size(44, 44)),
      padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 20)),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: quiet
          ? OutlinedButton(style: style, onPressed: onPressed, child: Text(label))
          : FilledButton(style: style, onPressed: onPressed, child: Text(label)),
    );
  }
}

/// The words for what a role may do; literal keys, so the catalogue tool sees them.
String roleDescription(BuildContext context, String role) => switch (role) {
  'org_admin' => context.t('users.roleDesc.org_admin'),
  'agent_owner' => context.t('users.roleDesc.agent_owner'),
  'security' => context.t('users.roleDesc.security'),
  'auditor' => context.t('users.roleDesc.auditor'),
  'controlling' => context.t('users.roleDesc.controlling'),
  _ => '',
};

const allRoles = ['org_admin', 'agent_owner', 'security', 'auditor', 'controlling', 'member'];
