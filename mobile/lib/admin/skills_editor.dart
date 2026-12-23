import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../agent_work.dart';
import '../api.dart';
import '../format.dart';
import '../i18n.dart';
import '../icons.dart';
import '../screens/agent_parts.dart';
import '../screens/agent_tools.dart' show pickArchive;
import '../theme.dart';
import 'kit.dart';
import 'targets_bits.dart';

const _entry = 'SKILL.md';

/// A file in the editor: its text to edit, or, for what is no text, itself.
class _DraftFile {
  _DraftFile(this.path, String content) : text = TextEditingController(text: content), raw = null;
  _DraftFile.from(Map<String, dynamic> f)
    : path = str(f['path']),
      raw = f['encoding'] == 'base64' ? f : null,
      text = TextEditingController(text: f['encoding'] == 'base64' ? '' : str(f['content']));

  final String path;
  final TextEditingController text;
  final Map<String, dynamic>? raw;

  Map<String, Object?> get body => raw ?? {'path': path, 'content': text.text};
}

/// A library skill, new or being changed. The name is the skill's directory and
/// slash command, so it stands once the skill exists.
class SkillEditorPage extends StatefulWidget {
  const SkillEditorPage(this.admin, {super.key, this.skill});

  final Admin admin;
  final Skill? skill;

  @override
  State<SkillEditorPage> createState() => _SkillEditorPageState();
}

class _SkillEditorPageState extends State<SkillEditorPage> {
  late final Map<String, dynamic> _raw = widget.skill?.raw ?? const {};
  late final _name = TextEditingController(text: widget.skill?.name);
  late final _description = TextEditingController(text: widget.skill?.description);
  late final _license = TextEditingController(text: str(_raw['license']));
  late final _tools = TextEditingController(text: str(_raw['allowed_tools']));
  late final _needs = TextEditingController(text: str(_raw['compatibility']));

  /// Edited as "key: value" lines, the way it reads in SKILL.md.
  late final _metadata = TextEditingController(
    text: [for (final e in obj(_raw['metadata']).entries) '${e.key}: ${e.value}'].join('\n'),
  );
  late final _files = [for (final f in objs(_raw['files'])) _DraftFile.from(f)];
  late bool _advanced = [_license, _tools, _needs, _metadata].any((f) => f.text.isNotEmpty);
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // Without it the runtime does not know the directory as a skill.
    final at = _files.indexWhere((f) => f.path == _entry);
    _files.insert(0, at < 0 ? _DraftFile(_entry, '') : _files.removeAt(at));
  }

  @override
  void dispose() {
    for (final c in [_name, _description, _license, _tools, _needs, _metadata, for (final f in _files) f.text]) {
      c.dispose();
    }
    super.dispose();
  }

  Map<String, Object?> get _body => {
    'name': _name.text.trim(),
    'description': _description.text.trim(),
    'license': _license.text.trim(),
    'compatibility': _needs.text.trim(),
    'allowed_tools': _tools.text.trim(),
    'metadata': {
      for (final line in _metadata.text.split('\n'))
        if (line.indexOf(':') case final at when at > 0 && line.substring(0, at).trim().isNotEmpty)
          line.substring(0, at).trim(): line.substring(at + 1).trim(),
    },
    'files': [for (final f in _files) f.body],
  };

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final skill = widget.skill;
      if (skill == null) {
        await widget.admin.api.post('/skills', _body);
      } else {
        await widget.admin.api.saveSkill(skill.id, _body);
      }
      if (mounted) Navigator.of(context).pop();
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _busy = false;
        });
      }
    }
  }

  Future<void> _add() async {
    final path = await askText(
      context,
      title: context.t('skills.addFile'),
      label: context.t('skills.name'),
      check: (p) => _files.any((f) => f.path == p) ? '„$p“: ${context.t('skills.importExists')}' : null,
    );
    if (path != null && mounted) setState(() => _files.add(_DraftFile(path, '')));
  }

  void _drop(_DraftFile f) {
    setState(() => _files.remove(f));
    // Its field is still on the screen until the next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) => f.text.dispose());
  }

  @override
  Widget build(BuildContext context) {
    final fresh = widget.skill == null;
    final ready = [_name, _description, _files.first.text].every((f) => f.text.trim().isNotEmpty);
    void changed(String _) => setState(() {});
    return AdminPage(
      title: widget.skill?.name ?? context.t('skills.new'),
      error: _error,
      children: [
        AdminField(
          _name,
          name: 'skill-name',
          label: context.t('skills.name'),
          mono: true,
          enabled: fresh,
          help: fresh ? null : context.t('skills.nameLocked'),
          onChanged: changed,
        ),
        AdminField(
          _description,
          name: 'skill-description',
          label: context.t('skills.description'),
          hint: context.t('skills.descriptionPlaceholder'),
          help: context.t('skills.descriptionHint'),
          lines: 2,
          onChanged: changed,
        ),
        for (final f in _files) ...[
          Row(
            children: [
              Expanded(
                child: Text(f.path, style: context.type.labelLarge?.copyWith(fontFamily: 'Menlo', fontSize: 12.5)),
              ),
              if (f.path != _entry)
                SheetIcon(
                  key: ValueKey('skill-file-remove:${f.path}'),
                  icon: AppIcons.delete,
                  label: context.t('skills.removeFile'),
                  onTap: _busy ? null : () => _drop(f),
                ),
            ],
          ),
          if (f.raw case final raw?)
            SheetHint(context.t('skills.binaryFile', args: {'size': fmtBytes(str(raw['content']).length * 3 ~/ 4)}))
          else
            AdminField(
              f.text,
              name: f.path == _entry ? 'skill-text' : 'skill-file:${f.path}',
              lines: f.path == _entry ? 10 : 6,
              mono: true,
              onChanged: changed,
            ),
        ],
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: SheetLink(
            key: const ValueKey('skill-file-add'),
            label: context.t('skills.addFile'),
            quiet: true,
            onTap: _busy ? null : _add,
          ),
        ),
        SheetHint(context.t('skills.filesHint')),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: SheetLink(
            key: const ValueKey('skill-advanced'),
            label: context.t('skills.advanced'),
            quiet: true,
            onTap: () => setState(() => _advanced = !_advanced),
          ),
        ),
        if (_advanced) ...[
          AdminField(_license, name: 'skill-license', label: context.t('skills.license'), hint: 'Apache-2.0'),
          AdminField(
            _tools,
            name: 'skill-tools',
            label: context.t('skills.allowedTools'),
            hint: 'Bash(git:*) Read',
            help: context.t('skills.allowedToolsHint'),
            mono: true,
          ),
          AdminField(
            _needs,
            name: 'skill-needs',
            label: context.t('skills.compatibility'),
            help: context.t('skills.compatibilityHint'),
          ),
          AdminField(
            _metadata,
            name: 'skill-metadata',
            label: context.t('skills.metadata'),
            hint: 'version: 1.0',
            help: context.t('skills.metadataHint'),
            lines: 3,
            mono: true,
          ),
        ],
        SheetButtons(
          save: context.t('skills.save'),
          onSave: ready && !_busy ? _save : null,
          onCancel: _busy ? null : () => Navigator.of(context).pop(),
        ),
      ],
    );
  }
}

enum _From { url, file }

/// Skills from a link or a ZIP file into the library, in two steps: first what
/// is there and what is wrong with it, storing nothing, then what is ticked.
class SkillImportPage extends StatefulWidget {
  const SkillImportPage(this.admin, {super.key});

  final Admin admin;

  @override
  State<SkillImportPage> createState() => _SkillImportPageState();
}

class _SkillImportPageState extends State<SkillImportPage> {
  final _url = TextEditingController();
  _From _from = _From.url;
  ({String name, Uint8List bytes})? _zip;
  bool _replace = false;
  bool _busy = false;
  SkillImport? _check;
  Set<String> _picked = {};
  int? _done;
  String? _error;

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  bool get _ready => _from == _From.url ? _url.text.trim().isNotEmpty : _zip != null;

  Future<void> _pick() async {
    final t = Strings.of(context).t;
    try {
      final zip = await pickArchive();
      if (zip == null || !mounted) return;
      setState(() {
        _zip = zip;
        _check = null;
        _error = null;
      });
    } on PlatformException catch (e) {
      if (mounted) setState(() => _error = t('mobile.fehler', args: {'error': e.message ?? e.code}));
    }
  }

  Future<void> _go({required bool dryRun}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      const route = '/skills/import';
      final zip = _from == _From.file ? _zip?.bytes : null;
      final names = dryRun ? null : _picked.toList();
      final answer = zip == null
          ? await widget.admin.api.post(route, {
              'url': _url.text.trim(),
              'dry_run': dryRun,
              'replace': _replace,
              'names': ?names,
            })
          : await widget.admin.api.postBytes(
              Uri(
                path: route,
                queryParameters: {
                  if (dryRun) 'dry_run': '1',
                  if (_replace) 'replace': '1',
                  if (names != null) 'names': names.join(','),
                },
              ).toString(),
              zip,
              'application/zip',
            );
      if (!mounted) return;
      final r = SkillImport.fromJson(obj(answer));
      setState(() {
        _check = r;
        if (dryRun) {
          _picked = {
            for (final s in r.skills)
              if (s.problems.isEmpty) s.name,
          };
        } else if (r.imported > 0) {
          _done = r.imported;
        }
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final check = _check;
    final done = _done;
    final style = context.type.bodyMedium?.copyWith(color: context.colors.textPrimary);
    return AdminPage(
      title: context.t('skills.import'),
      error: _error,
      children: [
        if (done != null) ...[
          Text(context.t('skills.importDone', count: done), style: style),
          SheetLink(
            key: const ValueKey('import-close'),
            label: context.t('skills.importClose'),
            quiet: true,
            onTap: () => Navigator.of(context).pop(),
          ),
        ] else ...[
          SheetHint(context.t('skills.importIntro')),
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: CapsuleTabs(
              name: 'skill-from',
              small: true,
              selected: _from,
              onSelect: (f) => setState(() {
                if (_busy || f == _from) return;
                _from = f;
                _check = null;
                _error = null;
              }),
              tabs: [(_From.url, context.t('skills.importFromUrl')), (_From.file, context.t('skills.importFromFile'))],
            ),
          ),
          if (_from == _From.url)
            AdminField(
              _url,
              name: 'skill-url',
              hint: 'https://',
              help: context.t('skills.importUrlHint'),
              mono: true,
              keyboard: TextInputType.url,
              enabled: !_busy,
              onChanged: (_) => setState(() => _check = null),
            )
          else
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton.icon(
                key: const ValueKey('skill-zip'),
                onPressed: _busy ? null : _pick,
                icon: Icon(AppIcons.file.of(context), size: 18),
                label: Text(
                  _zip == null ? context.t('targets.chooseFile') : '${_zip!.name} · ${fmtBytes(_zip!.bytes.length)}',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          SwitchListTile.adaptive(
            key: const ValueKey('skill-replace'),
            contentPadding: EdgeInsets.zero,
            title: Text(context.t('skills.importReplace'), style: style),
            value: _replace,
            onChanged: _busy
                ? null
                : (v) => setState(() {
                    _replace = v;
                    _check = null;
                  }),
          ),
          for (final s in check?.skills ?? const <FoundSkill>[])
            CheckboxListTile(
              key: ValueKey('found:${s.name}'),
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text(s.exists ? '${s.name} · ${context.t('skills.importExists')}' : s.name, style: style),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (s.description.isNotEmpty)
                    Text(s.description, maxLines: 2, overflow: TextOverflow.ellipsis, style: context.type.bodySmall),
                  SheetHint(context.t('skills.importFiles', count: s.files)),
                  for (final p in s.problems)
                    Text(p, style: context.type.bodySmall?.copyWith(color: context.colors.textDanger)),
                  for (final p in s.skipped) SheetHint(context.t('skills.importSkipped', args: {'what': p})),
                ],
              ),
              value: _picked.contains(s.name),
              onChanged: s.problems.isNotEmpty || _busy
                  ? null
                  : (on) => setState(() => on ?? false ? _picked.add(s.name) : _picked.remove(s.name)),
            ),
          SheetButtons(
            save: check == null
                ? context.t('skills.importCheck')
                : context.t('skills.importRun', count: _picked.length),
            onSave: _busy || !_ready || (check != null && _picked.isEmpty) ? null : () => _go(dryRun: check == null),
            onCancel: _busy ? null : () => Navigator.of(context).pop(),
          ),
        ],
      ],
    );
  }
}
