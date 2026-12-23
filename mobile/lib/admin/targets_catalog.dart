import 'dart:convert';

import 'package:flutter/material.dart';

import '../api.dart';
import '../i18n.dart';
import '../icons.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'kit.dart';
import 'targets_bits.dart';
import 'targets_detail.dart';

/// The plugin catalogue (spec/22). Every entry says who publishes it and where
/// it comes from; installing happens on a press and never by itself.
class CatalogTab extends StatefulWidget {
  const CatalogTab(this.admin, {super.key, required this.query, required this.canEdit, required this.onChanged});

  final Admin admin;
  final String query;
  final bool canEdit;
  final Future<void> Function() onChanged;

  @override
  State<CatalogTab> createState() => _CatalogTabState();
}

class _CatalogTabState extends State<CatalogTab> with AdminReads {
  Map<String, dynamic>? _view;

  /// What went wrong per entry: a digest that does not match belongs unshortened
  /// beside the plugin that was pressed.
  final _failed = <String, String>{};
  String? _installing;

  @override
  Future<void> read() async => _view = obj(await widget.admin.api.get('/marketplace'));

  Future<void> _install(String name) async {
    setState(() {
      _installing = name;
      _failed.remove(name);
    });
    try {
      await widget.admin.api.post('/marketplace/${Uri.encodeComponent(name)}/install', const {});
      await reload();
      await widget.onChanged();
    } on ApiException catch (e) {
      _failed[name] = e.message;
    } finally {
      if (mounted) setState(() => _installing = null);
    }
  }

  Future<void> _remove(String name, String label) async {
    final yes = await confirmDanger(
      context,
      title: context.t('catalog.removeTitle', args: {'name': label}),
      text: context.t('catalog.removeBody'),
      yes: context.t('catalog.remove'),
    );
    if (!yes || !mounted) return;
    if (await run(() => widget.admin.api.delete('/targets/${Uri.encodeComponent(name)}'))) await widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final view = _view;
    if (view == null) {
      return Padding(
        padding: const EdgeInsets.only(top: 10),
        child: error != null ? SheetError(error!) : SheetHint(context.t('catalog.loading')),
      );
    }
    if (!flag(view['enabled'])) {
      return SheetCard(title: context.t('catalog.disabled'), children: [SheetHint(context.t('catalog.disabledHint'))]);
    }
    final q = widget.query;
    final entries = [
      for (final e in objs(view['entries']))
        if (q.isEmpty ||
            '${str(e['name'])}\n${str(e['label'])}\n${str(e['description'])}\n${str(e['publisher'])}'
                .toLowerCase()
                .contains(q))
          e,
    ];
    final fetched = DateTime.tryParse(str(view['fetched_at']))?.toLocal();
    final host = Uri.tryParse(str(view['source']))?.host ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetHint(
          [
            '${context.t('catalog.source')} ${host.isEmpty ? str(view['source']) : host}',
            if (fetched != null)
              context.t('catalog.fetched', args: {'time': TimeOfDay.fromDateTime(fetched).format(context)}),
          ].join(' · '),
        ),
        if (str(view['error']).isNotEmpty) SheetError('${context.t('catalog.stale')} ${str(view['error'])}'),
        if (error != null) SheetError(error!),
        if (entries.isEmpty) SheetHint(context.t('catalog.empty')),
        for (final e in entries) _card(context, e),
      ],
    );
  }

  /// The badge the catalogue embeds; anything that is not a readable raster
  /// image falls back to the plain mark.
  Widget _icon(String data) {
    final at = data.indexOf('base64,');
    final plain = Icon(AppIcons.box.of(context), size: 18, color: context.colors.textSecondary);
    if (at < 0 || data.startsWith('data:image/svg')) return plain;
    try {
      return Image.memory(
        base64Decode(data.substring(at + 7)),
        width: 18,
        height: 18,
        errorBuilder: (_, _, _) => plain,
      );
    } on FormatException {
      return plain;
    }
  }

  Widget _card(BuildContext context, Map<String, dynamic> e) {
    final name = str(e['name']);
    final label = str(e['label']).isEmpty ? name : str(e['label']);
    final builtin = str(e['kind']) == 'builtin';
    final installed = flag(e['installed']);
    final update = installed && flag(e['update_available']);
    final homepage = Uri.tryParse(str(e['homepage']));
    final busyHere = _installing == name;
    final mayPress = widget.canEdit && _installing == null && !busy;
    final state = builtin
        ? context.t('catalog.shipped')
        : installed
        ? (update ? null : context.t('catalog.installed', args: {'v': str(e['installed_version'])}))
        : flag(e['installed_elsewhere'])
        ? context.t('catalog.taken')
        : null;
    return SheetCard(
      title: label,
      action: Padding(padding: const EdgeInsets.only(left: 8), child: _icon(str(e['icon']))),
      children: [
        SheetHint(
          [
            context.t(kindLabel(str(e['kind']))),
            '${context.t('catalog.by')} ${str(e['publisher'])}',
            if (str(e['license']).isNotEmpty) str(e['license']),
            if (str(e['version']).isNotEmpty) 'v${str(e['version'])}',
            if (builtin && str(e['builtin_since']).isNotEmpty)
              context.t('catalog.since', args: {'v': str(e['builtin_since'])}),
          ].join(' · '),
        ),
        if (str(e['description']).isNotEmpty) ...[
          const SizedBox(height: 4),
          SheetMore(str(e['description']), lines: 3),
        ],
        if (str(e['deprecated']).isNotEmpty) SheetError(str(e['deprecated'])),
        if (state != null) Padding(padding: const EdgeInsets.only(top: 6), child: StateWord(state)),
        if (!builtin && !installed && flag(e['installed_elsewhere'])) SheetHint(context.t('catalog.takenHint')),
        Wrap(
          spacing: 20,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (widget.canEdit && !builtin && (update || (!installed && !flag(e['installed_elsewhere']))))
              SheetLink(
                key: ValueKey('catalog-install:$name'),
                label: busyHere
                    ? context.t('catalog.installing')
                    : update
                    ? context.t('catalog.update', args: {'v': str(e['version'])})
                    : context.t('catalog.install'),
                quiet: true,
                onTap: mayPress ? () => _install(name) : null,
              ),
            if (homepage != null && (homepage.scheme == 'https' || homepage.scheme == 'http'))
              SheetLink(
                key: ValueKey('catalog-source:$name'),
                label: context.t('catalog.source2'),
                quiet: true,
                onTap: () => openOrSay(context, homepage),
              ),
            if (installed && widget.canEdit)
              SheetLink(
                key: ValueKey('catalog-remove:$name'),
                label: context.t('catalog.remove'),
                danger: true,
                quiet: true,
                onTap: mayPress ? () => _remove(name, label) : null,
              ),
          ],
        ),
        if (_failed[name] != null) SheetError(_failed[name]!),
        if (!builtin && !installed) SheetHint(context.t('catalog.arrivesDisabled')),
      ],
    );
  }
}
