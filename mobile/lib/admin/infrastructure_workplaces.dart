import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../format.dart';
import '../i18n.dart';
import '../icons.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'kit.dart';
import 'members_parts.dart';

/// A post that may take minutes (fetching an image, replacing a runner). The
/// api's plain post gives up after twenty seconds; the upload's post does not.
Future<Map<String, dynamic>> postSlow(Admin admin, String path, [String json = '{}']) async =>
    object(await admin.api.postBytes(path, Uint8List.fromList(json.codeUnits), 'application/json'));

/// The images agents work in, and the service images allowed beside them.
class Workplaces extends StatelessWidget {
  const Workplaces(this.admin, {super.key});

  final Admin admin;

  @override
  Widget build(BuildContext context) {
    final manages = admin.me.isSecurity;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(padding: const EdgeInsets.only(top: 10), child: SheetHint(context.t('workplaces.desc'))),
        Loaded<List<Map<String, dynamic>>>(
          read: () async => rows(await admin.api.get('/workplaces')),
          builder: (context, list, reload) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final w in list)
                _Workplace(key: ValueKey('wp:${str(w['name'])}'), admin: admin, w: w, reload: reload),
              if (manages) _Add(admin: admin, reload: reload),
            ],
          ),
        ),
        if (manages)
          Loaded<List<Map<String, dynamic>>>(
            read: () async => rows(await admin.api.get('/service-images')),
            builder: (context, list, reload) => _ServiceImages(admin: admin, list: list, reload: reload),
          ),
      ],
    );
  }
}

class _Workplace extends StatefulWidget {
  const _Workplace({super.key, required this.admin, required this.w, required this.reload});

  final Admin admin;
  final Map<String, dynamic> w;
  final Future<void> Function() reload;

  @override
  State<_Workplace> createState() => _WorkplaceState();
}

class _WorkplaceState extends State<_Workplace> with Acting {
  bool _pulling = false;
  List<String>? _problems;
  bool _contents = false;

  Future<void> _pull() async {
    setState(() {
      _pulling = true;
      _problems = null;
    });
    final ok = await act(() async {
      final r = await postSlow(widget.admin, '/workplaces/${str(widget.w['name'])}/pull');
      if (mounted) _problems = strings(r['problems']);
    });
    if (mounted) setState(() => _pulling = false);
    if (ok) await widget.reload();
  }

  Future<void> _delete() async {
    final w = widget.w;
    final yes = await confirmDanger(
      context,
      title: context.t(
        'workplaces.deleteTitle',
        args: {'name': str(w['label']).isEmpty ? str(w['name']) : str(w['label'])},
      ),
      text: context.t('workplaces.deleteBody'),
      yes: context.t('workplaces.delete'),
    );
    if (!yes || !mounted) return;
    final ok = await act(() => widget.admin.api.delete('/workplaces/${str(w['name'])}'));
    if (ok) await widget.reload();
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.w;
    final manages = widget.admin.me.isSecurity;
    final image = str(w['image']);
    final at = image.indexOf('@sha256:');
    final digest = at < 0 || image.length < at + 20 ? '' : image.substring(at + 8, at + 20);
    final available = w['available'];
    final agents = [for (final a in rows(w['agents'])) str(a['display_name'])];
    final stale = [for (final a in rows(w['stale'])) str(a['display_name'])];
    final pull = w['last_pull'] is Map ? object(w['last_pull']) : null;
    final provides = w['provides'] is Map ? object(w['provides']) : null;
    return SheetCard(
      title: str(w['label']).isEmpty ? str(w['name']) : str(w['label']),
      action: w['kind'] == 'own' && manages
          ? SheetIcon(icon: AppIcons.delete, label: context.t('workplaces.delete'), onTap: busy ? null : _delete)
          : null,
      children: [
        Row(
          children: [
            if (available is bool) ...[
              Dot(available ? context.colors.textSuccess : context.colors.textSecondary),
              const SizedBox(width: 6),
            ],
            Expanded(
              child: SheetHint(
                [
                  if (w['default'] == true) context.t('workplaces.default'),
                  if (available == true) context.t('workplaces.present'),
                  if (available == false) context.t('workplaces.absent'),
                  agents.isEmpty
                      ? context.t('workplaces.nobody')
                      : '${context.t('workplaces.worksHere')} ${agents.join(', ')}',
                ].join(' · '),
              ),
            ),
          ],
        ),
        if (stale.isNotEmpty) SheetError(context.t('workplaces.stale', args: {'agents': stale.join(', ')})),
        if (str(w['description']).isNotEmpty) SheetHint(str(w['description'])),
        const SizedBox(height: 6),
        SheetHint(
          [
            '${context.t('workplaces.image')} ${str(w['tag']).isEmpty ? image : str(w['tag'])}',
            if (digest.isNotEmpty) '@$digest…',
            if (strings(w['platforms']).isNotEmpty) strings(w['platforms']).join(', '),
          ].join(' · '),
        ),
        if (pull != null)
          SheetHint(
            context.t(
              'workplaces.lastPull',
              args: {
                'size': fmtBytes(numOf(pull['bytes']).toInt()),
                'time': fmtDelta(Duration(milliseconds: numOf(pull['ms']).toInt())),
              },
            ),
          ),
        SheetHint(switch (str(w['source'])) {
          'catalog' => context.t('workplaces.source.catalog'),
          'env' => context.t('workplaces.source.env'),
          'builtin' => context.t('workplaces.source.builtin'),
          _ => '',
        }),
        if (provides != null) ...[
          SheetLink(
            label: context.t('workplaces.contains', count: rows(provides['tools']).length),
            quiet: true,
            onTap: () => setState(() => _contents = !_contents),
          ),
          if (_contents) ...[
            for (final tool in rows(provides['tools']))
              SheetHint(
                [
                  '${str(tool['name'])} ${str(tool['version'])}'.trim(),
                  str(tool['note']),
                ].where((s) => s.isNotEmpty).join(' — '),
              ),
            if (object(provides['sdk_dirs']).isNotEmpty) ...[
              const SizedBox(height: 6),
              SheetHint(context.t('workplaces.sdkDirs')),
              for (final e in object(provides['sdk_dirs']).entries) SheetHint('${e.key} — ${e.value}'),
            ],
            for (final note in strings(provides['notes'])) SheetHint(note),
          ],
        ],
        if (available == false)
          // A self-built image has a name no registry knows: build it.
          if (image.contains('/')) ...[
            MainButton(
              label: _pulling ? context.t('workplaces.pulling') : context.t('workplaces.pull'),
              onPressed: manages && !busy ? _pull : null,
            ),
            SheetHint(context.t('workplaces.pullHint')),
          ] else
            SheetHint(context.t('workplaces.buildHint', args: {'build': str(w['build'])})),
        failureLine,
        if (_problems != null && _problems!.isEmpty && failure == null) SheetHint(context.t('workplaces.pulled')),
        for (final p in _problems ?? const <String>[]) SheetError(p),
      ],
    );
  }
}

class _Add extends StatefulWidget {
  const _Add({required this.admin, required this.reload});

  final Admin admin;
  final Future<void> Function() reload;

  @override
  State<_Add> createState() => _AddState();
}

class _AddState extends State<_Add> with Acting {
  bool _open = false;
  final _name = TextEditingController();
  final _label = TextEditingController();
  final _description = TextEditingController();
  final _image = TextEditingController();

  @override
  void dispose() {
    for (final c in [_name, _label, _description, _image]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _create() async {
    final ok = await act(
      () => widget.admin.api.post('/workplaces', {
        'name': _name.text.trim(),
        'label': _label.text.trim(),
        'description': _description.text.trim(),
        'image': _image.text.trim(),
      }),
    );
    if (!ok || !mounted) return;
    for (final c in [_name, _label, _description, _image]) {
      c.clear();
    }
    setState(() => _open = false);
    await widget.reload();
  }

  @override
  Widget build(BuildContext context) {
    if (!_open) {
      return Align(
        alignment: AlignmentDirectional.centerStart,
        child: MainButton(label: context.t('workplaces.add'), onPressed: () => setState(() => _open = true)),
      );
    }
    return SheetCard(
      title: context.t('workplaces.add'),
      children: [
        AdminInput(
          label: context.t('workplaces.fieldName'),
          controller: _name,
          hint: 'dev-flutter',
          mono: true,
          onChanged: (_) => setState(() {}),
        ),
        AdminInput(label: context.t('workplaces.fieldLabel'), controller: _label),
        AdminInput(
          label: context.t('workplaces.fieldDescription'),
          controller: _description,
          hint: context.t('workplaces.fieldDescriptionHint'),
        ),
        AdminInput(
          label: context.t('workplaces.fieldImage'),
          controller: _image,
          hint: 'registry.example.com/team/sandbox:2026-08',
          mono: true,
          onChanged: (_) => setState(() {}),
        ),
        failureLine,
        SheetButtons(
          save: context.t('workplaces.create'),
          onSave: busy || _name.text.trim().isEmpty || _image.text.trim().isEmpty ? null : _create,
          onCancel: () => setState(() => _open = false),
        ),
      ],
    );
  }
}

class _ServiceImages extends StatefulWidget {
  const _ServiceImages({required this.admin, required this.list, required this.reload});

  final Admin admin;
  final List<Map<String, dynamic>> list;
  final Future<void> Function() reload;

  @override
  State<_ServiceImages> createState() => _ServiceImagesState();
}

class _ServiceImagesState extends State<_ServiceImages> with Acting {
  final _pattern = TextEditingController();
  final _note = TextEditingController();

  @override
  void dispose() {
    _pattern.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    final ok = await act(
      () => widget.admin.api.post('/service-images', {'pattern': _pattern.text.trim(), 'note': _note.text.trim()}),
    );
    if (!ok || !mounted) return;
    _pattern.clear();
    _note.clear();
    await widget.reload();
  }

  Future<void> _remove(Map<String, dynamic> p) async {
    final yes = await confirmDanger(
      context,
      title: context.t('workplaces.serviceImagesRemove'),
      text: str(p['pattern']),
      yes: context.t('workplaces.serviceImagesRemove'),
    );
    if (!yes || !mounted) return;
    final ok = await act(() => widget.admin.api.delete('/service-images/${str(p['id'])}'));
    if (ok) await widget.reload();
  }

  @override
  Widget build(BuildContext context) => SheetCard(
    title: context.t('workplaces.serviceImages'),
    children: [
      SheetHint(context.t('workplaces.serviceImagesDesc')),
      if (widget.list.isEmpty) SheetHint(context.t('workplaces.serviceImagesEmpty')),
      SheetRows([
        for (final p in widget.list)
          SheetLine(
            title: str(p['pattern']),
            small: str(p['note']).isEmpty ? null : str(p['note']),
            trailing: SheetIcon(
              icon: AppIcons.delete,
              label: context.t('workplaces.serviceImagesRemove'),
              onTap: busy ? null : () => _remove(p),
            ),
          ),
      ]),
      AdminInput(label: '', controller: _pattern, hint: 'postgres:*', mono: true, onChanged: (_) => setState(() {})),
      AdminInput(label: '', controller: _note, hint: context.t('workplaces.serviceImagesNote')),
      failureLine,
      MainButton(
        label: context.t('workplaces.serviceImagesAdd'),
        onPressed: busy || _pattern.text.trim().isEmpty ? null : _add,
      ),
    ],
  );
}
