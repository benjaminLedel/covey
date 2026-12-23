import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../chat_files.dart' show saveFile;
import '../i18n.dart';
import '../icons.dart';
import '../screens/agent_parts.dart';
import 'kit.dart';
import 'targets_bits.dart';
import 'templates_forms.dart';

/// The agent templates (#884): look into one, make an agent from it, keep an
/// agent as one, take a bundle out as a file or bring one in.
class TemplatesPage extends StatefulWidget {
  const TemplatesPage(this.admin, {super.key});

  final Admin admin;

  @override
  State<TemplatesPage> createState() => _TemplatesPageState();
}

class _TemplatesPageState extends State<TemplatesPage> with AdminReads {
  List<Map<String, dynamic>>? _list;
  String? _language;

  bool get _canManage => widget.admin.me.isOrgAdmin || widget.admin.me.role == 'agent_owner';

  @override
  Future<void> read() async =>
      _list = objs(await widget.admin.api.get('/templates?lang=${Uri.encodeComponent(_language ?? 'en')}'));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The bundled templates come in the reader's language.
    final language = Strings.of(context).language;
    final changed = _language != null && _language != language;
    _language = language;
    if (changed) reload();
  }

  Future<void> _open(Widget page) async {
    await openAdminPage<void>(context, page);
    if (mounted) await reload();
  }

  Future<void> _delete(Map<String, dynamic> t) async {
    final yes = await confirmDanger(
      context,
      title: context.t('templates.deleteConfirm', args: {'name': str(t['name'])}),
      yes: context.t('templates.delete'),
    );
    if (yes && mounted) {
      await run(() => widget.admin.api.delete('/templates/${Uri.encodeComponent(str(t['id']))}'));
    }
  }

  Future<void> _export(Map<String, dynamic> t) async {
    final messenger = ScaffoldMessenger.of(context);
    final saved = context.t('mobile.gespeichert');
    final failed = context.t('mobile.nichtGespeichert');
    final slug = slugify(str(t['name']));
    final bytes = Uint8List.fromList(utf8.encode(const JsonEncoder.withIndent('  ').convert(t['bundle'])));
    try {
      final where = await saveFile(
        fileName: '${slug.isEmpty ? 'template' : slug}.covey-agent.json',
        bytes: bytes,
        mimeType: 'application/json',
      );
      if (where != null) messenger.showSnackBar(SnackBar(content: Text(saved)));
    } on PlatformException {
      messenger.showSnackBar(SnackBar(content: Text(failed)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = _list;
    return AdminPage(
      title: context.t('nav.templates'),
      error: error,
      loading: loading,
      onRefresh: reload,
      children: [
        if (_canManage)
          Wrap(
            spacing: 20,
            children: [
              SheetLink(
                key: const ValueKey('templates-import'),
                label: context.t('dashboard.importBundle'),
                quiet: true,
                onTap: () => _open(BundleImportPage(widget.admin)),
              ),
              SheetLink(
                key: const ValueKey('templates-from-agent'),
                label: context.t('agent.config.saveTemplate'),
                quiet: true,
                onTap: () => _open(SaveTemplatePage(widget.admin)),
              ),
            ],
          ),
        for (final t in list ?? const <Map<String, dynamic>>[]) _card(context, t),
        if (list != null && list.isEmpty)
          SheetCard(
            title: context.t('templates.noTemplates'),
            children: [SheetHint(context.t('templates.noTemplatesHint'))],
          ),
      ],
    );
  }

  Widget _card(BuildContext context, Map<String, dynamic> t) {
    final id = str(t['id']);
    final builtin = flag(t['builtin']);
    final agent = obj(obj(t['bundle'])['agent']);
    final runtime = str(agent['runtime']);
    final model = str(agent['model']);
    return SheetCard(
      title: str(t['name']),
      action: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SheetIcon(
            key: ValueKey('template-export:$id'),
            icon: AppIcons.save,
            label: context.t('mobile.templatesExport'),
            onTap: () => _export(t),
          ),
          if (_canManage && !builtin)
            SheetIcon(
              key: ValueKey('template-delete:$id'),
              icon: AppIcons.delete,
              label: context.t('templates.delete'),
              onTap: busy ? null : () => _delete(t),
            ),
        ],
      ),
      children: [
        if (builtin) SheetBadge(context.t('templates.builtinBadge')),
        if (str(t['description']).isNotEmpty) ...[const SizedBox(height: 4), SheetHint(str(t['description']))],
        const SizedBox(height: 4),
        SheetHint(
          [
            'Engine: ${runtime.isEmpty ? '—' : runtime}',
            if (model.isNotEmpty) '${context.t('templates.modelLabel')} $model',
            builtin
                ? context.t('templates.builtinSource')
                : context.t('templates.savedDate', args: {'date': dayOf(context, str(t['created_at']))}),
          ].join(' · '),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 16,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (_canManage)
              FilledButton(
                key: ValueKey('template-use:$id'),
                onPressed: () => _open(UseTemplatePage(widget.admin, t)),
                child: Text(context.t('templates.use')),
              ),
            SheetLink(
              key: ValueKey('template-preview:$id'),
              label: context.t('templates.preview'),
              quiet: true,
              onTap: () => _open(TemplatePreviewPage(widget.admin, t, mayUse: _canManage)),
            ),
          ],
        ),
      ],
    );
  }
}
