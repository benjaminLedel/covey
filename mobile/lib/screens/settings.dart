import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hotkey_manager/hotkey_manager.dart';

import '../chrome.dart';
import '../api.dart';
import '../call/call.dart';
import '../call/call_settings.dart';
import '../profile.dart';
import '../updater.dart';
import '../activity.dart';
import '../anywhere.dart';
import '../corner.dart';
import '../computer.dart';
import '../diagnostics.dart';
import '../dictation.dart';
import '../dictation_view.dart';
import '../face.dart';
import '../i18n.dart';
import '../icons.dart';
import '../level.dart';
import '../light.dart';
import '../models.dart';
import '../photo.dart';
import '../push.dart';
import '../setup.dart';
import '../speech_model.dart';
import '../theme.dart';
import '../ui.dart';
import '../invitations.dart';
import '../workspace.dart';
import 'my_computer.dart';
import 'notes.dart' show NotePage, dictationFailure;
import 'delete_account.dart';
import 'review.dart';
import 'suggestions.dart';

/// Settings (#349): who is signed in where, the speech model on this
/// device and the language it listens for, a place to try dictation, and
/// the way out. Reached from the person's initials.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.api,
    required this.me,
    required this.onDisconnect,
    this.onChanged,
    this.onTour,
    this.onSetup,
    this.onUsage,
    this.profiles = const [],
    this.active,
    this.onSwitch,
    this.onAddOrganisation,
    this.onConnectAll,
    this.area = 'account',
  });

  /// The area on screen first, where they stand beside each other.
  final String area;

  final CoveyApi api;
  final Me me;
  final VoidCallback onDisconnect;

  /// Told about a change to the seat — a new photo (#377).
  final ValueChanged<Me>? onChanged;

  /// Shows the tour again (#402); the settings close first, so it points at
  /// the home screen it explains.
  final VoidCallback? onTour;

  /// Goes on with the organisation's setup (#873), offered while something in
  /// it is open and the seat may do it.
  final ValueChanged<SetupState>? onSetup;

  /// Goes to what the personal workspace has used; the settings close first.
  final VoidCallback? onUsage;

  /// The connections on this device and the ways to switch and to pair
  /// another organisation (#417). Without [onSwitch] the section is left out.
  final List<Profile> profiles;
  final Profile? active;
  final ValueChanged<Profile>? onSwitch;
  final VoidCallback? onAddOrganisation;
  final VoidCallback? onConnectAll;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

/// Asks before this device gives its connection back.
Future<bool> confirmDisconnect(BuildContext context) async {
  final t = context.t;
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(t('nav.logout')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t('team.abbrechen'))),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(t('nav.logout'))),
      ],
    ),
  );
  return ok ?? false;
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _model = SpeechModel.instance;

  /// The seat after a change made here; null while it is as it came.
  Me? _me;

  /// The setup as far as it is still open; null where there is none.
  SetupState? _setup;

  /// What the personal workspace may use; null elsewhere and until read.
  Workspace? _space;

  /// Whether notifications are on (#379); null until read.
  bool? _push;

  /// The notification sound (#381).
  String _sound = 'bot';

  // Each key written out in t(…): tool/sync_locales.dart finds keys only
  // that way.
  static String _soundLabel(BuildContext context, String sound) => switch (sound) {
    'schar' => context.t('mobile.tonSchar'),
    'glas' => context.t('mobile.tonGlas'),
    'system' => context.t('mobile.tonSystem'),
    'none' => context.t('mobile.tonAus'),
    _ => context.t('mobile.tonBot'),
  };

  /// A list of the sounds; each plays when chosen, and the sheet stays open
  /// so the next can be heard too.
  Future<void> _pickSound() async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setSheet) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: InsetGroup(
              children: [
                for (final s in PushNotices.sounds)
                  GroupRow(
                    title: _soundLabel(context, s),
                    trailing: s == _sound ? Icon(Icons.check_rounded, color: context.colors.textAccent) : null,
                    onTap: () async {
                      setSheet(() {});
                      setState(() => _sound = s);
                      await PushNotices.instance.setSound(s);
                    },
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    if (widget.onSetup != null && widget.me.teamSurface && !widget.me.personal && maySetUp(widget.me.role)) {
      openSetup(widget.api).then((s) {
        if (mounted) setState(() => _setup = s);
      });
    }
    if (widget.onUsage != null && widget.me.personal) {
      widget.api.workspace().then<void>((s) {
        if (mounted) setState(() => _space = s);
      }, onError: (_) {});
    }
    PushNotices.instance.enabled.then((on) {
      if (mounted) setState(() => _push = on);
    });
    PushNotices.instance.sound.then((s) {
      if (mounted) setState(() => _sound = s);
    });
    _model.addListener(_changed);
    _model.loadPrefs().then((_) => _model.refresh(widget.api));
    Diagnostics.instance.addListener(_changed);
    if (ActivityRecorder.supported) {
      ActivityRecorder.instance.addListener(_changed);
      ActivityRecorder.instance.refreshCount();
    }
    if (DictateAnywhere.supported) {
      DictateAnywhere.instance.addListener(_changed);
      DictateAnywhere.instance.refresh();
    }
    _measureLog();
  }

  @override
  void dispose() {
    Diagnostics.instance.removeListener(_changed);
    if (DictateAnywhere.supported) DictateAnywhere.instance.removeListener(_changed);
    if (ActivityRecorder.supported) ActivityRecorder.instance.removeListener(_changed);
    _model.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  int? _logBytes;

  Future<void> _measureLog() async {
    final n = await Diagnostics.instance.size();
    if (mounted) setState(() => _logBytes = n);
  }

  Future<void> _copyLog() async {
    final messenger = ScaffoldMessenger.of(context);
    final done = context.t('mobile.protokollKopiert');
    final text = await Diagnostics.instance.read();
    await Clipboard.setData(ClipboardData(text: text));
    messenger.showSnackBar(SnackBar(content: Text(done)));
  }

  Future<void> _clearLog() async {
    await Diagnostics.instance.clear();
    await _measureLog();
  }

  /// The model as people know it.
  String _modelName(SpeechModelInfo m) => switch (m.engine) {
    'parakeet' => 'Parakeet',
    'sensevoice' => 'SenseVoice',
    _ => m.name,
  };

  String _mb(int bytes) => '${(bytes / 1000000).round()} MB';

  String _modelLine(BuildContext context) {
    final i = _model.info;
    if (_model.problem == SpeechModelProblem.off) return context.t('mobile.spracheAus');
    if (i == null) return context.t('common.loading');
    final name = '${_modelName(i)} · ${_mb(i.size)}';
    final p = _model.progress;
    final pct = p == null ? '…' : '${(p * 100).floor()} %';
    if (_model.onInstance) return context.t('mobile.instanzLaedtModell', args: {'pct': pct});
    if (_model.downloading) return '$name · $pct';
    if (_model.onDevice) return context.t('mobile.modellAufGeraet', args: {'name': name});
    if (_model.problem != null && _model.detail != null) return '$name · ${_model.detail}';
    return context.t('mobile.modellNichtGeladen', args: {'name': name});
  }

  /// The models the instance offers, smallest first, each with what it is
  /// good for; picking one starts its download right away.
  Future<void> _pickModel() async {
    final i = _model.info;
    // Speech models only: the speakers' model (#367) and the voice
    // detector (#494) are not a choice.
    final models = [
      for (final m in i?.models ?? const <SpeechModelInfo>[])
        if (m.engine != 'speaker' && m.engine != 'vad') m,
    ];
    if (i == null || models.isEmpty) return;
    // The model in use — chosen, or picked for the app's language.
    final current = i.name;
    String label(SpeechModelInfo m) {
      final name = '${_modelName(m)} · ${_mb(m.size)}';
      return m.name == i.defaultName ? '$name (${context.t('mobile.vorgabe')})' : name;
    }

    String? picked;
    if (isApple(context)) {
      await showCupertinoModalPopup<void>(
        context: context,
        builder: (context) => CupertinoActionSheet(
          title: Text(context.t('mobile.sprachmodell')),
          message: Text(context.t('mobile.modellWahlHinweis')),
          actions: [
            for (final m in models)
              CupertinoActionSheetAction(
                isDefaultAction: m.name == current,
                onPressed: () {
                  picked = m.name;
                  Navigator.pop(context);
                },
                child: Column(
                  children: [
                    Text(label(m)),
                    Text(
                      context.t('mobile.modell_${m.name}'),
                      style: context.type.bodySmall?.copyWith(color: context.colors.textMuted),
                    ),
                  ],
                ),
              ),
          ],
          cancelButton: CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(context),
            child: Text(context.t('team.abbrechen')),
          ),
        ),
      );
    } else {
      await showModalBottomSheet<void>(
        context: context,
        builder: (context) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final m in models)
                ListTile(
                  title: Text(label(m)),
                  subtitle: Text(context.t('mobile.modell_${m.name}')),
                  trailing: m.name == current ? const Icon(Icons.check_rounded) : null,
                  onTap: () {
                    picked = m.name;
                    Navigator.pop(context);
                  },
                ),
            ],
          ),
        ),
      );
    }
    final name = picked;
    if (name == null || name == current) return;
    await _model.choose(name == i.defaultName ? null : name);
    // Fetched now, not at the next dictation: that is what somebody who
    // just picked a model expects to see happen.
    unawaited(_model.ensure(widget.api).then((_) => _model.refresh(widget.api)));
  }

  /// Deletes the account itself (#1001); this device forgets it afterwards.
  Future<void> _deleteAccount() async {
    if (!await showDeleteAccount(context, widget.api) || !mounted) return;
    Navigator.of(context).popUntil((r) => r.isFirst);
    widget.onDisconnect();
  }

  Future<void> _disconnect() async {
    if (!await confirmDisconnect(context) || !mounted) return;
    Navigator.of(context).popUntil((r) => r.isFirst);
    widget.onDisconnect();
  }

  /// The activity log (#363): on and off, pause, today's review, deleting —
  /// Mac only.
  List<Widget> _activity(BuildContext context, TextStyle? small) {
    final a = ActivityRecorder.instance;
    final c = context.colors;
    return [
      SectionTitle(context.t('mobile.aktivitaeten')),
      InsetGroup(
        dividerIndent: 14,
        children: [
          GroupRow(
            title: context.t('mobile.aktivMitschreiben'),
            subtitle: !a.enabled
                ? null
                : a.paused
                ? context.t('mobile.aktivPausiert')
                : context.t('mobile.aktivHeute', args: {'count': a.today}),
            trailing: Switch.adaptive(value: a.enabled, onChanged: a.setEnabled),
          ),
          // Window, page and field come through the Accessibility
          // permission; without it only the apps' names are recorded.
          if (a.enabled && DictateAnywhere.supported && !DictateAnywhere.instance.trusted)
            GroupRow(
              title: context.t('mobile.bedienungshilfen'),
              subtitle: context.t('mobile.nichtFreigegeben'),
              trailing: TextButton(
                onPressed: DictateAnywhere.instance.askTrust,
                child: Text(context.t('mobile.freigeben')),
              ),
            ),
          if (a.enabled)
            GroupRow(
              title: a.paused ? context.t('mobile.aktivFortsetzen') : context.t('mobile.aktivPause'),
              onTap: a.togglePause,
            ),
          GroupRow(
            title: context.t('mobile.aktivRueckblick'),
            trailing: Icon(AppIcons.chevron.of(context), color: c.textMuted, size: 18),
            onTap: _review,
          ),
          GroupRow(
            title: context.t('mobile.vorschlaege'),
            trailing: Icon(AppIcons.chevron.of(context), color: c.textMuted, size: 18),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => SuggestionsScreen(api: widget.api, canHire: widget.me.canWrite),
              ),
            ),
          ),
          GroupRow(title: context.t('mobile.aktivLoeschenHeute'), onTap: () => _deleteActivity(all: false)),
          GroupRow(title: context.t('mobile.aktivLoeschenAlles'), onTap: () => _deleteActivity(all: true)),
        ],
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(32, 8, 32, 0),
        child: Text(context.t('mobile.aktivHinweis'), style: small),
      ),
    ];
  }

  /// The daily reviews, any recorded day (#368).
  Future<void> _review() async {
    final nav = Navigator.of(context);
    await nav.push<void>(
      MaterialPageRoute(
        builder: (_) => ReviewScreen(
          api: widget.api,
          onOpen: (note) => nav.push(
            MaterialPageRoute<void>(
              builder: (_) => NotePage(api: widget.api, note: note),
            ),
          ),
        ),
      ),
    );
    await ActivityRecorder.instance.refreshCount();
  }

  Future<void> _deleteActivity({required bool all}) async {
    final t = context.t;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(all ? t('mobile.aktivLoeschenAlles') : t('mobile.aktivLoeschenHeute')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t('team.abbrechen'))),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(t('mobile.loeschen'))),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await (all ? ActivityRecorder.instance.deleteAll() : ActivityRecorder.instance.deleteToday());
    } on ApiException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  /// A new shortcut, recorded as it is pressed. The current one is let go
  /// meanwhile, so pressing it records it rather than starting a dictation.
  Future<void> _recordHotKey() async {
    final a = DictateAnywhere.instance;
    await a.pause();
    HotKey? recorded;
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialog) => AlertDialog(
          title: Text(context.t('mobile.tastenkuerzel')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(context.t('mobile.kuerzelAufnehmen')),
              const SizedBox(height: 16),
              HotKeyRecorder(initalHotKey: a.hotKey, onHotKeyRecorded: (k) => setDialog(() => recorded = k)),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text(context.t('team.abbrechen'))),
            FilledButton(
              onPressed: (recorded?.modifiers ?? const []).isEmpty ? null : () => Navigator.pop(context, true),
              child: Text(context.t('mobile.uebernehmen')),
            ),
          ],
        ),
      ),
    );
    final k = recorded;
    if (ok == true && k != null) {
      await a.setHotKey(k);
    } else {
      await a.resume();
    }
  }

  /// Dictate anywhere (#355): the shortcut, the permission it needs, and
  /// the cleanup — Mac only.
  List<Widget> _anywhere(BuildContext context, TextStyle? small) {
    final a = DictateAnywhere.instance;
    final c = context.colors;
    return [
      SectionTitle(context.t('mobile.ueberall')),
      InsetGroup(
        dividerIndent: 14,
        children: [
          GroupRow(
            title: context.t('mobile.ueberallSchalter'),
            trailing: Switch.adaptive(value: a.enabled, onChanged: a.setEnabled),
          ),
          GroupRow(
            title: context.t('mobile.tastenkuerzel'),
            subtitle: a.label(space: context.t('mobile.leertaste')),
            trailing: Icon(AppIcons.chevron.of(context), color: c.textMuted, size: 18),
            onTap: _recordHotKey,
          ),
          GroupRow(
            title: context.t('mobile.bedienungshilfen'),
            subtitle: a.trusted ? context.t('mobile.freigegeben') : context.t('mobile.nichtFreigegeben'),
            trailing: a.trusted
                ? Icon(Icons.check_circle_rounded, color: c.textSuccess, size: 20)
                : TextButton(onPressed: a.askTrust, child: Text(context.t('mobile.freigeben'))),
          ),
          GroupRow(
            title: context.t('mobile.aufraeumen'),
            subtitle: a.cleanAvailable ? context.t('mobile.aufraeumenHinweis') : context.t('mobile.aufraeumenNicht'),
            trailing: Switch.adaptive(
              value: a.clean && a.cleanAvailable,
              onChanged: a.cleanAvailable ? a.setClean : null,
            ),
          ),
          GroupRow(
            title: context.t('mobile.umgebung'),
            subtitle: context.t('mobile.umgebungHinweis'),
            trailing: Switch.adaptive(
              value: a.useContext && a.clean && a.cleanAvailable,
              onChanged: a.clean && a.cleanAvailable ? a.setContext : null,
            ),
          ),
        ],
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(32, 8, 32, 0),
        child: Text(context.t('mobile.ueberallHinweis'), style: small),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final me = _me ?? widget.me;
    final small = context.type.bodySmall?.copyWith(color: c.textMuted);
    final areas = <_Area>[
      (
        id: 'account',
        icon: AppIcons.person,
        title: context.t('mobile.konto'),
        blocks: [
          [
            SectionTitle(context.t('mobile.konto')),
            InsetGroup(
              children: [
                GroupRow(
                  leading: PersonPhoto(api: widget.api, humanId: me.id, photoId: me.photoId, name: me.displayName),
                  title: me.displayName,
                  subtitle: me.email,
                ),
                // The profile photo (#377): taken here, or chosen, and cropped.
                GroupRow(
                  title: me.photoId == null ? context.t('mobile.fotoHinzufuegen') : context.t('mobile.fotoAendern'),
                  trailing: Icon(AppIcons.camera.of(context), color: c.textMuted, size: 20),
                  onTap: () async {
                    final changed = await changePhoto(context, widget.api, me);
                    if (changed == null || !mounted) return;
                    setState(() => _me = changed);
                    widget.onChanged?.call(changed);
                  },
                ),
                GroupRow(
                  title: context.t('mobile.instanz'),
                  trailing: Text(widget.api.base.host, style: context.type.bodyMedium),
                ),
                GroupRow(
                  title: context.t('mobile.rolle'),
                  trailing: Text(_roleName(context, me.role), style: context.type.bodyMedium),
                ),
                if (me.personal && widget.onUsage != null)
                  GroupRow(
                    key: const ValueKey('settings-usage'),
                    title: context.t('personal.usage'),
                    subtitle: _space?.usage(context),
                    trailing: Icon(AppIcons.chevron.of(context), color: c.textMuted, size: 20),
                    onTap: () {
                      Navigator.of(context).pop();
                      widget.onUsage!();
                    },
                  ),
              ],
            ),
            if (!me.teamSurface)
              Padding(
                padding: const EdgeInsets.fromLTRB(32, 8, 32, 0),
                child: Text(context.t('mobile.nurNotizen'), style: small),
              ),
          ],
          [
            if (widget.onSwitch != null)
              _Organisations(
                api: widget.api,
                profiles: widget.profiles,
                active: widget.active,
                onSwitch: widget.onSwitch!,
                onAdd: widget.onAddOrganisation,
                onConnectAll: widget.onConnectAll,
              ),
            if (me.teamSurface && widget.onTour != null) ...[
              const SizedBox(height: 26),
              InsetGroup(
                dividerIndent: 14,
                children: [
                  if (_setup case final setup?)
                    GroupRow(
                      key: const ValueKey('settings-setup'),
                      title: context.t('nav.setupPage'),
                      subtitle: context.t('setup.progress', args: {'done': setup.done, 'total': 3}),
                      trailing: Icon(AppIcons.chevron.of(context), color: c.textMuted, size: 20),
                      onTap: () {
                        Navigator.of(context).pop();
                        widget.onSetup!(setup);
                      },
                    ),
                  GroupRow(
                    title: context.t('tour.titel'),
                    trailing: Icon(AppIcons.chevron.of(context), color: c.textMuted, size: 20),
                    onTap: () {
                      Navigator.of(context).pop();
                      widget.onTour!();
                    },
                  ),
                ],
              ),
            ],
          ],
        ],
      ),
      (
        id: 'view',
        icon: AppIcons.eye,
        title: context.t('level.label'),
        blocks: [
          [
            // How much of an agent's work the conversations show (#869): the
            // web's three levels, kept on this device.
            if (me.teamSurface) ...[
              SectionTitle(context.t('level.label')),
              ValueListenableBuilder<Level>(
                valueListenable: LevelPref.level,
                builder: (context, level, _) => InsetGroup(
                  dividerIndent: 14,
                  children: [
                    for (final (l, title, text) in [
                      (Level.simple, context.t('level.simple'), context.t('level.simpleText')),
                      (Level.standard, context.t('level.standard'), context.t('level.standardText')),
                      (Level.tech, context.t('level.tech'), context.t('level.techText')),
                    ])
                      _LevelRow(
                        key: ValueKey('level:${l.name}'),
                        title: title,
                        text: text,
                        selected: l == level,
                        onTap: () => LevelPref.set(l),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(32, 8, 32, 0),
                child: Text(context.t('level.hint'), style: small),
              ),
              // The technical settings, and a conversation as quiet as one
              // likes (#960).
              ListenableBuilder(
                listenable: LevelPref.changes,
                builder: (context, _) => LevelPref.level.value != Level.tech
                    ? const SizedBox.shrink()
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SectionTitle(context.t('level.chat')),
                          InsetGroup(
                            dividerIndent: 14,
                            children: [
                              for (final (l, title, text) in [
                                (Level.simple, context.t('level.chatSimple'), context.t('level.chatSimpleText')),
                                (Level.standard, context.t('level.chatStandard'), context.t('level.chatStandardText')),
                                (Level.tech, context.t('level.chatTech'), context.t('level.chatTechText')),
                              ])
                                _LevelRow(
                                  key: ValueKey('chat-level:${l.name}'),
                                  title: title,
                                  text: text,
                                  selected: l == LevelPref.inChat,
                                  onTap: () => LevelPref.setChat(l),
                                ),
                            ],
                          ),
                        ],
                      ),
              ),
            ],
          ],
        ],
      ),
      (
        id: 'computer',
        icon: AppIcons.laptop,
        title: context.t('computer.page'),
        blocks: [
          // This computer as a place for agents (#885, #905).
          [if (ThisComputer.able && me.teamSurface) MyComputer(api: widget.api, me: me)],
        ],
      ),
      (
        id: 'notices',
        icon: AppIcons.bell,
        title: context.t('mobile.mitteilungen'),
        blocks: [
          [
            // Notifications (#379): questions, answers, results.
            if (PushNotices.supported && me.teamSurface) ...[
              SectionTitle(context.t('mobile.mitteilungen')),
              InsetGroup(
                children: [
                  GroupRow(
                    title: context.t('mobile.mitteilungenAn'),
                    trailing: Switch.adaptive(
                      value: _push ?? true,
                      onChanged: (on) async {
                        setState(() => _push = on);
                        await PushNotices.instance.setEnabled(on);
                      },
                    ),
                  ),
                  // The sound (#381): covey's own, one per kind of news.
                  GroupRow(
                    title: context.t('mobile.ton'),
                    trailing: Text(_soundLabel(context, _sound), style: context.type.bodyMedium),
                    onTap: _pickSound,
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(32, 8, 32, 0),
                child: Text(context.t('mobile.mitteilungenHinweis'), style: small),
              ),
            ],
          ],
          [
            // The birds in a corner of the Mac's screen (#913).
            if (CornerBirds.supported && me.teamSurface) ...[
              SectionTitle(context.t('mobile.ecke')),
              InsetGroup(
                children: [
                  GroupRow(
                    title: context.t('mobile.eckeAnzahl'),
                    trailing: ListenableBuilder(
                      listenable: CornerBirds.instance,
                      // None is off.
                      builder: (context, _) => CupertinoSlidingSegmentedControl<int>(
                        key: const ValueKey('corner-count'),
                        groupValue: CornerBirds.instance.count,
                        backgroundColor: c.fill,
                        thumbColor: c.surface0,
                        children: {
                          for (var n = 0; n <= CornerBirds.most; n++)
                            n: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 6),
                              child: Text('$n', style: context.type.bodyMedium?.copyWith(color: c.textPrimary)),
                            ),
                        },
                        onValueChanged: (n) => CornerBirds.instance.setCount(n ?? 0),
                      ),
                    ),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(32, 8, 32, 0),
                child: Text(context.t('mobile.eckeHinweis'), style: small),
              ),
            ],
          ],
        ],
      ),
      (
        id: 'speech',
        icon: AppIcons.mic,
        title: context.t('mobile.spracherkennung'),
        blocks: [
          [
            SectionTitle(context.t('mobile.spracherkennung')),
            InsetGroup(
              dividerIndent: 14,
              children: [
                GroupRow(
                  title: context.t('mobile.sprachmodell'),
                  subtitle: _modelLine(context),
                  onTap: (_model.info?.models.where((m) => m.engine != 'speaker' && m.engine != 'vad').length ?? 0) > 1
                      ? _pickModel
                      : null,
                  tabularSubtitle: true,
                  trailing: _model.problem == SpeechModelProblem.off || _model.info == null || _model.downloading
                      ? null
                      : _model.onDevice
                      ? TextButton(onPressed: _model.remove, child: Text(context.t('mobile.modellEntfernen')))
                      : TextButton(
                          onPressed: () => _model.ensure(widget.api),
                          child: Text(context.t('mobile.modellLaden')),
                        ),
                ),
                GroupRow(
                  title: context.t('mobile.diktatTesten'),
                  trailing: Icon(AppIcons.chevron.of(context), color: c.textMuted, size: 18),
                  onTap: () => Navigator.of(
                    context,
                  ).push(MaterialPageRoute<void>(builder: (_) => DictationTestScreen(api: widget.api))),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(32, 8, 32, 0),
              child: Text(
                // The model's licence asks to be named with it (#353).
                [context.t('mobile.sprachHinweis'), ?_model.info?.credit].join('\n'),
                style: small,
              ),
            ),
          ],
          [
            // Calls (#494): a trial on the Mac, switched here, on this device.
            if (CallSettings.supported && me.teamSurface) ...[
              SectionTitle(context.t('call.setting')),
              InsetGroup(
                children: [
                  GroupRow(
                    title: context.t('call.settingSwitch'),
                    trailing: ValueListenableBuilder<bool>(
                      valueListenable: CallSettings.enabled,
                      builder: (context, on, _) => Switch.adaptive(value: on, onChanged: CallSettings.setEnabled),
                    ),
                  ),
                  // The call's tuning and its diagnostics (#498).
                  GroupRow(
                    title: context.t('call.settingsTitle'),
                    trailing: Icon(AppIcons.chevron.of(context), color: c.textMuted, size: 18),
                    onTap: () =>
                        Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const CallSettingsScreen())),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(32, 8, 32, 0),
                child: Text(context.t('call.settingHint'), style: small),
              ),
            ],
          ],
          [if (DictateAnywhere.supported) ..._anywhere(context, small)],
        ],
      ),
      (
        id: 'activity',
        icon: AppIcons.clock,
        title: context.t('mobile.aktivitaeten'),
        blocks: [
          [if (ActivityRecorder.supported) ..._activity(context, small)],
        ],
      ),
      (
        id: 'diagnostics',
        icon: AppIcons.wrench,
        title: context.t('mobile.diagnose'),
        blocks: [
          [
            SectionTitle(context.t('mobile.diagnose')),
            InsetGroup(
              dividerIndent: 14,
              children: [
                GroupRow(
                  title: context.t('mobile.protokollAufzeichnen'),
                  trailing: Switch.adaptive(
                    value: Diagnostics.instance.enabled,
                    onChanged: (on) async {
                      await Diagnostics.instance.setEnabled(on);
                      await _measureLog();
                    },
                  ),
                ),
                GroupRow(
                  title: context.t('mobile.protokollKopieren'),
                  subtitle: _logBytes == null ? null : '${(_logBytes! / 1000).ceil()} KB',
                  tabularSubtitle: true,
                  onTap: (_logBytes ?? 0) > 0 ? _copyLog : null,
                ),
                GroupRow(title: context.t('mobile.protokollLoeschen'), onTap: (_logBytes ?? 0) > 0 ? _clearLog : null),
              ],
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(32, 8, 32, 0),
              child: Text(context.t('mobile.diagnoseHinweis'), style: small),
            ),
          ],
          [
            // A new version of the Mac app (#421); only where there is a feed.
            if (Updater.supported) ...[
              const SizedBox(height: 8),
              InsetGroup(
                children: [
                  GroupRow(
                    title: context.t('mobile.updatesSuchen'),
                    trailing: Icon(AppIcons.chevron.of(context), color: c.textMuted, size: 20),
                    onTap: Updater.check,
                  ),
                ],
              ),
            ],
          ],
        ],
      ),
    ];
    final leave = <Widget>[
      const SizedBox(height: 28),
      InsetGroup(
        children: [
          InkWell(
            onTap: _disconnect,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 18),
              child: Center(
                child: Text(context.t('nav.logout'), style: context.type.titleMedium?.copyWith(color: c.textDanger)),
              ),
            ),
          ),
        ],
      ),
      // From an organisation the administrator removes somebody.
      if (me.personal)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: TextButton(
            key: const ValueKey('delete-account'),
            onPressed: _deleteAccount,
            child: Text(context.t('account.deleteTitle')),
          ),
        ),
    ];
    // The person's place, lit as an agent's is: their address picks one of the
    // eight plumages, the same one every time.
    return PlumageLight(
      tint: faceTone(me.email),
      child: Scaffold(
        appBar: ChromeAppBar(title: Text(context.t('mobile.einstellungen'))),
        body: SafeArea(
          top: false,
          bottom: false,
          child: LayoutBuilder(
            builder: (context, box) => box.maxWidth >= 840
                ? _wide(context, areas, leave)
                : PageColumn(
                    child: ListView(
                      padding: const EdgeInsets.only(bottom: 40),
                      children: [
                        for (final a in areas)
                          for (final b in a.blocks) ...b,
                        ...leave,
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  /// The area on screen where they stand beside each other.
  late String _area = widget.area;

  /// The areas at the left and the chosen one beside them (#899), its groups in
  /// two columns where the window has the room.
  Widget _wide(BuildContext context, List<_Area> all, List<Widget> leave) {
    final areas = [
      for (final a in all)
        if (a.blocks.any((b) => b.isNotEmpty)) a,
    ];
    final here = areas.firstWhere((a) => a.id == _area, orElse: () => areas.first);
    final blocks = [
      for (final b in here.blocks)
        if (b.isNotEmpty) b,
      if (here.id == 'account') leave,
    ];
    Widget column(Iterable<List<Widget>> of) =>
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [for (final b in of) ...b]);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: 248,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(12, 22, 4, 24),
            children: [
              for (final a in areas)
                _AreaRow(area: a, selected: a.id == here.id, onTap: () => setState(() => _area = a.id)),
            ],
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) {
              final two = box.maxWidth >= 860 && blocks.length > 1;
              return SingleChildScrollView(
                key: ValueKey('settings-area:${here.id}'),
                padding: const EdgeInsets.fromLTRB(4, 0, 8, 40),
                child: Align(
                  alignment: Alignment.topLeft,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: two ? 1480 : 760),
                    child: two
                        ? Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              for (final side in [0, 1])
                                Expanded(
                                  child: column([
                                    for (final (i, b) in blocks.indexed)
                                      if (i % 2 == side) b,
                                  ]),
                                ),
                            ],
                          )
                        : column(blocks),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// One area of the settings: its groups, each with its title and its hint.
typedef _Area = ({String id, AppIcon icon, String title, List<List<Widget>> blocks});

/// An area in the list at the left, marked as a place in the sidebar is.
class _AreaRow extends StatelessWidget {
  const _AreaRow({required this.area, required this.selected, required this.onTap});

  final _Area area;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final ink = selected ? c.textPrimary : c.textSecondary;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Semantics(
        button: true,
        selected: selected,
        child: Material(
          color: selected ? c.surface1 : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey('settings:${area.id}'),
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Row(
                  children: [
                    Icon(area.icon.of(context), size: 20, color: ink),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        area.title,
                        style: context.type.titleSmall?.copyWith(
                          color: ink,
                          fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One of the three levels of detail: its name, what it shows, and the mark
/// on the one in force. The sentence wraps — it is the explanation.
class _LevelRow extends StatelessWidget {
  const _LevelRow({super.key, required this.title, required this.text, required this.selected, required this.onTap});

  final String title;
  final String text;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 62),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(title, style: context.type.titleMedium),
                      const SizedBox(height: 2),
                      Text(text, style: context.type.bodyMedium),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                Icon(
                  selected ? AppIcons.picked.of(context) : AppIcons.unpicked.of(context),
                  size: 22,
                  color: selected ? c.textAccent : c.textMuted,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Dictation to try, and nothing is saved: the waveform shows whether the
/// microphone delivers sound, the text what the model makes of it. Where a
/// dictation in a note fails, this is where to find out why.
class DictationTestScreen extends StatefulWidget {
  const DictationTestScreen({super.key, required this.api, this.dictation});

  final CoveyApi api;
  final Dictation? dictation;

  @override
  State<DictationTestScreen> createState() => _DictationTestScreenState();
}

class _DictationTestScreenState extends State<DictationTestScreen> {
  late final Dictation _d = widget.dictation ?? Dictation(api: widget.api);

  @override
  void initState() {
    super.initState();
    _d.addListener(_changed);
  }

  @override
  void dispose() {
    _d.removeListener(_changed);
    if (widget.dictation == null) _d.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _toggle() async {
    if (_d.preparing) return;
    if (_d.running) {
      await _d.stop();
      return;
    }
    await _d.start();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final failed = !_d.running && !_d.preparing && _d.failure != null;
    final text = _d.text;
    return Scaffold(
      appBar: ChromeAppBar(title: Text(context.t('mobile.diktatTesten'))),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(context.t('mobile.diktatTestHinweis'), style: context.type.bodyMedium),
              const SizedBox(height: 16),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(color: c.surface2, borderRadius: BorderRadius.circular(20)),
                  child: SingleChildScrollView(
                    reverse: true,
                    child: Text(
                      failed
                          ? dictationFailure(context, _d.failure, _d.detail)
                          : _d.preparing
                          ? modelLoadingText(context, _d)
                          : text.isEmpty
                          ? (_d.running ? context.t('mobile.hoertZu') : context.t('mobile.nochNichtsGehoert'))
                          : text,
                      style: context.type.bodyLarge?.copyWith(
                        color: failed
                            ? c.textDanger
                            : text.isEmpty
                            ? c.textMuted
                            : c.textPrimary,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Waveform(levels: _d.levels, height: 48, active: _d.running),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _d.preparing ? null : _toggle,
                icon: Icon(_d.running ? AppIcons.stop.of(context) : AppIcons.mic.of(context)),
                label: Text(_d.running ? context.t('mobile.anhalten') : context.t('mobile.zuhoeren')),
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56), shape: const StadiumBorder()),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The organisations (#417): the ones paired on this device — the active one
/// ticked, a tap switches — and one line that connects those still missing, all
/// at once (#897). A key cannot switch itself, so each has one of its own.
class _Organisations extends StatefulWidget {
  const _Organisations({
    required this.api,
    required this.profiles,
    required this.active,
    required this.onSwitch,
    required this.onAdd,
    required this.onConnectAll,
  });

  final CoveyApi api;
  final List<Profile> profiles;
  final Profile? active;
  final ValueChanged<Profile> onSwitch;
  final VoidCallback? onAdd;
  final VoidCallback? onConnectAll;

  @override
  State<_Organisations> createState() => _OrganisationsState();
}

class _OrganisationsState extends State<_Organisations> {
  List<Membership> _seats = const [];

  @override
  void initState() {
    super.initState();
    widget.api.memberships().then((m) {
      if (mounted) setState(() => _seats = m);
    }, onError: (_) {});
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final host = widget.api.base.host;
    // Seats on this instance that have no connection here yet.
    final paired = {
      for (final p in widget.profiles)
        if (Uri.tryParse(p.instance)?.host == host || p.instance == host) p.orgId,
    };
    final open = _seats.where((m) => !paired.contains(m.orgId)).toList();
    String name(Profile p) {
      if (p.personal) return context.t('personal.title');
      if (p.label.isNotEmpty) return p.label;
      return _seats.where((m) => m.orgId == p.orgId).firstOrNull?.orgName ??
          (Uri.tryParse(p.instance)?.host ?? p.instance);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OwnInvitations(api: widget.api, onJoined: () => widget.onConnectAll?.call()),
        SectionTitle(context.t('nav.orgSwitch')),
        InsetGroup(
          children: [
            for (final p in widget.profiles)
              GroupRow(
                title: name(p),
                subtitle: Uri.tryParse(p.instance)?.host ?? p.instance,
                trailing: widget.active != null && p.sameAs(widget.active!) && p.key == widget.active!.key
                    ? Icon(Icons.check_rounded, color: c.textAccent)
                    : null,
                onTap: () => widget.onSwitch(p),
              ),
            if (open.isNotEmpty && widget.onConnectAll != null)
              GroupRow(
                title: context.t('mobile.alleVerbinden'),
                subtitle: open.map((m) => m.personal ? context.t('personal.title') : m.orgName).join(', '),
                trailing: Icon(AppIcons.link.of(context), color: c.textAccent, size: 20),
                onTap: widget.onConnectAll,
              ),
            if (widget.onAdd != null)
              GroupRow(
                title: context.t('mobile.orgKoppeln'),
                trailing: Icon(AppIcons.add.of(context), color: c.textAccent, size: 20),
                onTap: widget.onAdd,
              ),
          ],
        ),
      ],
    );
  }
}

/// The role by its name in the catalogue; one the app does not know yet as the
/// server calls it.
String _roleName(BuildContext context, String role) {
  final key = 'role.$role';
  final name = context.t(key);
  return name == key ? role : name;
}
