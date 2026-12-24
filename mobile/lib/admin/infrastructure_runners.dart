import 'dart:async';
import 'dart:convert';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../api.dart';
import '../format.dart';
import '../i18n.dart';
import '../icons.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'infrastructure_workplaces.dart';
import 'kit.dart';
import 'members_parts.dart';

/// As the server's manage roles.
bool _manages(Admin a) => a.me.isOrgAdmin || a.me.role == 'agent_owner';

String _runnerName(BuildContext context, Map<String, dynamic> r) {
  if (str(r['name']).isNotEmpty) return str(r['name']);
  if (r['kind'] == 'builtin') return context.t('runners.builtin');
  if (str(r['description']).isNotEmpty) return str(r['description']);
  return str(r['id']).split('-').first;
}

/// The host's state as a colour and a word. Paused comes first: it is the one
/// state somebody wanted.
(Color, String) _state(BuildContext context, Map<String, dynamic> r) {
  final c = context.colors;
  final live = object(r['live']);
  if (str(r['paused_at']).isNotEmpty) return (c.textMuted, context.t('runners.paused'));
  if (live['connected'] != true) return (c.textMuted, context.t('runners.offline'));
  if (live['unresponsive'] == true) return (c.textDanger, context.t('runners.unresponsive'));
  return (c.textSuccess, context.t('runners.connected'));
}

String _ago(BuildContext context, Object? iso) {
  final at = DateTime.tryParse(str(iso));
  if (at == null) return '';
  final s = DateTime.now().difference(at).inSeconds;
  if (s < 90) return context.t('runners.agoJustNow');
  if (s < 3600) return context.t('runners.agoMinutes', count: (s / 60).round());
  if (s < 86400) return context.t('runners.agoHours', count: (s / 3600).round());
  return context.t('runners.agoDays', count: (s / 86400).round());
}

class Runners extends StatelessWidget {
  const Runners(this.admin, {super.key});

  final Admin admin;

  @override
  Widget build(BuildContext context) {
    final api = admin.api;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(padding: const EdgeInsets.only(top: 10), child: SheetHint(context.t('runners.intro'))),
        Loaded<Object?>(
          every: const Duration(seconds: 30),
          read: () => optional(() => api.get('/runners/health')),
          builder: (context, health, _) {
            final h = object(health);
            if (h['ready'] != false) return const SizedBox.shrink();
            return SheetCard(
              title: context.t('runners.problemsTitle'),
              children: [
                SheetHint(context.t('runners.problemsIntro')),
                for (final p in strings(h['problems'])) SheetError(p),
              ],
            );
          },
        ),
        Loaded<List<Map<String, dynamic>>>(
          every: const Duration(seconds: 10),
          read: () async => rows(await api.get('/runners')),
          builder: (context, list, reload) => _List(admin: admin, list: list, reload: reload),
        ),
        if (_manages(admin))
          Loaded<List<Map<String, dynamic>>>(
            read: () async => rows(await api.get('/runners/registration-tokens')),
            builder: (context, tokens, reload) => _Tokens(admin: admin, tokens: tokens, reload: reload),
          ),
        Loaded<Object?>(
          read: () => optional(() => api.get('/platform/home-store')),
          builder: (context, store, reload) => object(store)['enabled'] != true
              ? const SizedBox.shrink()
              : _Store(admin: admin, store: object(store), reload: reload),
        ),
      ],
    );
  }
}

class _List extends StatefulWidget {
  const _List({required this.admin, required this.list, required this.reload});

  final Admin admin;
  final List<Map<String, dynamic>> list;
  final Future<void> Function() reload;

  @override
  State<_List> createState() => _ListState();
}

class _ListState extends State<_List> with Acting {
  Future<void> _pause(Map<String, dynamic> r) async {
    final ok = await act(
      () => widget.admin.api.patch('/runners/${str(r['id'])}', {'paused': str(r['paused_at']).isEmpty}),
    );
    if (ok) await widget.reload();
  }

  @override
  Widget build(BuildContext context) => SheetCard(
    title: context.t('infra.tabRunners'),
    children: [
      for (final r in widget.list) ...[_line(context, r)],
      failureLine,
    ],
  );

  Widget _line(BuildContext context, Map<String, dynamic> r) {
    final live = object(r['live']);
    final capacity = object(r['capacity']);
    final (color, word) = _state(context, r);
    final total = numOf(capacity['total_bytes']);
    final free = numOf(capacity['free_bytes']);
    final used = total > 0 ? (total - free) / total : 0.0;
    final max = numOf(live['max_sandboxes']);
    final running = numOf(live['sandboxes']).toInt();
    final tags = strings(live['tags'] ?? r['tags']);
    final measured = DateTime.tryParse(str(capacity['measured_at']));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetRows([
          SheetLine(
            key: ValueKey('runner:${str(r['id'])}'),
            leading: Dot(color),
            title: _runnerName(context, r),
            small: [
              word,
              if (str(r['paused_at']).isNotEmpty)
                context.t('runners.pausedSince', args: {'when': _ago(context, r['paused_at'])})
              else if (live['connected'] != true && str(r['last_seen_at']).isNotEmpty)
                context.t('runners.lastSeen', args: {'when': _ago(context, r['last_seen_at'])}),
              if (live['unresponsive'] == true) context.t('runners.unresponsiveHint'),
              if (live['outdated'] == true) context.t('runners.outdated'),
              if (r['live'] is Map)
                max > 0
                    ? context.t('runners.sandboxesOf', args: {'running': running, 'max': max})
                    : context.t('runners.sandboxes', count: running),
              if (total > 0) context.t('runners.free', args: {'size': fmtBytes(free.toInt())}),
              if (total > 0 && measured != null && DateTime.now().difference(measured).inSeconds > 120)
                context.t('runners.diskAsOf', args: {'when': _ago(context, capacity['measured_at'])}),
              str(live['version'] ?? r['version']),
              tags.join(', '),
              strings(live['images']).join(', '),
              if (r['kind'] == 'builtin') context.t('runners.builtinHint'),
              if (str(r['owner_name']).isNotEmpty)
                context.t('runners.personalHint', args: {'name': str(r['owner_name'])}),
            ].where((s) => s.isNotEmpty).join(' · '),
            trailing: _manages(widget.admin)
                ? SheetIcon(
                    icon: str(r['paused_at']).isEmpty
                        ? const AppIcon(Icons.pause_rounded, CupertinoIcons.pause)
                        : const AppIcon(Icons.play_arrow_rounded, CupertinoIcons.play),
                    label: str(r['paused_at']).isEmpty
                        ? context.t('runners.detail.pause')
                        : context.t('runners.detail.resume'),
                    onTap: busy ? null : () => _pause(r),
                  )
                : Icon(AppIcons.chevron.of(context), size: 18),
            onTap: () async {
              await openAdminPage<void>(context, RunnerPage(widget.admin, id: str(r['id'])));
              await widget.reload();
            },
          ),
        ]),
        if (total > 0)
          LinearProgressIndicator(
            value: used.clamp(0, 1).toDouble(),
            minHeight: 4,
            borderRadius: BorderRadius.circular(2),
            backgroundColor: context.colors.fill,
            color: used > 0.9 ? context.colors.textDanger : context.colors.textSecondary,
          ),
      ],
    );
  }
}

class _Tokens extends StatefulWidget {
  const _Tokens({required this.admin, required this.tokens, required this.reload});

  final Admin admin;
  final List<Map<String, dynamic>> tokens;
  final Future<void> Function() reload;

  @override
  State<_Tokens> createState() => _TokensState();
}

class _TokensState extends State<_Tokens> with Acting {
  /// Shown once; only its hash lives on at the server. Gone with the page.
  String? _token;

  Future<void> _create() async {
    final ok = await act(() async {
      final r = object(await widget.admin.api.post('/runners/registration-tokens', {}));
      if (mounted) setState(() => _token = str(r['token']));
    });
    if (ok) await widget.reload();
  }

  Future<void> _revoke(Map<String, dynamic> t) async {
    final yes = await confirmDanger(
      context,
      title: context.t('runners.revokeToken'),
      yes: context.t('runners.revokeToken'),
    );
    if (!yes || !mounted) return;
    final ok = await act(() => widget.admin.api.post('/runners/registration-tokens/${str(t['id'])}/revoke', {}));
    if (ok) await widget.reload();
  }

  @override
  Widget build(BuildContext context) {
    final origin = '${widget.admin.api.base}';
    final token = _token;
    return SheetCard(
      title: context.t('runners.addTitle'),
      children: [
        SheetHint(context.t('runners.addHint')),
        if (token != null && token.isNotEmpty) ...[
          const SizedBox(height: 8),
          SheetHint(context.t('runners.tokenOnce')),
          CopyLine(
            'curl -fsSL $origin/install.sh | sh -s -- --runner\n'
            'covey-runner register --url $origin --token $token\n'
            'covey-runner run',
          ),
        ],
        SheetRows([for (final t in widget.tokens) _line(context, t)]),
        failureLine,
        MainButton(label: context.t('runners.newToken'), onPressed: busy ? null : _create),
      ],
    );
  }

  SheetLine _line(BuildContext context, Map<String, dynamic> t) {
    final expires = DateTime.tryParse(str(t['expires_at']));
    final revoked = str(t['revoked_at']).isNotEmpty;
    final expired = expires != null && expires.isBefore(DateTime.now());
    return SheetLine(
      title: when(context, t['created_at'], time: true),
      small: revoked
          ? context.t('runners.tokenRevoked')
          : expired
          ? context.t('runners.tokenExpired')
          : context.t('runners.tokenUsableUntil', args: {'until': when(context, t['expires_at'], time: true)}),
      trailing: revoked || expired
          ? null
          : SheetIcon(
              icon: AppIcons.delete,
              label: context.t('runners.revokeToken'),
              onTap: busy ? null : () => _revoke(t),
            ),
    );
  }
}

class _Store extends StatefulWidget {
  const _Store({required this.admin, required this.store, required this.reload});

  final Admin admin;
  final Map<String, dynamic> store;
  final Future<void> Function() reload;

  @override
  State<_Store> createState() => _StoreState();
}

class _StoreState extends State<_Store> with Acting {
  Map<String, dynamic>? _cleanup;

  Future<void> _run(bool preview) async {
    if (!preview) {
      final yes = await confirmDanger(
        context,
        title: context.t('runners.runCleanup'),
        text: context.t('runners.confirmCleanup'),
        yes: context.t('runners.runCleanup'),
      );
      if (!yes || !mounted) return;
    }
    final ok = await act(() async {
      final r = await postSlow(widget.admin, '/platform/home-store/cleanup?preview=$preview');
      if (mounted) setState(() => _cleanup = r);
    });
    if (ok && !preview) await widget.reload();
  }

  @override
  Widget build(BuildContext context) {
    final bytes = numOf(widget.store['bytes']).toInt();
    final logical = numOf(widget.store['logical_bytes']).toInt();
    final cleanup = _cleanup;
    final blocks = numOf(cleanup?['blocks_removed']).toInt();
    return SheetCard(
      title: context.t('runners.storeTitle'),
      children: [
        SheetHint(context.t('runners.storeHint')),
        const SizedBox(height: 8),
        Text(
          context.t('runners.storeSize', args: {'size': fmtBytes(bytes), 'agents': numOf(widget.store['agents'])}),
          style: context.type.bodyMedium,
        ),
        // Below 1.1x there is no saving worth claiming yet.
        if (logical > 0 && bytes > 0)
          SheetHint(
            logical / bytes >= 1.1
                ? context.t(
                    'runners.storeDedup',
                    args: {'logical': fmtBytes(logical), 'factor': (logical / bytes).toStringAsFixed(1)},
                  )
                : context.t('runners.storeNoDedupYet', args: {'logical': fmtBytes(logical)}),
          ),
        if (cleanup != null)
          SheetHint(
            context.t(
              cleanup['preview'] == true ? 'runners.cleanupPreview' : 'runners.cleanupDone',
              args: {'blocks': blocks, 'freed': fmtBytes(numOf(cleanup['freed_bytes']).toInt())},
            ),
          ),
        failureLine,
        if (_manages(widget.admin)) ...[
          MainButton(
            quiet: true,
            label: context.t('runners.previewCleanup'),
            onPressed: busy ? null : () => _run(true),
          ),
          MainButton(
            label: context.t('runners.runCleanup'),
            onPressed: busy || cleanup == null || cleanup['preview'] != true || blocks == 0 ? null : () => _run(false),
          ),
        ],
        SheetHint(context.t('runners.cleanupAutomatic')),
      ],
    );
  }
}

enum RunnerTab { identity, workplaces, log, state, maintenance }

/// One host: what it is called and may do, what it says, and its upkeep.
class RunnerPage extends StatefulWidget {
  const RunnerPage(this.admin, {super.key, required this.id});

  final Admin admin;
  final String id;

  @override
  State<RunnerPage> createState() => _RunnerPageState();
}

class _RunnerPageState extends State<RunnerPage> {
  RunnerTab _tab = RunnerTab.identity;
  String _title = '';

  Future<Object?> _read() async {
    final r = rows(await widget.admin.api.get('/runners')).where((r) => r['id'] == widget.id).firstOrNull;
    if (r != null && mounted) {
      final name = _runnerName(context, r);
      if (name != _title) setState(() => _title = name);
    }
    return r;
  }

  @override
  Widget build(BuildContext context) => AdminPage(
    title: _title,
    children: [
      Loaded<Object?>(
        every: const Duration(seconds: 10),
        read: _read,
        builder: (context, data, reload) {
          if (data == null) return SheetHint(context.t('runners.detail.gone'));
          final r = object(data);
          final manage = _manages(widget.admin);
          final tab = !manage && _tab == RunnerTab.maintenance ? RunnerTab.identity : _tab;
          final (color, word) = _state(context, r);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Dot(color),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SheetHint(
                      [
                        word,
                        if (object(r['live'])['outdated'] == true) context.t('runners.outdated'),
                        str(r['id']),
                      ].join(' · '),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              CapsuleTabs<RunnerTab>(
                name: 'runner',
                small: true,
                tabs: [
                  (RunnerTab.identity, context.t('runners.detail.subIdentity')),
                  (RunnerTab.workplaces, context.t('runners.detail.subWorkplaces')),
                  (RunnerTab.log, context.t('runners.detail.subLog')),
                  (RunnerTab.state, context.t('runners.detail.subState')),
                  if (manage) (RunnerTab.maintenance, context.t('runners.detail.subMaintenance')),
                ],
                selected: tab,
                onSelect: (t) => setState(() => _tab = t),
              ),
              switch (tab) {
                RunnerTab.identity => _Identity(admin: widget.admin, r: r, reload: reload),
                RunnerTab.workplaces => _Images(admin: widget.admin, r: r, reload: reload),
                RunnerTab.log => RunnerLog(admin: widget.admin, r: r, reload: reload),
                RunnerTab.state => _StateCard(r),
                RunnerTab.maintenance => _Maintenance(admin: widget.admin, r: r, reload: reload),
              },
            ],
          );
        },
      ),
    ],
  );
}

class _StateCard extends StatelessWidget {
  const _StateCard(this.r);

  final Map<String, dynamic> r;

  @override
  Widget build(BuildContext context) {
    final live = object(r['live']);
    final capacity = object(r['capacity']);
    final running = numOf(live['sandboxes'] ?? capacity['sandboxes']);
    final max = numOf(live['max_sandboxes'] ?? capacity['max_sandboxes']);
    String or(Object? a, Object? b) => str(a).isNotEmpty ? str(a) : (str(b).isNotEmpty ? str(b) : '—');
    final protocol = numOf(live['protocol'] ?? r['protocol']);
    return SheetCard(
      title: context.t('runners.detail.state'),
      children: [
        SheetRows([
          for (final (label, value) in [
            (context.t('runners.colVersion'), or(live['version'], r['version'])),
            (context.t('runners.detail.arch'), or(live['arch'], r['arch'])),
            (context.t('runners.detail.protocol'), protocol == 0 ? '—' : '$protocol'),
            (
              context.t('runners.detail.sandboxes'),
              max > 0 ? context.t('runners.detail.sandboxesOf', args: {'running': running, 'max': max}) : '$running',
            ),
            (context.t('runners.detail.workDir'), or(capacity['work_dir'], null)),
            (
              context.t('runners.detail.lastSeen'),
              str(r['last_seen_at']).isEmpty ? '—' : when(context, r['last_seen_at'], time: true),
            ),
          ])
            SheetLine(title: label, small: value),
        ]),
      ],
    );
  }
}

/// A field following the server: what the person has typed stays, what they
/// have not follows the next read.
class _Follow {
  _Follow(String value) : server = value, text = TextEditingController(text: value);

  String server;
  final TextEditingController text;

  void take(String value) {
    if (text.text == server) text.text = value;
    server = value;
  }

  bool get dirty => text.text.trim() != server;
}

List<String> _split(String v) => [
  for (final x in v.split(','))
    if (x.trim().isNotEmpty) x.trim(),
];

class _Identity extends StatefulWidget {
  const _Identity({required this.admin, required this.r, required this.reload});

  final Admin admin;
  final Map<String, dynamic> r;
  final Future<void> Function() reload;

  @override
  State<_Identity> createState() => _IdentityState();
}

class _IdentityState extends State<_Identity> with Acting {
  late final _name = _Follow(str(widget.r['name']));
  late final _description = _Follow(str(widget.r['description']));
  late final _tags = _Follow(strings(widget.r['extra_tags']).join(', '));

  @override
  void didUpdateWidget(_Identity old) {
    super.didUpdateWidget(old);
    _name.take(str(widget.r['name']));
    _description.take(str(widget.r['description']));
    _tags.take(strings(widget.r['extra_tags']).join(', '));
  }

  @override
  void dispose() {
    for (final f in [_name, _description, _tags]) {
      f.text.dispose();
    }
    super.dispose();
  }

  Future<void> _save(Map<String, Object?> body) async {
    final ok = await act(() => widget.admin.api.patch('/runners/${str(widget.r['id'])}', body));
    if (ok) await widget.reload();
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.r;
    final manage = _manages(widget.admin);
    final live = object(r['live']);
    String reported(Object? v) => strings(v).isEmpty ? '—' : strings(v).join(', ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetCard(
          title: context.t('runners.detail.identity'),
          children: [
            SheetHint(context.t('runners.detail.identityHint')),
            AdminInput(
              label: context.t('runners.detail.name'),
              controller: _name.text,
              hint: _runnerName(context, {...r, 'name': ''}),
              readOnly: !manage,
              onChanged: (_) => setState(() {}),
            ),
            AdminInput(
              label: context.t('runners.detail.description'),
              controller: _description.text,
              hint: context.t('runners.detail.descriptionPlaceholder'),
              readOnly: !manage,
              onChanged: (_) => setState(() {}),
            ),
            if (manage)
              MainButton(
                label: context.t('orgs.save'),
                onPressed: busy || !(_name.dirty || _description.dirty)
                    ? null
                    : () => _save({
                        if (_name.dirty) 'name': _name.text.text.trim(),
                        if (_description.dirty) 'description': _description.text.text.trim(),
                      }),
              ),
          ],
        ),
        SheetCard(
          title: context.t('runners.detail.steering'),
          children: [
            SheetHint(context.t('runners.detail.steeringHint')),
            AdminInput(
              label: context.t('runners.tagsLabel'),
              controller: _tags.text,
              hint: context.t('runners.tagsPlaceholder'),
              readOnly: !manage,
              onChanged: (_) => setState(() {}),
            ),
            if (manage)
              MainButton(
                label: context.t('orgs.save'),
                onPressed: busy || !_tags.dirty ? null : () => _save({'tags': _split(_tags.text.text)}),
              ),
            const SizedBox(height: 8),
            SheetHint('${context.t('runners.detail.reportedTags')}: ${reported(live['reported_tags'] ?? r['tags'])}'),
            SheetHint('${context.t('runners.detail.effectiveTags')}: ${reported(live['tags'] ?? r['tags'])}'),
          ],
        ),
        failureLine,
      ],
    );
  }
}

class _Images extends StatefulWidget {
  const _Images({required this.admin, required this.r, required this.reload});

  final Admin admin;
  final Map<String, dynamic> r;
  final Future<void> Function() reload;

  @override
  State<_Images> createState() => _ImagesState();
}

class _ImagesState extends State<_Images> with Acting {
  late final _assigned = _Follow(strings(widget.r['assigned_images']).join(', '));
  final _own = TextEditingController();
  List<Map<String, dynamic>> _workplaces = const [];
  bool _pulling = false;
  Map<String, dynamic>? _result;

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    final list = rows(await optional(() => widget.admin.api.get('/workplaces')));
    if (mounted) setState(() => _workplaces = list);
  }

  @override
  void didUpdateWidget(_Images old) {
    super.didUpdateWidget(old);
    _assigned.take(strings(widget.r['assigned_images']).join(', '));
  }

  @override
  void dispose() {
    _assigned.text.dispose();
    _own.dispose();
    super.dispose();
  }

  Future<void> _pull(Map<String, Object?> body) async {
    setState(() {
      _pulling = true;
      _result = null;
    });
    final ok = await act(() async {
      final r = await postSlow(widget.admin, '/runners/${str(widget.r['id'])}/pull', jsonEncode(body));
      if (mounted) _result = r;
    });
    if (mounted) setState(() => _pulling = false);
    if (ok) await widget.reload();
  }

  @override
  Widget build(BuildContext context) {
    final manage = _manages(widget.admin);
    final live = object(widget.r['live']);
    final connected = live['connected'] == true;
    final result = _result;
    final reported = strings(live['reported_images']);
    final can = connected && !busy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetCard(
          title: context.t('runners.imagesLabel'),
          children: [
            SheetHint(context.t('runners.detail.imagesHint')),
            AdminInput(
              label: context.t('runners.detail.assignedImages'),
              controller: _assigned.text,
              hint: context.t('runners.imagesPlaceholder'),
              readOnly: !manage,
              mono: true,
              onChanged: (_) => setState(() {}),
            ),
            if (manage)
              MainButton(
                label: context.t('orgs.save'),
                onPressed: busy || !_assigned.dirty
                    ? null
                    : () async {
                        final ok = await act(
                          () => widget.admin.api.patch('/runners/${str(widget.r['id'])}', {
                            'images': _split(_assigned.text.text),
                          }),
                        );
                        if (ok) await widget.reload();
                      },
              ),
            const SizedBox(height: 8),
            SheetHint(
              '${context.t('runners.detail.reportedImages')}: ${reported.isEmpty ? context.t('runners.imagesNone') : reported.join(', ')}',
            ),
          ],
        ),
        if (manage)
          SheetCard(
            title: context.t('runners.detail.pullTitle'),
            children: [
              SheetHint(context.t('runners.detail.pullHint')),
              if (!connected) SheetHint(context.t('runners.detail.pullOffline')),
              Wrap(
                spacing: 8,
                children: [
                  for (final w in _workplaces)
                    MainButton(
                      quiet: true,
                      label: str(w['label']).isEmpty ? str(w['name']) : str(w['label']),
                      onPressed: can ? () => _pull({'workplace': w['name']}) : null,
                    ),
                ],
              ),
              AdminInput(
                label: '',
                controller: _own,
                hint: context.t('runners.detail.pullPlaceholder'),
                mono: true,
                onChanged: (_) => setState(() {}),
              ),
              MainButton(
                label: context.t('runners.detail.pull'),
                onPressed: can && _own.text.trim().isNotEmpty ? () => _pull({'image': _own.text.trim()}) : null,
              ),
              if (_pulling) SheetHint(context.t('runners.detail.pullRunning')),
              if (result != null)
                result['ok'] == true
                    ? SheetHint(context.t('runners.detail.pullDone', args: {'image': str(result['image'])}))
                    : SheetError(
                        context.t(
                          'runners.detail.pullFailed',
                          args: {'image': str(result['image']), 'error': str(result['error'])},
                        ),
                      ),
            ],
          ),
        failureLine,
      ],
    );
  }
}

class _Maintenance extends StatefulWidget {
  const _Maintenance({required this.admin, required this.r, required this.reload});

  final Admin admin;
  final Map<String, dynamic> r;
  final Future<void> Function() reload;

  @override
  State<_Maintenance> createState() => _MaintenanceState();
}

class _MaintenanceState extends State<_Maintenance> with Acting {
  bool _updating = false;
  Map<String, dynamic>? _result;

  String get _path => '/runners/${str(widget.r['id'])}';

  Future<void> _update() async {
    setState(() {
      _updating = true;
      _result = null;
    });
    final ok = await act(() async {
      final r = await postSlow(widget.admin, '$_path/update');
      if (mounted) _result = r;
    });
    if (mounted) setState(() => _updating = false);
    if (ok) await widget.reload();
  }

  Future<void> _pause() async {
    final ok = await act(() => widget.admin.api.patch(_path, {'paused': str(widget.r['paused_at']).isEmpty}));
    if (ok) await widget.reload();
  }

  Future<void> _auto(bool on) async {
    final ok = await act(() => widget.admin.api.patch(_path, {'auto_update': on}));
    if (ok) await widget.reload();
  }

  Future<void> _remove() async {
    final yes = await confirmDanger(
      context,
      title: context.t('runners.detail.removeTitle'),
      text: context.t('runners.confirmDelete'),
      yes: context.t('runners.detail.remove'),
    );
    if (!yes || !mounted) return;
    final ok = await act(() => widget.admin.api.delete(_path));
    if (ok && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.r;
    final live = object(r['live']);
    final connected = live['connected'] == true;
    final remote = r['kind'] == 'remote';
    final paused = str(r['paused_at']).isNotEmpty;
    final auto = r['auto_update'] != false;
    final autoError = str(live['update_error']);
    final result = _result;
    final version = str(live['version']).isNotEmpty ? str(live['version']) : str(r['version']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (remote && str(r['owner_id']).isNotEmpty)
          SheetCard(
            title: context.t('runners.detail.updateTitle'),
            children: [
              SheetHint('${context.t('runners.colVersion')}: ${version.isEmpty ? '—' : version}'),
              SheetHint(context.t('runners.detail.updateWithApp')),
            ],
          )
        else if (remote)
          SheetCard(
            title: context.t('runners.detail.updateTitle'),
            children: [
              SheetHint(context.t('runners.detail.updateHint')),
              SheetHint('${context.t('runners.colVersion')}: ${version.isEmpty ? '—' : version}'),
              AdminSwitch(
                title: context.t('runners.detail.autoUpdate'),
                text: context.t('runners.detail.autoUpdateHint'),
                value: auto,
                onChanged: busy ? null : _auto,
              ),
              if (auto && autoError.isNotEmpty)
                SheetError(
                  context.t(
                    'runners.detail.autoUpdateFailed',
                    args: {'to': str(live['update_error_to']), 'error': autoError},
                  ),
                ),
              if (!connected) SheetHint(context.t('runners.detail.updateOffline')),
              MainButton(label: context.t('runners.detail.update'), onPressed: connected && !busy ? _update : null),
              if (_updating) SheetHint(context.t('runners.detail.updateRunning')),
              if (result != null) _outcome(context, result),
            ],
          ),
        SheetCard(
          title: context.t('runners.detail.pauseTitle'),
          children: [
            SheetHint(paused ? context.t('runners.detail.pausedHint') : context.t('runners.detail.pauseHint')),
            MainButton(
              quiet: true,
              label: paused ? context.t('runners.detail.resume') : context.t('runners.detail.pause'),
              onPressed: busy ? null : _pause,
            ),
          ],
        ),
        if (remote)
          SheetCard(
            title: context.t('runners.detail.removeTitle'),
            children: [
              SheetHint(context.t('runners.detail.removeHint')),
              SheetLink(
                label: context.t('runners.detail.remove'),
                danger: true,
                quiet: true,
                onTap: busy ? null : _remove,
              ),
            ],
          ),
        failureLine,
      ],
    );
  }

  Widget _outcome(BuildContext context, Map<String, dynamic> r) {
    final to = str(r['to']);
    final from = str(r['from']);
    // Carrying sandboxes is "not now", not a failure.
    if (r['planned'] == true) return SheetHint(context.t('runners.detail.updatePlanned', args: {'to': to}));
    if (r['ok'] != true) {
      return SheetError(context.t('runners.detail.updateFailed', args: {'error': str(r['error'])}));
    }
    return SheetHint(
      r['restarting'] == true
          ? context.t('runners.detail.updateDone', args: {'from': from, 'to': to})
          : context.t('runners.detail.updateCurrent', args: {'version': to.isEmpty ? from : to}),
    );
  }
}

/// What a host says, read again every five seconds.
class RunnerLog extends StatefulWidget {
  const RunnerLog({super.key, required this.admin, required this.r, required this.reload});

  final Admin admin;
  final Map<String, dynamic> r;
  final Future<void> Function() reload;

  @override
  State<RunnerLog> createState() => _RunnerLogState();
}

class _RunnerLogState extends State<RunnerLog> with Acting {
  final _search = TextEditingController();
  String _show = 'info';
  String? _agent;
  int _limit = 200;
  List<Map<String, dynamic>>? _lines;
  String? _readError;
  String _note = '';
  Timer? _timer;
  int _asked = 0;

  @override
  void initState() {
    super.initState();
    _read();
    _timer = Timer.periodic(const Duration(seconds: 5), (_) => _read());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    final asked = ++_asked;
    final query = Uri(
      queryParameters: {
        'level': _show,
        'limit': '$_limit',
        if (_search.text.trim().isNotEmpty) 'q': _search.text.trim(),
        'agent': ?_agent,
      },
    ).query;
    try {
      final lines = rows(await widget.admin.api.get('/runners/${str(widget.r['id'])}/logs?$query'));
      // A slow answer must not overwrite the one asked for after it.
      if (mounted && asked == _asked) {
        setState(() {
          _lines = lines;
          _readError = null;
        });
      }
    } on ApiException catch (e) {
      if (mounted && asked == _asked) setState(() => _readError = e.message);
    }
  }

  Future<void> _setLevel(String level) async {
    final ok = await act(() async {
      final res = object(await widget.admin.api.post('/runners/${str(widget.r['id'])}/log-level', {'level': level}));
      // Stored but not delivered: a host that is away takes it later.
      if (mounted) {
        _note = res['applied'] == true ? '' : context.t('runners.log.levelPending', args: {'error': str(res['error'])});
      }
    });
    if (ok) await widget.reload();
  }

  Widget _levels(String selected, ValueChanged<String>? onSelect, String name) => Wrap(
    spacing: 8,
    children: [
      for (final (l, label) in [
        ('info', context.t('runners.log.level_info')),
        ('debug', context.t('runners.log.level_debug')),
      ])
        ChoiceChip(
          key: ValueKey('$name:$l'),
          label: Text(label),
          selected: selected == l,
          showCheckmark: false,
          onSelected: onSelect == null || selected == l ? null : (_) => onSelect(l),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final r = widget.r;
    final live = object(r['live']);
    final connected = live['connected'] == true;
    final level = str(r['log_level']).isEmpty ? 'info' : str(r['log_level']);
    final ships = !connected || strings(live['features']).contains('log_shipping');
    final lines = _lines;
    var day = '';
    return SheetCard(
      title: context.t('runners.log.title'),
      children: [
        SheetHint(context.t('runners.log.hint')),
        if (_manages(widget.admin))
          Labelled(context.t('runners.log.levelLabel'), _levels(level, busy ? null : _setLevel, 'sends')),
        Labelled(
          context.t('runners.log.showLabel'),
          _levels(_show, (l) {
            setState(() => _show = l);
            _read();
          }, 'shows'),
        ),
        AdminInput(
          label: context.t('runners.log.searchLabel'),
          controller: _search,
          hint: context.t('runners.log.searchPlaceholder'),
          onChanged: (_) => _read(),
        ),
        if (!connected) SheetHint(context.t('runners.log.offline')),
        if (!ships) SheetError(context.t('runners.log.tooOld')),
        if (level == 'debug') SheetHint(context.t('runners.log.debugOn')),
        if (_note.isNotEmpty) SheetError(_note),
        if (_agent != null) ...[
          SheetHint(context.t('runners.log.filteredByAgent', args: {'agent': _agent!.split('-').first})),
          SheetLink(
            label: context.t('runners.log.clearFilter'),
            quiet: true,
            onTap: () {
              setState(() => _agent = null);
              _read();
            },
          ),
        ],
        failureLine,
        if (_readError != null) SheetError(_readError!),
        if (lines == null && _readError == null) SheetHint(context.t('common.loading')),
        if (lines != null && lines.isEmpty && ships) SheetHint(context.t('runners.log.empty')),
        // Newest first; a day's name stands before its first line.
        for (final l in lines ?? const <Map<String, dynamic>>[]) ...[
          if (when(context, l['ts']) != day)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(day = when(context, l['ts']), style: context.type.labelMedium),
            ),
          _line(context, l),
        ],
        if (lines != null && lines.length >= _limit && _limit < 1000)
          SheetLink(
            label: context.t('runners.log.more'),
            quiet: true,
            onTap: () {
              setState(() => _limit += 200);
              _read();
            },
          ),
        if (lines != null && lines.length >= 1000) SheetHint(context.t('runners.log.capped')),
      ],
    );
  }

  Widget _line(BuildContext context, Map<String, dynamic> l) {
    final at = DateTime.tryParse(str(l['ts']))?.toLocal();
    String two(int n) => '$n'.padLeft(2, '0');
    final time = at == null ? '' : '${two(at.hour)}:${two(at.minute)}:${two(at.second)}';
    final agent = str(l['agent_id']);
    final mono = context.type.bodySmall?.copyWith(fontFamily: 'Menlo', fontSize: 11.5);
    final bad = l['level'] == 'warn' || l['level'] == 'error';
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectableText(
            [
              time,
              str(l['level']),
              str(l['msg']),
              for (final e in object(l['attrs']).entries) '${e.key}=${e.value}',
            ].join(' '),
            style: mono?.copyWith(color: bad ? context.colors.textDanger : context.colors.textPrimary),
          ),
          if (agent.isNotEmpty)
            SheetLink(
              label: context.t('runners.log.agentChip', args: {'agent': agent.split('-').first}),
              quiet: true,
              onTap: () {
                setState(() => _agent = _agent == agent ? null : agent);
                _read();
              },
            ),
        ],
      ),
    );
  }
}
