import 'package:flutter/material.dart';

import '../api.dart';
import '../api_details.dart';
import '../i18n.dart';
import '../theme.dart';

/// The name of one of a person's details.
String detailLabel(BuildContext context, String field) => switch (field) {
  'first_name' => context.t('details.field.first_name'),
  'last_name' => context.t('details.field.last_name'),
  'company' => context.t('details.field.company'),
  'street' => context.t('details.field.street'),
  'postal_code' => context.t('details.field.postal_code'),
  'city' => context.t('details.field.city'),
  'country' => context.t('details.field.country'),
  'phone' => context.t('details.field.phone'),
  'email' => context.t('details.field.email'),
  'birth_date' => context.t('details.field.birth_date'),
  _ => field,
};

/// One of them to type in. They are the person's own, so the system may offer
/// what it knows.
class DetailInput extends StatelessWidget {
  const DetailInput({super.key, required this.field, required this.controller, required this.onChanged});

  final String field;
  final TextEditingController controller;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: TextField(
      key: ValueKey('detail-$field'),
      controller: controller,
      onChanged: (_) => onChanged(),
      autocorrect: false,
      textCapitalization: switch (field) {
        'email' || 'phone' || 'birth_date' => TextCapitalization.none,
        _ => TextCapitalization.words,
      },
      keyboardType: switch (field) {
        'email' => TextInputType.emailAddress,
        'phone' => TextInputType.phone,
        'birth_date' => TextInputType.datetime,
        _ => TextInputType.text,
      },
      autofillHints: switch (field) {
        'first_name' => const [AutofillHints.givenName],
        'last_name' => const [AutofillHints.familyName],
        'company' => const [AutofillHints.organizationName],
        'street' => const [AutofillHints.streetAddressLine1],
        'postal_code' => const [AutofillHints.postalCode],
        'city' => const [AutofillHints.addressCity],
        'country' => const [AutofillHints.countryName],
        'phone' => const [AutofillHints.telephoneNumber],
        'email' => const [AutofillHints.email],
        'birth_date' => const [AutofillHints.birthday],
        _ => null,
      },
      decoration: InputDecoration(
        labelText: detailLabel(context, field),
        hintText: field == 'birth_date' ? '1990-12-31' : null,
      ),
    ),
  );
}

/// The answer to an agent whose form wants the person's details (#962): the
/// site, the fields, and whether once or always. [wish] is "site/field,field".
/// true: they were shared.
Future<bool> showDetailsDialog(
  BuildContext context, {
  required CoveyApi api,
  required String name,
  required String taskId,
  required String wish,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (_) => _DetailsDialog(api: api, name: name, taskId: taskId, wish: wish),
    ) ??
    false;

class _DetailsDialog extends StatefulWidget {
  const _DetailsDialog({required this.api, required this.name, required this.taskId, required this.wish});

  final CoveyApi api;
  final String name;
  final String taskId;
  final String wish;

  @override
  State<_DetailsDialog> createState() => _DetailsDialogState();
}

class _DetailsDialogState extends State<_DetailsDialog> {
  late final String _site = widget.wish.split('/').first;
  late final _text = {
    for (final f in widget.wish.split('/').skip(1).join().split(','))
      if (f.isNotEmpty) f: TextEditingController(),
  };
  bool _busy = true;
  bool _loaded = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _act(() async {
      final mine = await widget.api.myDetails();
      for (final MapEntry(:key, :value) in _text.entries) {
        if (value.text.isEmpty) value.text = mine.details[key] ?? '';
      }
      _loaded = true;
    });
  }

  @override
  void dispose() {
    for (final c in _text.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _act(Future<void> Function() what) async {
    String? error;
    try {
      await what();
    } on ApiException catch (e) {
      error = e.message;
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
    });
  }

  Future<void> _share(bool always) async {
    setState(() => _busy = true);
    await _act(() async {
      await widget.api.shareDetails(widget.taskId, {
        for (final MapEntry(:key, :value) in _text.entries)
          if (value.text.trim().isNotEmpty) key: value.text.trim(),
      }, always: always);
      if (mounted) Navigator.pop(context, true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final small = context.type.bodySmall?.copyWith(color: context.colors.textSecondary);
    final ready = !_busy && _loaded && _text.values.any((c) => c.text.trim().isNotEmpty);
    return AlertDialog(
      title: Text(context.t('details.forSite', args: {'site': _site})),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(context.t('details.hint', args: {'name': widget.name}), style: small),
              for (final MapEntry(:key, :value) in _text.entries)
                DetailInput(field: key, controller: value, onChanged: () => setState(() {})),
              const SizedBox(height: 10),
              Text(context.t('details.leftOut'), style: small),
              if (_error case final e?) ...[
                const SizedBox(height: 10),
                Text(e, style: context.type.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(context.t('modal.cancel'))),
        TextButton(
          key: const ValueKey('details-always'),
          onPressed: ready ? () => _share(true) : null,
          child: Text(context.t('details.always')),
        ),
        TextButton(
          key: const ValueKey('details-once'),
          onPressed: ready ? () => _share(false) : null,
          child: Text(context.t('details.once')),
        ),
      ],
    );
  }
}
