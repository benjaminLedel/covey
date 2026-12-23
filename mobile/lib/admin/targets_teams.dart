import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../chat_files.dart' show saveFile;
import '../i18n.dart';
import '../models.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'kit.dart';
import 'targets_bits.dart';

/// The two Teams connections above the systems: the organisation's own bot,
/// and an agent working in a person's Teams. Each shows only where the
/// instance offers it.
class TeamsPanels extends StatefulWidget {
  const TeamsPanels(this.admin, {super.key});

  final Admin admin;

  @override
  State<TeamsPanels> createState() => _TeamsPanelsState();
}

class _TeamsPanelsState extends State<TeamsPanels> {
  /// A new bot changes what a person may delegate.
  int _bot = 0;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _BotPanel(widget.admin, onChanged: () => setState(() => _bot++)),
      _UserPanel(widget.admin, key: ValueKey(_bot)),
    ],
  );
}

class _BotPanel extends StatefulWidget {
  const _BotPanel(this.admin, {required this.onChanged});

  final Admin admin;
  final VoidCallback onChanged;

  @override
  State<_BotPanel> createState() => _BotPanelState();
}

class _BotPanelState extends State<_BotPanel> with AdminReads {
  Map<String, dynamic>? _status;
  List<Agent> _agents = const [];
  List<Map<String, dynamic>>? _channels;
  String? _channelError;
  bool _editing = false;
  bool _showChannels = false;

  final _name = TextEditingController();
  final _app = TextEditingController();
  final _tenant = TextEditingController();
  final _secret = TextEditingController();
  final _sso = TextEditingController();
  final _delegApp = TextEditingController();
  final _delegSecret = TextEditingController();

  bool get _admin => widget.admin.me.isOrgAdmin;

  /// The routes behind channels and the package are for who manages agents.
  bool get _manage => _admin || widget.admin.me.role == 'agent_owner';

  @override
  Future<void> read() async => _status = obj(await widget.admin.api.get('/teamsapp'));

  @override
  void dispose() {
    for (final c in [_name, _app, _tenant, _secret, _sso, _delegApp, _delegSecret]) {
      c.dispose();
    }
    super.dispose();
  }

  Map<String, dynamic> get _current => obj(_status?['bot']);

  void _edit() {
    final bot = _current;
    _name.text = str(bot['name']);
    _app.text = str(bot['app_id']);
    _tenant.text = str(bot['tenant_id']);
    _sso.text = str(bot['sso_connection']);
    _delegApp.text = str(bot['deleg_app_id']);
    _secret.clear();
    _delegSecret.clear();
    setState(() {
      _editing = true;
      error = null;
    });
  }

  Future<void> _save() async {
    final ok = await run(
      () => widget.admin.api.put('/teamsapp/bot', {
        'name': _name.text,
        'app_id': _app.text,
        'tenant_id': _tenant.text,
        'secret': _secret.text,
        'sso_connection': _sso.text,
        'deleg_app_id': _delegApp.text,
        'deleg_secret': _delegSecret.text,
      }),
    );
    if (ok && mounted) {
      _secret.clear();
      _delegSecret.clear();
      setState(() => _editing = false);
      widget.onChanged();
    }
  }

  Future<void> _remove() async {
    final yes = await confirmDanger(
      context,
      title: context.t('teamsApp.remove'),
      text: str(_current['name']),
      yes: context.t('teamsApp.remove'),
    );
    if (!yes || !mounted) return;
    if (await run(() => widget.admin.api.delete('/teamsapp/bot'))) widget.onChanged();
  }

  Future<void> _package() async {
    final messenger = ScaffoldMessenger.of(context);
    final saved = context.t('mobile.gespeichert');
    final notSaved = context.t('mobile.nichtGespeichert');
    try {
      final bytes = await widget.admin.api.largeBytes('/teamsapp/package');
      final where = await saveFile(fileName: 'covey-teams-app.zip', bytes: bytes, mimeType: 'application/zip');
      if (where != null) messenger.showSnackBar(SnackBar(content: Text(saved)));
    } on ApiException catch (e) {
      if (mounted) setState(() => error = e.message);
    } on PlatformException {
      messenger.showSnackBar(SnackBar(content: Text(notSaved)));
    }
  }

  Future<void> _loadChannels() async {
    setState(() {
      _showChannels = !_showChannels;
      _channelError = null;
    });
    if (!_showChannels) return;
    try {
      final channels = objs(await widget.admin.api.get('/teamsapp/channels'));
      final agents = await widget.admin.api.agents();
      if (mounted) {
        setState(() {
          _channels = channels;
          _agents = agents;
        });
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _channelError = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = _status;
    if (s == null) return error == null ? const SizedBox.shrink() : SheetError(error!);
    if (!flag(s['available'])) return const SizedBox.shrink();
    final bot = _current;
    final has = bot.isNotEmpty;
    return SheetCard(
      title: context.t('teamsApp.title'),
      children: [
        SheetHint(context.t('teamsApp.desc')),
        if (error != null) SheetError(error!),
        if (_editing) ..._form(context, has) else ..._summary(context, s, bot),
        const SizedBox(height: 6),
        SheetHint(context.t('teamsApp.howTo')),
        if (_showChannels && has) ..._channelList(context, obj(s['channel_agents'])),
      ],
    );
  }

  List<Widget> _summary(BuildContext context, Map<String, dynamic> s, Map<String, dynamic> bot) {
    final has = bot.isNotEmpty;
    return [
      const SizedBox(height: 6),
      if (!has) SheetHint(context.t(_admin ? 'teamsApp.noBot' : 'teamsApp.noBotAsk')),
      if (has) ...[
        Text(
          context.t(
            'teamsApp.botLine',
            args: {'name': str(bot['name']), 'app': str(bot['app_id']), 'tenant': str(bot['tenant_id'])},
          ),
          style: context.type.bodyMedium?.copyWith(color: context.colors.textPrimary),
        ),
        if (str(bot['deleg_app_id']).isNotEmpty)
          SheetHint(context.t('teamsApp.delegLine', args: {'app': str(bot['deleg_app_id'])})),
        if (str(s['endpoint']).isNotEmpty) ...[
          const SizedBox(height: 6),
          SheetHint(context.t('teamsApp.endpoint')),
          SheetCode(str(s['endpoint'])),
          SheetHint(context.t('teamsApp.redirects')),
          for (final u in strs(s['redirect_uris'])) SheetCode(u),
          SheetHint(context.t('teamsApp.ssoResource')),
          SheetCode(str(s['sso_resource'])),
        ],
        if (!flag(s['site_configured'])) SheetError(context.t('teamsApp.noSiteURL')),
      ],
      Wrap(
        spacing: 20,
        children: [
          if (_admin)
            SheetLink(
              key: const ValueKey('teams-edit'),
              label: context.t(has ? 'teamsApp.edit' : 'teamsApp.setUp'),
              quiet: true,
              onTap: busy ? null : _edit,
            ),
          if (has && _manage) ...[
            SheetLink(
              key: const ValueKey('teams-package'),
              label: context.t('teamsApp.package'),
              quiet: true,
              onTap: _package,
            ),
            SheetLink(
              key: const ValueKey('teams-channels'),
              label: context.t(_showChannels ? 'teamsApp.hideChannels' : 'teamsApp.showChannels'),
              quiet: true,
              onTap: _loadChannels,
            ),
          ],
          if (has && _admin)
            SheetLink(
              key: const ValueKey('teams-remove'),
              label: context.t('teamsApp.remove'),
              danger: true,
              quiet: true,
              onTap: busy ? null : _remove,
            ),
        ],
      ),
    ];
  }

  List<Widget> _form(BuildContext context, bool has) {
    final keep = context.t('teamsApp.keepSecret');
    return [
      AdminField(_name, name: 'teams-name', label: context.t('teamsApp.fName'), hint: 'covey'),
      AdminField(_app, name: 'teams-app', label: context.t('teamsApp.fAppID'), mono: true),
      AdminField(_tenant, name: 'teams-tenant', label: context.t('teamsApp.fTenant'), mono: true),
      AdminField(
        _secret,
        name: 'teams-secret',
        label: context.t('teamsApp.fSecret'),
        hint: has ? keep : '',
        secret: true,
      ),
      const SizedBox(height: 6),
      Text(context.t('teamsApp.advanced'), style: context.type.titleSmall),
      AdminField(_sso, name: 'teams-sso', label: context.t('teamsApp.fSSO'), hint: 'covey', mono: true),
      SheetHint(context.t('teamsApp.delegHint')),
      AdminField(_delegApp, name: 'teams-deleg-app', label: context.t('teamsApp.fDelegApp'), mono: true),
      AdminField(
        _delegSecret,
        name: 'teams-deleg-secret',
        label: context.t('teamsApp.fDelegSecret'),
        hint: str(_current['deleg_app_id']).isNotEmpty ? keep : '',
        secret: true,
      ),
      SheetButtons(
        save: context.t(busy ? 'teamsApp.checking' : 'teamsApp.save'),
        onSave: busy ? null : _save,
        onCancel: busy ? null : () => setState(() => _editing = false),
      ),
    ];
  }

  List<Widget> _channelList(BuildContext context, Map<String, dynamic> defaults) {
    final channels = _channels;
    if (_channelError != null) return [SheetError(_channelError!)];
    if (channels == null) return [SheetHint(context.t('teamsApp.loading'))];
    if (channels.isEmpty) return [SheetHint(context.t('teamsApp.noChannels'))];
    final style = context.type.bodyMedium?.copyWith(color: context.colors.textPrimary);
    return [
      const SizedBox(height: 8),
      SheetHint(context.t('teamsApp.defaultAgent')),
      for (final c in channels)
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: DropdownButtonFormField<String>(
            key: ValueKey('channel:${str(c['channel_id'])}'),
            initialValue: _agents.any((a) => a.id == defaults[str(c['channel_id'])])
                ? str(defaults[str(c['channel_id'])])
                : '',
            isExpanded: true,
            decoration: InputDecoration(labelText: '${str(c['team'])} / ${str(c['channel'])}', isDense: true),
            items: [
              DropdownMenuItem(
                value: '',
                child: Text(context.t('teamsApp.nobody'), overflow: TextOverflow.ellipsis, style: style),
              ),
              for (final a in _agents)
                DropdownMenuItem(
                  value: a.id,
                  child: Text(a.displayName.isEmpty ? a.slug : a.displayName, style: style),
                ),
            ],
            onChanged: busy
                ? null
                : (id) => run(
                    () => widget.admin.api.put('/teamsapp/channel-agent', {
                      'channel_id': str(c['channel_id']),
                      'agent_id': (id ?? '').isEmpty ? null : id,
                    }),
                  ),
          ),
        ),
    ];
  }
}

class _UserPanel extends StatefulWidget {
  const _UserPanel(this.admin, {super.key});

  final Admin admin;

  @override
  State<_UserPanel> createState() => _UserPanelState();
}

class _UserPanelState extends State<_UserPanel> with AdminReads {
  Map<String, dynamic>? _status;
  List<Agent> _agents = const [];

  @override
  Future<void> read() async {
    final status = obj(await widget.admin.api.get('/teamsuser'));
    if (flag(status['available'])) _agents = await widget.admin.api.agents();
    _status = status;
  }

  String _named(String id) {
    final a = _agents.where((a) => a.id == id).firstOrNull;
    return a == null ? id : (a.displayName.isEmpty ? a.slug : a.displayName);
  }

  Future<void> _revoke(String agent) async {
    final yes = await confirmDanger(
      context,
      title: context.t('teamsUser.revoke'),
      text: _named(agent),
      yes: context.t('teamsUser.revoke'),
    );
    if (yes && mounted) {
      await run(() => widget.admin.api.delete('/teamsuser/delegations/${Uri.encodeComponent(agent)}'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = _status;
    if (s == null) return error == null ? const SizedBox.shrink() : SheetError(error!);
    if (!flag(s['available'])) return const SizedBox.shrink();
    final admin = widget.admin.me.isOrgAdmin;
    final manage = admin || widget.admin.me.role == 'agent_owner';
    final base = widget.admin.api.base;
    return SheetCard(
      title: context.t('teamsUser.title'),
      children: [
        SheetHint(context.t('teamsUser.desc')),
        if (error != null) SheetError(error!),
        SheetRows([
          for (final d in objs(s['delegations']))
            SheetLine(
              title: context.t(
                'teamsUser.actsAs',
                args: {'agent': _named(str(d['agent_id'])), 'who': str(d['ms_user'])},
              ),
              trailing: admin || (manage && d['human_id'] == s['me'])
                  ? SheetLink(
                      key: ValueKey('teams-revoke:${str(d['agent_id'])}'),
                      label: context.t('teamsUser.revoke'),
                      danger: true,
                      onTap: busy ? null : () => _revoke(str(d['agent_id'])),
                    )
                  : null,
            ),
        ]),
        // Signing in at Microsoft returns to the browser that started it.
        if (manage) ...[
          if (!flag(s['can_delegate'])) SheetHint(context.t('teamsApp.noSiteURL')),
          if (flag(s['can_delegate'])) SheetHint(context.t('mobile.targetsInBrowser')),
          Wrap(
            spacing: 20,
            children: [
              if (flag(s['can_delegate']))
                SheetLink(
                  key: const ValueKey('teams-connect'),
                  label: context.t('teamsUser.connect'),
                  quiet: true,
                  onTap: () => openOrSay(context, base.replace(path: '${base.path}/targets')),
                ),
            ],
          ),
        ],
        const SizedBox(height: 6),
        SheetHint(context.t('teamsUser.note')),
      ],
    );
  }
}
