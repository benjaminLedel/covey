import 'dart:async';

import 'package:flutter/material.dart';

import '../admin/targets_bits.dart' show openBrowser;
import '../api.dart';
import '../chrome.dart';
import '../i18n.dart';
import '../icons.dart';
import '../theme.dart';
import '../ui.dart';

/// The help (#951): the topics of the web's drawer, in the same words.
/// Below them the introduction and the way to the source.
class HelpScreen extends StatefulWidget {
  const HelpScreen({super.key, required this.api, this.onTour});

  final CoveyApi api;

  /// Starts the tour again; null where there is none.
  final VoidCallback? onTour;

  @override
  State<HelpScreen> createState() => _HelpScreenState();
}

class _HelpScreenState extends State<HelpScreen> {
  /// Where the instance has its source; empty until read.
  String _source = '';

  @override
  void initState() {
    super.initState();
    widget.api.source().then((s) {
      if (mounted) setState(() => _source = s);
    }, onError: (_) {});
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final topics = [
      (context.t('help.topics.talk.title'), context.t('help.topics.talk.text')),
      (context.t('help.topics.needed.title'), context.t('help.topics.needed.text')),
      (context.t('help.topics.browser.title'), context.t('help.topics.browser.text')),
      (context.t('help.topics.regular.title'), context.t('help.topics.regular.text')),
      (context.t('help.topics.hire.title'), context.t('help.topics.hire.text')),
      (context.t('help.topics.where.title'), context.t('help.topics.where.text')),
      (context.t('help.topics.access.title'), context.t('help.topics.access.text')),
      (context.t('help.topics.view.title'), context.t('help.topics.view.text')),
    ];
    return Scaffold(
      appBar: ChromeAppBar(title: Text(context.t('help.title'))),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(0, 8, 0, 32),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: Column(
                children: [
                  InsetGroup(
                    dividerIndent: 16,
                    children: [
                      for (final (title, text) in topics)
                        Theme(
                          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                          child: Material(
                            type: MaterialType.transparency,
                            child: ExpansionTile(
                              initiallyExpanded: title == topics.first.$1,
                              title: Text(title, style: context.type.titleMedium),
                              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                              expandedCrossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SelectionArea(
                                  child: Text(
                                    text,
                                    style: context.type.bodyMedium?.copyWith(color: c.textSecondary, height: 1.5),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  if (widget.onTour != null || _source.isNotEmpty)
                    InsetGroup(
                      dividerIndent: 16,
                      children: [
                        if (widget.onTour != null)
                          GroupRow(
                            key: const ValueKey('help-tour'),
                            title: context.t('tour.titel'),
                            trailing: Icon(AppIcons.chevron.of(context), color: c.textMuted, size: 20),
                            onTap: () {
                              Navigator.of(context).pop();
                              widget.onTour!();
                            },
                          ),
                        if (_source.isNotEmpty)
                          GroupRow(
                            title: context.t('github.star'),
                            subtitle: context.t('github.hint'),
                            trailing: Icon(AppIcons.star.of(context), color: c.textMuted, size: 20),
                            onTap: () => unawaited(openBrowser(Uri.parse(_source))),
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
