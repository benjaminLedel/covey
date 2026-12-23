/// How a voice talks and sounds: the chat tone, the spoken voice at the
/// organisation's voice provider, and listening to it
/// (web/src/components/{ChatToneForm,SpeechForm,ProviderVoicePicker}.tsx).
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../api.dart';
import '../call/provider.dart';
import '../call/sounds.dart';
import '../call/spoken_voice.dart';
import '../call/voice.dart';
import '../chat_files.dart';
import '../i18n.dart';
import '../screens/agent_parts.dart';
import 'voices_model.dart';
import 'workflows_inspector.dart' show WfChoice, WfField, WfInput;

/// Whether a sample is played here; elsewhere it is handed over as a file.
bool get playsVoices => !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

/// Says [text] with a provider voice and completes when it has been heard. On
/// a device without the call's audio output the MP3 is saved instead.
/// Swapped in tests.
Future<void> Function(CoveyApi api, String text, SpokenVoice voice, String language) sayVoiceSample = _say;

Future<void> Function() stopVoiceSample = () async {
  if (playsVoices) await const ChannelEarconOutput().stopEarcon();
};

Future<void> _say(CoveyApi api, String text, SpokenVoice voice, String language) async {
  if (!playsVoices) {
    final (_, stream) = await api.synthesizeSpeechStream(
      text,
      voice: voice.voice,
      speed: voice.speed,
      instructions: voice.instructions,
      language: language,
    );
    final bytes = BytesBuilder();
    await for (final chunk in stream) {
      bytes.add(chunk);
    }
    await saveFile(fileName: 'voice-sample.mp3', bytes: bytes.takeBytes(), mimeType: 'audio/mpeg');
    return;
  }
  final samples = <double>[];
  var rate = 0;
  await for (final pcm in providerVoice(api, voice, agentId: '').stream(text, language: language)) {
    samples.addAll(pcm.samples);
    rate = pcm.sampleRate;
  }
  if (samples.isEmpty) return;
  final whole = Pcm(Float32List.fromList(samples), rate);
  await const ChannelEarconOutput().playEarcon(whole, volume: 1);
  await Future<void>.delayed(whole.duration);
}

/// The button that listens: it turns into stop while it speaks.
class ListenButton extends StatefulWidget {
  const ListenButton({super.key, required this.api, required this.text, required this.voice, this.language = ''});

  final CoveyApi api;
  final String Function() text;
  final SpokenVoice Function() voice;
  final String language;

  @override
  State<ListenButton> createState() => _ListenButtonState();
}

class _ListenButtonState extends State<ListenButton> {
  bool _playing = false;
  int _turn = 0;
  String _error = '';

  @override
  void dispose() {
    if (_playing) unawaited(stopVoiceSample());
    super.dispose();
  }

  Future<void> _toggle() async {
    final turn = ++_turn;
    if (_playing) {
      setState(() => _playing = false);
      await stopVoiceSample();
      return;
    }
    setState(() {
      _playing = true;
      _error = '';
    });
    try {
      await sayVoiceSample(widget.api, widget.text(), widget.voice(), widget.language);
    } on ApiException catch (e) {
      _error = e.message;
    } catch (e) {
      _error = '$e';
    }
    if (mounted && turn == _turn) setState(() => _playing = false);
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SheetLink(
        key: const ValueKey('voice-listen'),
        label: _playing
            ? context.t('voiceSpeech.stop')
            : context.t(playsVoices ? 'voiceSpeech.preview' : 'agent.files.download'),
        quiet: true,
        onTap: _toggle,
      ),
      if (_error.isNotEmpty) SheetError(_error),
    ],
  );
}

class ChatToneForm extends StatefulWidget {
  const ChatToneForm({super.key, required this.value, required this.editable, required this.onSave});

  final VoiceJson value;
  final bool editable;

  /// Completes with what went wrong, or null.
  final Future<String?> Function(Map<String, Object?>) onSave;

  @override
  State<ChatToneForm> createState() => _ChatToneFormState();
}

class _ChatToneFormState extends State<ChatToneForm> {
  late final _draft = {
    for (final k in const ['address', 'tone', 'emoji', 'note']) k: voiceStr(widget.value[k]),
  };
  String? _said;
  bool _busy = false;

  Future<void> _save() async {
    setState(() => _busy = true);
    final words = context.t('chatTone.saved');
    final failed = await widget.onSave({
      for (final e in _draft.entries)
        if (e.value.isNotEmpty) e.key: e.value,
    });
    if (mounted) {
      setState(() {
        _busy = false;
        _said = failed ?? words;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    Widget choice(String k, List<String> options) => WfField(
      t('chatTone.$k'),
      WfChoice(
        key: ValueKey('tone-$k'),
        value: _draft[k]!,
        options: [('', t('chatTone.unset')), for (final o in options) (o, t('chatTone.${k}_$o'))],
        onChanged: widget.editable
            ? (v) => setState(() {
                _draft[k] = v;
                _said = null;
              })
            : null,
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        choice('address', const ['du', 'sie', 'auto']),
        choice('tone', const ['casual', 'matter_of_fact', 'formal']),
        choice('emoji', const ['never', 'sparingly', 'freely']),
        WfField(
          t('chatTone.note'),
          WfInput(
            key: const ValueKey('tone-note'),
            value: _draft['note']!,
            hint: t('chatTone.notePlaceholder'),
            enabled: widget.editable,
            onChanged: (v) => _draft['note'] = v.length > 300 ? v.substring(0, 300) : v,
          ),
        ),
        if (widget.editable)
          SheetLink(
            key: const ValueKey('tone-save'),
            label: t('chatTone.save'),
            quiet: true,
            onTap: _busy ? null : _save,
          ),
        if (_said != null) SheetHint(_said!),
      ],
    );
  }
}

/// The spoken voice (#497): the name at the provider, a style hint, the speed.
class SpeechForm extends StatefulWidget {
  const SpeechForm({
    super.key,
    required this.api,
    required this.value,
    required this.name,
    required this.editable,
    required this.onSave,
  });

  final CoveyApi api;
  final VoiceJson value;

  /// Who introduces themselves in the sample sentence.
  final String name;
  final bool editable;
  final Future<String?> Function(Map<String, Object?>) onSave;

  @override
  State<SpeechForm> createState() => _SpeechFormState();
}

class _SpeechFormState extends State<SpeechForm> {
  late String _voice = voiceStr(widget.value['voice']);
  late String _instructions = voiceStr(widget.value['instructions']);
  late double _speed = switch ((widget.value['speed'] as num?)?.toDouble()) {
    final double s when s > 0 => s.clamp(0.7, 1.3),
    _ => 1,
  };
  List<VoiceJson> _listed = const [];
  bool? _available;
  String? _said;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    try {
      final m = voiceMap(await widget.api.get('/speech/model'));
      if (mounted) setState(() => _available = m['synthesize'] == true);
    } on ApiException {
      if (mounted) setState(() => _available = false);
    }
    try {
      final l = voiceMap(await widget.api.get('/org/voice-provider/voices'));
      if (mounted && l['listed'] == true) setState(() => _listed = voiceList(l['voices']));
    } on ApiException {
      // A provider without a list leaves the name as free text.
    }
  }

  Future<void> _save() async {
    setState(() => _busy = true);
    final words = context.t('voiceSpeech.saved');
    final failed = await widget.onSave({
      if (_voice.trim().isNotEmpty) 'voice': _voice.trim(),
      if (_instructions.trim().isNotEmpty) 'instructions': _instructions.trim(),
      if ((_speed - 1).abs() >= 0.001) 'speed': double.parse(_speed.toStringAsFixed(2)),
    });
    if (mounted) {
      setState(() {
        _busy = false;
        _said = failed ?? words;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final names = [..._listed]
      ..sort((a, b) => '${a['language']}${a['display_name']}'.compareTo('${b['language']}${b['display_name']}'));
    final unlisted = _voice.isNotEmpty && !names.any((v) => v['name'] == _voice);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        WfField(
          t('voiceSpeech.voice'),
          names.isEmpty
              ? WfInput(
                  key: const ValueKey('speech-voice'),
                  value: _voice,
                  hint: t('voiceSpeech.voiceDefault'),
                  enabled: widget.editable,
                  onChanged: (v) => _voice = v,
                )
              : WfChoice(
                  key: const ValueKey('speech-voice'),
                  value: _voice,
                  options: [
                    ('', t('voiceSpeech.voiceDefault')),
                    if (unlisted) (_voice, t('voicePicker.unlisted', args: {'name': _voice})),
                    for (final v in names) ('${v['name']}', '${v['display_name']} (${v['language']})'),
                  ],
                  onChanged: widget.editable ? (v) => setState(() => _voice = v) : null,
                ),
        ),
        WfField(
          t('voiceSpeech.speed', args: {'speed': _speed.toStringAsFixed(2)}),
          Slider.adaptive(
            key: const ValueKey('speech-speed'),
            min: 0.7,
            max: 1.3,
            divisions: 12,
            value: _speed,
            onChanged: widget.editable ? (v) => setState(() => _speed = v) : null,
          ),
        ),
        WfField(
          t('voiceSpeech.instructions'),
          WfInput(
            key: const ValueKey('speech-instructions'),
            value: _instructions,
            hint: t('voiceSpeech.instructionsPlaceholder'),
            enabled: widget.editable,
            onChanged: (v) => _instructions = v.length > 300 ? v.substring(0, 300) : v,
          ),
        ),
        if (_available == false) SheetHint(t('voiceSpeech.noProvider')),
        Wrap(
          spacing: 16,
          children: [
            if (_available == true)
              ListenButton(
                api: widget.api,
                text: () => t('voiceSpeech.sample', args: {'name': widget.name}),
                voice: () => SpokenVoice(voice: _voice.trim(), instructions: _instructions.trim(), speed: _speed),
              ),
            if (widget.editable)
              SheetLink(
                key: const ValueKey('speech-save'),
                label: t('voiceSpeech.save'),
                quiet: true,
                onTap: _busy ? null : _save,
              ),
          ],
        ),
        if (_said != null) SheetHint(_said!),
      ],
    );
  }
}
