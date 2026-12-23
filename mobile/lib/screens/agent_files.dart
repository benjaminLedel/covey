import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../agent_work.dart';
import '../api.dart';
import '../chat_files.dart';
import '../chat_text.dart';
import '../format.dart';
import '../i18n.dart';
import '../icons.dart';
import '../models.dart';
import '../pdf.dart';
import '../theme.dart';
import 'agent_computer.dart';
import 'agent_parts.dart';

enum _FileAct { download, rename, delete }

/// The agent's workplace (#873, the web's files tab): its persistent home, to
/// look into and - for whoever manages the agent - to change. Below it, the
/// snapshots the platform keeps of it.
class AgentFiles extends StatefulWidget {
  const AgentFiles({super.key, required this.api, required this.agent, required this.mayWrite});

  final CoveyApi api;
  final AgentDetail agent;
  final bool mayWrite;

  @override
  State<AgentFiles> createState() => _AgentFilesState();
}

class _AgentFilesState extends State<AgentFiles> {
  /// Where one is, from the home down; empty is the home itself.
  String _dir = '';

  /// The open file, and whether it was only just made.
  String? _file;
  FileListing? _listing;
  FilesUsage? _usage;
  HomeStore? _home;
  String? _error;
  bool _busy = false;
  int _uploading = 0;

  String get _id => widget.agent.id;

  @override
  void initState() {
    super.initState();
    _load();
    _loadAround();
  }

  Future<void> _load() async {
    final dir = _dir;
    try {
      final l = await widget.api.files(_id, dir);
      if (mounted && dir == _dir) setState(() => _listing = l);
    } on ApiException catch (e) {
      if (mounted && dir == _dir) setState(() => _error = e.message);
    }
  }

  /// The disk and the snapshots. The files stand without either.
  Future<void> _loadAround() async {
    try {
      final u = await widget.api.filesUsage(_id);
      if (mounted) setState(() => _usage = u);
    } on ApiException {
      // No figure is better than a wrong one.
    }
    try {
      final h = await widget.api.homeStore(_id);
      if (mounted) setState(() => _home = h);
    } on ApiException {
      // As above.
    }
  }

  void _go(String dir) {
    setState(() {
      _dir = dir;
      _file = null;
      _listing = null;
      _error = null;
    });
    _load();
  }

  Future<bool> _run(Future<void> Function() act) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await act();
      await _load();
      return true;
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _in(String name) => _dir.isEmpty ? name : '$_dir/$name';

  String? _checkName(String name) => name.contains('/') ? Strings.of(context).t('agent.files.noSlash') : null;

  Future<void> _upload() async {
    final t = Strings.of(context).t;
    final source = await chooseAttachSource(context);
    if (source == null || !mounted) return;
    final List<Attachment> files;
    try {
      files = await pickAttachments(source);
    } on PlatformException catch (e) {
      if (mounted) {
        setState(() => _error = e.code == 'camera_access_denied' ? t('mobile.kameraVerweigert') : e.message ?? e.code);
      }
      return;
    }
    if (files.isEmpty || !mounted) return;
    setState(() => _uploading = files.length);
    await _run(() => widget.api.uploadFiles(_id, _dir, files));
    if (mounted) setState(() => _uploading = 0);
    await _loadAround();
  }

  Future<void> _newFolder() async {
    final name = await askText(
      context,
      title: context.t('agent.files.newFolder'),
      label: context.t('agent.files.name'),
      check: _checkName,
    );
    if (name != null && mounted) await _run(() => widget.api.makeFolder(_id, _in(name)));
  }

  Future<void> _newFile() async {
    final name = await askText(
      context,
      title: context.t('agent.files.newFile'),
      label: context.t('agent.files.name'),
      check: (n) {
        final taken = _listing?.entries.any((e) => e.name == n) ?? false;
        // A new file must not empty one that is there.
        return _checkName(n) ?? (taken ? '„$n“: ${context.t('skills.importExists')}' : null);
      },
    );
    if (name == null || !mounted) return;
    final path = _in(name);
    if (await _run(() => widget.api.writeFile(_id, path, '')) && mounted) setState(() => _file = path);
  }

  Future<void> _rename(FileEntry e) async {
    final name = await askText(
      context,
      title: context.t('agent.files.renameTitle', args: {'name': e.name}),
      label: context.t('agent.files.newName'),
      initial: e.name,
      check: _checkName,
    );
    if (name != null && mounted) await _run(() => widget.api.moveFile(_id, e.path, _in(name)));
  }

  Future<void> _delete(FileEntry e) async {
    final args = {'name': e.name};
    final yes = await confirmDanger(
      context,
      title: context.t('agent.files.deleteTitle', args: args),
      text: e.isDir
          ? context.t('agent.files.deleteDirConfirm', args: args)
          : context.t('agent.files.deleteFileConfirm', args: args),
      yes: context.t('agent.files.delete'),
    );
    if (yes && mounted) await _run(() => widget.api.deleteFile(_id, e.path));
  }

  @override
  Widget build(BuildContext context) {
    final file = _file;
    if (file != null) {
      return _FileView(
        key: ValueKey('file:$file'),
        api: widget.api,
        agentId: _id,
        path: file,
        mayWrite: widget.mayWrite && !(_listing?.readOnly ?? false),
        onBack: () {
          setState(() => _file = null);
          _load();
        },
      );
    }
    final c = context.colors;
    final l = _listing;
    final working = const {'working', 'triage', 'triggered'}.contains(widget.agent.status);
    final write = widget.mayWrite && l != null && !l.readOnly;
    return ListView(
      key: ValueKey('dir:$_dir'),
      padding: sheetPadding(context, top: 4),
      children: [
        if (_dir.isEmpty) SheetHint(context.t('agent.files.desc')),
        if (working)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              context.t('agent.files.runningHint'),
              style: context.type.bodySmall?.copyWith(color: c.textWait),
            ),
          ),
        if (_dir.split('/').first == 'wiki') SheetHint(context.t('agent.files.wikiHint')),
        _path(context),
        if (l != null && l.readOnly) SheetHint(l.readOnlyReason),
        if (write)
          Wrap(
            spacing: 16,
            children: [
              SheetLink(
                key: const ValueKey('files-upload'),
                label: context.t('agent.files.upload'),
                quiet: true,
                onTap: _busy ? null : _upload,
              ),
              SheetLink(
                key: const ValueKey('files-new'),
                label: context.t('agent.files.newFile'),
                quiet: true,
                onTap: _busy ? null : _newFile,
              ),
              SheetLink(
                key: const ValueKey('files-folder'),
                label: context.t('agent.files.newFolder'),
                quiet: true,
                onTap: _busy ? null : _newFolder,
              ),
            ],
          ),
        if (_uploading > 0) SheetHint(context.t('agent.files.uploadingFiles', args: {'count': _uploading})),
        if (_error != null) SheetError(_error!),
        if (l == null && _error == null)
          Padding(padding: const EdgeInsets.symmetric(vertical: 12), child: SheetHint(context.t('common.loading'))),
        if (l != null && l.entries.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: SheetHint(l.exists ? context.t('agent.files.emptyDir') : context.t('agent.files.noHome')),
          ),
        if (l != null && l.entries.isNotEmpty)
          SheetBox(
            margin: const EdgeInsets.only(top: 8),
            padding: const EdgeInsets.fromLTRB(14, 2, 4, 2),
            child: SheetRows([for (final e in l.entries) _entry(context, e, write)]),
          ),
        if (l != null && l.truncated)
          Padding(padding: const EdgeInsets.only(top: 8), child: SheetHint(context.t('agent.files.tooManyEntries'))),
        if (_dir.isEmpty && widget.mayWrite) SharedFolders(agent: widget.agent),
        if (_dir.isEmpty) ...[_disk(context), _snapshots(context)],
      ],
    );
  }

  /// Where one is: each folder on the way can be gone back to.
  Widget _path(BuildContext context) {
    final parts = _dir.isEmpty ? const <String>[] : _dir.split('/');
    final up = parts.length < 2 ? '' : parts.sublist(0, parts.length - 1).join('/');
    final row = Semantics(
      container: true,
      label: context.t('agent.files.breadcrumb'),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        reverse: true,
        child: Row(
          children: [
            _crumb(context, context.t('agent.files.home'), '', parts.isEmpty),
            for (var i = 0; i < parts.length; i++) ...[
              Text('/', style: context.type.bodySmall),
              _crumb(context, parts[i], parts.sublist(0, i + 1).join('/'), i == parts.length - 1),
            ],
          ],
        ),
      ),
    );
    final line = Align(alignment: AlignmentDirectional.centerStart, child: row);
    if (parts.isEmpty) return line;
    return PopScope(
      canPop: ModalRoute.of(context)?.isFirst ?? true,
      onPopInvokedWithResult: (left, _) {
        if (!left) _go(up);
      },
      child: line,
    );
  }

  Widget _crumb(BuildContext context, String name, String dir, bool here) => TextButton(
    key: ValueKey('crumb:$dir'),
    style: TextButton.styleFrom(
      minimumSize: const Size(32, 44),
      padding: const EdgeInsets.symmetric(horizontal: 6),
      foregroundColor: here ? context.colors.textPrimary : context.colors.textSecondary,
      textStyle: context.type.labelLarge?.copyWith(fontWeight: here ? FontWeight.w600 : FontWeight.w500),
    ),
    onPressed: here ? null : () => _go(dir),
    child: Text(name, style: here ? TextStyle(color: context.colors.textPrimary) : null),
  );

  SheetLine _entry(BuildContext context, FileEntry e, bool write) {
    final c = context.colors;
    final lang = Strings.of(context).language;
    final changed = e.changed;
    return SheetLine(
      key: ValueKey('entry:${e.path}'),
      leading: Icon((e.isDir ? AppIcons.folder : AppIcons.file).of(context), size: 20, color: c.textSecondary),
      title: e.name,
      small: [
        if (e.symlink.isNotEmpty) context.t('agent.files.symlinkTo', args: {'target': e.symlink}),
        if (e.outside) context.t('agent.files.outside'),
        if (!e.isDir) fmtBytes(e.size),
        if (changed != null) DateFormat.yMMMd(lang).add_Hm().format(changed),
      ].join(' · '),
      // What points out of the home is not followed.
      onTap: e.outside ? null : () => e.isDir ? _go(e.path) : setState(() => _file = e.path),
      trailing: e.outside && !write
          ? null
          : PopupMenuButton<_FileAct>(
              key: ValueKey('entry-menu:${e.path}'),
              tooltip: '${context.t('conversation.more')}: ${e.name}',
              icon: Icon(AppIcons.more.of(context), size: 20, color: c.textSecondary),
              onSelected: (act) => switch (act) {
                _FileAct.download => _save(context, widget.api, _id, e.path, folder: e.isDir),
                _FileAct.rename => _rename(e),
                _FileAct.delete => _delete(e),
              },
              itemBuilder: (context) => [
                if (!e.outside)
                  PopupMenuItem(
                    value: _FileAct.download,
                    child: Text(e.isDir ? context.t('agent.files.downloadZip') : context.t('agent.files.download')),
                  ),
                if (write) ...[
                  PopupMenuItem(value: _FileAct.rename, child: Text(context.t('agent.files.rename'))),
                  PopupMenuItem(
                    value: _FileAct.delete,
                    child: Text(context.t('agent.files.delete'), style: TextStyle(color: c.textDanger)),
                  ),
                ],
              ],
            ),
    );
  }

  /// How full the disk is: checkouts pile up in the home until a run dies of
  /// it, and nobody sees that coming without a figure.
  Widget _disk(BuildContext context) {
    final u = _usage;
    if (u == null || !u.exists || u.total <= 0) return const SizedBox.shrink();
    final c = context.colors;
    final pct = (u.share * 100).round();
    return SheetCard(
      title: context.t('agent.files.disk'),
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: LinearProgressIndicator(
            value: u.share,
            minHeight: 6,
            color: pct >= 85 ? c.signal : c.textPrimary,
            backgroundColor: c.fill,
          ),
        ),
        const SizedBox(height: 8),
        SheetHint(
          context.t('agent.files.diskUsed', args: {'used': fmtBytes(u.used), 'total': fmtBytes(u.total), 'pct': pct}),
        ),
        if (u.checkouts > 0)
          SheetLink(
            label: context.t(
              'agent.files.diskCheckouts',
              args: {'count': u.checkouts, 'size': fmtBytes(u.checkoutBytes)},
            ),
            quiet: true,
            onTap: () => _go('repos'),
          ),
      ],
    );
  }

  Widget _snapshots(BuildContext context) {
    final h = _home;
    if (h == null) return const SizedBox.shrink();
    final date = DateFormat.yMMMd(Strings.of(context).language).add_Hm();
    final at = h.latestAt;
    final failed = h.failedAt;
    return SheetCard(
      title: context.t('agent.home.title'),
      children: [
        if (!h.enabled) SheetHint(context.t('agent.home.disabled')),
        // First: it devalues every figure below it.
        if (failed != null)
          SheetError(context.t('agent.home.syncFailed', args: {'when': date.format(failed), 'error': h.failure})),
        if (h.enabled && at == null) SheetHint(context.t('agent.home.noSnapshot')),
        if (h.enabled && at != null) ...[
          Text(
            context.t('agent.home.size', args: {'total': fmtBytes(h.total), 'exclusive': fmtBytes(h.exclusive)}),
            style: context.type.bodyMedium?.copyWith(color: context.colors.textPrimary),
          ),
          SheetHint(context.t('agent.home.sizeHint')),
          const SizedBox(height: 6),
          SheetHint(
            context.t(
              'agent.home.lastSync',
              args: {
                'when': date.format(at),
                'blocks': h.blocks,
                'bytes': fmtBytes(h.bytes),
                'seconds': h.seconds.toStringAsFixed(1),
              },
            ),
          ),
          if (h.builtin || h.runner.isNotEmpty)
            SheetHint(
              context.t('agent.home.runner', args: {'runner': h.builtin ? context.t('runners.builtin') : h.runner}),
            ),
          if (h.folders.isNotEmpty)
            SheetRows([
              for (final f in h.folders)
                SheetLine(
                  title: f.path,
                  small: context.t('agent.home.files', count: f.files),
                  trailing: Text(fmtBytes(f.bytes), style: context.type.bodySmall),
                ),
            ]),
        ],
        if (h.enabled && widget.mayWrite)
          SheetLink(
            key: const ValueKey('home-backup'),
            label: context.t('agent.home.backupNow'),
            quiet: true,
            onTap: _busy
                ? null
                : () async {
                    await _run(() => widget.api.backupHome(_id));
                    await _loadAround();
                  },
          ),
      ],
    );
  }
}

/// Fetches a file, or a folder as a ZIP, and hands it to the system's save
/// dialog.
Future<void> _save(BuildContext context, CoveyApi api, String agentId, String path, {bool folder = false}) async {
  final messenger = ScaffoldMessenger.of(context);
  final t = Strings.of(context).t;
  final name = path.split('/').last;
  try {
    final bytes = folder ? await api.folderZip(agentId, path) : await api.fileDownload(agentId, path);
    final where = await saveFile(
      fileName: folder ? '$name.zip' : name,
      bytes: bytes,
      mimeType: folder ? 'application/zip' : 'application/octet-stream',
    );
    if (where != null) messenger.showSnackBar(SnackBar(content: Text(t('mobile.gespeichert'))));
  } on ApiException catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(t('mobile.fehler', args: {'error': e.message}))));
  } on PlatformException {
    messenger.showSnackBar(SnackBar(content: Text(t('mobile.nichtGespeichert'))));
  }
}

/// A table file's rows, up to [most] of them after the head: the separator by
/// the file's extension, quotes with doubled quotes inside. A line break
/// within a field ends the row here; the source text shows it as it is.
List<List<String>> csvRows(String text, {String separator = ',', int most = 200}) {
  final rows = <List<String>>[];
  for (final line in text.replaceAll('\r\n', '\n').split('\n')) {
    if (line.isEmpty) continue;
    final cells = <String>[];
    final cell = StringBuffer();
    var quoted = false;
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (quoted) {
        if (ch == '"' && i + 1 < line.length && line[i + 1] == '"') {
          cell.write('"');
          i++;
        } else if (ch == '"') {
          quoted = false;
        } else {
          cell.write(ch);
        }
      } else if (ch == '"' && cell.isEmpty) {
        quoted = true;
      } else if (ch == separator) {
        cells.add(cell.toString());
        cell.clear();
      } else {
        cell.write(ch);
      }
    }
    rows.add(cells..add(cell.toString()));
    if (rows.length > most) break;
  }
  return rows;
}

/// One file, each kind the way one looks at it: Markdown drawn, a picture as a
/// picture, a PDF page by page, a table as a table, everything else as its text. What has a
/// source keeps it one tap away, and there it can be changed.
class _FileView extends StatefulWidget {
  const _FileView({
    super.key,
    required this.api,
    required this.agentId,
    required this.path,
    required this.mayWrite,
    required this.onBack,
  });

  final CoveyApi api;
  final String agentId;
  final String path;
  final bool mayWrite;
  final VoidCallback onBack;

  @override
  State<_FileView> createState() => _FileViewState();
}

class _FileViewState extends State<_FileView> {
  FileContent? _file;
  Uint8List? _picture;

  /// The open PDF, and whether the system refused it.
  PdfDoc? _pdf;
  bool _noPdf = false;
  String? _error;
  bool _source = false;
  bool _saving = false;
  final _text = TextEditingController();

  @override
  void initState() {
    super.initState();
    _text.addListener(() => setState(() {}));
    _load();
  }

  @override
  void dispose() {
    _pdf?.close();
    _text.dispose();
    super.dispose();
  }

  bool get _dirty => _file != null && _text.text != _file!.content;

  Future<void> _load() async {
    try {
      final f = await widget.api.fileContent(widget.agentId, widget.path);
      if (!mounted) return;
      setState(() {
        _file = f;
        _text.text = f.content;
      });
      if (f.preview == 'image') {
        final bytes = await widget.api.filePreview(widget.agentId, widget.path);
        if (mounted) setState(() => _picture = bytes);
      }
      if (f.preview == 'pdf' && _pdf == null) {
        final pdf = await PdfDoc.open(await widget.api.filePreview(widget.agentId, widget.path));
        if (!mounted) return pdf?.close();
        setState(() {
          _pdf = pdf;
          _noPdf = pdf == null;
        });
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _write() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.api.writeFile(widget.agentId, widget.path, _text.text);
      await _load();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final f = _file;
    final drawn = f != null && (f.preview == 'markdown' || f.preview == 'csv');
    final changed = f?.changed;
    return ListView(
      padding: sheetPadding(context, top: 4),
      children: [
        SheetBack(
          label: widget.path.contains('/')
              ? widget.path.split('/').reversed.skip(1).first
              : context.t('agent.files.home'),
          onBack: widget.onBack,
          actions: [
            if (drawn)
              SheetLink(
                key: const ValueKey('file-source'),
                label: _source ? context.t('agent.files.showPreview') : context.t('agent.files.showSource'),
                onTap: () => setState(() => _source = !_source),
              ),
            SheetLink(
              key: const ValueKey('file-download'),
              label: context.t('agent.files.download'),
              onTap: () => _save(context, widget.api, widget.agentId, widget.path),
            ),
          ],
        ),
        Text(widget.path.split('/').last, style: context.type.titleMedium),
        if (f != null)
          SheetHint(
            [
              fmtBytes(f.size),
              if (changed != null) DateFormat.yMMMd(Strings.of(context).language).add_Hm().format(changed),
            ].join(' · '),
          ),
        const SizedBox(height: 10),
        if (_error != null) SheetError(_error!),
        if (f == null && _error == null) SheetHint(context.t('common.loading')),
        if (f != null) ...[
          if (f.truncated) SheetHint(context.t('agent.files.truncated')),
          ...switch (f.preview) {
            'image' => [
              if (_picture != null)
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Image.memory(
                    _picture!,
                    semanticLabel: widget.path,
                    // A format this device does not draw is still a file.
                    errorBuilder: (context, _, _) => SheetHint(context.t('agent.files.binary')),
                  ),
                )
              else if (_error == null)
                SheetHint(context.t('common.loading')),
            ],
            'pdf' when !_noPdf => [
              if (_pdf case final pdf?)
                for (var i = 0; i < pdf.pages.length; i++)
                  PdfSheetPage(key: ValueKey('pdf-page:$i'), doc: pdf, at: i, title: widget.path.split('/').last)
              else if (_error == null)
                SheetHint(context.t('common.loading')),
            ],
            'pdf' || 'binary' => [SheetHint(context.t('agent.files.binary'))],
            'markdown' when !_source => [
              SelectionArea(
                child: ChatText(
                  flowed(_text.text),
                  color: c.textPrimary,
                  style: context.type.bodyMedium!.copyWith(color: c.textPrimary),
                ),
              ),
            ],
            'csv' when !_source => _table(context),
            _ => _editor(context, f),
          },
        ],
      ],
    );
  }

  List<Widget> _editor(BuildContext context, FileContent f) {
    final editable = widget.mayWrite && !f.truncated;
    if (!editable) {
      return [if (f.content.isEmpty) SheetHint(context.t('agent.files.emptyFile')) else SheetCode(f.content)];
    }
    return [
      TextField(
        key: const ValueKey('file-text'),
        controller: _text,
        minLines: 8,
        maxLines: null,
        autocorrect: false,
        enableSuggestions: false,
        smartQuotesType: SmartQuotesType.disabled,
        smartDashesType: SmartDashesType.disabled,
        style: context.type.bodySmall?.copyWith(
          fontFamily: 'Menlo',
          fontSize: 12.5,
          height: 1.45,
          color: context.colors.textPrimary,
        ),
        decoration: sheetField(context, ''),
      ),
      if (_dirty)
        SheetButtons(
          save: _saving ? context.t('agent.files.saving') : context.t('agent.files.save'),
          onSave: _saving ? null : _write,
          onCancel: _saving ? null : () => _text.text = f.content,
        ),
    ];
  }

  List<Widget> _table(BuildContext context) {
    final rows = csvRows(_text.text, separator: widget.path.toLowerCase().endsWith('.tsv') ? '\t' : ',');
    if (rows.isEmpty) return [SheetHint(context.t('agent.files.emptyFile'))];
    final head = rows.first;
    final body = rows.skip(1).toList();
    final style = context.type.bodySmall?.copyWith(color: context.colors.textPrimary);
    return [
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          headingRowHeight: 38,
          dataRowMinHeight: 32,
          dataRowMaxHeight: 40,
          columnSpacing: 20,
          horizontalMargin: 4,
          columns: [
            for (final h in head)
              DataColumn(
                label: Text(h, style: style?.copyWith(fontWeight: FontWeight.w600)),
              ),
          ],
          rows: [
            for (final r in body)
              DataRow(
                cells: [for (var i = 0; i < head.length; i++) DataCell(Text(i < r.length ? r[i] : '', style: style))],
              ),
          ],
        ),
      ),
      const SizedBox(height: 8),
      SheetHint(
        body.length >= 200
            ? context.t('agent.files.csvTruncated', args: {'shown': body.length, 'cols': head.length})
            : context.t('agent.files.csvRows', args: {'rows': body.length, 'cols': head.length}),
      ),
    ];
  }
}
