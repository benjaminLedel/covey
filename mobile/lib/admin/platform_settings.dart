import 'dart:convert';

import 'package:flutter/material.dart';

import '../i18n.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'infrastructure_workplaces.dart';
import 'kit.dart';
import 'members_parts.dart';
import 'platform_connect.dart';
import 'platform_messenger.dart';

/// What a flag means; literal keys, so the catalogue tool sees them.
String settingDescription(BuildContext context, String key) => switch (key) {
  'signup.mode' => context.t('platform.setting.signup.mode'),
  'signup.org_quota' => context.t('platform.setting.signup.org_quota'),
  'site.name' => context.t('platform.setting.site.name'),
  'site.url' => context.t('platform.setting.site.url'),
  'mail.smtp_host' => context.t('platform.setting.mail.smtp_host'),
  'mail.smtp_port' => context.t('platform.setting.mail.smtp_port'),
  'mail.security' => context.t('platform.setting.mail.security'),
  'mail.smtp_user' => context.t('platform.setting.mail.smtp_user'),
  'mail.smtp_password' => context.t('platform.setting.mail.smtp_password'),
  'mail.from' => context.t('platform.setting.mail.from'),
  'mail.from_name' => context.t('platform.setting.mail.from_name'),
  'notify.window' => context.t('platform.setting.notify.window'),
  'notify.decision' => context.t('platform.setting.notify.decision'),
  'notify.task' => context.t('platform.setting.notify.task'),
  'notify.cost' => context.t('platform.setting.notify.cost'),
  'notify.ops' => context.t('platform.setting.notify.ops'),
  'telemetry.mode' => context.t('platform.setting.telemetry.mode'),
  'telemetry.id' => context.t('platform.setting.telemetry.id'),
  'telemetry.url' => context.t('platform.setting.telemetry.url'),
  'telemetry.key' => context.t('platform.setting.telemetry.key'),
  _ => '',
};

/// The values a flag knows, with their words. The API checks them again.
List<(String, String)>? _choices(BuildContext context, String key) => switch (key) {
  'signup.mode' => [
    ('off', context.t('platform.choice.signup.mode.off')),
    ('waitlist', context.t('platform.choice.signup.mode.waitlist')),
    ('open', context.t('platform.choice.signup.mode.open')),
  ],
  'notify.decision' ||
  'notify.task' ||
  'notify.cost' ||
  'notify.ops' ||
  'telemetry.mode' => [('on', context.t('platform.choice.on')), ('off', context.t('platform.choice.off'))],
  _ => null,
};

/// The switches of the installation. mail.*, push.* and personal.* have pages of their
/// own, connect.* and messenger.* a card.
class InstallationSettings extends StatelessWidget {
  const InstallationSettings(this.admin, {super.key});

  final Admin admin;

  @override
  Widget build(BuildContext context) => Loaded<List<Map<String, dynamic>>>(
    read: () async => rows(await admin.api.get('/platform/settings')),
    builder: (context, settings, reload) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(padding: const EdgeInsets.only(top: 10), child: SheetHint(context.t('platform.settingsDesc'))),
        if (settings.any((s) => str(s['key']).startsWith('connect.')))
          ConnectSettings(admin, key: ValueKey('connect:${jsonEncode(settings)}'), settings: settings, reload: reload),
        if (settings.any((s) => str(s['key']).startsWith('messenger.')))
          MessengerSettings(
            admin,
            key: ValueKey('messenger:${jsonEncode(settings)}'),
            settings: settings,
            reload: reload,
          ),
        for (final s in settings)
          if (!const ['mail.', 'push.', 'personal.', 'connect.', 'messenger.'].any(str(s['key']).startsWith))
            _Setting(key: ValueKey(jsonEncode(s)), admin: admin, setting: s, reload: reload),
      ],
    ),
  );
}

class _Setting extends StatefulWidget {
  const _Setting({super.key, required this.admin, required this.setting, required this.reload});

  final Admin admin;
  final Map<String, dynamic> setting;
  final Future<void> Function() reload;

  @override
  State<_Setting> createState() => _SettingState();
}

class _SettingState extends State<_Setting> with Acting {
  late final _secret = widget.setting['secret'] == true;
  late final _value = TextEditingController(text: _secret ? '' : str(widget.setting['value']));

  @override
  void dispose() {
    _value.dispose();
    super.dispose();
  }

  Future<void> _save(String v) async {
    final ok = await act(() => widget.admin.api.put('/platform/settings/${str(widget.setting['key'])}', {'value': v}));
    if (!ok || !mounted) return;
    if (_secret) _value.clear();
    await widget.reload();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.setting;
    final key = str(s['key']);
    final choices = _choices(context, key);
    final value = str(s['value']);
    final changed = value != str(s['default']);
    return SheetCard(
      title: key,
      children: [
        if (settingDescription(context, key).isNotEmpty) SheetHint(settingDescription(context, key)),
        if (s['read_only'] == true)
          SheetCode(value)
        else if (choices != null)
          AdminSelect<String>(label: '', value: value, items: choices, onChanged: busy ? null : _save)
        else ...[
          AdminInput(
            label: '',
            controller: _value,
            obscure: _secret,
            hint: !_secret
                ? ''
                : s['set'] == true
                ? context.t('platform.mailPasswordSet')
                : context.t('platform.mailPasswordUnset'),
            onChanged: (_) => setState(() {}),
          ),
          MainButton(
            label: context.t('platform.save'),
            onPressed: busy || (_secret ? _value.text.isEmpty : _value.text == value) ? null : () => _save(_value.text),
          ),
        ],
        const SizedBox(height: 4),
        SheetHint(
          changed ? context.t('platform.default', args: {'value': str(s['default'])}) : context.t('platform.unchanged'),
        ),
        failureLine,
      ],
    );
  }
}

const _mailFields = [
  ('mail.smtp_host', 'mail.example.com'),
  ('mail.smtp_port', '587'),
  ('mail.security', ''),
  ('mail.smtp_user', 'no-reply@example.com'),
  ('mail.smtp_password', ''),
  ('mail.from', 'no-reply@example.com'),
  ('mail.from_name', 'covey'),
];

/// Mail delivery: seven fields that belong together, and a test of what is
/// stored.
class MailSettings extends StatelessWidget {
  const MailSettings(this.admin, {super.key});

  final Admin admin;

  @override
  Widget build(BuildContext context) => Loaded<List<Map<String, dynamic>>>(
    read: () async => rows(await admin.api.get('/platform/settings')),
    builder: (context, settings, reload) =>
        _Mail(admin: admin, byKey: {for (final s in settings) str(s['key']): s}, reload: reload),
  );
}

class _Mail extends StatefulWidget {
  const _Mail({required this.admin, required this.byKey, required this.reload});

  final Admin admin;
  final Map<String, Map<String, dynamic>> byKey;
  final Future<void> Function() reload;

  @override
  State<_Mail> createState() => _MailState();
}

class _MailState extends State<_Mail> with Acting {
  final _fields = {for (final (key, _) in _mailFields) key: TextEditingController()};
  String? _sentTo;
  bool _testing = false;

  String _stored(String key) => key == 'mail.smtp_password' ? '' : str(widget.byKey[key]?['value']);

  @override
  void initState() {
    super.initState();
    _seed();
  }

  // The server is the truth after every read.
  @override
  void didUpdateWidget(_Mail old) {
    super.didUpdateWidget(old);
    if (old.byKey != widget.byKey) _seed();
  }

  void _seed() {
    for (final e in _fields.entries) {
      e.value.text = _stored(e.key);
    }
  }

  @override
  void dispose() {
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  List<String> get _changed => [
    for (final e in _fields.entries)
      if (e.value.text != _stored(e.key)) e.key,
  ];

  Future<void> _save() async {
    setState(() => _sentTo = null);
    final values = {for (final k in _changed) k: _fields[k]!.text};
    // One after another, so that a refusal belongs to one value.
    final ok = await act(() async {
      for (final e in values.entries) {
        await widget.admin.api.put('/platform/settings/${e.key}', {'value': e.value});
      }
    });
    if (ok) _fields['mail.smtp_password']!.clear();
    await widget.reload();
  }

  Future<void> _test() async {
    setState(() {
      _sentTo = null;
      _testing = true;
    });
    await act(() async {
      final r = await postSlow(widget.admin, '/platform/mail/test');
      if (mounted) _sentTo = str(r['to']);
    });
    if (!mounted) return;
    setState(() => _testing = false);
    await widget.reload();
  }

  @override
  Widget build(BuildContext context) {
    final changed = _changed;
    final lastAt = str(widget.byKey['mail.last_test_at']?['value']);
    final lastError = str(widget.byKey['mail.last_test_error']?['value']);
    final date = when(context, lastAt, time: true);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(padding: const EdgeInsets.only(top: 10), child: SheetHint(context.t('platform.mailDesc'))),
        SheetCard(
          title: context.t('platform.tabMail'),
          children: [
            for (final (key, example) in _mailFields)
              if (key == 'mail.security')
                AdminSelect<String>(
                  label: key,
                  value: _fields[key]!.text,
                  items: [
                    ('starttls', context.t('platform.choice.mail.security.starttls')),
                    ('tls', context.t('platform.choice.mail.security.tls')),
                    ('none', context.t('platform.choice.mail.security.none')),
                  ],
                  onChanged: (v) => setState(() => _fields[key]!.text = v),
                  help: settingDescription(context, key),
                )
              else
                AdminInput(
                  label: key,
                  controller: _fields[key]!,
                  obscure: key == 'mail.smtp_password',
                  hint: key == 'mail.smtp_password'
                      ? (widget.byKey[key]?['set'] == true
                            ? context.t('platform.mailPasswordSet')
                            : context.t('platform.mailPasswordUnset'))
                      : example,
                  help: settingDescription(context, key),
                  onChanged: (_) => setState(() {}),
                ),
            if (changed.isNotEmpty) SheetHint(context.t('platform.mailSaveFirst')),
            // The server's own error, verbatim: it sends someone to the right place.
            failureLine,
            if (_sentTo != null)
              Text(
                context.t('platform.mailTestSent', args: {'to': _sentTo}),
                style: context.type.bodySmall?.copyWith(color: context.colors.textSuccess),
              ),
            MainButton(label: context.t('platform.save'), onPressed: busy || changed.isEmpty ? null : _save),
            MainButton(
              quiet: true,
              label: _testing ? context.t('platform.mailTesting') : context.t('platform.mailTest'),
              onPressed: busy || changed.isNotEmpty || _stored('mail.smtp_host').isEmpty ? null : _test,
            ),
          ],
        ),
        SheetHint(
          lastAt.isEmpty
              ? context.t('platform.mailNeverTested')
              : lastError.isEmpty
              ? context.t('platform.mailLastOk', args: {'date': date})
              : context.t('platform.mailLastFailed', args: {'date': date, 'error': lastError}),
        ),
      ],
    );
  }
}
