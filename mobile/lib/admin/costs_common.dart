import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../api.dart';
import '../face.dart';
import '../models.dart';
import '../screens/agent_panel.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'kit.dart';

/// What the pages of costs and supervision (#884) share.

List<Map<String, dynamic>> jsonList(Object? v) => [
  if (v is List)
    for (final e in v)
      if (e is Map<String, dynamic>) e,
];

Map<String, dynamic> jsonMap(Object? v) => v is Map<String, dynamic> ? v : const {};

int jsonInt(Object? v) => v is num ? v.toInt() : 0;

/// As the web writes counts: exact below ten thousand, then k and M.
String fmtCount(num n, String language) {
  final v = n.round();
  if (v < 10000) return fmtExact(v, language);
  String short(double x) => NumberFormat('#,##0.#', language).format(x);
  if (v < 1000000) return '${short(v / 1000)} k';
  if (v < 1000000000) return '${short(v / 1000000)} M';
  return '${short(v / 1000000000)} ${language == 'de' ? 'Mrd' : 'B'}';
}

String fmtExact(num n, String language) => NumberFormat.decimalPattern(language).format(n.round());

/// A moment in local time; today's without the date.
String fmtWhen(Object? iso, String language, {bool seconds = false}) {
  final at = DateTime.tryParse('${iso ?? ''}')?.toLocal();
  if (at == null) return '';
  final time = seconds ? DateFormat.Hms(language) : DateFormat.Hm(language);
  final now = DateTime.now();
  if (at.year == now.year && at.month == now.month && at.day == now.day) return time.format(at);
  return '${DateFormat.yMd(language).format(at)} ${time.format(at)}';
}

/// What the web refetches on a timer. A poll that fails says nothing and
/// leaves the last answer — and whatever a change just reported — standing.
mixin AdminPolls<T extends StatefulWidget> on AdminReads<T> {
  Timer? _timer;

  Duration get every;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(every, (_) async {
      try {
        await read();
        if (mounted) setState(() {});
      } on ApiException {
        // Kept: the next poll or a pull says it.
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

/// One choice of a list, as a capsule that opens a menu.
class PickButton extends StatelessWidget {
  const PickButton({
    super.key,
    required this.label,
    required this.value,
    required this.options,
    required this.onPick,
    this.menuKey,
  });

  final String label;
  final String value;
  final List<(String, String)> options;
  final ValueChanged<String> onPick;
  final String? menuKey;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    var shown = '';
    for (final (v, text) in options) {
      if (v == value) shown = text;
    }
    return Semantics(
      button: true,
      label: '$label: $shown',
      child: PopupMenuButton<String>(
        key: menuKey == null ? null : ValueKey<String>(menuKey!),
        tooltip: label,
        initialValue: value,
        onSelected: onPick,
        itemBuilder: (_) => [
          for (final (v, text) in options) PopupMenuItem(key: ValueKey('pick:$v'), value: v, child: Text(text)),
        ],
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Center(
            widthFactor: 1,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(color: c.fill, borderRadius: BorderRadius.circular(999)),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(shown, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.type.labelMedium),
                  ),
                  const SizedBox(width: 4),
                  Icon(Icons.unfold_more_rounded, size: 16, color: c.textMuted),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A state as a short word with its dot.
class StatusDot extends StatelessWidget {
  const StatusDot(this.text, {super.key, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 7,
        height: 7,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      ),
      const SizedBox(width: 6),
      Flexible(child: Text(text, style: context.type.labelSmall)),
    ],
  );
}

/// A label with a switch: one filter.
class SwitchLine extends StatelessWidget {
  const SwitchLine({super.key, required this.label, required this.value, required this.onChanged});

  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(child: Text(label, style: context.type.bodySmall)),
        const SizedBox(width: 8),
        Switch.adaptive(value: value, onChanged: onChanged),
      ],
    ),
  );
}

/// The agent's panel over the page, where the web links to the agent.
Future<void> openAgent(
  BuildContext context,
  Admin admin, {
  required String id,
  required String name,
  required String slug,
  AgentPanelTab tab = AgentPanelTab.profile,
}) async {
  final open = ValueNotifier(tab);
  await openAdminPage<void>(
    context,
    AgentPanel(
      api: admin.api,
      me: admin.me,
      agentId: id,
      name: name,
      slug: slug,
      faceState: FaceState.sleeping,
      tab: open,
    ),
  );
}

String agentName(Agent a) => a.displayName.isEmpty ? a.slug : a.displayName;

/// An empty card's sentence.
class Quiet extends StatelessWidget {
  const Quiet(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) =>
      Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: SheetHint(text));
}
