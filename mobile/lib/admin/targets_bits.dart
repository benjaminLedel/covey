import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../i18n.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';

/// What the pages of the setup group share (#884): defensive reading of JSON,
/// a labelled field, a state with its dot, and the two ways out of the app.

String str(Object? v) => v is String ? v : '';
bool flag(Object? v) => v == true;
int intOf(Object? v) => v is num ? v.toInt() : 0;
Map<String, dynamic> obj(Object? v) => v is Map<String, dynamic> ? v : const {};
List<Map<String, dynamic>> objs(Object? v) => [
  for (final e in (v is List ? v : const []))
    if (e is Map<String, dynamic>) e,
];
List<String> strs(Object? v) => [
  for (final e in (v is List ? v : const []))
    if (e is String) e,
];

/// A day in the reader's language; empty where the server sent no date.
String dayOf(BuildContext context, String iso) {
  final at = DateTime.tryParse(iso);
  return at == null ? '' : DateFormat.yMd(Strings.of(context).language).format(at.toLocal());
}

/// Swapped in tests.
typedef BrowserOpener = Future<bool> Function(Uri uri);

Future<bool> _systemBrowser(Uri uri) async {
  try {
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}

BrowserOpener openBrowser = _systemBrowser;

/// Opens [uri], and says the address where no browser would.
Future<void> openOrSay(BuildContext context, Uri uri) async {
  final messenger = ScaffoldMessenger.of(context);
  final failed = context.t('mobile.targetsBrowserFailed', args: {'url': '$uri'});
  if (!await openBrowser(uri)) messenger.showSnackBar(SnackBar(content: Text(failed)));
}

Future<void> copyText(BuildContext context, String text) async {
  final messenger = ScaffoldMessenger.of(context);
  final done = context.t('mobile.targetsCopied');
  await Clipboard.setData(ClipboardData(text: text));
  messenger.showSnackBar(SnackBar(content: Text(done)));
}

/// A state as a short word behind a small dot; [tone] only where it matters.
class StateWord extends StatelessWidget {
  const StateWord(this.text, {super.key, this.tone});

  final String text;
  final Color? tone;

  @override
  Widget build(BuildContext context) {
    final color = tone ?? context.colors.textMuted;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(text, style: context.type.labelMedium?.copyWith(color: tone ?? context.colors.textSecondary)),
        ),
      ],
    );
  }
}

/// A field with its name above it and its explanation below. A secret one is
/// masked and kept away from suggestions and autofill.
class AdminField extends StatelessWidget {
  const AdminField(
    this.controller, {
    super.key,
    required this.name,
    this.label,
    this.hint = '',
    this.help,
    this.lines = 1,
    this.mono = false,
    this.secret = false,
    this.enabled = true,
    this.maxLength,
    this.keyboard,
    this.onChanged,
  });

  final TextEditingController controller;

  /// The field's key.
  final String name;
  final String? label;
  final String hint;
  final String? help;
  final int lines;
  final bool mono;
  final bool secret;
  final bool enabled;
  final int? maxLength;
  final TextInputType? keyboard;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) {
    final style = context.type.bodyMedium?.copyWith(color: context.colors.textPrimary);
    final plain = mono || secret;
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (label != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(label!, style: context.type.labelLarge?.copyWith(color: context.colors.textPrimary)),
            ),
          Semantics(
            label: label,
            child: TextField(
              key: ValueKey(name),
              controller: controller,
              enabled: enabled,
              obscureText: secret,
              minLines: lines,
              maxLines: lines == 1 ? 1 : 16,
              maxLength: maxLength,
              keyboardType: keyboard,
              autocorrect: false,
              enableSuggestions: !plain,
              smartQuotesType: plain ? SmartQuotesType.disabled : null,
              smartDashesType: plain ? SmartDashesType.disabled : null,
              onChanged: onChanged,
              style: mono ? style?.copyWith(fontFamily: 'Menlo', fontSize: 12.5, height: 1.45) : style,
              decoration: sheetField(context, hint).copyWith(counterText: ''),
            ),
          ),
          if (help != null) Padding(padding: const EdgeInsets.only(top: 4), child: SheetHint(help!)),
        ],
      ),
    );
  }
}
