import 'package:flutter/material.dart';

import '../i18n.dart';
import '../screens/agent_parts.dart';
import 'kit.dart';
import 'targets_bits.dart';
import 'targets_setup.dart';

/// A target system as GET /targets lists it.
class TargetPlugin {
  TargetPlugin(this.raw);

  final Map<String, dynamic> raw;

  String get name => str(raw['name']);
  String get label => str(raw['label']);
  String get title => label.isEmpty ? name : label;
  String get description => str(raw['description']);
  String get kind => str(raw['kind']);
  String get category => str(raw['category']);
  String get setupDoc => str(raw['setup_doc']);
  bool get enabled => flag(raw['enabled']);

  /// It works in the account of whoever gave the task (#985): nothing to set
  /// up here.
  bool get personal => flag(raw['personal']);
  String get url => str(obj(raw['manifest'])['url']);
  String get host => Uri.tryParse(url)?.host ?? '';
  List<Map<String, dynamic>> get tools => objs(obj(raw['manifest'])['tools']);

  /// Only what somebody added here can be taken away again.
  bool get deletable => kind == 'custom' || kind == 'mcp';
}

String kindLabel(String kind) => switch (kind) {
  'custom' => 'targets.kindCustom',
  'mcp' => 'targets.kindMcp',
  'wasm' => 'targets.kindWasm',
  _ => 'targets.kindBuiltin',
};

class TargetDetailPage extends StatefulWidget {
  const TargetDetailPage(this.admin, this.name, {super.key});

  final Admin admin;
  final String name;

  @override
  State<TargetDetailPage> createState() => _TargetDetailPageState();
}

class _TargetDetailPageState extends State<TargetDetailPage> with AdminReads {
  TargetPlugin? _plugin;
  final _token = TextEditingController();

  String get _path => '/targets/${Uri.encodeComponent(widget.name)}';

  @override
  Future<void> read() async {
    _plugin = [
      for (final j in objs(await widget.admin.api.get('/targets'))) TargetPlugin(j),
    ].where((p) => p.name == widget.name).firstOrNull;
  }

  @override
  void dispose() {
    _token.dispose();
    super.dispose();
  }

  Future<void> _delete() async {
    final yes = await confirmDanger(
      context,
      title: context.t('targets.delete'),
      text: context.t('targets.deleteConfirm', args: {'name': widget.name}),
      yes: context.t('targets.delete'),
    );
    if (!yes || !mounted) return;
    // Not through run(): there is nothing left to read afterwards.
    setState(() => busy = true);
    try {
      await widget.admin.api.delete(_path);
      if (mounted) Navigator.of(context).pop();
    } on Exception catch (e) {
      if (mounted) {
        setState(() {
          error = '$e';
          busy = false;
        });
      }
    }
  }

  Future<void> _discover() async {
    final token = _token.text;
    final ok = await run(() => widget.admin.api.post('$_path/discover', {if (token.isNotEmpty) 'token': token}));
    if (ok && mounted) _token.clear();
  }

  @override
  Widget build(BuildContext context) {
    final p = _plugin;
    final canEdit = widget.admin.me.isSecurity;
    return AdminPage(
      title: p?.title ?? widget.name,
      error: error,
      loading: loading,
      onRefresh: reload,
      children: [
        if (p != null) ...[
          SheetCard(
            title: context.t('targets.about'),
            action: StateWord(context.t(p.enabled ? 'targets.active' : 'targets.inactive')),
            children: [
              SheetHint('${p.name} · ${context.t(kindLabel(p.kind))}'),
              if (p.url.isNotEmpty) SheetCode(p.url),
              if (p.description.isNotEmpty) ...[const SizedBox(height: 6), SheetHint(p.description)],
              if (p.personal) ...[const SizedBox(height: 6), SheetHint(context.t('connect.targetsHint'))],
              if (canEdit) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 16,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilledButton(
                      key: const ValueKey('target-toggle'),
                      onPressed: busy ? null : () => run(() => widget.admin.api.patch(_path, {'enabled': !p.enabled})),
                      child: Text(context.t(p.enabled ? 'targets.deactivate' : 'targets.activate')),
                    ),
                    if (!p.personal)
                      SheetLink(
                        key: const ValueKey('target-wizard'),
                        label: context.t('targets.wizard.open'),
                        quiet: true,
                        onTap: () async {
                          await openAdminPage<void>(context, TargetSetupPage(widget.admin, p.name));
                          if (mounted) await reload();
                        },
                      ),
                    if (p.deletable)
                      SheetLink(
                        key: const ValueKey('target-delete'),
                        label: context.t('targets.delete'),
                        danger: true,
                        quiet: true,
                        onTap: busy ? null : _delete,
                      ),
                  ],
                ),
              ],
            ],
          ),
          if (p.setupDoc.isNotEmpty) SheetCard(title: context.t('targets.setup'), children: [SheetCode(p.setupDoc)]),
          if (p.kind == 'mcp')
            SheetCard(
              title: context.t('targets.toolCount', args: {'count': p.tools.length}),
              children: [
                if (p.tools.isEmpty) SheetHint(context.t('targets.noTools')),
                SheetRows([
                  for (final t in p.tools)
                    SheetLine(
                      title: str(t['name']),
                      small: str(t['description']).isEmpty ? null : str(t['description']).split('\n').first,
                    ),
                ]),
                if (canEdit) ...[
                  AdminField(_token, name: 'target-token', hint: context.t('targets.tokenPlaceholder'), secret: true),
                  SheetLink(
                    key: const ValueKey('target-discover'),
                    label: context.t('targets.updateTools'),
                    quiet: true,
                    onTap: busy ? null : _discover,
                  ),
                ],
              ],
            ),
        ],
      ],
    );
  }
}
