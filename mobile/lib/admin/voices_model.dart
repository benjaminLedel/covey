/// The rules the voice screens read the server's data with: the six steps of
/// the guided way (web/src/pages/voices/flow.ts) and the voices per occasion
/// (occasions.ts).
library;

import '../i18n.dart';

typedef VoiceJson = Map<String, Object?>;

VoiceJson voiceMap(Object? v) => v is Map ? v.cast<String, Object?>() : <String, Object?>{};
List<VoiceJson> voiceList(Object? v) => v is List ? [for (final x in v) voiceMap(x)] : <VoiceJson>[];
String voiceStr(Object? v) => v == null ? '' : '$v';

const voicePurposes = ['blog', 'support_mail', 'chat', 'offers', 'other'];
const voiceStepKeys = ['purpose', 'source', 'material', 'tone', 'preview', 'release'];
const occasions = ['chat', 'customers', 'publications'];

/// The server's bound on a department's audience note.
const audienceNoteMax = 400;

bool canEditVoices(String role) => role == 'org_admin' || role == 'agent_owner';

/* ---------- the guided way ---------- */

class VoiceStep {
  const VoiceStep(this.key, this.status, {this.required = true, this.blocker});

  final String key;

  /// done, open, optional or blocked.
  final String status;
  final bool required;

  /// The last part of a key under voices.flow.block.
  final String? blocker;
}

List<Object?> _items(Object? v) => v is List ? v : const [];

bool _hasText(VoiceJson v) =>
    voiceStr(v['card']).trim().isNotEmpty ||
    voiceStr(v['released_card']).trim().isNotEmpty ||
    _items(v['exemplars']).isNotEmpty ||
    _items(v['draft_exemplars']).isNotEmpty;

/// Whether a draft waits for release.
bool pendingDraft(VoiceJson v) =>
    _items(v['draft_exemplars']).isNotEmpty ||
    (voiceStr(v['card']).trim().isNotEmpty && voiceStr(v['card']) != voiceStr(v['released_card']));

int voiceVersion(VoiceJson v) => (v['version'] as num?)?.toInt() ?? 0;

List<VoiceStep> flowSteps({
  required String name,
  required String purpose,
  required String source,
  VoiceJson? voice,
  bool previewed = false,
}) {
  final purposeDone = name.trim().isNotEmpty && purpose.isNotEmpty;
  final src = voice?['source'] == 'described'
      ? 'described'
      : voice != null && voiceVersion(voice) > 0
      ? 'texts'
      : source == 'described'
      ? 'described'
      : voice != null
      ? 'texts'
      : source;
  final sourceDone = src.isNotEmpty && (src == 'chat' || voice != null);
  final VoiceStep material;
  if (src == 'chat') {
    material = const VoiceStep('material', 'blocked', blocker: 'chat');
  } else if (voice == null) {
    material = const VoiceStep('material', 'blocked', blocker: 'create');
  } else if (src == 'texts') {
    final built = voiceVersion(voice) > 0;
    final corpus = voice['corpus'];
    final texts = corpus is List
        ? voiceList(corpus).any((d) => d['kind'] != 'reference')
        : (voice['documents'] as num? ?? 0) > 0;
    material = VoiceStep(
      'material',
      built ? 'done' : 'open',
      blocker: built
          ? null
          : texts
          ? 'notBuilt'
          : 'noTexts',
    );
  } else {
    final written = _hasText(voice);
    material = VoiceStep('material', written ? 'done' : 'open', blocker: written ? null : 'noDescription');
  }
  final materialDone = material.status == 'done';
  final toneSet = voiceMap(voice?['chat_tone']).values.any((x) => voiceStr(x).isNotEmpty);
  final VoiceStep release;
  if (voice == null || !materialDone) {
    release = const VoiceStep('release', 'blocked', blocker: 'materialFirst');
  } else if (voiceStr(voice['card']).trim().isEmpty && voiceStr(voice['released_card']).trim().isEmpty) {
    release = const VoiceStep('release', 'blocked', blocker: 'noCard');
  } else if (voiceStr(voice['released_at']).isNotEmpty && !pendingDraft(voice)) {
    release = const VoiceStep('release', 'done');
  } else {
    release = const VoiceStep('release', 'open', blocker: 'notReleased');
  }
  return [
    VoiceStep(
      'purpose',
      purposeDone ? 'done' : 'open',
      blocker: purposeDone
          ? null
          : name.trim().isEmpty
          ? 'name'
          : 'purpose',
    ),
    VoiceStep(
      'source',
      sourceDone
          ? 'done'
          : !purposeDone
          ? 'blocked'
          : 'open',
      blocker: sourceDone
          ? null
          : !purposeDone
          ? 'purposeFirst'
          : src.isEmpty
          ? 'source'
          : 'create',
    ),
    material,
    VoiceStep(
      'tone',
      voice == null
          ? 'blocked'
          : toneSet
          ? 'done'
          : 'optional',
      required: false,
      blocker: voice == null ? 'create' : null,
    ),
    VoiceStep(
      'preview',
      !materialDone
          ? 'blocked'
          : previewed
          ? 'done'
          : 'optional',
      required: false,
      blocker: materialDone ? null : 'nothingToHear',
    ),
    release,
  ];
}

VoiceStep _step(List<VoiceStep> steps, String k) => steps.firstWhere((s) => s.key == k);

String currentStep(List<VoiceStep> steps) {
  for (final s in steps) {
    if (s.status != 'done' && (s.required || s.status == 'open')) return s.key;
  }
  return 'release';
}

String? blockerFor(List<VoiceStep> steps, String at) {
  final s = _step(steps, at);
  if (s.status == 'blocked') return s.blocker;
  if (s.required && s.status != 'done') return s.blocker;
  return null;
}

/// A step as the list shows it: "preset" holds a value, but an earlier
/// required step is still open.
String shownStatus(List<VoiceStep> steps, String k) {
  final i = steps.indexWhere((s) => s.key == k);
  final s = steps[i];
  if (s.status != 'done') return s.status;
  return steps.take(i).any((x) => x.required && x.status != 'done') ? 'preset' : 'done';
}

bool reachable(List<VoiceStep> steps, String k, {required bool created}) {
  if (created && (k == 'purpose' || k == 'source')) return false;
  return voiceStepKeys
      .take(voiceStepKeys.indexOf(k))
      .every((key) => blockerFor(steps, key) == null || (key == 'source' && created));
}

String stepperStep(List<VoiceStep> steps, String? wanted, {required bool created}) {
  if (wanted != null && reachable(steps, wanted, created: created)) return wanted;
  final at = currentStep(steps);
  return created && (at == 'purpose' || at == 'source') ? 'material' : at;
}

/// The one thing that waits for a person: which step, and what its button says.
({String step, String label})? nextAction(List<VoiceStep> steps) {
  if (_step(steps, 'purpose').status != 'done') return (step: 'purpose', label: 'purpose');
  final material = _step(steps, 'material');
  if (material.status != 'done') {
    return switch (material.blocker) {
      'noTexts' => (step: 'material', label: 'addTexts'),
      'notBuilt' => (step: 'material', label: 'build'),
      'noDescription' => (step: 'material', label: 'describe'),
      _ => null,
    };
  }
  return _step(steps, 'release').status == 'open' ? (step: 'release', label: 'release') : null;
}

/* ---------- voices per occasion ---------- */

/// The server's Voice.Assignable: a described voice once released, a measured
/// one once built with a profile.
bool voiceAssignable(VoiceJson v) {
  if (v['source'] == 'described') {
    return voiceStr(v['released_card']).isNotEmpty && _items(v['exemplars']).isNotEmpty;
  }
  return voiceVersion(v) > 0 && voiceMap(voiceMap(v['profile'])['bands']).isNotEmpty;
}

/// The voices a slot may be set to, plus whatever it names now.
List<(String, String)> slotOptions(List<VoiceJson> voices, String current, String notSet) => [
  ('', notSet),
  for (final v in voices)
    if (voiceAssignable(v) || v['id'] == current)
      (voiceStr(v['id']), '${v['name']}${voiceStr(v['language']).isEmpty ? '' : ' (${v['language']})'}'),
];

/// The body of the PUT that names voices: every occasion, "" for an empty one.
Map<String, String> slotsBody(Map<String, String> values) => {for (final o in occasions) o: values[o] ?? ''};

String levelText(Strings t, VoiceJson cell) {
  final level = voiceStr(cell['level']);
  if (level == 'department') {
    final reason = voiceStr(cell['reason']);
    final i = reason.lastIndexOf('×');
    final head = i < 0 ? reason : reason.substring(0, i);
    return t.t('voices.occ.level.department', args: {'name': head.replaceFirst('department:', '')});
  }
  return t.t('voices.occ.level.${level.isEmpty ? 'none' : level}');
}
