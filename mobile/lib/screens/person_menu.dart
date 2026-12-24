import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoSlidingSegmentedControl;
import 'package:flutter/material.dart';

import '../admin/targets_bits.dart' show openBrowser;
import '../api.dart';
import '../i18n.dart';
import '../icons.dart';
import '../level.dart';
import '../models.dart';
import '../photo.dart';
import '../profile.dart';
import '../theme.dart';
import 'popover.dart';

/// Where the menu leads, apart from another organisation.
enum PersonGo { connect, settings, help, tour, leave }

/// What was picked at the person: another organisation, or one of [PersonGo].
typedef PersonChoice = ({Profile? to, PersonGo? go});

/// Who is signed in and what one needs rarely: the web's menu at the same place
/// (web/src/components/ShellFoot.tsx), entry for entry and in its order (#951).
/// Only the web's way to the apps is missing here.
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

  /// Where the instance has its source; empty until read.
  String _source = '';

  @override
  void initState() {
    super.initState();
    // The connections stand at once; what is not connected joins them.
    widget.api.memberships().then((m) {
      if (mounted) setState(() => _seats = m);
    }, onError: (_) {});
    widget.api.source().then((s) {
      if (mounted) setState(() => _source = s);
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
    final missing = _seats.where((m) => !paired.contains(m.orgId) && !m.inspecting).toList();
    void go(PersonGo to) => Navigator.pop(context, (to: null, go: to));
    // What this device is not connected to yet stands with the others: choosing
    // it connects everything that is missing (#897).
    List<Widget> seats({required bool personal}) => [
      for (final p in widget.profiles)
        if (p.personal == personal)
          MenuRow(
            key: ValueKey('org:${p.instance}|${p.orgId}'),
            isActive(p)
                ? AppIcons.done
                : personal
                ? AppIcons.person
                : AppIcons.box,
            name(p),
            isActive(p) ? () => Navigator.pop(context) : () => Navigator.pop(context, (to: p, go: null)),
            detail: hosts ? host(p) : '',
            selected: isActive(p),
          ),
      for (final m in missing)
        if (m.personal == personal)
          MenuRow(
            key: ValueKey('seat:${m.orgId}'),
            personal ? AppIcons.person : AppIcons.box,
            personal ? context.t('personal.title') : m.orgName,
            () => go(PersonGo.connect),
          ),
    ];
    final organisations = seats(personal: false);
    final own = seats(personal: true);
    const line = Padding(padding: EdgeInsets.symmetric(vertical: 6), child: Divider(height: 1));
    Widget caption(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(6, 6, 6, 4),
      child: Semantics(
        header: true,
        child: Text(text, style: context.type.labelMedium?.copyWith(color: context.colors.textSecondary)),
      ),
    );
    final role = context.t('role.${me.role}');
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          key: const ValueKey('person-head'),
          borderRadius: BorderRadius.circular(12),
          onTap: () => go(PersonGo.settings),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(6, 6, 6, 10),
            child: Row(
              children: [
                PersonPhoto(api: widget.api, humanId: me.id, photoId: me.photoId, name: me.displayName),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        me.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.type.titleSmall,
                      ),
                      if (me.personal || me.role.isNotEmpty)
                        Text(
                          me.personal
                              ? context.t('personal.title')
                              : [
                                  role.startsWith('role.') ? me.role : role,
                                  if (widget.active case final p? when widget.profiles.length + missing.length > 1)
                                    name(p),
                                ].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.type.bodySmall?.copyWith(color: context.colors.textMuted),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        line,
        if (organisations.length + own.length > 1) ...[
          caption(context.t('nav.orgSwitch')),
          ...organisations,
          line,
          if (own.isNotEmpty) ...[...own, line],
        ],
        if (me.teamSurface) ...[caption(context.t('level.label')), const _LevelSwitch(), line],
        MenuRow(
          key: const ValueKey('person-settings'),
          AppIcons.gear,
          context.t('nav.profile'),
          () => go(PersonGo.settings),
        ),
        line,
        MenuRow(key: const ValueKey('person-help'), AppIcons.help, context.t('nav.helpShort'), () => go(PersonGo.help)),
        if (me.teamSurface)
          MenuRow(
            key: const ValueKey('person-tour'),
            AppIcons.compass,
            context.t('tour.titel'),
            () => go(PersonGo.tour),
          ),
        if (_source.isNotEmpty)
          MenuRow(key: const ValueKey('person-source'), AppIcons.star, context.t('github.star'), () {
            Navigator.pop(context);
            unawaited(openBrowser(Uri.parse(_source)));
          }),
        line,
        MenuRow(
          key: const ValueKey('person-leave'),
          AppIcons.leave,
          context.t('nav.logout'),
          () => go(PersonGo.leave),
          danger: true,
        ),
      ],
    );
  }
}

/// How much of an agent's work is shown: chosen while working, so it stands in
/// the menu itself, as on the web.
class _LevelSwitch extends StatelessWidget {
  const _LevelSwitch();

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Level>(
    valueListenable: LevelPref.level,
    builder: (context, level, _) => CupertinoSlidingSegmentedControl<Level>(
      key: const ValueKey('person-level'),
      groupValue: level,
      backgroundColor: context.colors.fill,
      thumbColor: context.colors.surface0,
      children: {
        for (final (l, title) in [
          (Level.simple, context.t('level.simple')),
          (Level.standard, context.t('level.standard')),
          (Level.tech, context.t('level.tech')),
        ])
          l: Padding(
            padding: const EdgeInsets.symmetric(vertical: 7),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                title,
                style: context.type.bodyMedium?.copyWith(
                  color: l == level ? context.colors.textPrimary : context.colors.textSecondary,
                  fontWeight: l == level ? FontWeight.w600 : null,
                ),
              ),
            ),
          ),
      },
      onValueChanged: (l) => unawaited(LevelPref.set(l ?? level)),
    ),
  );
}
