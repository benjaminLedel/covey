import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../i18n.dart';
import '../icons.dart';
import '../theme.dart';

/// Reporting a message and blocking a person (#1033).

/// What a report can say is wrong, as the server knows it.
const reportReasons = ['offensive', 'sexual', 'dangerous', 'false', 'other'];

/// The message a report is about.
typedef ReportTarget = ({String conversation, String message, String name, bool human});

/// Asks for the reason and sends the report. [personal]: in a personal
/// workspace the operators of the instance get it. true: the author was
/// blocked as well.
Future<bool> showReport(BuildContext context, CoveyApi api, ReportTarget target, {required bool personal}) async =>
    await showDialog<bool>(
      context: context,
      builder: (_) => _Report(api, target, personal: personal),
    ) ??
    false;

class _Report extends StatefulWidget {
  const _Report(this.api, this.target, {required this.personal});

  final CoveyApi api;
  final ReportTarget target;
  final bool personal;

  @override
  State<_Report> createState() => _ReportState();
}

class _ReportState extends State<_Report> {
  final _note = TextEditingController();
  String? _reason;
  bool _block = false;
  bool _busy = false;
  bool _sent = false;
  String? _error;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.api.reportMessage(
        widget.target.conversation,
        widget.target.message,
        reason: _reason!,
        note: _note.text.trim(),
        block: _block,
      );
      if (mounted) setState(() => _sent = true);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final name = {'name': widget.target.name};
    if (_sent) {
      return AlertDialog(
        title: Text(context.t('report.sentTitle')),
        content: Text(context.t(widget.personal ? 'report.sentOperator' : 'report.sentOrg')),
        actions: [
          TextButton(
            key: const ValueKey('report-close'),
            onPressed: () => Navigator.pop(context, _block),
            child: Text(context.t('modal.close')),
          ),
        ],
      );
    }
    return AlertDialog(
      title: Text(context.t('report.title')),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(context.t(widget.personal ? 'report.leadOperator' : 'report.leadOrg', args: name)),
              const SizedBox(height: 14),
              Text(context.t('report.why'), style: context.type.titleSmall),
              RadioGroup<String>(
                groupValue: _reason,
                onChanged: (v) => setState(() => _reason = v),
                child: Column(
                  children: [
                    for (final r in reportReasons)
                      RadioListTile<String>(
                        key: ValueKey('report-$r'),
                        value: r,
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(context.t('report.reason.$r'), style: context.type.bodyMedium),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              TextField(
                controller: _note,
                minLines: 1,
                maxLines: 4,
                maxLength: 1000,
                buildCounter: (_, {required currentLength, required isFocused, maxLength}) => null,
                decoration: InputDecoration(labelText: context.t('report.note')),
              ),
              if (widget.target.human)
                CheckboxListTile(
                  key: const ValueKey('report-block'),
                  value: _block,
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(context.t('report.alsoBlock', args: name), style: context.type.bodyMedium),
                  onChanged: (v) => setState(() => _block = v ?? false),
                ),
              if (_error case final e?) ...[
                const SizedBox(height: 10),
                Semantics(
                  liveRegion: true,
                  child: Text(e, style: context.type.bodySmall?.copyWith(color: context.colors.textDanger)),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context, false),
          child: Text(context.t('modal.cancel')),
        ),
        TextButton(
          key: const ValueKey('report-send'),
          onPressed: _busy || _reason == null ? null : _send,
          child: Text(context.t('report.send')),
        ),
      ],
    );
  }
}

/// The quiet flag beside somebody else's message.
class ReportButton extends StatelessWidget {
  const ReportButton({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: context.t('report.action'),
    child: Semantics(
      button: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: SizedBox(
          width: 40,
          height: 28,
          child: Icon(AppIcons.flag.of(context), size: 15, color: context.colors.textMuted),
        ),
      ),
    ),
  );
}

/// A sentence with the way back, where a block stands.
class BlockedLine extends StatelessWidget {
  const BlockedLine(this.text, {super.key, required this.onUnblock, this.centred = false});

  final String text;
  final VoidCallback onUnblock;
  final bool centred;

  @override
  Widget build(BuildContext context) => Wrap(
    alignment: centred ? WrapAlignment.center : WrapAlignment.start,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      Text(text, style: context.type.bodyMedium?.copyWith(color: context.colors.textMuted)),
      TextButton(key: const ValueKey('unblock'), onPressed: onUnblock, child: Text(context.t('report.unblock'))),
    ],
  );
}
