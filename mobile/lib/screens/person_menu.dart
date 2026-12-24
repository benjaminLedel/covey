import 'package:flutter/material.dart';

import '../api.dart';
import '../i18n.dart';
import '../icons.dart';
import '../models.dart';
import '../photo.dart';
import '../profile.dart';
import '../theme.dart';
import 'popover.dart';

/// What was picked at the person: another organisation, all that are missing
/// (#897), one on another server, or the settings.
typedef PersonChoice = ({Profile? to, bool all, bool add, bool settings});

/// Who is signed in, and the organisations to switch between (#895), as the
/// web's menu at the same place has it.
Future<PersonChoice?> showPersonMenu(
  BuildContext context, {
  Rect? at,
  required CoveyApi api,
  required Me me,
  required List<Profile> profiles,
  Profile? active,
}) => showMenuAt<PersonChoice>(
  context,
  at: at,
  width: 300,
  menu: _PersonMenu(api: api, me: me, profiles: profiles, active: active),
);

class _PersonMenu extends StatefulWidget {
  const _PersonMenu({required this.api, required this.me, required this.profiles, this.active});

  final CoveyApi api;
  final Me me;
  final List<Profile> profiles;
  final Profile? active;

  @override
  State<_PersonMenu> createState() => _PersonMenuState();
}

class _PersonMenuState extends State<_PersonMenu> {
  List<Membership> _seats = const [];

  @override
  void initState() {
    super.initState();
    // The connections stand at once; what is not connected joins them.
    widget.api.memberships().then((m) {
      if (mounted) setState(() => _seats = m);
    }, onError: (_) {});
  }

  @override
  Widget build(BuildContext context) {
    final me = widget.me;
    final here = widget.api.base.toString();
    bool isActive(Profile p) => widget.active != null && p.sameAs(widget.active!) && p.key == widget.active!.key;
    String host(Profile p) => Uri.tryParse(p.instance)?.host ?? p.instance;
    String name(Profile p) => p.personal
        ? context.t('personal.title')
        : p.label.isNotEmpty
        ? p.label
        : _seats.where((m) => m.orgId == (p.orgId.isEmpty ? me.orgId : p.orgId)).firstOrNull?.orgName ?? host(p);
    // The address only where it tells two connections apart.
    final hosts = {for (final p in widget.profiles) host(p)}.length > 1;
    final paired = {
      me.orgId,
      for (final p in widget.profiles)
        if (p.instance == here || host(p) == widget.api.base.host) p.orgId,
    };
    final missing = _seats.where((m) => !paired.contains(m.orgId));
    void pick({Profile? to, bool all = false, bool add = false, bool settings = false}) =>
        Navigator.pop(context, (to: to, all: all, add: add, settings: settings));
    final role = context.t('role.${me.role}');
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 4, 6, 10),
          child: Row(
            children: [
              PersonPhoto(api: widget.api, humanId: me.id, photoId: me.photoId, name: me.displayName),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(me.displayName, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.type.titleSmall),
                    if (me.personal || me.role.isNotEmpty)
                      Text(
                        me.personal
                            ? context.t('personal.title')
                            : role.startsWith('role.')
                            ? me.role
                            : role,
                        style: context.type.bodySmall?.copyWith(color: context.colors.textMuted),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 12, 6, 4),
          child: Semantics(
            header: true,
            child: Text(
              context.t('nav.orgSwitch'),
              style: context.type.labelMedium?.copyWith(color: context.colors.textSecondary),
            ),
          ),
        ),
        for (final p in widget.profiles)
          MenuRow(
            key: ValueKey('org:${p.instance}|${p.orgId}'),
            p.personal ? AppIcons.person : AppIcons.organisation,
            name(p),
            isActive(p) ? () => Navigator.pop(context) : () => pick(to: p),
            detail: hosts ? host(p) : '',
            checked: isActive(p),
          ),
        if (missing.isNotEmpty)
          MenuRow(
            key: const ValueKey('org-all'),
            AppIcons.link,
            context.t('mobile.alleVerbinden'),
            () => pick(all: true),
            detail: missing.map((m) => m.personal ? context.t('personal.title') : m.orgName).join(', '),
          ),
        // One way at a time; another server stays in the settings.
        if (missing.isEmpty)
          MenuRow(key: const ValueKey('org-add'), AppIcons.add, context.t('mobile.orgKoppeln'), () => pick(add: true)),
        const Padding(padding: EdgeInsets.symmetric(vertical: 6), child: Divider(height: 1)),
        MenuRow(
          key: const ValueKey('person-settings'),
          AppIcons.gear,
          context.t('mobile.einstellungen'),
          () => pick(settings: true),
        ),
      ],
    );
  }
}
