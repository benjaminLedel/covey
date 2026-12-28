import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../format.dart';
import '../i18n.dart';
import '../icons.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'kit.dart';
import 'members_parts.dart';

typedef _Data = ({
  List<Map<String, dynamic>> seats,
  List<Map<String, dynamic>> engines,
  List<Map<String, dynamic>> agents,
  List<Map<String, dynamic>> secrets,
});

/// Seats (an engine plus the capacity that runs it) and the engines.
class Runtimes extends StatelessWidget {
  const Runtimes(this.admin, {super.key});

  final Admin admin;

  Future<_Data> _read() async {
    final api = admin.api;
    return (
      seats: rows(await api.get('/runtime-instances')),
      engines: rows(await api.get('/runtimes')),
      agents: rows(await optional(() => api.get('/agents'))),
      secrets: rows(await optional(() => api.get('/secrets'))),
    );
  }

  @override
  Widget build(BuildContext context) => Loaded<_Data>(
    read: _read,
    builder: (context, d, reload) {
      final canEdit = admin.me.isSecurity;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(padding: const EdgeInsets.only(top: 10), child: SheetHint(context.t('runtimes.desc'))),
          _Heading(context.t('runtimes.instances.title'), context.t('runtimes.instances.desc')),
          for (final seat in d.seats)
            _Seat(
              key: ValueKey('seat:${str(seat['id'])}'),
              admin: admin,
              seat: seat,
              data: d,
              canEdit: canEdit,
              reload: reload,
            ),
          if (d.seats.isEmpty) SheetHint(context.t('runtimes.instances.none')),
          if (canEdit) _CreateSeat(admin: admin, engines: d.engines, reload: reload),
          _Heading(context.t('runtimes.engines.title'), context.t('runtimes.engines.subtitle')),
          for (final engine in d.engines) _Engine(engine),
        ],
      );
    },
  );
}

class _Heading extends StatelessWidget {
  const _Heading(this.title, this.hint);

  final String title;
  final String hint;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(2, 20, 2, 0),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: context.type.titleMedium),
        SheetHint(hint),
      ],
    ),
  );
}

class _Engine extends StatefulWidget {
  const _Engine(this.engine);

  final Map<String, dynamic> engine;

  @override
  State<_Engine> createState() => _EngineState();
}

class _EngineState extends State<_Engine> {
  bool _open = false;

  static String _plain(String s) => s.replaceAll('`', '');

  @override
  Widget build(BuildContext context) {
    final e = widget.engine;
    final setup = rows(e['setup']);
    final capabilities = object(e['capabilities']);
    return SheetCard(
      title: str(e['label']),
      action: setup.isEmpty
          ? null
          : SheetIcon(
              icon: AppIcons.info,
              label: context.t('runtimes.showInfo'),
              onTap: () => setState(() => _open = !_open),
            ),
      children: [
        SheetHint('${str(e['name'])} · ${str(e['description'])}'),
        SheetHint(
          rows(e['credentials']).isEmpty ? context.t('runtimes.noCredential') : context.t('runtimes.needsCredential'),
        ),
        if (e['capabilities'] != null && capabilities['resume'] != true)
          SheetError('${context.t('runtimes.instances.noResume')}. ${context.t('runtimes.instances.noResumeHint')}'),
        if (_open) ...[
          const SizedBox(height: 8),
          Text(context.t('runtimes.setup', args: {'label': str(e['label'])}), style: context.type.labelLarge),
          for (var i = 0; i < setup.length; i++) ...[
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('${i + 1}. ${_plain(str(setup[i]['text']))}', style: context.type.bodySmall),
            ),
            for (final item in strings(setup[i]['items']))
              Padding(padding: const EdgeInsets.only(left: 16), child: SheetHint('· ${_plain(item)}')),
          ],
        ],
      ],
    );
  }
}

class _CreateSeat extends StatefulWidget {
  const _CreateSeat({required this.admin, required this.engines, required this.reload});

  final Admin admin;
  final List<Map<String, dynamic>> engines;
  final Future<void> Function() reload;

  @override
  State<_CreateSeat> createState() => _CreateSeatState();
}

class _CreateSeatState extends State<_CreateSeat> with Acting {
  bool _open = false;
  String _engine = '';
  final _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    final ok = await act(
      () => widget.admin.api.post('/runtime-instances', {'engine': _engine, 'display_name': _name.text.trim()}),
    );
    if (!ok || !mounted) return;
    _name.clear();
    setState(() => _open = false);
    await widget.reload();
  }

  @override
  Widget build(BuildContext context) {
    if (!_open) {
      return Align(
        alignment: AlignmentDirectional.centerStart,
        child: MainButton(label: context.t('runtimes.instances.add'), onPressed: () => setState(() => _open = true)),
      );
    }
    return SheetCard(
      title: context.t('runtimes.instances.add'),
      children: [
        AdminSelect<String>(
          label: context.t('runtimes.instances.engine'),
          value: _engine,
          items: [('', '—'), for (final e in widget.engines) (str(e['name']), str(e['label']))],
          onChanged: (v) => setState(() => _engine = v),
        ),
        AdminInput(
          label: context.t('runtimes.instances.name'),
          controller: _name,
          hint: context.t('runtimes.instances.namePlaceholder'),
          onChanged: (_) => setState(() {}),
        ),
        failureLine,
        SheetButtons(
          save: context.t('runtimes.instances.create'),
          onSave: busy || _engine.isEmpty || _name.text.trim().isEmpty ? null : _create,
          onCancel: () => setState(() => _open = false),
        ),
      ],
    );
  }
}

enum _Panel { none, endpoint, env, addCredential }

class _Seat extends StatefulWidget {
  const _Seat({
    super.key,
    required this.admin,
    required this.seat,
    required this.data,
    required this.canEdit,
    required this.reload,
  });

  final Admin admin;
  final Map<String, dynamic> seat;
  final _Data data;
  final bool canEdit;
  final Future<void> Function() reload;

  @override
  State<_Seat> createState() => _SeatState();
}

class _SeatState extends State<_Seat> with Acting {
  _Panel _panel = _Panel.none;

  String get _path => '/runtime-instances/${str(widget.seat['id'])}';

  Future<bool> _write(Future<dynamic> Function() change) async {
    final ok = await act(() async => await change());
    if (ok) await widget.reload();
    return ok;
  }

  void _toggle(_Panel p) => setState(() => _panel = _panel == p ? _Panel.none : p);

  Future<void> _closePanel() async {
    setState(() => _panel = _Panel.none);
    await widget.reload();
  }

  Future<void> _delete() async {
    final yes = await confirmDanger(
      context,
      title: context.t('secrets.delete'),
      text: context.t('runtimes.instances.deleteConfirm', args: {'name': str(widget.seat['display_name'])}),
      yes: context.t('secrets.delete'),
    );
    if (yes && mounted) await _write(() => widget.admin.api.delete(_path));
  }

  @override
  Widget build(BuildContext context) {
    final seat = widget.seat;
    final data = widget.data;
    final engine = data.engines.where((e) => e['name'] == seat['engine']).firstOrNull;
    final endpointDefault = str(object(engine?['endpoint'])['default']);
    final env = object(seat['env']);
    final creds = rows(seat['creds']);
    final bindings = rows(seat['bindings']);
    String agentName(String id) =>
        str(data.agents.where((a) => a['id'] == id).firstOrNull?['display_name'] ?? id.split('-').first);
    final assigned = [
      for (final a in data.agents)
        if (a['runtime_id'] == seat['id']) str(a['display_name']),
    ];
    final stray = [
      for (final a in data.agents)
        if (a['runtime'] == seat['engine'] && a['runtime_id'] != seat['id']) a,
    ];
    return SheetCard(
      title: str(seat['display_name']),
      action: widget.canEdit
          ? SheetIcon(icon: AppIcons.delete, label: context.t('secrets.delete'), onTap: busy ? null : _delete)
          : null,
      children: [
        SheetHint(
          [
            str(engine?['label'] ?? seat['engine']),
            str(seat['model']),
            str(seat['base_url']),
          ].where((s) => s.isNotEmpty).join(' · '),
        ),
        if (seat['can_carry_blocking'] != true)
          SheetError('${context.t('runtimes.instances.noResume')}. ${context.t('runtimes.instances.noResumeHint')}'),
        Wrap(
          spacing: 16,
          children: [
            if (endpointDefault.isNotEmpty)
              SheetLink(
                label: context.t('runtimes.instances.endpoint'),
                quiet: true,
                onTap: () => _toggle(_Panel.endpoint),
              ),
            if (widget.canEdit || env.isNotEmpty)
              SheetLink(
                label: env.isEmpty
                    ? context.t('runtimes.instances.env')
                    : '${context.t('runtimes.instances.env')} (${env.length})',
                quiet: true,
                onTap: () => _toggle(_Panel.env),
              ),
          ],
        ),
        if (_panel == _Panel.endpoint)
          _Endpoint(
            admin: widget.admin,
            seat: seat,
            engineDefault: endpointDefault,
            canEdit: widget.canEdit,
            done: _closePanel,
          ),
        if (_panel == _Panel.env)
          _Env(admin: widget.admin, path: _path, env: env, canEdit: widget.canEdit, done: _closePanel),
        if (creds.isEmpty) SheetError(context.t('runtimes.instances.noCapacity')),
        for (final c in creds)
          _Credential(
            key: ValueKey('cred:${c['ord']}'),
            admin: widget.admin,
            path: '$_path/credentials/${numOf(c['ord'])}',
            cred: c,
            seats: [
              for (final b in bindings)
                if (b['ord'] == c['ord']) '${agentName(str(b['agent_id']))} (${_reason(context, str(b['reason']))})',
            ],
            canEdit: widget.canEdit,
            reload: widget.reload,
          ),
        if (widget.canEdit && _panel != _Panel.addCredential)
          SheetLink(
            label: context.t('runtimes.instances.addCredential'),
            quiet: true,
            onTap: () => _toggle(_Panel.addCredential),
          ),
        if (_panel == _Panel.addCredential)
          _AddCredential(
            admin: widget.admin,
            path: '$_path/credentials',
            engine: engine,
            secrets: data.secrets,
            done: _closePanel,
            cancel: () => _toggle(_Panel.addCredential),
          ),
        const SizedBox(height: 8),
        SheetHint(
          '${context.t('runtimes.instances.worksHere')} ${assigned.isEmpty ? context.t('runtimes.instances.nobody') : assigned.join(', ')}',
        ),
        if (stray.isNotEmpty) ...[
          SheetError(context.t('runtimes.instances.strayLabel')),
          for (final a in stray) ...[
            SheetHint(context.t('runtimes.instances.strayHint', args: {'name': str(a['display_name'])})),
            SheetLink(
              label: context.t('runtimes.instances.moveHere', args: {'name': str(a['display_name'])}),
              quiet: true,
              onTap: busy
                  ? null
                  : () => _write(
                      () =>
                          widget.admin.api.post('/agents/${str(a['id'])}/runtime-instance', {'runtime_id': seat['id']}),
                    ),
            ),
          ],
        ],
        failureLine,
      ],
    );
  }

  String _reason(BuildContext context, String reason) => switch (reason) {
    'initial' => context.t('runtimes.instances.reason.initial'),
    'limit' => context.t('runtimes.instances.reason.limit'),
    'error' => context.t('runtimes.instances.reason.error'),
    'return' => context.t('runtimes.instances.reason.return'),
    'paused' => context.t('runtimes.instances.reason.paused'),
    _ => reason,
  };
}

/// Where a gateway engine's seat points, and what is served there.
class _Endpoint extends StatefulWidget {
  const _Endpoint({
    required this.admin,
    required this.seat,
    required this.engineDefault,
    required this.canEdit,
    required this.done,
  });

  final Admin admin;
  final Map<String, dynamic> seat;
  final String engineDefault;
  final bool canEdit;
  final Future<void> Function() done;

  @override
  State<_Endpoint> createState() => _EndpointState();
}

class _EndpointState extends State<_Endpoint> with Acting {
  late final _url = TextEditingController(text: str(widget.seat['base_url']));
  late final _models = TextEditingController(text: strings(widget.seat['models']).join('\n'));
  late final _efforts = TextEditingController(text: strings(widget.seat['effort_levels']).join(', '));

  @override
  void dispose() {
    _url.dispose();
    _models.dispose();
    _efforts.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final ok = await act(
      () => widget.admin.api.put('/runtime-instances/${str(widget.seat['id'])}/endpoint', {
        'base_url': _url.text.trim(),
        'models': _models.text.split('\n'),
        'effort_levels': _efforts.text.split(','),
      }),
    );
    if (ok) await widget.done();
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      AdminInput(
        label: context.t('runtimes.instances.endpointUrl'),
        controller: _url,
        hint: widget.engineDefault,
        help: context.t('runtimes.instances.endpointUrlHint', args: {'default': widget.engineDefault}),
        readOnly: !widget.canEdit,
        mono: true,
      ),
      AdminInput(
        label: context.t('runtimes.instances.endpointModels'),
        controller: _models,
        help: context.t('runtimes.instances.endpointModelsHint'),
        readOnly: !widget.canEdit,
        lines: 2,
        mono: true,
      ),
      AdminInput(
        label: context.t('runtimes.instances.endpointEfforts'),
        controller: _efforts,
        help: context.t('runtimes.instances.endpointEffortsHint'),
        readOnly: !widget.canEdit,
        mono: true,
      ),
      failureLine,
      if (widget.canEdit)
        MainButton(label: context.t('runtimes.instances.endpointSave'), onPressed: busy ? null : _save),
    ],
  );
}

/// The sandbox's environment as NAME=value lines. Which names are allowed is
/// the server's rule; its sentence is shown as it comes.
class _Env extends StatefulWidget {
  const _Env({required this.admin, required this.path, required this.env, required this.canEdit, required this.done});

  final Admin admin;
  final String path;
  final Map<String, dynamic> env;
  final bool canEdit;
  final Future<void> Function() done;

  @override
  State<_Env> createState() => _EnvState();
}

class _EnvState extends State<_Env> with Acting {
  late final _text = TextEditingController(
    text: (widget.env.keys.toList()..sort()).map((k) => '$k=${widget.env[k]}').join('\n'),
  );
  int _badLine = 0;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final vars = <String, String>{};
    final lines = _text.text.split('\n');
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final eq = line.indexOf('=');
      if (eq <= 0) {
        setState(() => _badLine = i + 1);
        return;
      }
      vars[line.substring(0, eq).trim()] = line.substring(eq + 1).trim();
    }
    setState(() => _badLine = 0);
    final ok = await act(() => widget.admin.api.put('${widget.path}/env', {'env': vars}));
    if (ok) await widget.done();
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      AdminInput(
        label: context.t('runtimes.instances.envLabel'),
        controller: _text,
        hint: 'TZ=Europe/Berlin',
        help: context.t('runtimes.instances.envHint'),
        readOnly: !widget.canEdit,
        lines: 3,
        mono: true,
      ),
      if (_badLine > 0) SheetError(context.t('runtimes.instances.envBadLine', args: {'line': _badLine})),
      failureLine,
      if (widget.canEdit) MainButton(label: context.t('runtimes.instances.envSave'), onPressed: busy ? null : _save),
    ],
  );
}

class _Credential extends StatefulWidget {
  const _Credential({
    super.key,
    required this.admin,
    required this.path,
    required this.cred,
    required this.seats,
    required this.canEdit,
    required this.reload,
  });

  final Admin admin;
  final String path;
  final Map<String, dynamic> cred;
  final List<String> seats;
  final bool canEdit;
  final Future<void> Function() reload;

  @override
  State<_Credential> createState() => _CredentialState();
}

class _CredentialState extends State<_Credential> with Acting {
  bool _editing = false;

  Future<bool> _write(Future<dynamic> Function() change) async {
    final ok = await act(() async => await change());
    if (ok) await widget.reload();
    return ok;
  }

  Future<void> _remove() async {
    final yes = await confirmDanger(
      context,
      title: context.t('secrets.delete'),
      text: context.t('runtimes.instances.removeCredentialConfirm'),
      yes: context.t('secrets.delete'),
    );
    if (yes && mounted) await _write(() => widget.admin.api.delete(widget.path));
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.cred;
    final colors = context.colors;
    final lang = Strings.of(context).language;
    final limit = object(c['limit']);
    final usage = object(c['usage']);
    final reported = c['reported'] is Map && numOf(object(c['reported'])['window_percent']) >= 0
        ? object(c['reported'])
        : null;
    final pausedAt = str(c['paused_at']);
    final until = DateTime.tryParse(str(c['cooldown_until']));
    final parked = until != null && until.isAfter(DateTime.now());
    final tokens = limit['unit'] == 'tokens';
    final used = numOf(tokens ? usage['tokens'] : usage['usd']);
    final amount = numOf(limit['amount']);
    final share = numOf(limit['window_secs']) > 0 && amount > 0 ? (used / amount).clamp(0, 1).toDouble() : 0.0;
    String amountOf(num n) => tokens ? _count(n, lang) : fmtUsd(n.toDouble(), lang);
    final window = _window(numOf(c['window_secs']).toInt());
    final kind = switch (str(c['kind'])) {
      'subscription' => (
        context.t('runtimes.instances.kind.subscription'),
        context.t('runtimes.instances.kindHint.subscription'),
      ),
      _ => (context.t('runtimes.instances.kind.api_key'), context.t('runtimes.instances.kindHint.api_key')),
    };
    final slot = numOf(c['secret_slot']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Divider(height: 17, color: colors.hairline),
        Row(
          children: [
            Expanded(
              child: Tooltip(
                message: kind.$2,
                child: Text(
                  str(c['label']).isEmpty
                      ? context.t('runtimes.instances.unnamed', args: {'ord': numOf(c['ord'])})
                      : str(c['label']),
                  style: context.type.bodyMedium,
                ),
              ),
            ),
            if (widget.canEdit) ...[
              if (parked)
                SheetIcon(
                  icon: const AppIcon(Icons.lock_open_rounded, CupertinoIcons.lock_open),
                  label: context.t('runtimes.instances.release'),
                  onTap: busy ? null : () => _write(() => widget.admin.api.patch(widget.path, {'cooldown': false})),
                ),
              SheetIcon(
                icon: pausedAt.isEmpty
                    ? const AppIcon(Icons.pause_rounded, CupertinoIcons.pause)
                    : const AppIcon(Icons.play_arrow_rounded, CupertinoIcons.play),
                label: context.t(pausedAt.isEmpty ? 'runtimes.instances.pause' : 'runtimes.instances.resume'),
                onTap: busy
                    ? null
                    : () => _write(() => widget.admin.api.patch(widget.path, {'paused': pausedAt.isEmpty})),
              ),
              SheetIcon(
                icon: AppIcons.sliders,
                label: context.t('runtimes.instances.limit'),
                onTap: () => setState(() => _editing = !_editing),
              ),
              SheetIcon(icon: AppIcons.delete, label: context.t('secrets.delete'), onTap: busy ? null : _remove),
            ],
          ],
        ),
        SheetHint('${kind.$1} · ${str(c['secret_key'])}${slot > 0 ? '#$slot' : ''}'),
        if (pausedAt.isNotEmpty)
          SheetError(context.t('runtimes.instances.paused', args: {'since': when(context, pausedAt, time: true)})),
        if (parked)
          SheetError(
            [
              context.t('runtimes.instances.parked', args: {'until': when(context, c['cooldown_until'], time: true)}),
              str(c['cooldown_reason']),
            ].where((s) => s.isNotEmpty).join(' · '),
          ),
        if (widget.seats.isNotEmpty) SheetHint(widget.seats.join(', ')),
        // The provider's own number first, where there is one.
        if (reported != null) ...[
          _Bar(numOf(reported['window_percent']) / 100, warn: 0.7, danger: 0.9),
          SheetHint(
            [
              context.t(
                'runtimes.instances.reported',
                args: {
                  'window': numOf(reported['window_percent']),
                  'week': numOf(reported['week_percent']) >= 0 ? numOf(reported['week_percent']) : '—',
                },
              ),
              if (reported['stale'] == true) context.t('runtimes.instances.stale'),
            ].join(' · '),
          ),
        ],
        if (numOf(limit['window_secs']) > 0) ...[
          _Bar(share, warn: 0.8, danger: 1),
          SheetHint(
            context.t(
              'runtimes.instances.usedOfLimit',
              args: {'used': amountOf(used), 'limit': amountOf(amount), 'window': window},
            ),
          ),
        ] else
          SheetHint(
            context.t(
              'runtimes.instances.usedNoLimit',
              args: {
                'usd': fmtUsd(numOf(usage['usd']).toDouble(), lang),
                'tokens': _count(numOf(usage['tokens']), lang),
                'window': window,
              },
            ),
          ),
        // What the money figure means depends on the kind of capacity.
        if (c['metered'] != true && numOf(usage['usd']) > 0) SheetHint(context.t('runtimes.instances.notionalHint')),
        if (_editing)
          _Limit(
            limit: limit,
            metered: c['metered'] == true,
            busy: busy,
            onSave: (l) async {
              if (await _write(() => widget.admin.api.patch(widget.path, {'limit': l})) && mounted) {
                setState(() => _editing = false);
              }
            },
          ),
        failureLine,
      ],
    );
  }

  static String _window(int secs) => secs % 86400 == 0 ? '${secs ~/ 86400} d' : '${(secs / 3600).round()} h';

  static String _count(num n, String lang) => n >= 1000000
      ? '${(n / 1000000).toStringAsFixed(1)} M'
      : n >= 1000
      ? '${(n / 1000).toStringAsFixed(1)} k'
      : '$n';
}

class _Bar extends StatelessWidget {
  const _Bar(this.share, {required this.warn, required this.danger});

  final double share;
  final double warn;
  final double danger;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: LinearProgressIndicator(
      value: share.clamp(0, 1),
      minHeight: 5,
      borderRadius: BorderRadius.circular(3),
      backgroundColor: context.colors.fill,
      color: share >= danger
          ? context.colors.textDanger
          : share >= warn
          ? context.colors.textSecondary
          : context.colors.textPrimary,
    ),
  );
}

class _Limit extends StatefulWidget {
  const _Limit({required this.limit, required this.metered, required this.busy, required this.onSave});

  final Map<String, dynamic> limit;
  final bool metered;
  final bool busy;
  final void Function(Map<String, Object?>) onSave;

  @override
  State<_Limit> createState() => _LimitState();
}

class _LimitState extends State<_Limit> {
  late final _amount = TextEditingController(
    text: numOf(widget.limit['amount']) == 0 ? '' : '${numOf(widget.limit['amount'])}',
  );
  late final _hours = TextEditingController(
    text: numOf(widget.limit['window_secs']) == 0 ? '5' : '${numOf(widget.limit['window_secs']) / 3600}',
  );
  // Money where money is spent, the window's quota where it is not.
  late String _unit = str(widget.limit['unit']).isEmpty
      ? (widget.metered ? 'usd' : 'tokens')
      : str(widget.limit['unit']);

  @override
  void dispose() {
    _amount.dispose();
    _hours.dispose();
    super.dispose();
  }

  static double _number(String s) => double.tryParse(s.trim().replaceAll(',', '.')) ?? 0;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      AdminInput(label: context.t('runtimes.instances.amount'), controller: _amount, number: true),
      AdminSelect<String>(
        label: context.t('runtimes.instances.unit'),
        value: _unit,
        items: [
          ('usd', context.t('runtimes.instances.unitUsd')),
          ('tokens', context.t('runtimes.instances.unitTokens')),
        ],
        onChanged: (v) => setState(() => _unit = v),
      ),
      AdminInput(label: context.t('runtimes.instances.windowHours'), controller: _hours, number: true),
      SheetHint(context.t('runtimes.instances.limitHint')),
      MainButton(
        label: context.t('runtimes.instances.saveLimit'),
        onPressed: widget.busy
            ? null
            : () => widget.onSave({
                'amount': _number(_amount.text),
                'unit': _unit,
                'window_secs': (_number(_hours.text) * 3600).round(),
              }),
      ),
    ],
  );
}

class _AddCredential extends StatefulWidget {
  const _AddCredential({
    required this.admin,
    required this.path,
    required this.engine,
    required this.secrets,
    required this.done,
    required this.cancel,
  });

  final Admin admin;
  final String path;
  final Map<String, dynamic>? engine;
  final List<Map<String, dynamic>> secrets;
  final Future<void> Function() done;
  final VoidCallback cancel;

  @override
  State<_AddCredential> createState() => _AddCredentialState();
}

class _AddCredentialState extends State<_AddCredential> with Acting {
  late final _kinds = rows(widget.engine?['credentials']);
  late String _kind = _kinds.isEmpty ? '' : str(_kinds.first['kind']);
  int? _slot;
  final _label = TextEditingController();

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final declared = _kinds.where((k) => k['kind'] == _kind).firstOrNull;
    // The key follows from the engine's declaration; nothing else would load.
    final key = str(declared?['secret']);
    final values = rows(widget.secrets.where((s) => s['key'] == key).firstOrNull?['values']);
    final slots = [for (final v in values) numOf(v['slot']).toInt()];
    final slot = slots.contains(_slot) ? _slot! : (slots.isEmpty ? 0 : slots.first);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AdminSelect<String>(
          label: context.t('runtimes.instances.kindLabel'),
          value: _kind,
          items: [for (final k in _kinds) (str(k['kind']), str(k['label']))],
          onChanged: (v) => setState(() => _kind = v),
        ),
        if (values.isNotEmpty)
          AdminSelect<int>(
            label: context.t('runtimes.instances.value'),
            value: slot,
            items: [
              for (final v in values)
                (
                  numOf(v['slot']).toInt(),
                  '$key${numOf(v['slot']) > 0 ? ' #${numOf(v['slot'])}' : ''}'
                      '${str(v['prefix']).isEmpty ? '' : ' (${str(v['prefix'])}…)'}',
                ),
            ],
            onChanged: (v) => setState(() => _slot = v),
          ),
        AdminInput(
          label: context.t('runtimes.instances.label'),
          controller: _label,
          hint: context.t('runtimes.instances.labelHint'),
        ),
        if (declared != null && values.isEmpty)
          SheetError(context.t('runtimes.instances.missingSecret', args: {'key': key})),
        failureLine,
        SheetButtons(
          save: context.t('secrets.pool.add'),
          onSave: busy || declared == null || values.isEmpty
              ? null
              : () async {
                  final ok = await act(
                    () => widget.admin.api.post(widget.path, {
                      'kind': _kind,
                      'secret_key': key,
                      'secret_slot': slot,
                      'label': _label.text.trim(),
                    }),
                  );
                  if (ok) await widget.done();
                },
          onCancel: widget.cancel,
        ),
      ],
    );
  }
}
