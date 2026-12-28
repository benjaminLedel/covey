import 'package:flutter/material.dart';

import '../i18n.dart';
import '../screens/agent_parts.dart';
import 'kit.dart';
import 'members_parts.dart';

const _token = 'messenger.telegram_token';

/// The bot people write to in Telegram (#987).
class MessengerSettings extends StatefulWidget {
  const MessengerSettings(this.admin, {super.key, required this.settings, required this.reload});

  final Admin admin;
  final List<Map<String, dynamic>> settings;
  final Future<void> Function() reload;

  @override
  State<MessengerSettings> createState() => _MessengerSettingsState();
}

class _MessengerSettingsState extends State<MessengerSettings> with Acting {
  final _text = TextEditingController();

  bool get _set => widget.settings.any((s) => s['key'] == _token && s['set'] == true);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _save(String value) async {
    if (!await act(() => widget.admin.api.put('/platform/settings/$_token', {'value': value})) || !mounted) return;
    _text.clear();
    await widget.reload();
  }

  @override
  Widget build(BuildContext context) => SheetCard(
    title: context.t('messenger.setupTitle'),
    children: [
      SheetHint(context.t('messenger.setupHint')),
      AdminInput(
        key: const ValueKey(_token),
        label: context.t('messenger.token'),
        controller: _text,
        obscure: true,
        help: _set ? context.t('mailbox.server.kept') : null,
        onChanged: (_) => setState(() {}),
      ),
      if (_set)
        Loaded<Object?>(
          read: () => optional(() => widget.admin.api.get('/platform/messengers')),
          builder: (context, all, _) {
            final tg = all is Map ? all['telegram'] : null;
            final bot = tg is Map ? str(tg['bot']) : '', trouble = tg is Map ? str(tg['trouble']) : '';
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (bot.isNotEmpty) SheetHint(context.t('messenger.bot', args: {'name': bot})),
                if (trouble.isNotEmpty) SheetHint(context.t('messenger.trouble', args: {'reason': trouble})),
              ],
            );
          },
        ),
      failureLine,
      MainButton(
        key: const ValueKey('save:$_token'),
        label: context.t('connect.save'),
        onPressed: busy || _text.text.trim().isEmpty ? null : () => _save(_text.text.trim()),
      ),
      if (_set) SheetLink(label: context.t('messenger.remove'), danger: true, onTap: busy ? null : () => _save('')),
    ],
  );
}
