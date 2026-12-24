import 'package:flutter/material.dart';

import '../i18n.dart';
import '../icons.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'kit.dart';
import 'targets_bits.dart';
import 'targets_catalog.dart';
import 'targets_detail.dart';
import 'targets_forms.dart';
import 'targets_setup.dart';
import 'targets_teams.dart';

enum _Tab { available, active, store }

enum _Cat { all, ticketing, code, communication, files, web, dev, other }

/// The connected systems (#884): what this instance has, what is switched on,
/// and the catalogue more is installed from.
class TargetsPage extends StatefulWidget {
  const TargetsPage(this.admin, {super.key});

  final Admin admin;

  @override
  State<TargetsPage> createState() => _TargetsPageState();
}

class _TargetsPageState extends State<TargetsPage> with AdminReads {
  List<TargetPlugin>? _list;
  _Tab _tab = _Tab.available;
  _Cat _cat = _Cat.all;
  final _query = TextEditingController();

  /// Read anew after a pull: the Teams panels and the catalogue read their own.
  int _round = 0;

  bool get _canEdit => widget.admin.me.isSecurity;

  @override
  Future<void> read() async => _list = [for (final j in objs(await widget.admin.api.get('/targets'))) TargetPlugin(j)];

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _open(Widget page) async {
    await openAdminPage<void>(context, page);
    if (mounted) await reload();
  }

  static String _catLabel(_Cat c) => switch (c) {
    _Cat.all => 'targets.cat.all',
    _Cat.ticketing => 'targets.cat.ticketing',
    _Cat.code => 'targets.cat.code',
    _Cat.communication => 'targets.cat.communication',
    _Cat.files => 'targets.cat.files',
    _Cat.web => 'targets.cat.web',
    _Cat.dev => 'targets.cat.dev',
    _Cat.other => 'targets.cat.other',
  };

  static _Cat _catOf(TargetPlugin p) =>
      _Cat.values.where((c) => c != _Cat.all && c.name == p.category).firstOrNull ?? _Cat.other;

  @override
  Widget build(BuildContext context) {
    final list = _list ?? const <TargetPlugin>[];
    final active = list.where((p) => p.enabled).length;
    final q = _query.text.trim().toLowerCase();
    final cat = list.any((p) => _catOf(p) == _cat) ? _cat : _Cat.all;
    final shown = [
      for (final p in list)
        if ((_tab == _Tab.available || p.enabled) &&
            (_tab != _Tab.available || cat == _Cat.all || _catOf(p) == cat) &&
            (q.isEmpty || '${p.name}\n${p.label}\n${p.description}'.toLowerCase().contains(q)))
          p,
    ]..sort((a, b) => a.enabled == b.enabled ? a.title.compareTo(b.title) : (a.enabled ? -1 : 1));
    // A workspace (#948) connects what is there; it has no Teams bot, no store
    // and no systems of its own.
    final personal = widget.admin.me.personal;
    return AdminPage(
      title: context.t('place.connections'),
      intro: context.t(personal ? 'personal.connections' : 'targets.desc'),
      error: error,
      loading: loading,
      width: 900,
      onRefresh: () {
        setState(() => _round++);
        return reload();
      },
      children: [
        if (!personal) TeamsPanels(widget.admin, key: ValueKey('teams:$_round')),
        const SizedBox(height: 14),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: CapsuleTabs(
            name: 'targets',
            selected: _tab,
            onSelect: (t) => setState(() => _tab = t),
            tabs: [
              (_Tab.available, context.t('targets.tabAvailable')),
              (_Tab.active, context.t('targets.tabActive', args: {'count': active})),
              if (!personal) (_Tab.store, context.t('targets.tabStore')),
            ],
          ),
        ),
        if (list.isNotEmpty || _tab == _Tab.store)
          AdminField(
            _query,
            name: 'targets-search',
            hint: context.t('targets.search'),
            onChanged: (_) => setState(() {}),
          ),
        if (_tab == _Tab.available && list.isNotEmpty)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: CapsuleTabs(
              name: 'targets-cat',
              small: true,
              selected: cat,
              onSelect: (c) => setState(() => _cat = c),
              tabs: [
                for (final c in _Cat.values)
                  if (c == _Cat.all || list.any((p) => _catOf(p) == c))
                    (
                      c,
                      '${context.t(_catLabel(c))} ${c == _Cat.all ? list.length : list.where((p) => _catOf(p) == c).length}',
                    ),
              ],
            ),
          ),
        if (_tab == _Tab.store)
          CatalogTab(widget.admin, key: ValueKey('catalog:$_round'), query: q, canEdit: _canEdit, onChanged: reload)
        else ...[
          if (list.isNotEmpty) SheetHint(context.t('targets.summary', args: {'total': list.length, 'active': active})),
          if (shown.isNotEmpty)
            SheetBox(
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: SheetRows([for (final p in shown) _row(context, p)]),
            ),
          if (_list != null && list.isEmpty) SheetHint(context.t('targets.noTargets')),
          if (list.isNotEmpty && shown.isEmpty) ...[
            const SizedBox(height: 10),
            SheetHint(context.t(_tab == _Tab.active && q.isEmpty ? 'targets.noneActive' : 'targets.noMatch')),
            if (_tab == _Tab.active && q.isEmpty)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: SheetLink(
                  label: context.t('targets.toAvailable'),
                  quiet: true,
                  onTap: () => setState(() => _tab = _Tab.available),
                ),
              ),
          ],
        ],
        if (_canEdit && !personal && _tab == _Tab.available)
          SheetCard(
            title: context.t('targets.ownTarget'),
            children: [
              SheetHint(context.t('targets.connectHint')),
              Wrap(
                spacing: 20,
                children: [
                  SheetLink(
                    key: const ValueKey('targets-manifest'),
                    label: context.t('targets.uploadManifest'),
                    quiet: true,
                    onTap: () => _open(ManifestPage(widget.admin)),
                  ),
                  SheetLink(
                    key: const ValueKey('targets-mcp'),
                    label: context.t('targets.addMcp'),
                    quiet: true,
                    onTap: () => _open(McpPage(widget.admin)),
                  ),
                ],
              ),
            ],
          ),
        if (!_canEdit)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: SheetHint(context.t('targets.noAccess', args: {'role': widget.admin.me.role})),
          ),
      ],
    );
  }

  SheetLine _row(BuildContext context, TargetPlugin p) => SheetLine(
    key: ValueKey('target:${p.name}'),
    title: p.title,
    small: [
      context.t(kindLabel(p.kind)),
      context.t(_catLabel(_catOf(p))),
      if (p.host.isNotEmpty) p.host,
      if (p.kind == 'mcp') context.t('targets.toolCount', args: {'count': p.tools.length}),
    ].join(' · '),
    below: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _open(TargetDetailPage(widget.admin, p.name)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (p.description.isNotEmpty)
            Text(
              p.description,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: context.type.bodySmall?.copyWith(color: context.colors.textSecondary),
            ),
          const SizedBox(height: 4),
          StateWord(
            context.t(p.enabled ? 'targets.active' : 'targets.inactive'),
            tone: p.enabled ? context.colors.textSuccess : null,
          ),
        ],
      ),
    ),
    onTap: () => _open(TargetDetailPage(widget.admin, p.name)),
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_canEdit)
          SheetIcon(
            key: ValueKey('target-setup:${p.name}'),
            icon: AppIcons.sliders,
            label: context.t('targets.wizard.open'),
            onTap: () => _open(TargetSetupPage(widget.admin, p.name)),
          ),
        ExcludeSemantics(child: Icon(AppIcons.chevron.of(context), size: 16, color: context.colors.textMuted)),
      ],
    ),
  );
}
