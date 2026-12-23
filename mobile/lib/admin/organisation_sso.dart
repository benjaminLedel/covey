import 'package:flutter/material.dart';

import '../i18n.dart';
import '../icons.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'kit.dart';
import 'members_parts.dart';

/// Single sign-on: the provider, the domains it speaks for, and whether it is
/// required. Requiring it and confirming a domain by hand need the browser.
class SsoSettings extends StatelessWidget {
  const SsoSettings(this.admin, {super.key});

  final Admin admin;

  @override
  Widget build(BuildContext context) => !admin.me.isOrgAdmin
      ? const SizedBox.shrink()
      : Loaded<Map<String, dynamic>>(
          read: () async => object(await admin.api.get('/org/sso')),
          builder: (context, status, reload) => status['available'] != true
              ? const SizedBox.shrink()
              : _Sso(admin: admin, status: status, reload: reload),
        );
}

class _Sso extends StatefulWidget {
  const _Sso({required this.admin, required this.status, required this.reload});

  final Admin admin;
  final Map<String, dynamic> status;
  final Future<void> Function() reload;

  @override
  State<_Sso> createState() => _SsoState();
}

class _SsoState extends State<_Sso> with Acting {
  bool _editing = false;
  String _role = 'auditor';
  final _issuer = TextEditingController();
  final _client = TextEditingController();
  final _secret = TextEditingController();
  final _domain = TextEditingController();

  @override
  void dispose() {
    for (final c in [_issuer, _client, _secret, _domain]) {
      c.dispose();
    }
    super.dispose();
  }

  Map<String, dynamic>? get _config => widget.status['config'] is Map ? object(widget.status['config']) : null;

  Future<bool> _write(Future<dynamic> Function() change) async {
    final ok = await act(() async => await change());
    if (ok) await widget.reload();
    return ok;
  }

  Future<void> _save() async {
    final ok = await _write(
      () => widget.admin.api.put('/org/sso', {
        'issuer': _issuer.text.trim(),
        'client_id': _client.text.trim(),
        'secret': _secret.text,
        'default_role': _role,
      }),
    );
    if (ok && mounted) {
      _secret.clear();
      setState(() => _editing = false);
    }
  }

  Future<void> _remove() async {
    final yes = await confirmDanger(context, title: context.t('sso.remove'), yes: context.t('sso.remove'));
    if (yes && mounted) await _write(() => widget.admin.api.delete('/org/sso'));
  }

  String _path(Map<String, dynamic> d) => '/org/sso/domains/${Uri.encodeComponent(str(d['domain']))}';

  Future<void> _drop(Map<String, dynamic> d) async {
    final yes = await confirmDanger(
      context,
      title: context.t('sso.removeDomain'),
      text: str(d['domain']),
      yes: context.t('sso.removeDomain'),
    );
    if (yes && mounted) await _write(() => widget.admin.api.delete(_path(d)));
  }

  @override
  Widget build(BuildContext context) {
    final config = _config;
    final domains = rows(widget.status['domains']);
    final redirect = str(widget.status['redirect_uri']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetCard(
          title: context.t('sso.title'),
          action: _editing
              ? null
              : SheetLink(
                  label: config == null ? context.t('sso.setUp') : context.t('sso.edit'),
                  onTap: () => setState(() {
                    _issuer.text = str(config?['issuer']);
                    _client.text = str(config?['client_id']);
                    _secret.clear();
                    _role = config == null ? 'auditor' : str(config['default_role']);
                    _editing = true;
                  }),
                ),
          children: [
            SheetHint(context.t('sso.desc')),
            if (!_editing) ...[
              if (config == null)
                SheetHint(context.t('sso.none'))
              else ...[
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    context.t('sso.configured', args: {'issuer': str(config['issuer'])}),
                    style: context.type.bodyMedium,
                  ),
                ),
                SheetHint(context.t('sso.roleLine', args: {'role': context.t('role.${str(config['default_role'])}')})),
                if (str(config['last_error']).isNotEmpty)
                  SheetError(
                    '${context.t('sso.lastError', args: {'when': when(context, config['last_error_at'], time: true)})} ${str(config['last_error'])}',
                  ),
              ],
            ],
            if (redirect.isNotEmpty) ...[
              const SizedBox(height: 8),
              SheetHint(context.t('sso.redirect')),
              CopyLine(redirect),
            ],
            if (_editing) ...[
              AdminInput(
                label: context.t('sso.fIssuer'),
                controller: _issuer,
                hint: 'https://login.example.org/realms/acme',
              ),
              AdminInput(label: context.t('sso.fClientID'), controller: _client),
              AdminInput(
                label: context.t('sso.fSecret'),
                controller: _secret,
                obscure: true,
                hint: config == null ? '' : context.t('sso.keepSecret'),
              ),
              AdminSelect<String>(
                label: context.t('sso.fRole'),
                value: _role,
                items: [for (final r in allRoles) (r, context.t('role.$r'))],
                onChanged: (r) => setState(() => _role = r),
              ),
              SheetButtons(
                save: busy ? context.t('sso.checking') : context.t('sso.save'),
                onSave: busy ? null : _save,
                onCancel: () {
                  _secret.clear();
                  setState(() {
                    _editing = false;
                    failure = null;
                  });
                },
              ),
            ],
            failureLine,
            if (!_editing && config != null)
              SheetLink(label: context.t('sso.remove'), quiet: true, danger: true, onTap: busy ? null : _remove),
          ],
        ),
        SheetCard(
          title: context.t('sso.domains'),
          children: [
            SheetHint(context.t('sso.domainsDesc')),
            SheetRows([
              for (final d in domains)
                SheetLine(
                  leading: Dot(d['verified_at'] != null ? context.colors.textSuccess : context.colors.textDanger),
                  title: str(d['domain']),
                  small: d['verified_at'] != null
                      ? (d['verified_method'] == 'manual' ? context.t('sso.verifiedByHand') : context.t('sso.verified'))
                      : context.t('sso.txtHint'),
                  trailing: SheetIcon(
                    icon: AppIcons.delete,
                    label: context.t('sso.removeDomain'),
                    onTap: busy ? null : () => _drop(d),
                  ),
                  below: d['verified_at'] != null
                      ? null
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            CopyLine(str(d['record'])),
                            CopyLine(str(d['token'])),
                            SheetLink(
                              label: context.t('sso.verify'),
                              quiet: true,
                              onTap: busy ? null : () => _write(() => widget.admin.api.post('${_path(d)}/verify', {})),
                            ),
                            if (widget.admin.me.systemAdmin) ...[
                              SheetHint(context.t('sso.confirmByHand')),
                              BrowserStep(words: BrowserStep.sessionOnly, address: widget.admin.api.base),
                            ],
                          ],
                        ),
                ),
            ]),
            AdminInput(
              label: context.t('sso.fDomain'),
              controller: _domain,
              hint: 'example.org',
              onChanged: (_) => setState(() {}),
            ),
            MainButton(
              label: context.t('sso.addDomain'),
              onPressed: busy || _domain.text.trim().isEmpty
                  ? null
                  : () async {
                      final ok = await _write(
                        () => widget.admin.api.post('/org/sso/domains', {'domain': _domain.text.trim()}),
                      );
                      if (ok && mounted) setState(_domain.clear);
                    },
            ),
          ],
        ),
        if (config != null)
          SheetCard(
            title: context.t('sso.requiredTitle'),
            children: [
              SheetHint(context.t('sso.requiredDesc')),
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  config['required'] == true ? context.t('platform.choice.on') : context.t('platform.choice.off'),
                  style: context.type.bodyMedium,
                ),
              ),
              BrowserStep(words: BrowserStep.sessionOnly, address: widget.admin.api.base),
            ],
          ),
      ],
    );
  }
}
