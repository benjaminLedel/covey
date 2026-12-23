import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../i18n.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'infrastructure_workplaces.dart';
import 'kit.dart';
import 'members_parts.dart';

/// Push notifications of the installation: how they are sent, and the service
/// account, which goes to the server and never comes back.
class PushSettingsPanel extends StatelessWidget {
  const PushSettingsPanel(this.admin, {super.key});

  final Admin admin;

  /// The text of the chosen service account file; replaced in tests.
  static Future<String?> Function() pick = _pick;

  static Future<String?> _pick() async {
    final files = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: const ['json']);
    return files.isEmpty ? null : utf8.decode(await files.first.readAsBytes(), allowMalformed: true);
  }

  @override
  Widget build(BuildContext context) => Loaded<Map<String, dynamic>>(
    read: () async => object(await admin.api.get('/platform/push')),
    builder: (context, cfg, reload) => _Push(key: ValueKey(jsonEncode(cfg)), admin: admin, cfg: cfg, reload: reload),
  );
}

class _Push extends StatefulWidget {
  const _Push({super.key, required this.admin, required this.cfg, required this.reload});

  final Admin admin;
  final Map<String, dynamic> cfg;
  final Future<void> Function() reload;

  @override
  State<_Push> createState() => _PushState();
}

class _PushState extends State<_Push> with Acting {
  late String _mode = str(widget.cfg['mode']);
  late bool _accept = widget.cfg['relay_accept'] == true;
  late final _relay = TextEditingController(text: str(widget.cfg['relay_url']));
  String? _tested;
  bool _testing = false;

  @override
  void dispose() {
    _relay.dispose();
    super.dispose();
  }

  Future<void> _write(Future<dynamic> Function() change) async {
    final ok = await act(() async => await change());
    if (ok) await widget.reload();
  }

  Future<void> _upload() async {
    final text = await PushSettingsPanel.pick();
    if (text == null || !mounted) return;
    await _write(() => widget.admin.api.put('/platform/push/credentials', {'credentials': text}));
  }

  Future<void> _remove() async {
    final yes = await confirmDanger(
      context,
      title: context.t('platform.push.remove'),
      yes: context.t('platform.push.remove'),
    );
    if (yes && mounted) await _write(() => widget.admin.api.delete('/platform/push/credentials'));
  }

  Future<void> _test() async {
    setState(() {
      _tested = null;
      _testing = true;
    });
    await act(() async {
      final r = await postSlow(widget.admin, '/platform/push/test');
      if (mounted) _tested = str(r['project_id']);
    });
    if (!mounted) return;
    setState(() => _testing = false);
    // The last-test line comes from the server; a failure keeps its words.
    if (failure == null) await widget.reload();
  }

  String _status(BuildContext context, Map<String, dynamic> creds) {
    final cfg = widget.cfg;
    final url = str(cfg['relay_url']);
    final project = str(creds['project_id']);
    if (cfg['problem'] == 'relay_self') return context.t('platform.push.statusRelaySelf', args: {'url': url});
    if (cfg['problem'] == 'relay_accept_without_credentials' && cfg['mode'] != 'direct') {
      return context.t('platform.push.statusAcceptMissing');
    }
    if (cfg['mode'] == 'off') return context.t('platform.push.statusOff');
    if (cfg['mode'] == 'relay') return context.t('platform.push.statusRelay', args: {'url': url});
    if (creds['set'] != true || str(creds['error']).isNotEmpty) return context.t('platform.push.statusDirectMissing');
    return cfg['relay_accept'] == true
        ? context.t('platform.push.statusDirectRelaying', args: {'project': project})
        : context.t('platform.push.statusDirect', args: {'project': project});
  }

  @override
  Widget build(BuildContext context) {
    final cfg = widget.cfg;
    final creds = object(cfg['credentials']);
    final set = creds['set'] == true;
    final stored = set && creds['source'] == 'settings';
    final warn =
        str(cfg['problem']).isNotEmpty || (cfg['mode'] == 'direct' && (!set || str(creds['error']).isNotEmpty));
    final dirty =
        _mode != cfg['mode'] || _relay.text != str(cfg['relay_url']) || _accept != (cfg['relay_accept'] == true);
    final lastAt = str(cfg['last_test_at']);
    final date = when(context, lastAt, time: true);
    String modeName(Object? m) => switch (m) {
      'direct' => context.t('platform.push.mode_direct'),
      'relay' => context.t('platform.push.mode_relay'),
      _ => context.t('platform.push.mode_off'),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(padding: const EdgeInsets.only(top: 10), child: SheetHint(context.t('platform.push.desc'))),
        const SizedBox(height: 8),
        Text(
          _status(context, creds),
          style: context.type.bodyMedium?.copyWith(color: warn ? context.colors.textDanger : null),
        ),
        if (cfg['mode_chosen'] == false) SheetHint(context.t('platform.push.modeAuto')),
        SheetCard(
          title: context.t('platform.push.mode'),
          children: [
            AdminChoices(
              choices: [
                ('direct', context.t('platform.push.mode_direct'), context.t('platform.push.mode_directDesc')),
                ('relay', context.t('platform.push.mode_relay'), context.t('platform.push.mode_relayDesc')),
                ('off', context.t('platform.push.mode_off'), context.t('platform.push.mode_offDesc')),
              ],
              value: _mode,
              onChanged: (v) => setState(() => _mode = v),
            ),
            if (_mode == 'relay')
              AdminInput(
                label: context.t('platform.push.relayURL'),
                controller: _relay,
                hint: 'https://app.covey.work',
                help: context.t('platform.push.relayURLDesc'),
                onChanged: (_) => setState(() {}),
              ),
            if (_mode == 'direct')
              AdminSwitch(
                title: context.t('platform.push.relayAccept'),
                text: context.t('platform.push.relayAcceptDesc'),
                value: _accept,
                onChanged: (v) => setState(() => _accept = v),
              ),
            MainButton(
              label: context.t('platform.save'),
              onPressed: busy || !dirty
                  ? null
                  : () => _write(
                      () => widget.admin.api.patch('/platform/push', {
                        'mode': _mode,
                        'relay_url': _relay.text,
                        'relay_accept': _accept,
                      }),
                    ),
            ),
          ],
        ),
        SheetCard(
          title: context.t('platform.push.account'),
          children: [
            SheetHint(context.t('platform.push.accountDesc')),
            if (set) ...[
              SheetCode('${str(creds['project_id'])}\n${str(creds['client_email'])}'),
              SheetHint(
                creds['source'] == 'environment'
                    ? context.t('platform.push.fromEnvironment')
                    : context.t('platform.push.fromSettings'),
              ),
              SheetHint(
                cfg['mode'] == 'direct'
                    ? context.t('platform.push.accountInUse')
                    : context.t('platform.push.accountUnused', args: {'mode': modeName(cfg['mode'])}),
              ),
              if (str(creds['error']).isNotEmpty) SheetError(str(creds['error'])),
            ] else
              SheetHint(context.t('platform.push.noAccount')),
            failureLine,
            if (_tested != null)
              Text(
                context.t('platform.push.testOk', args: {'project': _tested}),
                style: context.type.bodySmall?.copyWith(color: context.colors.textSuccess),
              ),
            MainButton(
              quiet: true,
              label: stored ? context.t('platform.push.replace') : context.t('platform.push.upload'),
              onPressed: busy ? null : _upload,
            ),
            MainButton(
              quiet: true,
              label: _testing ? context.t('platform.push.testing') : context.t('platform.push.test'),
              onPressed: busy || !set ? null : _test,
            ),
            if (stored)
              SheetLink(
                label: context.t('platform.push.remove'),
                quiet: true,
                danger: true,
                onTap: busy ? null : _remove,
              ),
            const SizedBox(height: 8),
            SheetHint(
              lastAt.isEmpty
                  ? context.t('platform.push.neverTested')
                  : str(cfg['last_test_error']).isEmpty
                  ? context.t('platform.push.lastOk', args: {'date': date})
                  : context.t('platform.push.lastFailed', args: {'date': date, 'error': str(cfg['last_test_error'])}),
            ),
          ],
        ),
        SheetHint(context.t('platform.push.apnsNote')),
      ],
    );
  }
}
