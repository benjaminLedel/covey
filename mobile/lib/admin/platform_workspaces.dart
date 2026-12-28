import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../format.dart';
import '../i18n.dart';
import '../screens/agent_parts.dart';
import 'kit.dart';
import 'mail_server.dart';
import 'members_parts.dart';
import 'platform_access.dart';

/// The personal workspaces of this installation (#948): whether there are any,
/// which access they work on, and how much each may use. Looking into one needs
/// a session, so it is done in the browser.
class Workspaces extends StatelessWidget {
  const Workspaces(this.admin, {super.key});

  final Admin admin;

  static const on = 'personal.workspaces',
      limit = 'personal.limit_usd',
      total = 'personal.total_limit_usd',
      contact = 'personal.upgrade_contact';

  @override
  Widget build(
    BuildContext context,
  ) => Loaded<(List<Map<String, dynamic>>, List<Map<String, dynamic>>, Map<String, dynamic>?, num?)>(
    read: () async {
      final mail = await optional(() => admin.api.get(MailServerCard.path(true)));
      final all = await optional(() => admin.api.get('/platform/workspaces/total'));
      return (
        rows(await admin.api.get('/platform/settings')),
        rows(await admin.api.get('/platform/workspaces')),
        mail is Map ? object(mail) : null,
        all is Map ? all['spent_usd'] as num? : null,
      );
    },
    builder: (context, data, reload) {
      final (settings, people, mail, spent) = data;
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
            WorkspaceAccess(
              key: ValueKey(
                'access:${str(setting(WorkspaceAccess.access)['value'])}:${str(setting(WorkspaceAccess.url)['value'])}',
              ),
              setting: setting,
              save: save,
              reload: reload,
            ),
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
              title: context.t('personal.adminTotal'),
              children: [
                SheetHint(context.t('personal.adminTotalText')),
                _Amount(
                  key: ValueKey('total:${str(setting(total)['value'])}'),
                  name: 'total',
                  label: context.t('personal.perMonth'),
                  value: str(setting(total)['value']),
                  save: (v) => save(total, v),
                  reload: reload,
                ),
                if (spent != null)
                  SheetHint(context.t('personal.adminTotalSpent', args: {'spent': fmtUsd(spent.toDouble(), lang)})),
              ],
            ),
            SheetCard(
              title: context.t('personal.adminContact'),
              children: [
                SheetHint(context.t('personal.adminContactText')),
                _Amount(
                  key: ValueKey('contact:${str(setting(contact)['value'])}'),
                  name: 'contact',
                  label: context.t('personal.adminContact'),
                  value: str(setting(contact)['value']),
                  number: false,
                  save: (v) => save(contact, v),
                  reload: reload,
                ),
              ],
            ),
            if (mail != null) MailServerCard(admin, server: mail, reload: reload, platform: true),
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
                      below: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (DateTime.tryParse(str(w['upgrade_at'])) case final asked?)
                            SheetHint(
                              [
                                context.t(
                                  'personal.adminAsked',
                                  args: {'date': DateFormat.yMMMd(lang).format(asked.toLocal())},
                                ),
                                if (str(w['upgrade_note']).isNotEmpty) str(w['upgrade_note']),
                              ].join(': '),
                            ),
                          _Amount(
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
                          _Amount(
                            key: ValueKey('agents:${str(w['org_id'])}:${w['max_agents']}'),
                            name: 'agents:${str(w['org_id'])}',
                            label: context.t('personal.adminAgents'),
                            value: w['max_agents'] == null ? '' : '${w['max_agents']}',
                            // What applies without a number of one's own.
                            hint: '3',
                            whole: true,
                            save: (v) => admin.api.patch('/platform/workspaces/${str(w['org_id'])}', {
                              'max_agents': v.isEmpty ? null : int.parse(v),
                            }),
                            reload: reload,
                          ),
                        ],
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

/// An amount in dollars a month, a [whole] number, or with [number] off a
/// line of text. Empty is the default where there is one.
class _Amount extends StatefulWidget {
  const _Amount({
    super.key,
    required this.name,
    required this.label,
    required this.value,
    required this.save,
    required this.reload,
    this.hint = '',
    this.number = true,
    this.whole = false,
  });

  final bool number;
  final bool whole;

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
  String get _typed => widget.number ? _text.text.trim().replaceAll(',', '.') : _text.text.trim();

  @override
  Widget build(BuildContext context) {
    final changed = _typed != widget.value;
    final valid =
        !widget.number ||
        _typed.isEmpty ||
        ((widget.whole ? int.tryParse(_typed) : double.tryParse(_typed)) ?? -1) >= 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AdminInput(
          key: ValueKey('amount:${widget.name}'),
          label: widget.label,
          controller: _text,
          number: widget.number,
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
