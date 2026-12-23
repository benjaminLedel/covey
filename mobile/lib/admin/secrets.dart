import 'package:flutter/material.dart';

import '../api.dart';
import '../i18n.dart';
import '../icons.dart';
import '../models.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'kit.dart';
import 'targets_bits.dart';

/// The organisation's secret store (#884). A sensitive value is write-only:
/// what was typed leaves the field once it is saved.
class SecretsPage extends StatefulWidget {
  const SecretsPage(this.admin, {super.key});

  final Admin admin;

  @override
  State<SecretsPage> createState() => _SecretsPageState();
}

/// A fortnight before its date the platform starts saying so, as the lint does.
const _warnAhead = Duration(days: 14);

class _SecretsPageState extends State<SecretsPage> with AdminReads {
  List<Map<String, dynamic>>? _secrets;
  List<Agent> _agents = const [];
  bool _denied = false;

  final _key = TextEditingController();
  final _value = TextEditingController();
  bool _sensitive = false;

  /// What the live check said about the value saved last.
  (String, Map<String, dynamic>)? _check;

  /// The keys whose values are unfolded, or folded although they are many.
  final _toggled = <String>{};
  String? _adding;
  final _added = TextEditingController();

  bool get _canEdit => widget.admin.me.isSecurity;

  @override
  Future<void> read() async {
    try {
      _secrets = objs(await widget.admin.api.get('/secrets'));
      _denied = false;
    } on ApiException catch (e) {
      if (e.status != 403) rethrow;
      _denied = true;
      return;
    }
    try {
      _agents = await widget.admin.api.agents();
    } on ApiException {
      // The store stands without the names; the ids stay.
    }
  }

  @override
  void dispose() {
    _key.dispose();
    _value.dispose();
    _added.dispose();
    super.dispose();
  }

  static String _path(String key) => '/secrets/${Uri.encodeComponent(key)}';

  Future<void> _save() async {
    final key = _key.text.trim();
    await run(() async {
      final out = obj(await widget.admin.api.put(_path(key), {'value': _value.text, 'sensitive': _sensitive}));
      _check = (key, obj(out['check']));
      _key.clear();
      _value.clear();
      _sensitive = false;
    });
  }

  Future<void> _protect(String key) async {
    final yes = await confirmDanger(
      context,
      title: context.t('secrets.protect'),
      text: context.t('secrets.protectConfirm', args: {'key': key}),
      yes: context.t('secrets.protect'),
    );
    if (yes && mounted) await run(() => widget.admin.api.patch(_path(key), {'sensitive': true}));
  }

  Future<void> _delete(String key) async {
    final yes = await confirmDanger(
      context,
      title: context.t('secrets.delete'),
      text: key,
      yes: context.t('secrets.delete'),
    );
    if (yes && mounted) await run(() => widget.admin.api.delete(_path(key)));
  }

  Future<void> _expiry(String key, String held) async {
    final now = DateTime.now();
    final at = DateTime.tryParse(held) ?? now;
    final first = DateTime(2020);
    final last = DateTime(now.year + 20);
    final day = await showDatePicker(
      context: context,
      initialDate: at.isBefore(first) || at.isAfter(last) ? now : at,
      firstDate: first,
      lastDate: last,
      helpText: context.t('secrets.life.setExpiry'),
    );
    if (day == null || !mounted) return;
    final iso = day.toIso8601String().substring(0, 10);
    await run(() => widget.admin.api.patch(_path(key), {'expires_at': iso}));
  }

  Future<void> _addValue(String key) async {
    final ok = await run(() async {
      await widget.admin.api.post('${_path(key)}/values', {'value': _added.text});
      _added.clear();
    });
    if (ok && mounted) setState(() => _adding = null);
  }

  Future<void> _dropValue(String key, int slot) async {
    final yes = await confirmDanger(
      context,
      title: context.t('secrets.pool.deleteConfirm', args: {'slot': slot}),
      text: key,
      yes: context.t('secrets.delete'),
    );
    if (yes && mounted) await run(() => widget.admin.api.delete('${_path(key)}/values/$slot'));
  }

  @override
  Widget build(BuildContext context) {
    final secrets = _secrets;
    return AdminPage(
      title: context.t('nav.secrets'),
      intro: context.t('secrets.desc'),
      error: error,
      loading: loading,
      onRefresh: reload,
      children: [
        if (_denied)
          SheetHint(context.t('secrets.noAccess', args: {'role': widget.admin.me.role}))
        else ...[
          if (_canEdit) _form(context),
          for (final s in secrets ?? const <Map<String, dynamic>>[]) _card(context, s),
          if (secrets != null && secrets.isEmpty)
            Padding(padding: const EdgeInsets.only(top: 10), child: SheetHint(context.t('secrets.noSecrets'))),
        ],
      ],
    );
  }

  Widget _form(BuildContext context) {
    final check = _check;
    void changed(String _) => setState(() {});
    return SheetCard(
      title: context.t('secrets.pool.addValue'),
      children: [
        AdminField(
          _key,
          name: 'secret-key',
          label: context.t('secrets.key'),
          hint: 'zammad_token',
          mono: true,
          onChanged: changed,
        ),
        AdminField(
          _value,
          name: 'secret-value',
          label: context.t('secrets.value'),
          secret: _sensitive,
          mono: true,
          onChanged: changed,
        ),
        CheckboxListTile(
          key: const ValueKey('secret-sensitive'),
          contentPadding: EdgeInsets.zero,
          dense: true,
          controlAffinity: ListTileControlAffinity.leading,
          title: Text(
            context.t('secrets.markSensitive'),
            style: context.type.bodyMedium?.copyWith(color: context.colors.textPrimary),
          ),
          value: _sensitive,
          onChanged: (v) => setState(() => _sensitive = v ?? false),
        ),
        FilledButton(
          key: const ValueKey('secret-save'),
          onPressed: busy || _key.text.trim().isEmpty || _value.text.trim().isEmpty ? null : _save,
          child: Text(context.t('secrets.save')),
        ),
        if (check != null) ...[
          const SizedBox(height: 8),
          if (!flag(check.$2['checked']))
            SheetHint(context.t('secrets.savedOk', args: {'key': check.$1}))
          else if (flag(check.$2['valid']))
            StateWord(context.t('secrets.savedValid', args: {'key': check.$1}), tone: context.colors.textSuccess)
          else
            SheetError(context.t('secrets.savedInvalid', args: {'key': check.$1, 'hint': str(check.$2['hint'])})),
        ],
      ],
    );
  }

  /// What a value shows of itself: a variable its text, a secret its prefix.
  static String _shown(Map<String, dynamic> v) =>
      !flag(v['sensitive']) && v['value'] is String ? str(v['value']) : '${str(v['prefix'])}••••••••';

  Widget _card(BuildContext context, Map<String, dynamic> s) {
    final key = str(s['key']);
    final sensitive = flag(s['sensitive']);
    final assigned = strs(s['agent_ids']);
    final values = objs(s['values']);
    final open = (values.length > 1) != _toggled.contains(key);
    String name(String id) =>
        _agents.where((a) => a.id == id).firstOrNull?.displayName ?? (id.length > 8 ? id.substring(0, 8) : id);
    return SheetCard(
      title: key,
      action: _canEdit
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!sensitive)
                  SheetIcon(
                    key: ValueKey('secret-protect:$key'),
                    icon: AppIcons.shield,
                    label: context.t('secrets.protect'),
                    onTap: busy ? null : () => _protect(key),
                  ),
                SheetIcon(
                  key: ValueKey('secret-delete:$key'),
                  icon: AppIcons.delete,
                  label: context.t('secrets.delete'),
                  onTap: busy ? null : () => _delete(key),
                ),
              ],
            )
          : null,
      children: [
        Text(
          _shown(s),
          style: context.type.bodySmall?.copyWith(fontFamily: 'Menlo', fontSize: 12, color: context.colors.textPrimary),
        ),
        if (sensitive)
          Tooltip(message: context.t('secrets.sensitiveHint'), child: StateWord(context.t('secrets.sensitive'))),
        ..._life(context, key, s),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SheetHint(context.t('secrets.assignedTo')),
            if (assigned.isEmpty) StateWord(context.t('secrets.nobody'), tone: context.colors.textWait),
            for (final id in assigned) SheetBadge(name(id)),
          ],
        ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: SheetLink(
            key: ValueKey('pool:$key'),
            label: context.t('secrets.pool.values', count: values.length),
            quiet: true,
            onTap: () => setState(() => _toggled.contains(key) ? _toggled.remove(key) : _toggled.add(key)),
          ),
        ),
        if (open) ..._pool(context, key, sensitive, values),
      ],
    );
  }

  List<Widget> _life(BuildContext context, String key, Map<String, dynamic> s) {
    final expiresAt = DateTime.tryParse(str(s['expires_at']));
    final rejected = str(s['rejected_at']);
    final probed = str(s['probed_at']);
    final probeError = str(s['probe_error']);
    final rotatable = flag(s['rotatable']);
    final now = DateTime.now();
    final expired = expiresAt != null && !expiresAt.isAfter(now);
    final expiring = expiresAt != null && !expired && expiresAt.difference(now) < _warnAhead;
    final date = dayOf(context, str(s['expires_at']));
    final danger = context.colors.textDanger;
    final wait = context.colors.textWait;
    return [
      if (rejected.isNotEmpty) ...[
        StateWord(context.t('secrets.life.rejected', args: {'date': dayOf(context, rejected)}), tone: danger),
        if (str(s['rejected_reason']).isNotEmpty) SheetHint(str(s['rejected_reason'])),
      ] else if (expired)
        StateWord(context.t('secrets.life.expired', args: {'date': date}), tone: danger)
      else if (expiring)
        StateWord(context.t('secrets.life.expiring', args: {'date': date}), tone: wait),
      if (probeError.isNotEmpty && rejected.isEmpty) ...[
        StateWord(context.t('secrets.life.checkFailed'), tone: wait),
        SheetHint(probeError),
      ],
      if (expiresAt != null && !expired && !expiring)
        SheetHint(context.t('secrets.life.expiresOn', args: {'date': date})),
      if (rotatable) SheetHint(context.t('secrets.life.renewed')),
      if (probed.isNotEmpty && probeError.isEmpty)
        SheetHint(
          context.t(
            'secrets.life.checked',
            args: {
              'date': dayOf(context, probed),
              'identity': str(s['probe_identity']).isEmpty ? '—' : str(s['probe_identity']),
            },
          ),
        ),
      if (_canEdit && !rotatable)
        Wrap(
          spacing: 20,
          children: [
            Tooltip(
              message: context.t('secrets.life.expiryHint'),
              child: SheetLink(
                key: ValueKey('secret-expiry:$key'),
                label: context.t(expiresAt == null ? 'secrets.life.setExpiry' : 'secrets.life.changeExpiry'),
                quiet: true,
                onTap: busy ? null : () => _expiry(key, str(s['expires_at'])),
              ),
            ),
            if (expiresAt != null)
              SheetLink(
                key: ValueKey('secret-noexpiry:$key'),
                label: context.t('mobile.secretsClearExpiry'),
                quiet: true,
                onTap: busy ? null : () => run(() => widget.admin.api.patch(_path(key), {'expires_at': ''})),
              ),
          ],
        ),
    ];
  }

  List<Widget> _pool(BuildContext context, String key, bool sensitive, List<Map<String, dynamic>> values) => [
    SheetRows([
      for (final v in values)
        SheetLine(
          title: _shown(v),
          small: '#${intOf(v['slot'])}',
          trailing: _canEdit && values.length > 1
              ? SheetIcon(
                  key: ValueKey('value-delete:$key:${intOf(v['slot'])}'),
                  icon: AppIcons.delete,
                  label: context.t('secrets.delete'),
                  onTap: busy ? null : () => _dropValue(key, intOf(v['slot'])),
                )
              : null,
        ),
    ]),
    SheetHint(context.t('secrets.pool.capacityHint')),
    if (_canEdit)
      if (_adding == key) ...[
        AdminField(
          _added,
          name: 'pool-value',
          label: context.t('secrets.pool.newValue'),
          secret: sensitive,
          mono: true,
          onChanged: (_) => setState(() {}),
        ),
        SheetButtons(
          save: context.t('secrets.pool.add'),
          onSave: busy || _added.text.trim().isEmpty ? null : () => _addValue(key),
          onCancel: busy
              ? null
              : () => setState(() {
                  _added.clear();
                  _adding = null;
                }),
        ),
      ] else
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: SheetLink(
            key: ValueKey('value-add:$key'),
            label: context.t('secrets.pool.addValue'),
            quiet: true,
            onTap: () => setState(() {
              _added.clear();
              _adding = key;
            }),
          ),
        ),
  ];
}
