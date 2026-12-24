import 'package:flutter/material.dart';

import '../chrome.dart';
import '../i18n.dart';
import '../theme.dart';
import '../ui.dart';

/// The help (#951): the topics of the web's drawer, in the same words.
class HelpScreen extends StatelessWidget {
  const HelpScreen({super.key});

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
              child: InsetGroup(
                dividerIndent: 16,
                children: [
                  for (final (title, text) in topics)
                    Theme(
                      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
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
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
