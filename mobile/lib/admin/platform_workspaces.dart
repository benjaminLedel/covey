import 'package:flutter/material.dart';

import '../format.dart';
import '../i18n.dart';
import '../screens/agent_parts.dart';
import 'kit.dart';
import 'members_parts.dart';

/// The personal workspaces of this installation (#948): whether there are any,
/// which access they work on, and how much each may use. Looking into one needs
/// a session, so it is done in the browser.
class Workspaces extends StatelessWidget {
  const Workspaces(this.admin, {super.key});

  final Admin admin;

  static const on = 'personal.workspaces', limit = 'personal.limit_usd', key_ = 'personal.anthropic_api_key';

  @override
  Widget build(BuildContext context) => Loaded<(List<Map<String, dynamic>>, List<Map<String, dynamic>>)>(
    read: () async =>
        (rows(await admin.api.get('/platform/settings')), rows(await admin.api.get('/platform/workspaces'))),
    builder: (context, data, reload) {
      final (settings, people) = data;
      Map<String, dynamic> setting(String key) => settings.where((s) => s['key'] == key).firstOrNull ?? const {};
      Future<void> save(String key, String value) => admin.api.put('/platform/settings/$key', {'value': value});
      final offered = str(setting(on)['value']) != 'off';
      final standard = str(setting(limit)['value']).isEmpty ? '0' : str(setting(limit)['value']);
      final lang = Strings.of(context).language;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SheetCard(
            title: context.t('personal.tab'),
            children: [
              SheetHint(context.t('personal.adminText')),
              _Offer(on: offered, save: (v) => save(on, v ? 'on' : 'off'), reload: reload),
            ],
          ),
          if (offered) ...[
            _Access(set: setting(key_)['set'] == true, save: (v) => save(key_, v), reload: reload),
            SheetCard(
              title: context.t('personal.adminLimit'),
              children: [
                SheetHint(context.t('personal.adminLimitText')),
                _Amount(
                  key: ValueKey('limit:$standard'),
                  name: 'all',
                  label: context.t('personal.perMonth'),
                  value: standard,
                  save: (v) => save(limit, v.isEmpty ? '0' : v),
                  reload: reload,
                ),
              ],
            ),
            SheetCard(
              title: context.t('personal.adminList'),
              children: [
                SheetHint(context.t('personal.adminListText')),
                if (people.isEmpty) SheetHint(context.t('personal.adminNone')),
                SheetRows([
                  for (final w in people)
                    SheetLine(
                      title: str(w['display_name']).isEmpty ? str(w['email']) : str(w['display_name']),
                      small:
                          '${str(w['email'])} · ${context.t('personal.adminUse', args: {'spent': fmtUsd((w['spent_usd'] as num? ?? 0).toDouble(), lang), 'count': w['agents'] as int? ?? 0})}',
                      below: _Amount(
                        key: ValueKey('limit:${str(w['org_id'])}:${w['limit_usd']}'),
                        name: str(w['org_id']),
                        label: context.t('personal.perMonth'),
                        value: w['limit_usd'] == null ? '' : _plain(w['limit_usd'] as num),
                        hint: standard,
                        save: (v) => admin.api.patch('/platform/workspaces/${str(w['org_id'])}', {
                          'limit_usd': v.isEmpty ? null : num.parse(v),
                        }),
                        reload: reload,
                      ),
                    ),
                ]),
              ],
            ),
            SheetCard(
              title: context.t('personal.look'),
              children: [
                BrowserStep(
                  words: context.t('personal.lookBrowser'),
                  address: admin.api.base.replace(path: '${admin.api.base.path}/platform/workspaces'),
                ),
              ],
            ),
          ],
        ],
      );
    },
  );

  static String _plain(num n) => n == n.roundToDouble() ? '${n.round()}' : '$n';
}

class _Offer extends StatefulWidget {
  const _Offer({required this.on, required this.save, required this.reload});

  final bool on;
  final Future<void> Function(bool on) save;
  final Future<void> Function() reload;

  @override
  State<_Offer> createState() => _OfferState();
}

class _OfferState extends State<_Offer> with Acting {
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      AdminSwitch(
        title: context.t('personal.adminOn'),
        value: widget.on,
        onChanged: busy
            ? null
            : (v) async {
                if (await act(() => widget.save(v))) await widget.reload();
              },
      ),
      failureLine,
    ],
  );
}

/// The one key every workspace works on. Written, never read back.
class _Access extends StatefulWidget {
  const _Access({required this.set, required this.save, required this.reload});

  final bool set;
  final Future<void> Function(String value) save;
  final Future<void> Function() reload;

  @override
  State<_Access> createState() => _AccessState();
}

class _AccessState extends State<_Access> with Acting {
  final _value = TextEditingController();

  @override
  void dispose() {
    _value.dispose();
    super.dispose();
  }

  Future<void> _save(String v) async {
    if (!await act(() => widget.save(v)) || !mounted) return;
    _value.clear();
    await widget.reload();
  }

  @override
  Widget build(BuildContext context) => SheetCard(
    title: context.t('personal.adminKey'),
    children: [
      AdminInput(
        label: '',
        controller: _value,
        obscure: true,
        hint: widget.set ? context.t('personal.adminKeySet') : 'sk-ant-api…',
        help: context.t('personal.adminKeyText'),
        onChanged: (_) => setState(() {}),
      ),
      MainButton(
        label: context.t('platform.save'),
        onPressed: busy || _value.text.trim().isEmpty ? null : () => _save(_value.text.trim()),
      ),
      if (widget.set)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: SheetLink(
            key: const ValueKey('workspace-key-remove'),
            label: context.t('personal.adminKeyRemove'),
            onTap: busy ? null : () => _save(''),
          ),
        ),
      failureLine,
    ],
  );
}

/// An amount in dollars a month. Empty is the default where there is one.
class _Amount extends StatefulWidget {
  const _Amount({
    super.key,
    required this.name,
    required this.label,
    required this.value,
    required this.save,
    required this.reload,
    this.hint = '',
  });

  final String name;
  final String label;
  final String value;
  final String hint;
  final Future<void> Function(String value) save;
  final Future<void> Function() reload;

  @override
  State<_Amount> createState() => _AmountState();
}

class _AmountState extends State<_Amount> with Acting {
  late final _text = TextEditingController(text: widget.value);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  /// With a comma too, as many keyboards offer it.
  String get _typed => _text.text.trim().replaceAll(',', '.');

  @override
  Widget build(BuildContext context) {
    final changed = _typed != widget.value;
    final valid = _typed.isEmpty || (double.tryParse(_typed) ?? -1) >= 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AdminInput(
          key: ValueKey('amount:${widget.name}'),
          label: widget.label,
          controller: _text,
          number: true,
          hint: widget.hint,
          onChanged: (_) => setState(() {}),
        ),
        if (changed)
          MainButton(
            label: context.t('platform.save'),
            onPressed: busy || !valid
                ? null
                : () async {
                    if (await act(() => widget.save(_typed))) await widget.reload();
                  },
          ),
        failureLine,
      ],
    );
  }
}
