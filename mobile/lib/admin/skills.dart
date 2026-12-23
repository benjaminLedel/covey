import 'package:flutter/material.dart';

import '../agent_work.dart';
import '../api.dart';
import '../i18n.dart';
import '../icons.dart';
import '../models.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'kit.dart';
import 'skills_editor.dart';
import 'targets_bits.dart';

/// The organisation's skill library (#884): skills an agent gets only through
/// a link, so every entry says who has it.
class SkillsPage extends StatefulWidget {
  const SkillsPage(this.admin, {super.key});

  final Admin admin;

  @override
  State<SkillsPage> createState() => _SkillsPageState();
}

class _SkillsPageState extends State<SkillsPage> with AdminReads {
  List<Skill>? _skills;
  List<Agent> _agents = const [];

  bool get _canEdit => widget.admin.me.isOrgAdmin || widget.admin.me.role == 'agent_owner';

  @override
  Future<void> read() async {
    _skills = await widget.admin.api.skillLibrary();
    try {
      _agents = await widget.admin.api.agents();
    } on ApiException {
      // The library stands without the names.
    }
  }

  Future<void> _open(Widget page) async {
    await openAdminPage<void>(context, page);
    if (mounted) await reload();
  }

  /// The skill as it is now, not as the list had it: a save replaces it whole.
  Future<void> _edit(Skill s) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    Skill? now;
    try {
      now = await widget.admin.api.skill(s.id);
    } on ApiException catch (e) {
      error = e.message;
    }
    if (!mounted) return;
    setState(() => busy = false);
    if (now != null) await _open(SkillEditorPage(widget.admin, skill: now));
  }

  Future<void> _delete(Skill s) async {
    final yes = await confirmDanger(
      context,
      title: context.t('skills.deleteConfirm', args: {'name': s.name}),
      yes: context.t('skills.delete'),
    );
    if (yes && mounted) await run(() => widget.admin.api.deleteSkill(s.id));
  }

  String _name(String id) =>
      _agents.where((a) => a.id == id).firstOrNull?.displayName ?? (id.length > 8 ? id.substring(0, 8) : id);

  @override
  Widget build(BuildContext context) {
    final skills = _skills;
    return AdminPage(
      title: context.t('place.skills'),
      intro: context.t('skills.desc'),
      error: error,
      loading: loading,
      onRefresh: reload,
      children: [
        if (_canEdit)
          Wrap(
            spacing: 16,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton(
                key: const ValueKey('skills-new'),
                onPressed: () => _open(SkillEditorPage(widget.admin)),
                child: Text(context.t('skills.new')),
              ),
              SheetLink(
                key: const ValueKey('skills-import'),
                label: context.t('skills.import'),
                quiet: true,
                onTap: () => _open(SkillImportPage(widget.admin)),
              ),
            ],
          ),
        for (final s in skills ?? const <Skill>[]) _card(context, s),
        if (skills != null && skills.isEmpty)
          Padding(padding: const EdgeInsets.only(top: 10), child: SheetHint(context.t('skills.empty'))),
      ],
    );
  }

  Widget _card(BuildContext context, Skill s) {
    final free = _agents.where((a) => !s.assignedTo.contains(a.id)).toList();
    final style = context.type.bodyMedium?.copyWith(color: context.colors.textPrimary);
    return SheetCard(
      title: s.name,
      action: _canEdit
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SheetIcon(
                  key: ValueKey('skill-edit:${s.id}'),
                  icon: AppIcons.edit,
                  label: context.t('skills.edit'),
                  onTap: busy ? null : () => _edit(s),
                ),
                SheetIcon(
                  key: ValueKey('skill-delete:${s.id}'),
                  icon: AppIcons.delete,
                  label: context.t('skills.delete'),
                  onTap: busy ? null : () => _delete(s),
                ),
              ],
            )
          : null,
      children: [
        if (s.description.isNotEmpty) SheetMore(s.description, lines: 3),
        const SizedBox(height: 8),
        SheetHint(context.t('skills.assignedTo')),
        if (s.assignedTo.isEmpty) StateWord(context.t('skills.nobody'), tone: context.colors.textWait),
        SheetRows([
          for (final id in s.assignedTo)
            SheetLine(
              title: _name(id),
              trailing: _canEdit
                  ? SheetIcon(
                      key: ValueKey('skill-unlink:${s.id}:$id'),
                      icon: AppIcons.close,
                      label: context.t('skills.unlink'),
                      onTap: busy ? null : () => run(() => widget.admin.api.unlinkSkill(s.id, id)),
                    )
                  : null,
            ),
        ]),
        if (_canEdit && free.isNotEmpty) ...[
          const SizedBox(height: 4),
          DropdownButtonFormField<String>(
            // A choice is an act here; the field goes back to its prompt.
            key: ValueKey('skill-link:${s.id}:${s.assignedTo.join()}'),
            isExpanded: true,
            decoration: const InputDecoration(isDense: true),
            hint: Text(context.t('skills.linkTo'), style: style),
            items: [
              for (final a in free)
                DropdownMenuItem(
                  value: a.id,
                  child: Text(a.displayName.isEmpty ? a.slug : a.displayName, style: style),
                ),
            ],
            onChanged: busy
                ? null
                : (id) {
                    if (id != null) run(() => widget.admin.api.linkSkill(s.id, id));
                  },
          ),
        ],
      ],
    );
  }
}
