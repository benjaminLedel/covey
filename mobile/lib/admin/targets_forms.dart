import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../i18n.dart';
import '../screens/agent_parts.dart';
import 'kit.dart';
import 'targets_bits.dart';

/// Asks for a JSON file and reads it; null when none was chosen. Swapped in
/// tests.
typedef JsonPicker = Future<String?> Function();

Future<String?> _systemJson() async {
  final files = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: const ['json']);
  final f = files.firstOrNull;
  if (f == null) return null;
  final bytes = BytesBuilder(copy: false);
  await f.readAsByteStream().forEach(bytes.add);
  return utf8.decode(bytes.takeBytes(), allowMalformed: true);
}

JsonPicker pickJson = _systemJson;

/// The web's example manifest.
const exampleManifest = r'''{
  "name": "helpdesk",
  "label": "Helpdesk",
  "description": "Beispiel: REST-Zielsystem per Manifest",
  "auth": { "header": "X-API-Key", "format": "{token}" },
  "webhook": {
    "id_field": "issue.id",
    "event_id_field": "comment.id",
    "title_field": "issue.title",
    "body_field": "comment.text",
    "ignore_when": [{ "field": "comment.author_type", "equals": "agent" }]
  },
  "actions": {
    "get_issue": { "method": "GET", "path": "/issues/{issue_id}" },
    "comment": { "method": "POST", "path": "/issues/{issue_id}/comments" }
  },
  "prompt_doc": "Verfügbare helpdesk-Aktionen: get_issue {\"issue_id\":N}, comment {\"issue_id\":N,\"text\":\"...\"}."
}''';

/// A plugin from a manifest: typed, pasted or read from a file.
class ManifestPage extends StatefulWidget {
  const ManifestPage(this.admin, {super.key});

  final Admin admin;

  @override
  State<ManifestPage> createState() => _ManifestPageState();
}

class _ManifestPageState extends State<ManifestPage> {
  final _text = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _choose() async {
    final failed = Strings.of(context).t;
    try {
      final text = await pickJson();
      if (text != null && mounted) setState(() => _text.text = text);
    } on PlatformException catch (e) {
      if (mounted) setState(() => _error = failed('mobile.fehler', args: {'error': e.message ?? e.code}));
    }
  }

  Future<void> _upload() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      // The server takes the manifest itself as the body.
      await widget.admin.api.postBytes('/targets', utf8.encode(_text.text), 'application/json');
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

  @override
  Widget build(BuildContext context) => AdminPage(
    title: context.t('targets.uploadManifestTitle'),
    intro: context.t('targets.manifestFormDesc'),
    error: _error,
    children: [
      AdminField(
        _text,
        name: 'manifest',
        lines: 12,
        mono: true,
        hint: '{ "name": … }',
        onChanged: (_) => setState(() {}),
      ),
      Wrap(
        spacing: 20,
        children: [
          SheetLink(
            key: const ValueKey('manifest-file'),
            label: context.t('targets.chooseFile'),
            quiet: true,
            onTap: _busy ? null : _choose,
          ),
          SheetLink(
            key: const ValueKey('manifest-example'),
            label: context.t('targets.insertExample'),
            quiet: true,
            onTap: () => setState(() => _text.text = exampleManifest),
          ),
        ],
      ),
      SheetButtons(
        save: context.t('targets.upload'),
        onSave: _busy || _text.text.trim().isEmpty ? null : _upload,
        onCancel: () => Navigator.of(context).pop(),
      ),
    ],
  );
}

/// Connects an MCP server and discovers its tools.
class McpPage extends StatefulWidget {
  const McpPage(this.admin, {super.key});

  final Admin admin;

  @override
  State<McpPage> createState() => _McpPageState();
}

class _McpPageState extends State<McpPage> {
  final _name = TextEditingController();
  final _label = TextEditingController();
  final _url = TextEditingController();
  final _description = TextEditingController();
  final _header = TextEditingController();
  final _format = TextEditingController();
  final _token = TextEditingController();
  String? _error;
  bool _busy = false;

  /// Set once the server holds it: a second press would create it again.
  bool _created = false;

  @override
  void dispose() {
    for (final c in [_name, _label, _url, _description, _header, _format, _token]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _connect() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final header = _header.text.trim();
    final format = _format.text.trim();
    try {
      final out = obj(
        await widget.admin.api.post('/targets/mcp', {
          'name': _name.text.trim(),
          'label': _label.text.trim(),
          'description': _description.text.trim(),
          'url': _url.text.trim(),
          'auth': header.isEmpty && format.isEmpty ? <String, Object?>{} : {'header': header, 'format': format},
          'token': _token.text,
        }),
      );
      if (!mounted) return;
      _token.clear();
      final failed = str(out['discover_error']);
      if (failed.isEmpty) {
        Navigator.of(context).pop();
      } else {
        setState(() {
          _created = true;
          _busy = false;
          _error = context.t('targets.discoverError', args: {'err': failed});
        });
      }
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    void changed(String _) => setState(() {});
    return AdminPage(
      title: context.t('targets.mcpSection'),
      intro: context.t('targets.mcpFormDesc'),
      error: _error,
      children: [
        AdminField(
          _name,
          name: 'mcp-name',
          label: context.t('targets.mcpNameSlug'),
          hint: 'weather',
          mono: true,
          onChanged: changed,
        ),
        AdminField(_label, name: 'mcp-label', label: context.t('targets.mcpLabel')),
        AdminField(
          _url,
          name: 'mcp-url',
          label: context.t('targets.mcpUrl'),
          hint: 'https://mcp.example.org/mcp',
          mono: true,
          keyboard: TextInputType.url,
          onChanged: changed,
        ),
        AdminField(_description, name: 'mcp-description', label: context.t('targets.mcpDesc')),
        AdminField(
          _header,
          name: 'mcp-header',
          label: context.t('targets.mcpAuthHeader'),
          hint: 'Authorization',
          mono: true,
        ),
        AdminField(
          _format,
          name: 'mcp-format',
          label: context.t('targets.mcpAuthFormat'),
          hint: 'Bearer {token}',
          mono: true,
        ),
        AdminField(_token, name: 'mcp-token', label: context.t('targets.mcpToken'), secret: true),
        SheetButtons(
          save: context.t('targets.mcpConnect'),
          onSave: _busy || _created || _name.text.trim().isEmpty || _url.text.trim().isEmpty ? null : _connect,
          onCancel: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }
}
