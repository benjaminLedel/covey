import 'package:flutter/material.dart';

import '../i18n.dart';
import '../screens/agent_parts.dart';
import 'members_parts.dart';

/// What the personal workspaces reach a model with (#952). A private token
/// and a shared one are stored separately and never read back.
class WorkspaceAccess extends StatefulWidget {
  const WorkspaceAccess({super.key, required this.setting, required this.save, required this.reload});

  static const access = 'personal.access', url = 'personal.endpoint_url';
  static const _key = 'personal.anthropic_api_key',
      _subscription = 'personal.claude_subscription',
      _sharedSubscription = 'personal.shared_claude_subscription',
      _token = 'personal.endpoint_token',
      _model = 'personal.endpoint_model',
      _priceIn = 'personal.endpoint_price_in',
      _priceOut = 'personal.endpoint_price_out';

  /// Seven AI is such a service whose address and model are known.
  static const _sevenUrl = 'https://api.educaai.de', _sevenModel = 'gemma-4-26B-A4B-it';

  final Map<String, dynamic> Function(String key) setting;
  final Future<void> Function(String key, String value) save;
  final Future<void> Function() reload;

  @override
  State<WorkspaceAccess> createState() => _WorkspaceAccessState();
}

class _WorkspaceAccessState extends State<WorkspaceAccess> with Acting {
  static const _fields = [
    WorkspaceAccess.url,
    WorkspaceAccess._model,
    WorkspaceAccess._priceIn,
    WorkspaceAccess._priceOut,
  ];

  late final String _now = _stored();
  late String _kind = _now;
  final _secret = TextEditingController();
  late final _text = {for (final k in _fields) k: TextEditingController(text: _value(k))};

  String _value(String key) => str(widget.setting(key)['value']);

  String _stored() {
    final v = _value(WorkspaceAccess.access);
    if (v == 'endpoint' && _value(WorkspaceAccess.url) == WorkspaceAccess._sevenUrl) return 'seven';
    return v.isEmpty ? 'anthropic' : v;
  }

  bool get _other => _kind == 'seven' || _kind == 'endpoint';

  String get _secretKey => switch (_kind) {
    'anthropic' => WorkspaceAccess._key,
    'subscription' => WorkspaceAccess._subscription,
    'shared_subscription' => WorkspaceAccess._sharedSubscription,
    _ => WorkspaceAccess._token,
  };

  /// With a comma too, as many keyboards offer it.
  String _typed(String key) {
    final v = _text[key]!.text.trim();
    return key == WorkspaceAccess._priceIn || key == WorkspaceAccess._priceOut ? v.replaceAll(',', '.') : v;
  }

  /// A token belongs to its address: the one stored for another service is
  /// neither taken for this one's nor sent there.
  bool get _moved => _other && (_kind != _now || _typed(WorkspaceAccess.url) != _value(WorkspaceAccess.url));
  bool get _has => widget.setting(_secretKey)['set'] == true && !_moved;

  bool get _complete => _other
      ? _fields.every((k) => _typed(k).isNotEmpty) && (_kind != 'seven' || _has || _secret.text.trim().isNotEmpty)
      : _has || _secret.text.trim().isNotEmpty;

  bool get _changed =>
      _kind != _now || _secret.text.trim().isNotEmpty || (_other && _fields.any((k) => _typed(k) != _value(k)));

  @override
  void dispose() {
    _secret.dispose();
    for (final c in _text.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _pick(String kind) {
    setState(() {
      _kind = kind;
      _secret.clear();
      for (final k in _fields) {
        _text[k]!.text = kind == _now ? _value(k) : '';
      }
      if (kind == 'seven' && kind != _now) {
        _text[WorkspaceAccess.url]!.text = WorkspaceAccess._sevenUrl;
        _text[WorkspaceAccess._model]!.text = WorkspaceAccess._sevenModel;
      }
    });
  }

  Future<void> _store() async {
    final secret = _secret.text.trim();
    final done = await act(() async {
      if (secret.isNotEmpty || _moved) await widget.save(_secretKey, secret);
      if (_other) {
        for (final k in _fields) {
          await widget.save(k, _typed(k));
        }
      }
      // Last: until everything is there the workspaces stay on what they had.
      await widget.save(WorkspaceAccess.access, _other ? 'endpoint' : _kind);
    });
    if (!done || !mounted) return;
    _secret.clear();
    await widget.reload();
  }

  Future<void> _remove() async {
    if (await act(() => widget.save(_secretKey, '')) && mounted) await widget.reload();
  }

  @override
  Widget build(BuildContext context) {
    Widget field(String key, String label, {String hint = '', bool number = false}) => AdminInput(
      key: ValueKey(key),
      label: label,
      controller: _text[key]!,
      hint: hint,
      number: number,
      onChanged: (_) => setState(() {}),
    );
    return SheetCard(
      title: context.t('personal.adminKey'),
      children: [
        SheetHint(switch (_kind) {
          'anthropic' => context.t('personal.adminKeyText'),
          'subscription' => context.t('personal.accessSubscriptionText'),
          'shared_subscription' => context.t('personal.accessSharedSubscriptionText'),
          _ => context.t('personal.accessOtherText'),
        }),
        AdminSelect<String>(
          key: const ValueKey('workspace-access'),
          label: context.t('personal.access'),
          value: _kind,
          items: [
            ('anthropic', context.t('personal.accessAnthropic')),
            ('subscription', context.t('personal.accessSubscription')),
            ('shared_subscription', context.t('personal.accessSharedSubscription')),
            ('seven', 'Seven AI'),
            ('endpoint', context.t('personal.accessOther')),
          ],
          onChanged: busy ? null : _pick,
        ),
        if (_kind == 'endpoint')
          field(WorkspaceAccess.url, context.t('personal.accessUrl'), hint: 'https://models.example.org'),
        AdminInput(
          key: const ValueKey('workspace-secret'),
          label: _kind == 'anthropic' ? '' : context.t('personal.accessToken'),
          controller: _secret,
          obscure: true,
          hint: _has
              ? context.t('personal.adminKeySet')
              : switch (_kind) {
                  'anthropic' => 'sk-ant-api…',
                  'subscription' || 'shared_subscription' => 'sk-ant-oat…',
                  'endpoint' => context.t('personal.accessTokenHint'),
                  _ => '',
                },
          onChanged: (_) => setState(() {}),
        ),
        if (_other) ...[
          field(WorkspaceAccess._model, context.t('personal.accessModel')),
          field(WorkspaceAccess._priceIn, context.t('personal.accessPriceIn'), number: true),
          field(WorkspaceAccess._priceOut, context.t('personal.accessPriceOut'), number: true),
          SheetHint(context.t('personal.accessPerMillion')),
        ],
        MainButton(label: context.t('platform.save'), onPressed: busy || !_complete || !_changed ? null : _store),
        if (_has)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: SheetLink(
              key: const ValueKey('workspace-key-remove'),
              label: context.t('personal.adminKeyRemove'),
              onTap: busy ? null : _remove,
            ),
          ),
        failureLine,
      ],
    );
  }
}
